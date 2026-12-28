// SpaceShortcuts.swift — answer the system's own desktop shortcuts with instant switches
import AppKit
import CoreGraphics
import Foundation
import MacotronEngine

/// Takes over the Mission Control shortcuts that are turned on in System Settings, on the
/// keys they already have. macOS keeps a shortcut off after the process that turned it off
/// is gone, so what was taken is written down first and given back at the next launch if
/// this one never got to.
// ponytail: editing these shortcuts in System Settings turns the system's back on until
// plugins next reload. Watch com.apple.symbolichotkeys if anyone runs into that.
@MainActor
final class SpaceShortcuts {
    private static let takenKey = "takenSpaceShortcuts"
    private var hotKeys: [UInt32] = []

    /// The system's ids: 79 and 81 are "Move left/right a space", 118 to 133 are "Switch to Desktop 1" to 16.
    static let ids: [Int32] = [79, 81] + Array(118...133)

    enum Move: Equatable {
        case by(Int)
        case desktop(Int)
    }

    static func move(for id: Int32) -> Move? {
        switch id {
        case 79: return .by(-1)
        case 81: return .by(1)
        case 118...133: return .desktop(Int(id) - 117)
        default: return nil
        }
    }

    /// A Carbon hot key cannot ask for Globe, so Globe-1 would register as a bare 1 and
    /// stop it typing anywhere. Arrows and F-keys, 0x60 and up, always carry that flag.
    static func canRegister(keyCode: UInt32, flags: CGEventFlags) -> Bool {
        !flags.contains(.maskSecondaryFn) || keyCode >= 0x60
    }

    /// Returns how many shortcuts were taken over.
    func take() -> Int {
        guard hotKeys.isEmpty else { return hotKeys.count }
        // Never take keys we could not then answer.
        guard !Spaces.list().isEmpty else { return 0 }
        for id in Self.ids {
            guard let move = Self.move(for: id), SkyLight.isHotKeyEnabled(id),
                  let (keyCode, flags) = SkyLight.hotKey(id),
                  Self.canRegister(keyCode: keyCode, flags: flags) else { continue }
            Self.taken.append(id)
            SkyLight.setHotKey(id, enabled: false)
            if let hotKey = CarbonHotKeys.shared.register(
                keyCode: keyCode,
                carbonModifiers: CarbonHotKeys.modifiers(from: flags),
                handler: { DispatchQueue.main.async { Self.perform(move) } }
            ) {
                hotKeys.append(hotKey)
            } else {
                SkyLight.setHotKey(id, enabled: true)
                Self.taken.removeAll { $0 == id }
            }
        }
        return hotKeys.count
    }

    func release() {
        guard !hotKeys.isEmpty else { return }
        CarbonHotKeys.shared.unregister(hotKeys)
        hotKeys.removeAll()
        Self.giveBack()
    }

    /// Turn on again whatever is still written down as taken, except what the user has
    /// since turned off in System Settings. Taking one leaves that saved setting alone.
    static func giveBack() {
        guard !taken.isEmpty else { return }
        let saved = UserDefaults(suiteName: "com.apple.symbolichotkeys")?.dictionary(forKey: "AppleSymbolicHotKeys")
        for id in taken where ids.contains(id) && !isOff(id, in: saved) {
            SkyLight.setHotKey(id, enabled: true)
        }
        taken = []
    }

    static func isOff(_ id: Int32, in saved: [String: Any]?) -> Bool {
        (saved?[String(id)] as? [String: Any])?["enabled"] as? Bool == false
    }

    private static var taken: [Int32] {
        get { (UserDefaults.standard.array(forKey: takenKey) as? [Int] ?? []).compactMap(Int32.init(exactly:)) }
        set { UserDefaults.standard.set(newValue.map(Int.init), forKey: takenKey) }
    }

    /// These keys stop doing anything if we do nothing, so when a swipe cannot get there
    /// (another display, or no Accessibility) switch the plain way.
    private static func perform(_ move: Move) {
        let spaces = Spaces.list()
        let spec: [String: Any]
        var reachable = true
        switch move {
        case .by(let offset):
            spec = ["by": offset]
        case .desktop(let number):
            guard let space = desktop(number, in: spaces) else { return }
            spec = ["id": Int(space.id)]
            reachable = Spaces.rowUnderPointer(spaces).contains { $0.id == space.id }
        }
        if reachable, CGPreflightPostEventAccess() {
            _ = SpaceSwipe.go(spec)
        } else {
            _ = Spaces.go(spec)
        }
    }

    /// The system numbers desktops only, skipping full-screen apps.
    static func desktop(_ number: Int, in spaces: [SpaceInfo]) -> SpaceInfo? {
        let desktops = spaces.filter { $0.type == "user" }
        return desktops.indices.contains(number - 1) ? desktops[number - 1] : nil
    }
}

extension SkyLight {
    static func isHotKeyEnabled(_ id: Int32) -> Bool {
        symbol("SLSIsSymbolicHotKeyEnabled", as: (@convention(c) (Int32) -> Bool).self)?(id) ?? false
    }

    static func setHotKey(_ id: Int32, enabled: Bool) {
        _ = symbol("SLSSetSymbolicHotKeyEnabled", as: (@convention(c) (Int32, Bool) -> Int32).self)?(id, enabled)
    }

    static func hotKey(_ id: Int32) -> (keyCode: UInt32, flags: CGEventFlags)? {
        typealias Get = @convention(c) (
            Int32, UnsafeMutablePointer<UInt16>, UnsafeMutablePointer<UInt16>, UnsafeMutablePointer<UInt32>
        ) -> Int32
        guard let get = symbol("SLSGetSymbolicHotKeyValue", as: Get.self) else { return nil }
        var character: UInt16 = 0, keyCode: UInt16 = 0, flags: UInt32 = 0
        guard get(id, &character, &keyCode, &flags) == 0, keyCode != .max else { return nil }
        return (UInt32(keyCode), CGEventFlags(rawValue: UInt64(flags)))
    }
}
