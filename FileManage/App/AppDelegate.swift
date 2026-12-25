import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        StatusBarController.shared.start()
        PerfBenchRunner.startIfNeeded()
    }

    func applicationWillTerminate(_ notification: Notification) {
        StatusBarController.shared.stop()
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        // SwiftUI 的 onOpenURL 会接管文件 URL，这里可能收到空数组；两个入口都指向同一处理逻辑。
        AppWindows.shared.handleExternalOpen(urls)
    }

    /// 关闭最后一个窗口只关闭窗口，应用继续在 Dock 中运行。
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        let menu = NSMenu()
        let item = NSMenuItem(title: String(localized: "新建窗口"), action: #selector(newWindow), keyEquivalent: "")
        item.target = self
        menu.addItem(item)
        return menu
    }

    @objc private func newWindow() {
        NSApp.activate(ignoringOtherApps: true)
        AppWindows.shared.openNewWindow?()
    }
}
