import AppKit
import ServiceManagement

/// Copies settings saved under the old Framemark bundle ID, once, so the rename keeps them.
private func migrateLegacyDefaults() {
    let defaults = UserDefaults.standard
    let marker = "migratedFromFramemark"
    guard Bundle.main.bundleIdentifier != nil, !defaults.bool(forKey: marker) else { return }
    for (key, value) in defaults.persistentDomain(forName: "com.framemark.capture") ?? [:]
        where defaults.object(forKey: key) == nil {
        defaults.set(value, forKey: key)
    }
    defaults.set(true, forKey: marker)
}

/// Turns on Start at login the first time the app runs. Only once, so turning it off in Settings sticks.
private func enableStartAtLoginOnce() {
    let defaults = UserDefaults.standard
    let marker = "startAtLoginDefaultApplied"
    guard Bundle.main.bundleIdentifier != nil, !defaults.bool(forKey: marker) else { return }
    do {
        try SMAppService.mainApp.register()
        defaults.set(true, forKey: marker)
    } catch {
        NSLog("Cleanshot Z couldn't turn on Start at login: \(error)")
    }
}

let arguments = CommandLine.arguments
if arguments.count == 3, arguments[1] == CrashRelaunch.flag, let pid = pid_t(arguments[2]) {
    CrashRelaunch.watch(pid)
}

MainActor.assumeIsolated {
    migrateLegacyDefaults()
    enableStartAtLoginOnce()
    CrashRelaunch.start()
    let app = NSApplication.shared
    let controller = AppController()
    app.delegate = controller
    app.setActivationPolicy(.accessory)
    withExtendedLifetime(controller) { app.run() }
}
