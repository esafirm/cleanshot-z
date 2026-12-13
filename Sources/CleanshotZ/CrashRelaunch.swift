import AppKit

/// Reopens the app after a crash. A second copy of the binary waits for the app to exit and opens it again.
/// A normal quit stops that copy first, so only a crash or a force quit brings the app back.
enum CrashRelaunch {
    static let flag = "--relaunch-after-crash"
    /// A crash sooner than this after launch would just crash again, so the watcher lets it stay closed.
    static let minimumUptime: TimeInterval = 10
    private static var watcher: Process?

    /// Starts the watcher. Only from the app bundle, so `swift run` and tests don't start one.
    static func start() {
        guard Bundle.main.bundleIdentifier != nil, let executable = Bundle.main.executableURL else { return }
        let process = Process()
        process.executableURL = executable
        process.arguments = [flag, String(getpid())]
        do {
            try process.run()
            watcher = process
        } catch {
            NSLog("Cleanshot Z couldn't start its crash watcher: \(error)")
        }
    }

    static func stop() {
        watcher?.terminate()
        watcher = nil
    }

    /// Quits and opens the app again, which macOS needs before the app can see a new Screen Recording permission.
    @MainActor
    static func relaunch() {
        let bundle = Bundle.main.bundleURL
        guard bundle.pathExtension == "app" else { return }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        // Waits for this process to exit, then opens the bundle passed as $0.
        process.arguments = ["-c", "while kill -0 \(getpid()) 2>/dev/null; do sleep 0.2; done; /usr/bin/open \"$0\"", bundle.path]
        do {
            try process.run()
        } catch {
            NSLog("Cleanshot Z couldn't reopen itself: \(error)")
            return
        }
        NSApp.terminate(nil)
    }

    /// Runs in the watcher: waits for `pid` to exit, then reopens the app bundle.
    static func watch(_ pid: pid_t) -> Never {
        let started = Date()
        var handled = false
        let exited = {
            guard !handled else { return }
            handled = true
            guard Date().timeIntervalSince(started) >= minimumUptime else { exit(0) }
            reopen(attempts: 40)
        }
        let source = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: .main)
        source.setEventHandler(handler: exited)
        source.resume()
        // The app may have exited before the source was set up, and then the source never fires.
        DispatchQueue.main.async { if kill(pid, 0) != 0, errno == ESRCH { exited() } }
        dispatchMain()
    }

    /// macOS lists a crashed app as running for a moment after it exits, and opening it then does nothing.
    /// So wait until it's gone, checking every quarter second.
    private static func reopen(attempts: Int) {
        let id = Bundle.main.bundleIdentifier ?? ""
        if !NSRunningApplication.runningApplications(withBundleIdentifier: id).isEmpty {
            guard attempts > 0 else { exit(0) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { reopen(attempts: attempts - 1) }
            return
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: configuration) { _, error in
            if let error { NSLog("Cleanshot Z couldn't reopen after a crash: \(error)") }
            exit(0)
        }
    }
}
