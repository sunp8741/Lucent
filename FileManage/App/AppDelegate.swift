import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    func application(_ application: NSApplication, open urls: [URL]) {
        // SwiftUI 的 onOpenURL 会接管文件 URL，这里可能收到空数组；两个入口都指向同一处理逻辑。
        AppState.shared.handleExternalOpen(urls)
    }
}
