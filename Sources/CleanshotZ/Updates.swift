import AppKit
import Sparkle

/// Sparkle updates from the appcast attached to the latest GitHub release. See docs/releasing.md.
/// It only runs from an app bundle with a feed, so `swift run`, tests and demo renders never check.
@MainActor
final class Updates: ObservableObject {
    private let controller: SPUStandardUpdaterController?

    @Published var automaticallyChecks: Bool {
        didSet { controller?.updater.automaticallyChecksForUpdates = automaticallyChecks }
    }

    var isAvailable: Bool { controller != nil }

    static var version: String {
        let info = Bundle.main.infoDictionary ?? [:]
        let short = info["CFBundleShortVersionString"] as? String ?? "dev"
        let build = info["CFBundleVersion"] as? String
        return build.map { "\(short) (\($0))" } ?? short
    }

    init() {
        guard Bundle.main.bundleURL.pathExtension == "app",
              Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") != nil else {
            controller = nil
            automaticallyChecks = false
            return
        }
        let controller = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil)
        self.controller = controller
        automaticallyChecks = controller.updater.automaticallyChecksForUpdates
    }

    func checkForUpdates() {
        guard let controller else { return }
        // A menu bar app isn't active, so the update window would open behind other apps.
        NSApp.activate()
        controller.checkForUpdates(nil)
    }
}
