import AppKit

@MainActor final class FourOrbDelegate: NSObject, NSApplicationDelegate {
    var controller: FourOrbController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        self.controller = FourOrbController()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        self.controller?.reopen()
        return true
    }
}

enum OrbMain {
    @MainActor static func run() {
        let rows = OrbExamples.rows(false)
        guard rows.count == 4, rows.allSatisfy({ $0.compact == "—" && $0.status == "暂无数据" && $0.band == .neutral }) else { return }
        let assets = rows.map { "ProviderIcon-" + $0.provider.rawValue + ".svg" } + ["Brand-ProviderIcon-antigravity.png"]
        for asset in assets {
            guard let url = Bundle.main.url(forResource: asset, withExtension: nil),
                  let bytes = try? Data(contentsOf: url), !bytes.isEmpty else { print("Missing asset", asset); return }
        }

        guard CodexBarSingleInstance.shouldContinueLaunch(
            arguments: CommandLine.arguments,
            bundleIdentifier: Bundle.main.bundleIdentifier ?? "local.codexbar.fourorbs.optin")
        else { return }

        var count: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &count) == .success, count > 0, !NSScreen.screens.isEmpty else {
            print("No desktop available. No widget created.")
            return
        }
        let app = NSApplication.shared
        guard !NSScreen.screens.isEmpty else { print("No desktop available. No widget created."); return }
        app.setActivationPolicy(.accessory)
        let delegate = FourOrbDelegate()
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}
