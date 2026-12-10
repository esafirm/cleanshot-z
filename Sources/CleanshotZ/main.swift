import AppKit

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

MainActor.assumeIsolated {
    migrateLegacyDefaults()
    let app = NSApplication.shared
    let controller = AppController()
    app.delegate = controller
    app.setActivationPolicy(.accessory)
    withExtendedLifetime(controller) { app.run() }
}
