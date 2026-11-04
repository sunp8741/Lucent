import AppKit
import SwiftUI

/// 应用内预览面板。替代系统 Quick Look 面板，统一控制各类文件的呈现方式。
@MainActor
final class PreviewManager: NSObject, NSWindowDelegate {

    static let shared = PreviewManager()

    private var panel: PreviewPanel?
    private var currentEntry: FileEntry?

    /// 关闭预览后通知外层恢复文件列表焦点。
    var onClose: (() -> Void)?

    var isVisible: Bool { panel?.isVisible ?? false }
    var isOpen: Bool { isVisible }

    func toggle(entry: FileEntry) {
        if isVisible,
           let currentEntry,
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
        currentEntry = entry

        let panel = ensurePanel()
        panel.title = entry.name
        panel.subtitle = Self.subtitle(for: entry)
        panel.contentView = NSHostingView(
            rootView: PreviewPanelView(entry: entry)
                .foregroundStyle(Color.appText)
        )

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
        if currentEntry?.url.hasSameFileLocation(as: entry.url) != true {
            // 只替换内容，不抢走主窗口焦点。
            present(entry: entry, activate: false)
        }
    }

    func close() {
        currentEntry = nil
        panel?.orderOut(nil)
        onClose?()
    }

    // MARK: - Panel

    private func ensurePanel() -> PreviewPanel {
        if let panel { return panel }

        let panel = PreviewPanel(
            contentRect: NSRect(x: 0, y: 0, width: 860, height: 680),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        panel.isReleasedWhenClosed = false
        panel.minSize = NSSize(width: 460, height: 340)
        panel.level = .floating
        panel.hidesOnDeactivate = true
        panel.collectionBehavior = [.fullScreenAuxiliary]
        panel.delegate = self
        panel.onCloseRequest = { [weak self] in
            self?.close()
        }

        if !panel.setFrameUsingName("FileManagePreviewPanel") {
            panel.center()
        }
        panel.setFrameAutosaveName("FileManagePreviewPanel")

        self.panel = panel
        return panel
    }

    private static func subtitle(for entry: FileEntry) -> String {
        if entry.isBrowsableDirectory {
            return "文件夹"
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

    func windowWillClose(_ notification: Notification) {
        currentEntry = nil
        onClose?()
    }
}

final class PreviewPanel: NSPanel {
    var onCloseRequest: (() -> Void)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    /// 在事件分发前拦截空格 / Esc，保证焦点在文本视图时也能关闭预览。
    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, event.keyCode == 49 || event.keyCode == 53 {
            onCloseRequest?()
            return
        }
        super.sendEvent(event)
    }
}
