import AppKit
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    /// True when this process only hosts the unit tests.
    static let isHostingTests: Bool = {
        let env = ProcessInfo.processInfo.environment
        return env["XCTestConfigurationFilePath"] != nil || env["XCTestBundlePath"] != nil
    }()

    func applicationDidFinishLaunching(_ notification: Notification) {
        // A test run launches the app only to host the tests; the launch work
        // would check the license, reach npm and touch the real state.
        guard !Self.isHostingTests else { return }
        #if DEBUG
        // A screenshot tour (LAVADUCT_UI_TOUR) stands in for the launch work.
        if UITour.start() { return }
        #endif
        AppModel.shared.launch()
    }

    /// lavaduct:// links from the store page's button, at launch or while running.
    func application(_ application: NSApplication, open urls: [URL]) {
        guard !Self.isHostingTests, !Self.isTouring else { return }
        // Checked now: the helper only waits until it's told the link arrived.
        let fromButton = LinkSender.currentEventIsFromHelper()
        for url in urls {
            LinkSender.acknowledge(url)
            AppModel.shared.handle(url, fromButton: fromButton)
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { !Self.isTouring }

    private static var isTouring: Bool {
        #if DEBUG
        return UITour.backend != nil
        #else
        return false
        #endif
    }
}

@main
struct LavaductApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    init() {
        // `--convert` runs without a window and exits.
        Headless.runIfRequested()
        #if DEBUG
        UITour.prepare()
        #endif
    }

    var body: some Scene {
        // One main window; no ⌘N duplicates.
        Window("Lavaduct", id: "main") {
            RootView(model: .shared, flow: AppModel.shared.flow)
                .tint(Theme.Colors.primary)
        }
        .windowResizability(.contentMinSize)
        .defaultSize(width: 540, height: 600)
        .commands {
            // Settings is its own AppKit window, so ⌘, is wired here.
            CommandGroup(replacing: .appSettings) {
                Button("Settings…") { SettingsWindowController.show() }
                    .keyboardShortcut(",", modifiers: .command)
            }
            CommandGroup(replacing: .newItem) {}
        }
    }
}

/// Routes the main window between first-launch setup and the Convert window.
struct RootView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var flow: SetupFlow

    var body: some View {
        Group {
            if flow.isActive {
                SetupView(model: model, flow: flow)
            } else {
                ConvertView(model: model)
            }
        }
        .alert(linkTitle, isPresented: Binding(get: { model.linkQuestion != nil },
                                                set: { if !$0 { model.linkQuestion = nil } }),
               presenting: model.linkQuestion) { question in
            Button("Cancel", role: .cancel) { model.answerLink(question, yes: false) }
            switch question.request {
            case .install: Button("Install") { model.answerLink(question, yes: true) }
            case .remove: Button("Remove", role: .destructive) { model.answerLink(question, yes: true) }
            }
        } message: { question in
            switch question.request {
            case .install: Text("This didn't come from the Add to Firefox button. Install it only if you meant to.")
            case .remove: Text("This didn't come from the Remove from Firefox button. Remove it only if you meant to.")
            }
        }
    }

    private var linkTitle: String {
        guard let question = model.linkQuestion else { return "" }
        let name = question.name.map { "“\($0)”" } ?? "this extension"
        switch question.request {
        case .install: return "Install \(name) in Firefox?"
        case .remove: return "Remove \(name) from Firefox?"
        }
    }
}

/// Brings the main window forward from outside its scene (a store request
/// that hit the free limit, a lavaduct:// link with nothing to do).
@MainActor
enum MainWindow {
    static var openAction: OpenWindowAction?

    static func show() {
        if let window = NSApp.windows.first(where: { $0.identifier?.rawValue.hasPrefix("main") == true }) {
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.makeKeyAndOrderFront(nil)
        } else {
            openAction?(id: "main")
        }
        NSApp.activate(ignoringOtherApps: true)
    }
}
