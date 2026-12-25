import AppKit
import Quartz
import SwiftUI

/// 每个主窗口一个搜索窗口：再次触发时前置并聚焦，而不是重复创建。
@MainActor
final class SearchWindowManager {

    static let shared = SearchWindowManager()

    private var controllers: [ObjectIdentifier: SearchWindowController] = [:]

    func show(for appState: AppState, tagFilter: String? = nil) {
        let key = ObjectIdentifier(appState)
        if let existing = controllers[key] {
            if let tagFilter {
                existing.session.applyTagFilter(tagFilter)
            }
            existing.present()
            return
        }

        let controller = SearchWindowController(appState: appState) { [weak self] in
            self?.controllers[key] = nil
        }
        controllers[key] = controller
        if let tagFilter {
            controller.session.applyTagFilter(tagFilter)
        }
        controller.present()
    }

    func close(for appState: AppState) {
        let key = ObjectIdentifier(appState)
        guard let controller = controllers.removeValue(forKey: key) else { return }
        controller.session.cancel()
        controller.close()
    }
}

/// 承载搜索窗口的 NSWindowController，同时负责结果列表的快速查看面板。
@MainActor
final class SearchWindowController: NSWindowController, NSWindowDelegate {

    let session: SearchSession

    private let appState: AppState
    private let onClose: () -> Void
    private weak var hostWindow: NSWindow?
    private let previewSource = SearchPreviewSource()

    init(appState: AppState, onClose: @escaping () -> Void) {
        self.appState = appState
        self.session = SearchSession(appState: appState)
        self.onClose = onClose
        self.hostWindow = NSApp.keyWindow

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 920, height: 560),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = String(localized: "搜索")
        window.minSize = NSSize(width: 680, height: 420)
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        window.center()

        super.init(window: window)
        window.delegate = self

        window.contentView = NSHostingView(
            rootView: SearchWindowView(
                session: session,
                appState: appState,
                openFolder: { [weak self] url in self?.navigateToFolder(url) },
                close: { [weak self] in self?.close() },
                togglePreview: { [weak self] urls in self?.togglePreview(urls) },
                anchorWindow: { [weak self] in self?.window }
            )
        )
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func present() {
        NSApp.activate(ignoringOtherApps: true)
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        session.requestFocus()
    }

    func windowWillClose(_ notification: Notification) {
        session.cancel()
        onClose()
    }

    // MARK: - Navigation

    /// 双击搜索结果里的文件夹：主窗口跳转过去并关闭搜索窗口。
    private func navigateToFolder(_ url: URL) {
        appState.navigateToFolder(url)
        close()
        if let hostWindow {
            NSApp.activate(ignoringOtherApps: true)
            hostWindow.makeKeyAndOrderFront(nil)
        }
    }

    // MARK: - Quick Look

    private func togglePreview(_ urls: [URL]) {
        guard let panel = QLPreviewPanel.shared() else { return }
        previewSource.urls = urls

        if panel.isVisible {
            panel.orderOut(nil)
            return
        }
        panel.dataSource = previewSource
        panel.currentPreviewItemIndex = 0
        panel.makeKeyAndOrderFront(nil)
    }

    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool {
        true
    }

    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        panel.dataSource = previewSource
    }

    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        panel.dataSource = nil
    }
}

/// QLPreviewPanel 的数据源。回调只发生在主线程，单独成类避免主 actor 隔离告警。
private final class SearchPreviewSource: NSObject, QLPreviewPanelDataSource {

    var urls: [URL] = []

    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int {
        urls.count
    }

    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> QLPreviewItem! {
        urls[index] as NSURL
    }
}
