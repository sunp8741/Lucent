import AppKit
import Observation
import SwiftUI

/// 可观察的预览会话状态：由单一 NSHostingView 持久持有，切换文件时只更新 entry，彻底消除闪烁。
@MainActor
@Observable
final class PreviewPanelSession {
    var entry: FileEntry?
    /// 每次关闭预览时递增，确保下次重新打开时重建预览视图，避免复用已关闭的内部状态。
    var generation: Int = 0
}

/// 应用内预览面板。替代系统 Quick Look 面板，统一控制各类文件的呈现方式。
@MainActor
final class PreviewManager: NSObject, NSWindowDelegate {

    static let shared = PreviewManager()

    private var panel: PreviewPanel?
    private let session = PreviewPanelSession()

    /// 关闭预览后通知外层恢复文件列表焦点。
    var onClose: (() -> Void)?

    var isVisible: Bool { panel?.isVisible ?? false }
    var isOpen: Bool { isVisible }
    var currentEntry: FileEntry? { session.entry }

    func toggle(entry: FileEntry) {
        if isVisible,
           let currentEntry = session.entry,
           currentEntry.url.hasSameFileLocation(as: entry.url) {
            close()
        } else {
            show(entry: entry)
        }
    }

    func show(entry: FileEntry) {
        present(entry: entry, activate: true)
    }

    private func present(entry: FileEntry, activate: Bool) {
        let panel = ensurePanel()
        panel.title = entry.name
        panel.subtitle = Self.subtitle(for: entry)
        session.entry = entry

        if activate {
            panel.makeKeyAndOrderFront(nil)
        }
    }

    /// 选择变化时同步已打开的预览；没有选中项则关闭。
    func selectionChanged(_ entry: FileEntry?) {
        guard isVisible else { return }
        guard let entry else {
            close()
            return
        }
        if session.entry?.url.hasSameFileLocation(as: entry.url) != true {
            // 只切换模型数据，不重建视图也不抢走主窗口焦点。
            present(entry: entry, activate: false)
        }
    }

    func close() {
        session.entry = nil
        session.generation &+= 1
        panel?.orderOut(nil)
        onClose?()
    }

    // MARK: - Panel

    private func ensurePanel() -> PreviewPanel {
        if let panel { return panel }

        let panel = PreviewPanel(
            contentRect: NSRect(x: 0, y: 0, width: 900, height: 700),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        panel.isReleasedWhenClosed = false
        panel.minSize = NSSize(width: 480, height: 360)
        panel.level = .floating
        panel.hidesOnDeactivate = true
        panel.collectionBehavior = [.fullScreenAuxiliary]
        panel.delegate = self
        panel.onCloseRequest = { [weak self] in
            self?.close()
        }

        // 只创建一次 NSHostingView，后续切换文件只更新 session.entry，零闪烁。
        panel.contentView = NSHostingView(
            rootView: PreviewHostView(session: session)
        )

        if !panel.setFrameUsingName("FileManagePreviewPanel") {
            panel.center()
        }
        panel.setFrameAutosaveName("FileManagePreviewPanel")

        self.panel = panel
        return panel
    }

    private static func subtitle(for entry: FileEntry) -> String {
        if entry.isBrowsableDirectory {
            return String(localized: "文件夹")
        }

        let values = try? entry.url.resourceValues(forKeys: [.contentTypeKey, .fileSizeKey])
        var parts: [String] = []

        if let type = values?.contentType {
            parts.append(type.localizedDescription ?? type.identifier)
        } else if !entry.url.pathExtension.isEmpty {
            parts.append(entry.url.pathExtension.uppercased())
        }

        if let size = values?.fileSize {
            parts.append(ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file))
        }
        return parts.joined(separator: " · ")
    }

    // MARK: - NSWindowDelegate

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        close()
        return false
    }

    func windowWillClose(_ notification: Notification) {
        session.entry = nil
        session.generation &+= 1
        onClose?()
    }
}

private struct PreviewHostView: View {
    let session: PreviewPanelSession

    var body: some View {
        if let entry = session.entry {
            PreviewPanelView(entry: entry)
                .id(session.generation)
        } else {
            Color(nsColor: .textBackgroundColor)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

final class PreviewPanel: NSPanel {
    var onCloseRequest: (() -> Void)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    /// 在事件分发前拦截空格 / Esc，保证焦点在文本视图时也能关闭预览。
    /// 若焦点在搜索框内则放行空格以允许输入关键词。
    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown {
            if event.keyCode == 53 { // Esc
                onCloseRequest?()
                return
            }
            if event.keyCode == 49 { // Space
                if let textView = firstResponder as? NSTextView, textView.isEditable {
                    super.sendEvent(event)
                    return
                }
                onCloseRequest?()
                return
            }
        }
        super.sendEvent(event)
    }
}
