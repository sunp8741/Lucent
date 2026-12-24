import AppKit
import SwiftUI

/// 记录每个主窗口对应的 AppState，负责把外部打开请求送给正确的窗口；
/// 没有可用窗口时先新建一个窗口，再投递请求。
@MainActor
final class AppWindows {

    static let shared = AppWindows()

    private struct Entry {
        weak var window: NSWindow?
        weak var appState: AppState?
    }

    private var entries: [Entry] = []
    private var pendingURL: URL?
    private var lastRequest: (url: URL, time: Date)?
    private var closeObserver: NSObjectProtocol?

    /// 由窗口内的视图注册，用于在没有窗口时重新打开窗口。
    var openNewWindow: (() -> Void)?

    private init() {
        closeObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let closingWindow = notification.object as? NSWindow
            MainActor.assumeIsolated {
                self?.handleWindowWillClose(closingWindow)
            }
        }
    }

    private func handleWindowWillClose(_ closingWindow: NSWindow?) {
        if let closingWindow {
            for entry in entries where entry.window === closingWindow {
                if let appState = entry.appState {
                    appState.stopWatchingDirectories()
                    SearchWindowManager.shared.close(for: appState)
                }
            }
            entries.removeAll { $0.window == nil || $0.appState == nil || $0.window === closingWindow }
        } else {
            entries.removeAll { $0.window == nil || $0.appState == nil }
        }
    }

    private var liveEntries: [Entry] {
        entries.filter { $0.window != nil && $0.appState != nil }
    }

    func register(window: NSWindow, appState: AppState) {
        entries.removeAll { $0.window == nil || $0.appState == nil || $0.window === window }
        entries.append(Entry(window: window, appState: appState))

        guard let url = pendingURL else { return }
        pendingURL = nil
        // 等窗口完成第一次布局，再让新窗口响应导航请求。
        DispatchQueue.main.async { [weak appState, weak window] in
            guard let appState else { return }
            appState.handleExternalOpen([url], in: window)
        }
    }

    func handleExternalOpen(_ urls: [URL], from window: NSWindow? = nil) {
        guard let url = urls.first else { return }

        // 同一次请求会同时到达 onOpenURL 与 AppDelegate，多窗口时还可能通知每个窗口，只处理一次。
        if let lastRequest, lastRequest.url == url, Date().timeIntervalSince(lastRequest.time) < 0.5 {
            return
        }
        lastRequest = (url, Date())

        if let appState = appState(for: window) {
            appState.handleExternalOpen([url], in: window)
            return
        }

        // 所有窗口都已关闭：记下请求，新建窗口后由 register 投递。
        pendingURL = url
        openNewWindow?()
        NSApp.activate(ignoringOtherApps: true)
    }

    func appState(for window: NSWindow?) -> AppState? {
        let live = liveEntries
        if let window, let match = live.first(where: { $0.window === window }) {
            return match.appState
        }
        if let key = NSApp.keyWindow, let match = live.first(where: { $0.window === key }) {
            return match.appState
        }
        if let main = NSApp.mainWindow, let match = live.first(where: { $0.window === main }) {
            return match.appState
        }
        return live.last?.appState
    }
}

/// 弱持有 NSWindow，避免 SwiftUI @State 与 WindowReader 闭包形成自环泄漏。
@MainActor
final class WeakWindowBox {
    weak var window: NSWindow?
}

/// 把 SwiftUI 视图所在的 NSWindow 交给调用方。
struct WindowReader: NSViewRepresentable {
    var onChange: (NSWindow?) -> Void

    func makeNSView(context: Context) -> WindowCaptureView {
        let view = WindowCaptureView()
        view.onWindowChange = onChange
        return view
    }

    func updateNSView(_ nsView: WindowCaptureView, context: Context) {
        nsView.onWindowChange = onChange
    }

    static func dismantleNSView(_ nsView: WindowCaptureView, coordinator: ()) {
        nsView.onWindowChange = nil
    }

    final class WindowCaptureView: NSView {
        var onWindowChange: ((NSWindow?) -> Void)?

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            super.viewWillMove(toWindow: newWindow)
            if newWindow == nil {
                onWindowChange?(nil)
                onWindowChange = nil
            }
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window {
                onWindowChange?(window)
            }
        }
    }
}
