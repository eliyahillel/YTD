// Application entry point, AppDelegate, and standalone Sparkle updater.

import SwiftUI
import AppKit
#if STANDALONE
import Sparkle
#endif

// MARK: - Sparkle (standalone build)

#if STANDALONE
/// Updates of the standalone app: Sparkle reads the appcast (Info.plist `SUFeedURL`, a GitHub release asset),
/// checks the EdDSA signature against `SUPublicEDKey`, replaces the app and reopens it. YTD's own check shows the
/// "version X is out" line; pressing it opens Sparkle's window. Sparkle's own scheduled checks are off.
@MainActor
enum AppUpdater {
    final class Delegate: NSObject, SPUUpdaterDelegate {
        /// Test hook: YTD_FEED=<url> reads another appcast (a local one in tests).
        func feedURLString(for updater: SPUUpdater) -> String? { ProcessInfo.processInfo.environment["YTD_FEED"] }
    }
    static let delegate = Delegate()
    static var controller: SPUStandardUpdaterController?

    static func start() {
        let env = ProcessInfo.processInfo.environment
        // test runs leave Sparkle alone unless a test feed is given
        guard env["YTD_SNAPSHOT"] == nil || env["YTD_FEED"] != nil else { return }
        controller = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: delegate, userDriverDelegate: nil)
        if env["YTD_SPARKLECHECK"] != nil {          // test hook: open Sparkle's check after 3s
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { check() }
        }
    }

    static func check() { controller?.checkForUpdates(nil) }
}
#endif

// MARK: - App

final class AppDelegate: NSObject, NSApplicationDelegate {
    /// (With the global shortcut on, YTD stays in the Dock: that is what makes the shortcut work.)
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { MainActor.assumeIsolated { AppModel.shared?.shortcutOn != true } }

    // A test run stays out of the way of whoever is using the Mac: no Dock icon, never the active app, its window
    // behind all the others (snapshots don't need it in front).
    private let testRun = ProcessInfo.processInfo.environment["YTD_SNAPSHOT"] != nil

    func applicationWillFinishLaunching(_ notification: Notification) {
        if testRun { NSApp.setActivationPolicy(.accessory) }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard testRun else { return }
        NSApp.setActivationPolicy(.accessory)
        for w in NSApp.windows { w.orderBack(nil) }
        if NSApp.isActive { NSApp.deactivate() }
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        if testRun { NSApp.windows.forEach { $0.orderBack(nil) }; NSApp.deactivate() }
    }

    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated { AppModel.shared?.killAll() }
        clearCookieFiles(onlyStale: false)
    }

    private var finishingRecording = false

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        MainActor.assumeIsolated {
            // already finishing a recording (or it took too long, or Quit was pressed again): don't ask twice
            guard let m = AppModel.shared, m.hasActive, !finishingRecording else { return .terminateNow }
            let alert = NSAlert()
            alert.messageText = L("יש הורדות פעילות", "Downloads are in progress")
            let live = m.jobs.contains { $0.info.isLive && $0.isActive }
            alert.informativeText = live
                ? L("לצאת? ההקלטה החיה תיעצר ותישמר, ושאר ההורדות יבוטלו.", "Quit? The live recording stops and is saved; other downloads are cancelled.")
                : L("לצאת ולבטל אותן?", "Quit and cancel them?")
            alert.addButton(withTitle: L("המשך להוריד", "Keep downloading"))
            alert.addButton(withTitle: L("צא", "Quit"))
            if alert.runModal() == .alertSecondButtonReturn {
                m.saveHistory()
                m.cancelAll()
                guard live else { return .terminateNow }
                // a recording is only playable once it has been finished: stay for the few seconds that takes, then quit.
                // (Not `.terminateLater`: it waits in a loop of its own, where the recording's own code may never run.)
                finishingRecording = true
                Task {
                    let limit = Date().addingTimeInterval(600)
                    while m.jobs.contains(where: { $0.info.isLive && $0.isActive }), Date() < limit {
                        try? await Task.sleep(nanoseconds: 200_000_000)
                    }
                    sender.terminate(nil)
                }
                return .terminateCancel
            }
            return .terminateCancel
        }
    }
}

@main
struct YTDApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @StateObject private var model = AppModel()

    init() {
        // Test hook: a test build may carry its test environment inside (Contents/Resources/ytd-test-env,
        // KEY=VALUE lines; build.sh YTD_TEST_ENV), so it stays a test run even when Sparkle reopens it after an
        // update without any environment. Real builds don't have the file.
        if let p = Bundle.main.path(forResource: "ytd-test-env", ofType: nil),
           let text = try? String(contentsOfFile: p, encoding: .utf8) {
            for line in text.split(separator: "\n") {
                let kv = line.split(separator: "=", maxSplits: 1).map(String.init)
                if kv.count == 2 { setenv(kv[0], kv[1], 1) }
            }
        }
    }

    var body: some Scene {
        Window("YTD", id: "main") {
            ContentView()
                .environmentObject(model)
                .environment(\.layoutDirection, model.isRTL ? .rightToLeft : .leftToRight)
                .environment(\.locale, Locale(identifier: model.isRTL ? "he" : "en"))
        }
        .defaultSize(width: 760, height: 720)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button(model.isRTL ? "עיבוד קובץ מהמחשב…" : "Process a File…") { model.chooseFiles() }.keyboardShortcut("o")
            }
            #if STANDALONE
            CommandGroup(after: .appInfo) {
                Button(model.isRTL ? "בדוק אם יש עדכונים…" : "Check for Updates…") { AppUpdater.check() }
            }
            #endif
        }

        Settings {
            SettingsView()
                .environmentObject(model)
                .environment(\.layoutDirection, model.isRTL ? .rightToLeft : .leftToRight)
                .environment(\.locale, Locale(identifier: model.isRTL ? "he" : "en"))
        }
    }
}
