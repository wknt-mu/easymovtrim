import SwiftUI
import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    private(set) static weak var shared: AppDelegate?
    private var mainWindow: NSWindow?
    private var licenseWindow: NSWindow?

    override init() {
        super.init()
        Self.shared = self
    }

    // The windows are created here rather than by SwiftUI scenes: there is one shared player, so
    // there must be exactly one main window however the app is launched or a file is opened.
    func showMainWindow() {
        if mainWindow == nil {
            let window = Self.makeWindow(title: "EasyMovTrim", size: NSSize(width: 1320, height: 860)) {
                ContentView()
                    .environmentObject(AppModel.shared)
                    .frame(minWidth: 1100, minHeight: 760)
            }
            window.setFrameAutosaveName("main")
            mainWindow = window
        }
        mainWindow?.makeKeyAndOrderFront(nil)
    }

    func showLicenses() {
        if licenseWindow == nil {
            licenseWindow = Self.makeWindow(title: "ライセンス情報", size: NSSize(width: 720, height: 640)) { LicenseView() }
        }
        licenseWindow?.makeKeyAndOrderFront(nil)
    }

    private static func makeWindow<Content: View>(title: String, size: NSSize, @ViewBuilder content: () -> Content) -> NSWindow {
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = title
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.tabbingMode = .disallowed
        window.contentView = NSHostingView(rootView: content())
        if let visible = (window.screen ?? NSScreen.main)?.visibleFrame {
            let fitted = NSSize(width: min(window.frame.width, visible.width), height: min(window.frame.height, visible.height))
            window.setFrame(NSRect(origin: window.frame.origin, size: fitted), display: false)
        }
        window.center()
        return window
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showMainWindow()
        return false
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        showMainWindow()
        NSApp.activate(ignoringOtherApps: true)
        // Allow `EasyMovTrim <file>` from the command line.
        let args = CommandLine.arguments.dropFirst().filter { !$0.hasPrefix("-") }
        if let path = args.first, FileManager.default.fileExists(atPath: path) {
            AppModel.shared.open(url: URL(fileURLWithPath: path))
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func application(_ application: NSApplication, open urls: [URL]) {
        if let url = urls.first {
            AppModel.shared.open(url: url)
            showMainWindow()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        MediaImporter.cleanupTemp()
    }
}

struct EasyMovTrimApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    @ObservedObject private var model = AppModel.shared

    var body: some Scene {
        // No SwiftUI-managed windows (see AppDelegate); this scene only carries the menus.
        Settings { EmptyView() }
        .commands {
            CommandGroup(replacing: .appSettings) {}
            CommandGroup(replacing: .newItem) {
                Button("動画を開く…") { model.showOpenPanel() }
                    .keyboardShortcut("o")
            }
            CommandMenu("再生") {
                Button("再生 / 一時停止（Space）") { model.togglePlay() }
                Button("範囲を再生") { model.playRange() }
                Divider()
                Button("現在位置を開始点に（I）") { model.setInToCurrent() }
                Button("現在位置を終了点に（O）") { model.setOutToCurrent() }
                Button("範囲をリセット") { model.resetRange() }
            }
            CommandMenu("タイムライン") {
                Button("拡大") { model.zoomTimeline(by: 1.5) }
                    .keyboardShortcut("+", modifiers: .command)
                Button("縮小") { model.zoomTimeline(by: 1 / 1.5) }
                    .keyboardShortcut("-", modifiers: .command)
                Divider()
                Button("全体を表示") { model.showWholeTimeline() }
                    .keyboardShortcut("0", modifiers: .command)
                Button("トリム範囲に合わせる") { model.zoomToRange() }
                    .keyboardShortcut("9", modifiers: .command)
            }
            HelpCommands()
        }
    }
}

enum AppLinks {
    static let repository = URL(string: "https://github.com/wknt-mu/easymovtrim")!
    static let issues = URL(string: "https://github.com/wknt-mu/easymovtrim/issues")!
}

struct HelpCommands: Commands {
    var body: some Commands {
        CommandGroup(replacing: .help) {
            Button("EasyMovTrim のサイト（GitHub）") { NSWorkspace.shared.open(AppLinks.repository) }
            Button("お問い合わせ・不具合報告…") { NSWorkspace.shared.open(AppLinks.issues) }
            Divider()
            Button("ライセンス情報") { AppDelegate.shared?.showLicenses() }
        }
    }
}

/// Shows THIRD_PARTY_NOTICES.md and gives access to the bundled license texts.
struct LicenseView: View {
    private var text: String {
        guard let url = Bundle.main.url(forResource: "THIRD_PARTY_NOTICES", withExtension: "md"),
              let s = try? String(contentsOf: url, encoding: .utf8) else {
            return "Copyright © 2026 Naoto Iwaki — GPL-3.0-or-later\n\(AppLinks.repository.absoluteString)"
        }
        return s
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ScrollView {
                Text(text)
                    .font(.system(.body, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding()
            }
            HStack {
                Button("ライセンス全文のフォルダを開く") {
                    if let res = Bundle.main.resourceURL {
                        NSWorkspace.shared.open(res.appendingPathComponent("licenses"))
                    }
                }
                Button("ソースコード（GitHub）") { NSWorkspace.shared.open(AppLinks.repository) }
                Spacer()
            }
            .padding([.horizontal, .bottom])
        }
    }
}
