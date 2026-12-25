import AppKit
import SwiftUI

/// 弱引用持有 NSWindow，避免 SwiftUI @State 与 WindowReader 闭包形成自环泄漏。
@MainActor
final class WeakWindowRef {
    weak var window: NSWindow?
}

typealias WeakWindowBox = WeakWindowRef

/// 记录每个主窗口对应的 AppState，负责把外部打开请求送给正确的窗口；
/// 没有可用窗口时先新建一个窗口，再投递请求。
@MainActor
final class AppWindows {

    static let shared = AppWindows()

    private struct Entry {
        weak var window: NSWindow?
        weak var appState: AppState?
    }

    enum PendingAction: Equatable {
        case externalOpen(URL)
        case onboarding
    }

    private var entries: [Entry] = []
    private weak var settingsWindow: NSWindow?
    private var pendingURL: URL?
    private var pendingOnboarding = false
    private var lastRequest: (url: URL, time: Date)?
    private var closeObserver: NSObjectProtocol?

    /// 由窗口内的视图注册，用于在没有窗口时重新打开窗口。
    var openNewWindow: (() -> Void)?
    /// 由窗口内的视图注册，用于从窗口外（如状态栏面板）打开设置窗口。
    var openSettingsWindow: (() -> Void)?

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
        entries.filter {
            guard let window = $0.window, $0.appState != nil else { return false }
            return window.isVisible || window.isMiniaturized
        }
    }

    func register(window: NSWindow, appState: AppState) {
        entries.removeAll { $0.window == nil || $0.appState == nil || $0.window === window }
        entries.append(Entry(window: window, appState: appState))

        guard let action = consumeNextPendingAction() else { return }
        switch action {
        case .externalOpen(let url):
            // 等窗口完成第一次布局，再让新窗口响应导航请求。
            DispatchQueue.main.async { [weak appState, weak window] in
                guard let appState else { return }
                appState.handleExternalOpen([url], in: window)
            }
        case .onboarding:
            DispatchQueue.main.async { [weak appState, weak window] in
                guard let appState else { return }
                window?.makeKeyAndOrderFront(nil)
                appState.presentOnboarding()
            }
        }
    }

    /// 消费下一条待投递给新主窗口的动作：`pendingURL` 严格优先于 `pendingOnboarding`，避免并发派发。
    func consumeNextPendingAction() -> PendingAction? {
        if let url = pendingURL {
            pendingURL = nil
            pendingOnboarding = false
            return .externalOpen(url)
        }
        if pendingOnboarding {
            pendingOnboarding = false
            return .onboarding
        }
        return nil
    }

    func resetPendingActionsForTesting() {
        pendingURL = nil
        pendingOnboarding = false
        lastRequest = nil
    }

    func unregister(window: NSWindow) {
        entries.removeAll { $0.window == nil || $0.appState == nil || $0.window === window }
    }

    func registerSettingsWindow(_ window: NSWindow) {
        // SwiftUI Settings 窗口关闭后通常仅隐藏复用，保留弱引用随窗口销毁自然释放。
        settingsWindow = window
    }

    func handleExternalOpen(_ urls: [URL], from window: NSWindow? = nil) {
        guard let url = urls.first else { return }

        // 同一次请求会同时到达 onOpenURL 与 AppDelegate，多窗口时还可能通知每个窗口，只处理一次。
        if let lastRequest, lastRequest.url == url, Date().timeIntervalSince(lastRequest.time) < 0.5 {
            return
        }
        lastRequest = (url, Date())
        OnboardingAutoPresentGate.suppress()

        if let match = entry(for: window), let appState = match.appState {
            if let targetWindow = match.window, targetWindow.isMiniaturized {
                targetWindow.deminiaturize(nil)
            }
            appState.handleExternalOpen([url], in: match.window)
            return
        }

        // 所有窗口都已关闭：记下请求并取消待投递的新手引导，新建窗口后由 register 投递。
        pendingOnboarding = false
        pendingURL = url
        openNewWindow?()
        NSApp?.activate(ignoringOtherApps: true)
    }

    func appState(for window: NSWindow?) -> AppState? {
        entry(for: window)?.appState
    }

    func window(for appState: AppState) -> NSWindow? {
        liveEntries.first { $0.appState === appState }?.window
    }

    func openMainWindow() {
        NSApp?.activate(ignoringOtherApps: true)
        if let target = entry(for: nil)?.window {
            if target.isMiniaturized {
                target.deminiaturize(nil)
            }
            target.makeKeyAndOrderFront(nil)
            return
        }
        openNewWindow?()
    }

    func openInMainWindow(_ url: URL) {
        if let match = entry(for: nil), let targetWindow = match.window, let appState = match.appState {
            if targetWindow.isMiniaturized {
                targetWindow.deminiaturize(nil)
            }
            appState.handleExternalOpen([url], in: targetWindow)
            return
        }
        handleExternalOpen([url])
    }

    func presentOnboarding() {
        NSApp?.activate(ignoringOtherApps: true)
        if let match = entry(for: nil), let targetWindow = match.window, let appState = match.appState {
            if targetWindow.isMiniaturized {
                targetWindow.deminiaturize(nil)
            }
            targetWindow.makeKeyAndOrderFront(nil)
            appState.presentOnboarding()
            return
        }
        guard let openNewWindow else { return }
        pendingOnboarding = true
        openNewWindow()
    }

    func openSettings(section: SettingsSection? = nil) {
        if let section {
            SettingsRouter.shared.selectedSection = section
        }
        NSApp?.activate(ignoringOtherApps: true)

        if let settingsWindow, settingsWindow.isVisible || settingsWindow.isMiniaturized {
            if settingsWindow.isMiniaturized {
                settingsWindow.deminiaturize(nil)
            }
            settingsWindow.makeKeyAndOrderFront(nil)
            return
        }

        if let openSettingsWindow {
            openSettingsWindow()
        } else {
            NSApp?.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil)
        }
    }

    private func entry(for window: NSWindow?) -> Entry? {
        let live = liveEntries
        if let window, let match = live.first(where: { $0.window === window }) {
            return match
        }
        if let key = NSApp?.keyWindow, let match = live.first(where: { $0.window === key }) {
            return match
        }
        if let main = NSApp?.mainWindow, let match = live.first(where: { $0.window === main }) {
            return match
        }
        return live.last
    }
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
