import AppKit
import Observation

/// 轮询系统剪贴板的变化，供界面判断是否显示「粘贴」「移动到此处」以及被剪切文件的半透明状态。
/// 只读取 changeCount，剪贴板未变化时不解析内容。
@MainActor
@Observable
final class ClipboardWatcher {

    private(set) var hasCopiedFiles = false
    private(set) var hasPasteableContent = false
    private(set) var cutURLs: [URL] = [] {
        didSet {
            cutPaths = cutURLs.isEmpty ? [] : Set(cutURLs.map(\.canonicalFilePath))
        }
    }
    @ObservationIgnored private var cutPaths: Set<String> = []

    var hasCutFiles: Bool { !cutURLs.isEmpty }
    var canPasteAsFile: Bool { !hasCopiedFiles && hasPasteableContent }

    func isCut(_ url: URL) -> Bool {
        guard !cutPaths.isEmpty else { return false }
        return cutPaths.contains(url.canonicalFilePath)
    }

    func isCutPath(_ canonicalPath: String) -> Bool {
        guard !cutPaths.isEmpty else { return false }
        return cutPaths.contains(canonicalPath)
    }

    @ObservationIgnored private let pasteboard: NSPasteboard
    @ObservationIgnored private var lastChangeCount = -1
    @ObservationIgnored private var watchTask: Task<Void, Never>?
    @ObservationIgnored private var activeObserver: NSObjectProtocol?

    init(pasteboard: NSPasteboard = .general, startWatching: Bool = true) {
        self.pasteboard = pasteboard
        refresh()
        if startWatching {
            activeObserver = NotificationCenter.default.addObserver(
                forName: NSApplication.didBecomeActiveNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.refreshIfChanged()
                }
            }
            watchTask = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(600))
                    guard let self else { return }
                    self.refreshIfChanged()
                }
            }
        }
    }

    deinit {
        watchTask?.cancel()
        if let activeObserver {
            NotificationCenter.default.removeObserver(activeObserver)
        }
    }

    /// 应用内刚写入剪贴板后立即同步状态，不必等下一次轮询。
    func refresh() {
        lastChangeCount = pasteboard.changeCount
        FileClipboard.validateCutState(pasteboard: pasteboard)
        cutURLs = FileClipboard.activeCutURLs(pasteboard: pasteboard)
        hasCopiedFiles = FileClipboard.hasFileURLs(in: pasteboard)
        hasPasteableContent = !hasCopiedFiles && FileClipboard.hasPasteableContent(in: pasteboard)
    }

    func cancelCut() {
        FileClipboard.clearCutState()
        cutURLs = []
    }

    private func refreshIfChanged() {
        guard pasteboard.changeCount != lastChangeCount else { return }
        refresh()
    }
}
