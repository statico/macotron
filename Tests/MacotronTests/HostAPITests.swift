import AppKit
import CoreAudio
import Foundation
import IOKit.ps
import Testing
@testable import Modules

@Suite("Spaces")
struct SpacesTests {
    @Test("type names")
    func types() {
        #expect(Spaces.typeName(0) == "user")
        #expect(Spaces.typeName(4) == "fullscreen")
        #expect(Spaces.typeName(9) == "other")
    }

    @Test("parse display dictionaries")
    func parse() {
        let raw: [[String: Any]] = [
            [
                "Display Identifier": "ABC",
                "Current Space": ["id64": 11],
                "Spaces": [
                    ["id64": 10, "type": 0],
                    ["id64": 11, "type": 0],
                    ["id64": 12, "type": 4],
                ],
            ],
        ]
        let spaces = Spaces.parse(raw)
        #expect(spaces.count == 3)
        #expect(spaces[0].desktop == 1)
        #expect(spaces[1].desktop == 2)
        #expect(spaces[1].current)
        #expect(spaces[1].index == 2)
        #expect(spaces[1].display == "ABC")
        #expect(spaces[2].type == "fullscreen")
        #expect(!spaces[0].current)
    }

    @Test("int coercion")
    func ints() {
        #expect(Coerce.int(3) == 3)
        #expect(Coerce.int(NSNumber(value: 9)) == 9)
        #expect(Coerce.int(2.0) == 2)
        #expect(Coerce.int("x") == nil)
        #expect(Coerce.int(nil) == nil)
        #expect(Coerce.double(2) == 2.0)
        #expect(Coerce.double("x") == nil)
    }
}

@Suite("SpaceSwipe")
@MainActor
struct SpaceSwipeTests {
    private let row = (0..<3).map {
        SpaceInfo(id: UInt64(10 + $0), index: $0 + 1, desktop: $0 + 1, display: "A", current: $0 == 0, type: "user")
    }

    @Test("a relative move never leaves the row")
    func bounds() {
        #expect(SpaceSwipe.target(["by": 1], in: row, from: 0) == 1)
        #expect(SpaceSwipe.target(["by": 1], in: row, from: 2) == nil)
        #expect(SpaceSwipe.target(["by": -1], in: row, from: 0) == nil)
        #expect(SpaceSwipe.target(["by": Int.max], in: row, from: 2) == nil)
        #expect(SpaceSwipe.target(["by": 1], in: [], from: 0) == nil)
        #expect(Spaces.relative(3) == nil)
    }

    @Test("a negative number names no space")
    func negative() {
        #expect(Spaces.resolve(-1) == nil)
        #expect(Spaces.resolve(["id": -1]) == nil)
        #expect(Spaces.parse([["Spaces": [["id64": -1]]]]).isEmpty)
    }

    @Test("system shortcuts map to moves, and desktop numbers skip full-screen apps")
    func shortcuts() {
        #expect(SpaceShortcuts.ids.allSatisfy { SpaceShortcuts.move(for: $0) != nil })
        #expect(SpaceShortcuts.move(for: 79) == .by(-1))
        #expect(SpaceShortcuts.move(for: 81) == .by(1))
        #expect(SpaceShortcuts.move(for: 118) == .desktop(1))
        #expect(SpaceShortcuts.move(for: 64) == nil)
        var spaces = row
        spaces[1].type = "fullscreen"
        #expect(SpaceShortcuts.desktop(2, in: spaces)?.id == 12)
        #expect(SpaceShortcuts.desktop(3, in: spaces) == nil)
        #expect(SpaceShortcuts.desktop(0, in: spaces) == nil)

        let globe = CGEventFlags.maskSecondaryFn
        #expect(!SpaceShortcuts.canRegister(keyCode: 18, flags: globe))
        #expect(SpaceShortcuts.canRegister(keyCode: 18, flags: .maskControl))
        #expect(SpaceShortcuts.canRegister(keyCode: 123, flags: [globe, .maskControl]))

        let saved: [String: Any] = ["118": ["enabled": false], "119": ["enabled": 1]]
        #expect(SpaceShortcuts.isOff(118, in: saved))
        #expect(!SpaceShortcuts.isOff(119, in: saved))
        #expect(!SpaceShortcuts.isOff(120, in: saved))
    }

    @Test("fixed point keeps the sign of a tiny value")
    func fixedPoint() {
        #expect(SpaceSwipe.fixed(0.000016) == 1)
        #expect(SpaceSwipe.fixed(-0.000001) == -1)
        #expect(SpaceSwipe.fixed(0) == 0)
        #expect(SpaceSwipe.fixed(-9999) == -655_294_464)
    }

    @Test("macOS 27 events carry a HID record and survive the round trip")
    func modern() throws {
        for phase in SpaceSwipe.Phase.allCases {
            let event = try #require(SpaceSwipe.modernEvent(phase, right: true, natural: true))
            #expect(event.getIntegerValueField(CGEventField(rawValue: 55)!) == 30)
            #expect(event.getIntegerValueField(CGEventField(rawValue: 132)!) == phase.rawValue)
            #expect(event.getDoubleValueField(CGEventField(rawValue: 124)!) < 0)
            #expect(SpaceSwipe.hidRecord(for: event).count == (phase == .ended ? 96 : 68))
        }
        let ended = try #require(SpaceSwipe.modernEvent(.ended, right: true, natural: false))
        #expect(ended.getDoubleValueField(CGEventField(rawValue: 129)!) == 9999)
    }
}

@Suite("AppMenu")
struct AppMenuTests {
    @Test("shortcut suffix is ignored")
    func shortcut() {
        #expect(AppMenu.stripShortcut("New\t⌘N") == "New")
        #expect(AppMenu.match("New Window…", "New Window"))
        #expect(AppMenu.match("Save", "Save"))
        #expect(!AppMenu.match("Save As…", "Save"))
    }
}

@Suite("ShortcutsCLI")
struct ShortcutsCLITests {
    @Test("list output splits on lines")
    func parse() {
        #expect(ShortcutsCLI.parseList("One\nTwo\n\nThree\n") == ["One", "Two", "Three"])
    }
}

@Suite("AppControl")
struct AppControlTests {
    @Test("empty bundle id uses the frontmost app helper")
    func running() {
        #expect(AppControl.running("io.statico.macotron.missing-app") == nil)
    }
}

@Suite("BatteryStatus")
struct BatteryStatusTests {
    @Test("maps IOPS fields including time remaining")
    func snapshot() {
        let snap = BatteryStatus.snapshot([[
            kIOPSCurrentCapacityKey as String: 80,
            kIOPSMaxCapacityKey as String: 100,
            kIOPSPowerSourceStateKey as String: kIOPSACPowerValue as String,
            kIOPSIsChargedKey as String: false,
            kIOPSTimeToEmptyKey as String: -1,
            kIOPSTimeToFullChargeKey as String: 45,
        ]])
        #expect(snap["level"] as? Double == 80)
        #expect(snap["charging"] as? Bool == true)
        #expect(snap["charged"] as? Bool == false)
        #expect(snap["timeRemaining"] as? Int == -1)
        #expect(snap["timeToFull"] as? Int == 45)
        #expect(snap["source"] as? String == "ac")
    }

    @Test("on the adapter but held by charge preservation is not charging")
    func notCharging() {
        let snap = BatteryStatus.snapshot([[
            kIOPSPowerSourceStateKey as String: kIOPSACPowerValue as String,
            kIOPSIsChargingKey as String: false,
        ]])
        #expect(snap["charging"] as? Bool == false)
        #expect(snap["source"] as? String == "ac")
    }

    @Test("smart battery extras include health, cycles, and adapter watts")
    func smartExtras() {
        let extras = BatteryStatus.smartExtras([
            "CycleCount": 69,
            "AppleRawMaxCapacity": 6004,
            "DesignCapacity": 6249,
            "AdapterDetails": ["Watts": 87],
        ])
        #expect(extras["cycles"] as? Int == 69)
        #expect(extras["health"] as? Int == 96)
        #expect(extras["watts"] as? Int == 87)
    }

    @Test("low power mode script uses pmset with admin privileges")
    func lowPowerModeScript() {
        #expect(LowPowerMode.script(true).contains("lowpowermode 1"))
        #expect(LowPowerMode.script(false).contains("lowpowermode 0"))
        #expect(LowPowerMode.script(true).contains("administrator privileges"))
    }

    @Test("low power mode dry run skips pmset")
    func lowPowerModeDryRun() {
        let result = LowPowerMode.set(true, dryRun: true)
        #expect(result["ok"] as? Bool == true)
        #expect(result["lowPowerMode"] as? Bool == true)
        #expect(result["error"] == nil)
    }
}

@Suite("ClipboardPasteboard")
struct ClipboardPasteboardTests {
    @Test("types are UTI strings")
    func typeNames() {
        #expect(ClipboardPasteboard.names([.string, .png]) == [
            NSPasteboard.PasteboardType.string.rawValue,
            NSPasteboard.PasteboardType.png.rawValue,
        ])
    }
}

@Suite("ContactsList")
struct ContactsListTests {
    @Test("search matches name email phone org")
    func matches() {
        #expect(ContactsList.matches("ada", name: "Ada Lovelace", emails: ["ada@x.com"], phones: [], organization: ""))
        #expect(ContactsList.matches("555", name: "Ada", emails: [], phones: ["555-0100"], organization: ""))
        #expect(ContactsList.matches("acme", name: "Ada", emails: [], phones: [], organization: "Acme"))
        #expect(!ContactsList.matches("bob", name: "Ada Lovelace", emails: [], phones: [], organization: ""))
        #expect(ContactsList.matches("", name: "Ada", emails: [], phones: [], organization: ""))
    }
}
