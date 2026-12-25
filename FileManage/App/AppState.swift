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

struct PermanentDeleteContext: Identifiable {
    let id = UUID()
    let entries: [FileEntry]
    let targetBrowser: BrowserModel
}

/// 进程级首次引导自动弹出防重门控：
/// 首次启动同时打开多个窗口时，仅允许首个主窗口自动弹出新手引导。
@MainActor
enum OnboardingAutoPresentGate {
    private(set) static var hasAutoPresentedInProcess = false

    @discardableResult
    static func tryClaim() -> Bool {
        guard !hasAutoPresentedInProcess else { return false }
        hasAutoPresentedInProcess = true
        return true
    }

    /// 抑制当前进程后续自动弹出首次引导（例如由外部「在访达中显示」拉起时）。
    static func suppress() {
        hasAutoPresentedInProcess = true
    }

    static func resetForTesting() {
        hasAutoPresentedInProcess = false
    }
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
    let transferManager: FileTransferManager
    let releaseSpace: ReleaseSpaceSession

    /// 文件内容或元数据（如原地旋转、清除 EXIF、访达标签）变更后递增，驱动缩略图与检查器重拉。
    var fileContentRevision: Int = 0
    /// 当前激活的非目录特殊视图（如「释放空间」）。
    var activeSpecialView: SpecialView? = nil

    var browser: BrowserModel {
        tabManager.activeTab.browser
    }

    /// 正在重命名的上下文，记录条目与发起操作的特定 BrowserModel。
    var renamingContext: RenamingContext?
    /// 正在批量重命名的上下文。
    var batchRenamingContext: BatchRenamingContext?
    /// 待确认的立即删除操作。
    var pendingPermanentDelete: PermanentDeleteContext?
    /// 待确认的清倒废纸篓操作。
    var pendingEmptyTrash = false
    /// 是否弹出「前往文件夹」对话框。
    var isGoToFolderPresented = false
    /// 是否弹出「连接服务器」对话框（⌘E）。
    var isConnectToServerPresented = false
    /// 正在浏览的压缩包（右键「浏览压缩包内容…」弹出独立浏览窗）。
    var browsingArchiveEntry: FileEntry?
    /// 是否弹出「保存当前工作区」对话框。
    var isSaveWorkspacePresented = false
    /// 是否展示全局快速跳转面板（Command Palette）。
    var isCommandPalettePresented = false
    /// 每次打开快速跳转面板递增，确保关闭动画期间快速重开时重建全新卡片状态。
    var commandPalettePresentationID = 0
    /// 是否展示首次使用新手引导覆盖层。
    var isOnboardingPresented = false
    /// 每次打开新手引导递增，确保重开时重置为全新引导卡片状态。
    var onboardingPresentationID = 0
    /// 递增以请求底部地址栏进入编辑模式并全选。
    var pathBarEditRequestToken = 0
    /// 行内重命名校验失败提示（用于保持可编辑态或反馈错误）。
    var renameErrorMessage: String?
    var renamingEntry: FileEntry? {
        get { renamingContext?.entry }
        set {
            cancelPendingInlineRename()
            if let newValue {
                renamingContext = RenamingContext(entry: newValue, targetBrowser: browser)
            } else {
                renamingContext = nil
            }
        }
    }

    /// 文件操作失败时展示的提示。
    var errorMessage: String?
    /// 「连接服务器」Sheet 退场后再展示的非致命提示，避免同视图 Sheet 与 Alert 并发竞争。
    var pendingConnectNotice: String?
    /// 正在卸载/断开的卷路径集合，防止点击断开时侧边栏选中回调重新导航进待卸载卷。
    private(set) var ejectingVolumePaths: Set<String> = []

    @ObservationIgnored private var watcherToken: UUID?
    @ObservationIgnored private var watchedDirectoryPaths: Set<String> = []
    @ObservationIgnored private var pendingInlineRenameTask: Task<Void, Never>?
    @ObservationIgnored private var pendingInlineRenameToken: UUID?

    init(settings: AppSettings? = nil) {
        let settings = settings ?? .shared
        let initialURL = Self.initialURL(settings: settings)
        let tabManager = TabManager(initialURL: initialURL, settings: settings)
        let preview = PreviewManager()
        let undoHistory = UndoHistory()
        let transferManager = FileTransferManager()
        let releaseSpace = ReleaseSpaceSession()
        let actions = FileActions(
            browserProvider: { [weak tabManager] in
                tabManager?.activeTab.browser ?? BrowserModel(settings: settings)
            },
            preview: preview,
            undoHistory: undoHistory,
            transferManager: transferManager,
            settings: settings
        )

        self.settings = settings
        self.locations = LocationsProvider()
        self.tabManager = tabManager
        self.preview = preview
        self.undoHistory = undoHistory
        self.transferManager = transferManager
        self.actions = actions
        self.clipboard = ClipboardWatcher()
        self.releaseSpace = releaseSpace

        releaseSpace.onRegisterUndo = { [weak self] title, perform in
            self?.undoHistory.push(title, perform)
        }
        releaseSpace.onRegisterUndoWithID = { [weak self] title, id, perform in
            self?.undoHistory.push(title, id: id, perform)
        }
        releaseSpace.onInvalidateDirectories = { [weak self] directories in
            guard let self else { return }
            for dir in directories {
                DirectoryLoader.shared.invalidate(dir)
            }
            for tab in self.tabManager.tabs {
                for paneBrowser in [tab.leftBrowser, tab.rightBrowser] {
                    for dir in directories {
                        paneBrowser.refreshDirectory(dir)
                        if paneBrowser.expandedDirectories.contains(where: {
                            $0.standardizedFileURL == dir.standardizedFileURL
                        }) {
                            paneBrowser.reloadExpandedSubtree(dir)
                        }
                    }
                }
            }
        }
        releaseSpace.onError = { [weak self] message in
            self?.errorMessage = message
        }

        actions.presentError = { [weak self] message in
            self?.errorMessage = message
        }
        actions.onClipboardChanged = { [weak self] in
            self?.clipboard.refresh()
        }
        actions.onFileContentChanged = { [weak self] in
            self?.fileContentRevision &+= 1
        }

        preview.onClose = { [weak self] in
            self?.browser.requestFocusForActiveColumn()
        }

        tabManager.onActiveTabChanged = { [weak self] tab in
            self?.activeSpecialView = nil
            self?.cancelPendingInlineRename()
            self?.preview.close()
            tab.browser.requestFocusForActiveColumn()
        }
    }

    func openSpecialView(_ view: SpecialView) {
        cancelPendingInlineRename()
        preview.close()
        activeSpecialView = view
        if view == .releaseSpace {
            releaseSpace.startScanIfNeeded()
        }
    }

    func closeSpecialView() {
        activeSpecialView = nil
    }

    func createNewTab(url: URL? = nil) {
        activeSpecialView = nil
        let target = url ?? settings.resolvedNewTabURL
        tabManager.newTab(url: target, recordVisit: url != nil)
    }

    /// 除新手引导之外，是否存在其他会阻断顶层覆盖层呼出的模态弹窗或警告框。
    var hasOtherBlockingModalSheet: Bool {
        batchRenamingContext != nil
            || isGoToFolderPresented
            || isConnectToServerPresented
            || isSaveWorkspacePresented
            || browsingArchiveEntry != nil
            || pendingPermanentDelete != nil
            || pendingEmptyTrash
            || transferManager.conflictResolver.currentConflict != nil
            || errorMessage != nil
    }

    /// 当前是否存在会阻断全局快速跳转面板等呼出的模态弹窗、警告框或新手引导。
    var hasBlockingModalSheet: Bool {
        isOnboardingPresented || hasOtherBlockingModalSheet
    }

    static func isPerfBenchLaunch(arguments: [String] = ProcessInfo.processInfo.arguments) -> Bool {
        arguments.contains { $0.hasPrefix("--perf-bench=") }
    }

    @discardableResult
    func presentOnboardingIfNeeded(
        arguments: [String] = ProcessInfo.processInfo.arguments
    ) -> Bool {
        guard !settings.hasCompletedOnboarding,
              !Self.isPerfBenchLaunch(arguments: arguments),
              !hasBlockingModalSheet,
              !isCommandPalettePresented,
              OnboardingAutoPresentGate.tryClaim()
        else {
            return false
        }
        cancelPendingInlineRename()
        if renamingContext != nil {
            renamingContext = nil
            renameErrorMessage = nil
        }
        onboardingPresentationID &+= 1
        isOnboardingPresented = true
        return true
    }

    func presentOnboarding() {
        guard !isOnboardingPresented, !hasOtherBlockingModalSheet else { return }
        _ = OnboardingAutoPresentGate.tryClaim()
        if isCommandPalettePresented {
            dismissCommandPalette(restoreFocus: false)
        }
        cancelPendingInlineRename()
        if renamingContext != nil {
            renamingContext = nil
            renameErrorMessage = nil
        }
        onboardingPresentationID &+= 1
        isOnboardingPresented = true
    }

    func dismissOnboarding(markCompleted: Bool = true, restoreFocus: Bool = true) {
        if markCompleted {
            settings.hasCompletedOnboarding = true
        }
        guard isOnboardingPresented else { return }
        isOnboardingPresented = false
        if restoreFocus {
            DispatchQueue.main.async { [weak self] in
                self?.browser.requestFocusForActiveColumn()
            }
        }
    }

    func toggleCommandPalette() {
        if isCommandPalettePresented {
            dismissCommandPalette(restoreFocus: true)
        } else {
            presentCommandPalette()
        }
    }

    func presentCommandPalette() {
        guard !hasBlockingModalSheet else { return }
        cancelPendingInlineRename()
        if renamingContext != nil {
            renamingContext = nil
            renameErrorMessage = nil
        }
        commandPalettePresentationID &+= 1
        isCommandPalettePresented = true
    }

    func dismissCommandPalette(restoreFocus: Bool = true) {
        guard isCommandPalettePresented else { return }
        isCommandPalettePresented = false
        if restoreFocus {
            DispatchQueue.main.async { [weak self] in
                self?.browser.requestFocusForActiveColumn()
            }
        }
    }

    func closeCurrentTab() {
        tabManager.closeTab(id: tabManager.activeTabID)
    }

    /// 外部应用“在访达中显示/打开文件夹”时调用。
    func handleExternalOpen(_ urls: [URL], in window: NSWindow? = nil) {
        guard let url = urls.first else { return }
        OnboardingAutoPresentGate.suppress()
        if isOnboardingPresented {
            dismissOnboarding(markCompleted: false, restoreFocus: false)
        }
        activeSpecialView = nil
        browser.reveal(url)

        // 接管后窗口可能已关闭或不在前台，主动带出来，否则看起来“没有反应”。
        if let app = NSApp {
            app.activate(ignoringOtherApps: true)
            let target = window ?? app.windows.first { $0.canBecomeMain && !($0 is NSPanel) }
            target?.makeKeyAndOrderFront(nil)
        }
    }

    /// 开始重命名。若右键的条目属于多选集合，则进入批量重命名。
    func beginRenaming(_ entry: FileEntry, in targetBrowser: BrowserModel? = nil) {
        cancelPendingInlineRename()
        let target = targetBrowser ?? browser
        let selectedURLs = target.activeSelectionURLs

        if selectedURLs.count > 1,
           selectedURLs.contains(where: { $0.hasSameFileLocation(as: entry.url) }) {
            let entries = target.visibleEntries.filter { candidate in
                selectedURLs.contains { $0.hasSameFileLocation(as: candidate.url) }
            }
            batchRenamingContext = BatchRenamingContext(entries: entries, targetBrowser: target)
        } else {
            renameErrorMessage = nil
            renamingContext = RenamingContext(entry: entry, targetBrowser: target)
        }
    }

    func isInlineRenaming(_ entry: FileEntry, in targetBrowser: BrowserModel) -> Bool {
        guard let context = renamingContext else { return false }
        return context.targetBrowser === targetBrowser
            && context.entry.url.hasSameFileLocation(as: entry.url)
    }

    @discardableResult
    func commitInlineRename(_ newName: String) -> Bool {
        cancelPendingInlineRename()
        guard let context = renamingContext else { return true }
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed == context.entry.name {
            renamingContext = nil
            renameErrorMessage = nil
            context.targetBrowser.requestFocusForActiveColumn()
            return true
        }
        do {
            try actions.rename(context.entry, to: newName, in: context.targetBrowser)
            renamingContext = nil
            renameErrorMessage = nil
            context.targetBrowser.requestFocusForActiveColumn()
            return true
        } catch {
            renameErrorMessage = error.localizedDescription
            errorMessage = error.localizedDescription
            return false
        }
    }

    func cancelInlineRename() {
        cancelPendingInlineRename()
        let target = renamingContext?.targetBrowser
        renamingContext = nil
        renameErrorMessage = nil
        target?.requestFocusForActiveColumn()
    }

    // MARK: - Permanent delete & Trash

    func requestPermanentDelete(_ entries: [FileEntry], in targetBrowser: BrowserModel? = nil) {
        guard !entries.isEmpty else { return }
        pendingPermanentDelete = PermanentDeleteContext(
            entries: entries,
            targetBrowser: targetBrowser ?? browser
        )
    }

    func requestEmptyTrash() {
        pendingEmptyTrash = true
    }

    func confirmEmptyTrash() {
        actions.emptyTrash(in: browser)
        guard activeSpecialView == .releaseSpace || releaseSpace.hasCompletedScan else { return }
        Task { @MainActor [weak self] in
            // 短暂等待异步删除任务注册进 transferManager
            try? await Task.sleep(for: .milliseconds(150))
            guard let self else { return }
            let deadline = ContinuousClock.now + .seconds(60)
            while ContinuousClock.now < deadline {
                guard !Task.isCancelled else { return }
                let hasActiveDelete = self.transferManager.activeTasks.contains { $0.kind == .delete }
                if !hasActiveDelete {
                    break
                }
                try? await Task.sleep(for: .milliseconds(250))
            }
            self.releaseSpace.refreshStorageOverview()
        }
    }

    // MARK: - Navigation & Creation helpers

    func requestPathBarEdit() {
        pathBarEditRequestToken &+= 1
    }

    func presentGoToFolder() {
        guard !hasBlockingModalSheet else { return }
        isGoToFolderPresented = true
    }

    func presentConnectToServer() {
        guard !hasBlockingModalSheet else { return }
        if isCommandPalettePresented {
            dismissCommandPalette(restoreFocus: false)
        }
        cancelPendingInlineRename()
        if renamingContext != nil {
            renamingContext = nil
            renameErrorMessage = nil
        }
        isConnectToServerPresented = true
    }

    func handleConnectedServer(_ outcome: ConnectMountOutcome) {
        activeSpecialView = nil
        locations.refresh()
        browser.navigate(to: outcome.primaryURL)
        for extraURL in outcome.additionalTabURLs {
            createNewTab(url: extraURL)
        }
        if let notice = outcome.noticeMessage, !notice.isEmpty {
            if isConnectToServerPresented {
                pendingConnectNotice = notice
            } else {
                errorMessage = notice
            }
        }
    }

    func flushPendingConnectNotice() {
        guard let notice = pendingConnectNotice else { return }
        pendingConnectNotice = nil
        errorMessage = notice
    }

    func isEjectingVolume(_ url: URL) -> Bool {
        let candidate = url.standardizedFileURL.path
        return ejectingVolumePaths.contains { path in
            FileTransferEngine.isSelfOrDescendant(
                source: URL(fileURLWithPath: path, isDirectory: true),
                destinationDirectory: URL(fileURLWithPath: candidate, isDirectory: true)
            )
        }
    }

    func presentSaveWorkspace() {
        guard !hasBlockingModalSheet else { return }
        isSaveWorkspacePresented = true
    }

    func saveCurrentWorkspace(named name: String) {
        let preset = tabManager.makeWorkspaceSnapshot(name: name)
        settings.saveWorkspace(preset)
    }

    func updateWorkspace(_ preset: WorkspacePreset) {
        let updated = tabManager.makeWorkspaceSnapshot(name: preset.name, id: preset.id)
        settings.saveWorkspace(updated)
    }

    func applyWorkspace(_ preset: WorkspacePreset) {
        activeSpecialView = nil
        tabManager.applyWorkspace(preset)
    }

    func toggleInspector() {
        settings.showInspector.toggle()
    }

    func openInspector(for entry: FileEntry? = nil, in targetBrowser: BrowserModel? = nil) {
        if let entry {
            let target = targetBrowser ?? browser
            if let columnID = target.activeColumn?.id,
               !target.activeSelectionURLs.contains(where: { $0.hasSameFileLocation(as: entry.url) }) {
                target.updateSelection([entry.url], in: columnID)
            }
        }
        settings.showInspector = true
    }

    func navigateToFolder(_ url: URL) {
        activeSpecialView = nil
        browser.navigate(to: url)
    }

    func createFile(template: FileTemplate, in directory: URL, targetBrowser: BrowserModel? = nil) {
        let target = targetBrowser ?? browser
        actions.createFile(template: template, in: directory, in: target) { [weak self] entry in
            self?.beginInlineRenameWhenVisible(entry: entry, target: target)
        }
    }

    func createFolderWithSelection(
        _ entries: [FileEntry],
        anchorEntry: FileEntry,
        targetBrowser: BrowserModel? = nil
    ) {
        let target = targetBrowser ?? browser
        actions.createFolderWithSelection(entries, anchorEntry: anchorEntry, in: target) { [weak self] entry in
            self?.beginInlineRenameWhenVisible(entry: entry, target: target)
        }
    }

    private func cancelPendingInlineRename() {
        pendingInlineRenameTask?.cancel()
        pendingInlineRenameTask = nil
        pendingInlineRenameToken = nil
    }

    private func isBrowserVisibleInActiveTab(_ target: BrowserModel) -> Bool {
        let activeTab = tabManager.activeTab
        if activeTab.isDualPane {
            return target === activeTab.leftBrowser || target === activeTab.rightBrowser
        }
        return target === activeTab.leftBrowser
    }

    private func isEntryCurrentlyVisible(_ entry: FileEntry, in target: BrowserModel) -> Bool {
        if target.viewMode == .gallery {
            let inColumn = target.activeColumn?.entries.contains { $0.url.hasSameFileLocation(as: entry.url) } ?? false
            let isSelected = target.activeSelection?.url.hasSameFileLocation(as: entry.url) ?? false
            return inColumn && isSelected
        }
        return target.visibleEntries.contains { $0.url.hasSameFileLocation(as: entry.url) }
            || (target.activeColumn?.entries.contains { $0.url.hasSameFileLocation(as: entry.url) } ?? false)
    }

    private func beginInlineRenameWhenVisible(entry: FileEntry, target: BrowserModel) {
        cancelPendingInlineRename()
        let token = UUID()
        pendingInlineRenameToken = token
        pendingInlineRenameTask = Task { @MainActor [weak self] in
            defer {
                if let self, self.pendingInlineRenameToken == token {
                    self.pendingInlineRenameTask = nil
                    self.pendingInlineRenameToken = nil
                }
            }
            // 等待目录刷新把新文件纳入可见条目后，再挂载行内重命名编辑框以稳定获得焦点。
            let targetDirectory = entry.url.deletingLastPathComponent()
            var becameVisible = false
            for _ in 0..<30 {
                guard !Task.isCancelled else { return }
                if let self, self.isEntryCurrentlyVisible(entry, in: target) {
                    becameVisible = true
                    break
                }
                try? await Task.sleep(for: .milliseconds(15))
            }
            guard let self,
                  !Task.isCancelled,
                  self.pendingInlineRenameToken == token,
                  becameVisible,
                  self.renamingContext == nil,
                  !(NSApp.keyWindow?.firstResponder is NSTextView),
                  !self.hasBlockingModalSheet,
                  !self.isCommandPalettePresented,
                  self.isBrowserVisibleInActiveTab(target),
                  (target.activeDirectory?.hasSameFileLocation(as: targetDirectory) == true
                      || target.expandedDirectories.contains { $0.hasSameFileLocation(as: targetDirectory) }),
                  self.isEntryCurrentlyVisible(entry, in: target)
            else { return }
            self.renameErrorMessage = nil
            self.renamingContext = RenamingContext(entry: entry, targetBrowser: target)
        }
    }

    func ejectVolume(_ volume: LocationsProvider.Volume) {
        let volumeURL = volume.url
        let volumeKey = volumeURL.standardizedFileURL.path
        ejectingVolumePaths.insert(volumeKey)
        if volume.isNetwork {
            closePreviewIfInside(volumeURL: volumeURL)
            navigateTabsOutOfVolume(volumeURL)
        }
        actions.ejectVolume(
            volume,
            onSuccess: { [weak self] in
                guard let self else { return }
                self.ejectingVolumePaths.remove(volumeKey)
                self.closePreviewIfInside(volumeURL: volumeURL)
                self.navigateTabsOutOfVolume(volumeURL)
            },
            onFailure: { [weak self] in
                self?.ejectingVolumePaths.remove(volumeKey)
            }
        )
    }

    private func closePreviewIfInside(volumeURL: URL) {
        guard preview.isVisible,
              let previewURL = preview.currentEntry?.url,
              FileTransferEngine.isSelfOrDescendant(source: volumeURL, destinationDirectory: previewURL)
        else { return }
        preview.close()
    }

    private func navigateTabsOutOfVolume(_ volumeURL: URL) {
        let home = FileManager.default.homeDirectoryForCurrentUser
        var didChange = false
        for tab in tabManager.tabs {
            for paneBrowser in [tab.leftBrowser, tab.rightBrowser] {
                let rootMatches = paneBrowser.rootURL.map {
                    FileTransferEngine.isSelfOrDescendant(source: volumeURL, destinationDirectory: $0)
                } ?? false
                let activeMatches = paneBrowser.activeDirectory.map {
                    FileTransferEngine.isSelfOrDescendant(source: volumeURL, destinationDirectory: $0)
                } ?? false
                let columnMatches = paneBrowser.columns.contains {
                    FileTransferEngine.isSelfOrDescendant(source: volumeURL, destinationDirectory: $0.url)
                }
                let matchingExpanded = paneBrowser.expandedDirectories.filter {
                    FileTransferEngine.isSelfOrDescendant(source: volumeURL, destinationDirectory: $0)
                }

                if rootMatches || activeMatches || columnMatches {
                    let recordHistory = !(paneBrowser.rootURL?.hasSameFileLocation(as: home) ?? false)
                    paneBrowser.navigate(to: home, recordHistory: recordHistory, recordVisit: false)
                    didChange = true
                } else if !matchingExpanded.isEmpty {
                    for directory in matchingExpanded {
                        paneBrowser.toggleExpanded(directory)
                        DirectoryLoader.shared.invalidate(directory)
                    }
                    didChange = true
                }
            }
        }
        if didChange {
            updateWatchedDirectories(collectWatchedDirectoryPaths())
        }
    }

    private func collectWatchedDirectoryPaths() -> Set<String> {
        var paths: Set<String> = []
        for tab in tabManager.tabs {
            for paneBrowser in [tab.leftBrowser, tab.rightBrowser] {
                for column in paneBrowser.columns {
                    paths.insert(column.url.path)
                }
                for directory in paneBrowser.expandedDirectories {
                    paths.insert(directory.path)
                }
            }
        }
        return paths
    }

    // MARK: - Clipboard

    func cutSelection(from browser: BrowserModel? = nil) {
        let target = browser ?? self.browser
        let urls = target.activeSelectionURLs
        guard !urls.isEmpty else { return }
        actions.cutItems(urls)
    }

    func copySelection(from browser: BrowserModel? = nil) {
        let target = browser ?? self.browser
        let urls = target.activeSelectionURLs
        guard !urls.isEmpty else { return }
        actions.copyItems(urls)
    }

    func paste(into directory: URL, targetBrowser: BrowserModel? = nil) {
        let target = targetBrowser ?? browser
        actions.paste(into: directory, in: target) { [weak self] entry, shouldRename in
            guard shouldRename else { return }
            self?.beginInlineRenameWhenVisible(entry: entry, target: target)
        }
    }

    func pasteIntoCurrentDirectory() {
        guard let directory = browser.activeDirectory else { return }
        paste(into: directory, targetBrowser: browser)
    }

    func pasteClipboardAsFile(in directory: URL? = nil, targetBrowser: BrowserModel? = nil) {
        let target = targetBrowser ?? browser
        guard let targetDirectory = directory ?? target.activeDirectory else { return }
        actions.pasteClipboardAsFile(into: targetDirectory, in: target, reportEmptyContent: true) { [weak self] entry, shouldRename in
            guard shouldRename else { return }
            self?.beginInlineRenameWhenVisible(entry: entry, target: target)
        }
    }

    func moveClipboardIntoCurrentDirectory() {
        guard let directory = browser.activeDirectory else { return }
        actions.moveClipboardItems(into: directory, in: browser)
    }

    func cancelCutIfNeeded() -> Bool {
        guard clipboard.hasCutFiles else { return false }
        clipboard.cancelCut()
        return true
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
