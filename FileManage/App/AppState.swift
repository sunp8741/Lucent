import AppKit
import Foundation
import Observation

struct RenamingContext: Identifiable {
    let entry: FileEntry
    let targetBrowser: BrowserModel
    var id: URL { entry.id }
}

struct BatchRenamingContext: Identifiable {
    let id = UUID()
    let entries: [FileEntry]
    let targetBrowser: BrowserModel
}

@MainActor
@Observable
final class AppState {

    static let shared = AppState()

    let settings: AppSettings
    let locations: LocationsProvider
    let tabManager: TabManager
    let actions: FileActions
    let preview: PreviewManager
    let undoHistory: UndoHistory
    let clipboard: ClipboardWatcher

    var browser: BrowserModel {
        tabManager.activeTab.browser
    }

    /// 正在重命名的上下文，记录条目与发起操作的特定 BrowserModel。
    var renamingContext: RenamingContext?
    /// 正在批量重命名的上下文。
    var batchRenamingContext: BatchRenamingContext?
    var renamingEntry: FileEntry? {
        get { renamingContext?.entry }
        set {
            if let newValue {
                renamingContext = RenamingContext(entry: newValue, targetBrowser: browser)
            } else {
                renamingContext = nil
            }
        }
    }

    /// 文件操作失败时展示的提示。
    var errorMessage: String?

    @ObservationIgnored private var watcherToken: UUID?
    @ObservationIgnored private var watchedDirectoryPaths: Set<String> = []

    init() {
        let settings = AppSettings.shared
        let initialURL = Self.initialURL(settings: settings)
        let tabManager = TabManager(initialURL: initialURL)
        let preview = PreviewManager()
        let undoHistory = UndoHistory()
        let actions = FileActions(
            browserProvider: { [weak tabManager] in
                tabManager?.activeTab.browser ?? BrowserModel()
            },
            preview: preview,
            undoHistory: undoHistory
        )

        self.settings = settings
        self.locations = LocationsProvider()
        self.tabManager = tabManager
        self.preview = preview
        self.undoHistory = undoHistory
        self.actions = actions
        self.clipboard = ClipboardWatcher()

        actions.presentError = { [weak self] message in
            self?.errorMessage = message
        }

        preview.onClose = { [weak self] in
            self?.browser.requestFocusForActiveColumn()
        }

        tabManager.onActiveTabChanged = { [weak self] tab in
            self?.preview.close()
            tab.browser.requestFocusForActiveColumn()
        }
    }

    func createNewTab(url: URL? = nil) {
        let target = url ?? settings.resolvedNewTabURL
        tabManager.newTab(url: target)
    }

    func closeCurrentTab() {
        tabManager.closeTab(id: tabManager.activeTabID)
    }

    /// 外部应用“在访达中显示/打开文件夹”时调用。
    func handleExternalOpen(_ urls: [URL], in window: NSWindow? = nil) {
        guard let url = urls.first else { return }
        browser.reveal(url)

        // 接管后窗口可能已关闭或不在前台，主动带出来，否则看起来“没有反应”。
        NSApp.activate(ignoringOtherApps: true)
        let target = window ?? NSApp.windows.first { $0.canBecomeMain && !($0 is NSPanel) }
        target?.makeKeyAndOrderFront(nil)
    }

    /// 开始重命名。若右键的条目属于多选集合，则进入批量重命名。
    func beginRenaming(_ entry: FileEntry, in targetBrowser: BrowserModel? = nil) {
        let target = targetBrowser ?? browser
        let selectedURLs = target.activeSelectionURLs

        if selectedURLs.count > 1,
           selectedURLs.contains(where: { $0.hasSameFileLocation(as: entry.url) }) {
            let entries = target.visibleEntries.filter { candidate in
                selectedURLs.contains { $0.hasSameFileLocation(as: candidate.url) }
            }
            batchRenamingContext = BatchRenamingContext(entries: entries, targetBrowser: target)
        } else {
            renamingContext = RenamingContext(entry: entry, targetBrowser: target)
        }
    }

    // MARK: - Clipboard

    func copySelection(from browser: BrowserModel? = nil) {
        let target = browser ?? self.browser
        let urls = target.activeSelectionURLs
        guard !urls.isEmpty else { return }
        actions.copyItems(urls)
        clipboard.refresh()
    }

    func pasteIntoCurrentDirectory() {
        guard let directory = browser.activeDirectory else { return }
        actions.paste(into: directory, in: browser)
    }

    // MARK: - File system watching

    /// 由界面在可见目录集合变化时调用（包含所有标签页与双栏两侧的列目录）。
    func updateWatchedDirectories(_ paths: Set<String>) {
        guard paths != watchedDirectoryPaths else { return }
        watchedDirectoryPaths = paths

        if watcherToken == nil {
            watcherToken = DirectoryWatcher.shared.register { [weak self] changedDirectories in
                self?.directoriesDidChange(changedDirectories)
            }
        }
        guard let watcherToken else { return }
        DirectoryWatcher.shared.update(paths, for: watcherToken)
    }

    func stopWatchingDirectories() {
        guard let watcherToken else { return }
        DirectoryWatcher.shared.unregister(watcherToken)
        self.watcherToken = nil
        watchedDirectoryPaths = []
    }

    /// 访达或其他应用改动目录内容后，丢弃该目录的缓存并重新读取可见列。
    private func directoriesDidChange(_ changedDirectories: Set<String>) {
        for tab in tabManager.tabs {
            for browser in [tab.leftBrowser, tab.rightBrowser] {
                for column in browser.columns {
                    let resolved = column.url.resolvingSymlinksInPath().canonicalFilePath
                    guard changedDirectories.contains(resolved) else { continue }
                    DirectoryLoader.shared.invalidate(column.url)
                    browser.refreshDirectory(column.url)
                }
                for directory in browser.expandedDirectories {
                    let resolved = directory.resolvingSymlinksInPath().canonicalFilePath
                    guard changedDirectories.contains(resolved) else { continue }
                    DirectoryLoader.shared.invalidate(directory)
                    browser.reloadExpandedSubtree(directory)
                }
            }
        }
    }

    private static func initialURL(settings: AppSettings) -> URL {
        let fileManager = FileManager.default
        if settings.restoreLastLocation, !settings.lastFolderPath.isEmpty {
            var isDirectory: ObjCBool = false
            if fileManager.fileExists(atPath: settings.lastFolderPath, isDirectory: &isDirectory),
               isDirectory.boolValue {
                return URL(fileURLWithPath: settings.lastFolderPath, isDirectory: true)
            }
        }
        return settings.resolvedNewTabURL
    }
}
