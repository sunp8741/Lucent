import AppKit
import Observation

/// 轮询系统剪贴板的变化，供界面判断是否显示「粘贴」入口。
/// 只读取 changeCount，剪贴板未变化时不解析内容。
@MainActor
@Observable
final class ClipboardWatcher {

    private(set) var hasCopiedFiles = false

    @ObservationIgnored private var lastChangeCount = -1
    @ObservationIgnored private var watchTask: Task<Void, Never>?

    init() {
        refresh()
        watchTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(600))
                guard let self else { return }
                self.refreshIfChanged()
            }
        }
    }

    /// 应用内刚写入剪贴板后立即同步状态，不必等下一次轮询。
    func refresh() {
        lastChangeCount = NSPasteboard.general.changeCount
        hasCopiedFiles = FileClipboard.hasFileURLs
    }

    private func refreshIfChanged() {
        guard NSPasteboard.general.changeCount != lastChangeCount else { return }
        refresh()
    }
}
