import Foundation
import Testing
@testable import MacotronEngine

@MainActor
@Suite("Battery")
struct BatteryTests {
    @Test("click menu lists health, cycles, and settings — not a click-through")
    func menuShowsDetails() throws {
        let result = try PluginHarness.eval(plugin: "battery.js", mock: #"""
            var statusConfig = null;
            var macotron = {
                plugin: () => ({}),
                system: {
                    battery: () => ({
                        level: 80,
                        charging: true,
                        charged: false,
                        timeRemaining: -1,
                        timeToFull: 45,
                        source: "ac",
                        health: 96,
                        cycles: 69,
                        watts: 87,
                        lowPowerMode: false
                    })
                },
                menubar: { status: (id, cfg) => { statusConfig = cfg; } },
                url: { open: () => {} },
                every: () => {},
                command: () => {},
                notify: { toast: () => {} }
            };
            """#, extra: #"""
            JSON.stringify({
                onClick: typeof statusConfig.onClick,
                menu: statusConfig.menu.map((row) => row === "-" ? "-" : row.title)
            })
            """#)
        #expect(result.contains("\"onClick\":\"undefined\""))
        #expect(result.contains("Maximum capacity 96%"))
        #expect(result.contains("69 cycles"))
        #expect(result.contains("87W adapter"))
        #expect(result.contains("Battery Settings"))
    }

    @Test("a full battery on the adapter reads Charged, not 0m to full")
    func fullOnAdapterReadsCharged() throws {
        // kIOPSIsCharged stays false on this Mac while the adapter is in and
        // there is nothing left to charge, so only timeToFull says it is done.
        let result = try PluginHarness.eval(plugin: "battery.js", mock: #"""
            var statusConfig = null;
            var macotron = {
                plugin: () => ({}),
                system: {
                    battery: () => ({
                        level: 100,
                        charging: true,
                        charged: false,
                        timeRemaining: -1,
                        timeToFull: 0,
                        source: "ac",
                        lowPowerMode: false
                    })
                },
                menubar: { status: (id, cfg) => { statusConfig = cfg; } },
                url: { open: () => {} },
                every: () => {},
                command: () => {},
                notify: { toast: () => {} }
            };
            """#, extra: #"""
            JSON.stringify({
                subtitle: statusConfig.subtitle,
                menu: statusConfig.menu.map((row) => row === "-" ? "-" : row.title)
            })
            """#)
        #expect(result.contains("\"subtitle\":\"Charged\""))
        #expect(!result.contains("0m"))
        #expect(result.contains("Power adapter \u{00B7} Charged"))
    }

    @Test("just plugged in at 32% reads Charging, not Charged")
    func justPluggedInReadsCharging() throws {
        // macOS reports 0 minutes to full until it has an estimate.
        let result = try PluginHarness.eval(plugin: "battery.js", mock: #"""
            var statusConfig = null;
            var macotron = {
                plugin: () => ({}),
                system: {
                    battery: () => ({
                        level: 32,
                        charging: true,
                        charged: false,
                        timeRemaining: -1,
                        timeToFull: 0,
                        source: "ac",
                        lowPowerMode: false
                    })
                },
                menubar: { status: (id, cfg) => { statusConfig = cfg; } },
                url: { open: () => {} },
                every: () => {},
                command: () => {},
                notify: { toast: () => {} }
            };
            """#, extra: #"""
            JSON.stringify({
                subtitle: statusConfig.subtitle,
                menu: statusConfig.menu.map((row) => row === "-" ? "-" : row.title)
            })
            """#)
        #expect(result.contains("\"subtitle\":\"Charging\""))
        #expect(!result.contains("0m"))
        #expect(result.contains("Power adapter \u{00B7} Charging"))
    }

    @Test("time to full still shows while it is charging")
    func chargingShowsTimeToFull() throws {
        let result = try PluginHarness.eval(plugin: "battery.js", mock: #"""
            var statusConfig = null;
            var macotron = {
                plugin: () => ({}),
                system: {
                    battery: () => ({
                        level: 80,
                        charging: true,
                        charged: false,
                        timeRemaining: -1,
                        timeToFull: 45,
                        source: "ac",
                        lowPowerMode: false
                    })
                },
                menubar: { status: (id, cfg) => { statusConfig = cfg; } },
                url: { open: () => {} },
                every: () => {},
                command: () => {},
                notify: { toast: () => {} }
            };
            """#, extra: "statusConfig.subtitle")
        #expect(result == "45m to full")
    }

    @Test("held short of full on the adapter reads Not charging, not a time to full")
    func heldReadsNotCharging() throws {
        // Optimized Charging still reports a time to full while it holds.
        let result = try PluginHarness.eval(plugin: "battery.js", mock: #"""
            var statusConfig = null;
            var macotron = {
                plugin: () => ({}),
                system: {
                    battery: () => ({
                        level: 89,
                        charging: false,
                        charged: false,
                        timeRemaining: -1,
                        timeToFull: 31,
                        source: "ac",
                        lowPowerMode: false
                    })
                },
                menubar: { status: (id, cfg) => { statusConfig = cfg; } },
                url: { open: () => {} },
                every: () => {},
                command: () => {},
                notify: { toast: () => {} }
            };
            """#, extra: #"""
            JSON.stringify({
                subtitle: statusConfig.subtitle,
                menu: statusConfig.menu.map((row) => row === "-" ? "-" : row.title)
            })
            """#)
        #expect(result.contains("\"subtitle\":\"Not charging\""))
        #expect(result.contains("Power adapter \u{00B7} Not charging"))
        #expect(!result.contains("31m"))
    }

    @Test("compact mode shortens the menu bar text and leaves the menu alone", arguments: [
        ("level: 89, charging: false, source: 'ac', timeToFull: 31", "N/C|0"),
        ("level: 100, charging: true, source: 'ac', timeToFull: 0", "Full|0"),
        ("level: 80, charging: true, source: 'ac', timeToFull: 45", "0:45|0"),
        ("level: 32, charging: true, source: 'ac', timeToFull: 0", "Chg|0"),
        ("level: 60, charging: false, source: 'battery', timeRemaining: 185", "3:05|0"),
        ("level: 60, charging: false, source: 'battery', timeRemaining: -1", "Batt|0"),
        ("level: null", "undefined|0"),
    ])
    func compact(battery: String, expected: String) throws {
        let result = try PluginHarness.eval(plugin: "battery.js", mock: """
            var statusConfig = null;
            var macotron = {
                plugin: () => ({ compact: true }),
                system: { battery: () => ({ \(battery) }) },
                menubar: { status: (id, cfg) => { statusConfig = cfg; } },
                every: () => {},
                command: () => {}
            };
            """, extra: """
            statusConfig.subtitle + "|" + statusConfig.minWidth
                + (statusConfig.menu.some((row) => /N\\/C|Chg|Batt$/.test(row.title)) ? " in menu" : "")
            """)
        #expect(result == expected)
    }

    @Test("low power mode menu item turns it on and toasts")
    func lowPowerModeTurnsOn() throws {
        let engine = try PluginHarness.load(plugin: "battery.js", mock: #"""
            var statusConfig = null;
            var setArg = null;
            var toast = null;
            var macotron = {
                plugin: () => ({}),
                system: {
                    battery: () => ({
                        level: 80,
                        charging: false,
                        charged: false,
                        timeRemaining: 120,
                        timeToFull: -1,
                        source: "battery",
                        lowPowerMode: false
                    }),
                    setLowPowerMode: (on) => { setArg = on; return Promise.resolve({ ok: true, lowPowerMode: on }); }
                },
                menubar: { status: (id, cfg) => { statusConfig = cfg; } },
                url: { open: () => {} },
                every: () => {},
                command: () => {},
                notify: { toast: (title, body) => { toast = { title: title, body: body }; } }
            };
            """#, extra: #"""
            var row = statusConfig.menu.find((item) => item.title && item.title.indexOf("Low Power Mode") === 0);
            var hasClick = typeof row.onClick === "function";
            row.onClick();
            """#)
        // setLowPowerMode is a promise, so the toast lands once the job queue
        // has drained -- which load()'s evaluate does on its way out.
        let result = PluginHarness.run(engine, #"""
            JSON.stringify({ setArg: setArg, toast: toast, hasClick: hasClick })
            """#)
        #expect(result.contains("\"hasClick\":true"))
        #expect(result.contains("\"setArg\":true"))
        #expect(result.contains("\"title\":\"Low Power Mode\""))
        #expect(result.contains("\"body\":\"on\""))
    }
}
