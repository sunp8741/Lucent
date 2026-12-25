import AppKit
import Foundation

enum FileActionError: LocalizedError {
    case emptyName
    case invalidName
    case alreadyExists

    var errorDescription: String? {
        switch self {
        case .emptyName: String(localized: "名称不能为空。")
        case .invalidName: String(localized: "名称不能包含“/”，也不能是“.”或“..”。")
        case .alreadyExists: String(localized: "该名称已存在。")
        }
    }
}

enum FileTemplate: String, CaseIterable, Identifiable, Sendable {
    case plainText
    case markdown
    case json
    case shellScript

    var id: String { rawValue }

    var title: String {
        switch self {
        case .plainText: String(localized: "纯文本 (.txt)")
        case .markdown: String(localized: "Markdown (.md)")
        case .json: String(localized: "JSON (.json)")
        case .shellScript: String(localized: "Shell 脚本 (.sh)")
        }
    }

    var baseName: String { String(localized: "未命名") }

    var fileExtension: String {
        switch self {
        case .plainText: "txt"
        case .markdown: "md"
        case .json: "json"
        case .shellScript: "sh"
        }
    }

    var defaultContents: String {
        switch self {
        case .plainText: ""
        case .markdown: ""
        case .json: "{\n}\n"
        case .shellScript: "#!/bin/zsh\n\n"
        }
    }
}

/// 所有文件操作集中在这里，右键菜单、主菜单和快捷操作条共用同一套实现。
@MainActor
final class FileActions {

    private let browserProvider: () -> BrowserModel
    private let previewManager: PreviewManager
    private let undoHistory: UndoHistory
    private let settings: AppSettings
    private let sharingService = FileSharingService()
    let transferManager: FileTransferManager

    /// 持有运行中的命令进程，进程结束后自动释放。
    private var runningCommands: [Process] = []
    /// 串行化访达标签读写，避免快速连续点击导致后写覆盖前写的竞态。
    private var lastTagMutationTask: Task<Void, Never>?
    private var latestTagMutationID: UInt64 = 0

    var presentError: (String) -> Void = { _ in }
    var onClipboardChanged: (() -> Void)?
    var onFileContentChanged: (() -> Void)?

    private final class ProcessBox: @unchecked Sendable {
        private let lock = NSLock()
        private var process: Process?
        private var cancelled = false

        func set(_ process: Process) {
            lock.lock()
            self.process = process
            let shouldTerminate = cancelled
            lock.unlock()
            if shouldTerminate {
                process.terminate()
            }
        }

        func terminate() {
            lock.lock()
            cancelled = true
            let current = process
            lock.unlock()
            current?.terminate()
        }
    }

    init(
        browserProvider: @escaping () -> BrowserModel,
        preview: PreviewManager,
        undoHistory: UndoHistory? = nil,
        transferManager: FileTransferManager? = nil,
        settings: AppSettings? = nil
    ) {
        self.browserProvider = browserProvider
        self.previewManager = preview
        self.undoHistory = undoHistory ?? UndoHistory()
        self.transferManager = transferManager ?? FileTransferManager()
        self.settings = settings ?? .shared
        self.sharingService.presentError = { [weak self] message in
            self?.presentError(message)
        }
    }

    convenience init(browser: BrowserModel, preview: PreviewManager) {
        self.init(browserProvider: { browser }, preview: preview)
    }

    private var currentBrowser: BrowserModel {
        browserProvider()
    }

    // MARK: - Open / preview

    func open(_ entry: FileEntry, in targetBrowser: BrowserModel? = nil) {
        open([entry], in: targetBrowser)
    }

    /// 单选目录时导航进入；多选时批量用 NSWorkspace 打开。
    func open(_ entries: [FileEntry], in targetBrowser: BrowserModel? = nil) {
        guard !entries.isEmpty else { return }
        if entries.count == 1, let single = entries.first, single.isBrowsableDirectory {
            (targetBrowser ?? currentBrowser).navigate(to: single.url)
            return
        }
        let configuration = NSWorkspace.OpenConfiguration()
        for entry in entries {
            NSWorkspace.shared.open(entry.url, configuration: configuration) { [weak self] _, error in
                guard let error else { return }
                Task { @MainActor in
                    self?.presentError(String(localized: "无法打开“\(entry.name)”：\(error.localizedDescription)"))
                }
            }
        }
    }

    func open(_ entry: FileEntry, with application: URL) {
        NSWorkspace.shared.open(
            [entry.url],
            withApplicationAt: application,
            configuration: NSWorkspace.OpenConfiguration()
        ) { [weak self] _, error in
            guard let error else { return }
            Task { @MainActor in
                self?.presentError(String(localized: "无法打开“\(entry.name)”：\(error.localizedDescription)"))
            }
        }
    }

    /// 以目录为工作目录，通过登录 shell 执行用户配置的外部命令（如 `code .`）。
    /// 使用 `-l` 加载登录环境，保证 Homebrew 等安装的 CLI 能被找到。
    func runOpenCommand(_ command: String, in directory: URL) {
        let trimmed = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        // stderr 写入临时文件而不是管道，避免命令输出过多时阻塞子进程。
        let errorURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("FileManage-command-\(UUID().uuidString).log")
        guard FileManager.default.createFile(atPath: errorURL.path, contents: nil),
              let errorHandle = try? FileHandle(forWritingTo: errorURL) else {
            presentError(String(localized: "无法创建命令输出文件。"))
            return
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = ["-lc", trimmed]
        process.currentDirectoryURL = directory
        process.standardError = errorHandle
        process.terminationHandler = { [weak self] finished in
            let data = (try? Data(contentsOf: errorURL)) ?? Data()
            try? FileManager.default.removeItem(at: errorURL)
            let message = String(data: data, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            Task { @MainActor in
                self?.runningCommands.removeAll { $0 === finished }
                if finished.terminationStatus != 0, !message.isEmpty {
                    self?.presentError(message)
                }
            }
        }

        runningCommands.append(process)
        do {
            try process.run()
            try? errorHandle.close()
        } catch {
            try? errorHandle.close()
            try? FileManager.default.removeItem(at: errorURL)
            runningCommands.removeAll { $0 === process }
            presentError(String(localized: "无法执行命令“\(trimmed)”：\(error.localizedDescription)"))
        }
    }

    func applications(for entry: FileEntry) -> [URL] {
        var seen = Set<String>()
        var result: [URL] = []

        let applications = NSWorkspace.shared.urlsForApplications(toOpen: entry.url)
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }

        for application in applications {
            let key = Bundle(url: application)?.bundleIdentifier ?? application.path
            guard seen.insert(key).inserted else { continue }
            result.append(application)
        }
        return result
    }

    func preview(_ entry: FileEntry) {
        previewManager.toggle(entry: entry)
    }

    func share(_ entries: [FileEntry], preferredWindow: NSWindow? = nil) {
        share(urls: entries.map(\.url), preferredWindow: preferredWindow)
    }

    func share(urls: [URL], preferredWindow: NSWindow? = nil) {
        sharingService.showSharePicker(for: urls, preferredWindow: preferredWindow)
    }

    func sendViaAirDrop(_ entries: [FileEntry], preferredWindow: NSWindow? = nil) {
        sendViaAirDrop(urls: entries.map(\.url), preferredWindow: preferredWindow)
    }

    func sendViaAirDrop(urls: [URL], preferredWindow: NSWindow? = nil) {
        sharingService.sendViaAirDrop(urls, preferredWindow: preferredWindow)
    }

    func canAirDrop(_ entries: [FileEntry]) -> Bool {
        canAirDrop(urls: entries.map(\.url))
    }

    func canAirDrop(urls: [URL]) -> Bool {
        FileSharingService.canAirDrop(urls)
    }

    func revealInFinder(_ entry: FileEntry) {
        FinderReveal.reveal(entry.url)
    }

    func copyPath(_ entry: FileEntry) {
        copyPaths([entry])
    }

    func copyPaths(_ entries: [FileEntry]) {
        guard !entries.isEmpty else { return }
        let joined = entries.map(\.url.path).joined(separator: "\n")
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(joined, forType: .string)
        onClipboardChanged?()
    }

    func showInfo(_ entry: FileEntry) {
        let escapedPath = entry.url.path
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        let source = "tell application \"Finder\" to open information window of (POSIX file \"\(escapedPath)\" as alias)"

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var errorInfo: NSDictionary?
            NSAppleScript(source: source)?.executeAndReturnError(&errorInfo)
            guard let errorInfo else { return }
            let message = errorInfo[NSAppleScript.errorMessage] as? String ?? String(localized: "无法通过访达显示简介。")
            DispatchQueue.main.async {
                self?.presentError(message)
            }
        }
    }

    func openInTerminal(_ entry: FileEntry) {
        openInTerminal(directory: entry.isBrowsableDirectory ? entry.url : entry.url.deletingLastPathComponent())
    }

    func openInTerminal(directory: URL) {
        guard let terminal = TerminalApp.resolvePreferred(bundleID: settings.defaultTerminalBundleID) else {
            presentError(String(localized: "未找到可用的终端应用。"))
            return
        }
        NSWorkspace.shared.open(
            [directory],
            withApplicationAt: terminal.url,
            configuration: NSWorkspace.OpenConfiguration()
        ) { [weak self] _, error in
            guard let error else { return }
            Task { @MainActor in
                self?.presentError(String(localized: "无法打开 \(terminal.name)：\(error.localizedDescription)"))
            }
        }
    }

    // MARK: - Volumes

    func ejectVolume(
        _ volume: LocationsProvider.Volume,
        onSuccess: @escaping () -> Void = {},
        onFailure: @escaping () -> Void = {}
    ) {
        let url = volume.url
        let name = volume.name
        let isNetwork = volume.isNetwork
        Task { [weak self] in
            let result = await Task.detached(priority: .userInitiated) {
                Result { try NSWorkspace.shared.unmountAndEjectDevice(at: url) }
            }.value
            guard let self else { return }
            switch result {
            case .success:
                onSuccess()
            case .failure(let error):
                onFailure()
                if isNetwork {
                    self.presentError(String(localized: "无法断开“\(name)”：\(error.localizedDescription)"))
                } else {
                    self.presentError(String(localized: "无法推出“\(name)”：\(error.localizedDescription)"))
                }
            }
        }
    }

    // MARK: - Mutations

    func rename(_ entry: FileEntry, to newName: String, in targetBrowser: BrowserModel? = nil) throws {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw FileActionError.emptyName }
        guard !trimmed.contains("/"), trimmed != ".", trimmed != ".." else {
            throw FileActionError.invalidName
        }
        guard trimmed != entry.name else { return }

        let directory = entry.url.deletingLastPathComponent()
        let destination = directory.appendingPathComponent(trimmed)

        if FileManager.default.fileExists(atPath: destination.path),
           destination.path.lowercased() != entry.url.path.lowercased() {
            throw FileActionError.alreadyExists
        }

        do {
            if destination.path.lowercased() == entry.url.path.lowercased() {
                // 仅大小写不同的重命名：借助中间名，兼容大小写不敏感的文件系统。
                let temporary = directory.appendingPathComponent(".rename-\(UUID().uuidString)")
                try FileManager.default.moveItem(at: entry.url, to: temporary)
                do {
                    try FileManager.default.moveItem(at: temporary, to: destination)
                } catch {
                    try? FileManager.default.moveItem(at: temporary, to: entry.url)
                    throw error
                }
            } else {
                try FileManager.default.moveItem(at: entry.url, to: destination)
            }
        } catch {
            throw error
        }

        let browserToRefresh = targetBrowser ?? currentBrowser
        browserToRefresh.refreshDirectory(directory, selecting: destination)

        let source = entry.url
        undoHistory.push(String(localized: "重新命名")) { [weak self] in
            self?.moveBack(from: destination, to: source, in: directory, browser: browserToRefresh)
        }
    }

    /// 批量重命名。规则先生成计划并校验冲突，全部成功或全部回滚。
    func renameBatch(
        _ entries: [FileEntry],
        using rule: BatchRenameRule,
        in targetBrowser: BrowserModel? = nil
    ) throws {
        guard !entries.isEmpty else { return }
        let items = try BatchRename.plan(entries: entries, rule: rule).get()
        guard !items.isEmpty else { return }

        try BatchRename.apply(items)

        let directory = entries[0].url.deletingLastPathComponent()
        let browserToRefresh = targetBrowser ?? currentBrowser
        browserToRefresh.refreshDirectory(directory)

        undoHistory.push(String(localized: "批量重新命名")) { [weak self] in
            guard let self else { return }
            for item in items.reversed() {
                self.moveBack(
                    from: item.destination,
                    to: item.source,
                    in: directory,
                    browser: browserToRefresh,
                    refresh: false
                )
            }
            browserToRefresh.refreshDirectory(directory)
        }
    }

    func duplicate(_ entry: FileEntry, in targetBrowser: BrowserModel? = nil) {
        duplicate([entry], in: targetBrowser)
    }

    /// 在后台线程执行异步操作，并把父 Task 的取消信号可靠桥接到 detached Task。
    private static func runDetachedCancellable<T: Sendable>(
        priority: TaskPriority = .userInitiated,
        operation: @escaping @Sendable () async -> T
    ) async -> T {
        let detached = Task.detached(priority: priority) {
            await operation()
        }
        return await withTaskCancellationHandler {
            await detached.value
        } onCancel: {
            detached.cancel()
        }
    }

    /// 批量复制副本：全部成功项记为一条撤销记录，一次 ⌘Z 将整批副本丢入废纸篓。
    func duplicate(_ entries: [FileEntry], in targetBrowser: BrowserModel? = nil) {
        guard !entries.isEmpty else { return }
        let browserToRefresh = targetBrowser ?? currentBrowser
        let sources = entries.map(\.url)
        let title = entries.count == 1
            ? String(localized: "复制“\(entries[0].name)”")
            : String(localized: "复制 \(entries.count) 个项目")
        let manager = transferManager
        let taskID = manager.beginTask(
            kind: .copy,
            title: title,
            totalItems: entries.count,
            currentItemName: entries[0].name
        )

        let work = Task { [weak self] in
            let grouped = Dictionary(grouping: sources) { $0.standardizedFileURL.deletingLastPathComponent() }
            let groupEntries = Array(grouped)
            let groupTotalsList = await Self.runDetachedCancellable {
                groupEntries.map { (_, dirSources) in
                    FileTransferEngine.estimateTotals(for: dirSources)
                }
            }
            let totalItems = groupTotalsList.reduce(0) { $0 + $1.items }
            let totalBytes = groupTotalsList.reduce(Int64(0)) { $0 + $1.bytes }
            manager.updateProgress(id: taskID, totalItems: totalItems, totalBytes: totalBytes)

            var created: [URL] = []
            var failures: [String] = []
            var completedItemsOffset = 0
            var completedBytesOffset: Int64 = 0

            for ((directory, dirSources), groupTotals) in zip(groupEntries, groupTotalsList) {
                if Task.isCancelled { break }
                let baseItems = completedItemsOffset
                let baseBytes = completedBytesOffset

                let outcome = await Self.runDetachedCancellable {
                    await FileTransferEngine.execute(
                        sources: dirSources,
                        into: directory,
                        mode: .copy,
                        autoRenameOnSameSource: true,
                        onProgress: { snapshot in
                            Task { @MainActor in
                                manager.updateProgress(
                                    id: taskID,
                                    completedItems: baseItems + snapshot.completedItems,
                                    completedBytes: baseBytes + snapshot.completedBytes,
                                    currentItemName: snapshot.currentItemName
                                )
                            }
                        },
                        resolveConflict: { _ in FileConflictDecision(resolution: .keepBoth, applyToAll: true) }
                    )
                }

                created.append(contentsOf: outcome.createdURLs)
                failures.append(contentsOf: outcome.failures)
                completedItemsOffset += groupTotals.items
                completedBytesOffset += groupTotals.bytes
                if outcome.cancelled { break }
            }

            guard let self else { return }
            let didCancel = Task.isCancelled
            if didCancel {
                manager.finish(id: taskID, state: .cancelled)
            } else if !failures.isEmpty && created.isEmpty {
                let message = ListFormatter.localizedString(byJoining: failures)
                manager.finish(id: taskID, state: .failed, errorMessage: message)
                self.presentError(String(localized: "无法复制副本：\(message)"))
            } else {
                manager.finish(id: taskID, state: .completed)
                if !failures.isEmpty {
                    let joined = ListFormatter.localizedString(byJoining: failures)
                    self.presentError(String(localized: "以下项目无法复制：\(joined)"))
                }
            }

            let affectedDirs = Array(grouped.keys)
            for dir in affectedDirs {
                let firstInDir = created.first { $0.deletingLastPathComponent().hasSameFileLocation(as: dir) }
                browserToRefresh.refreshDirectory(dir, selecting: firstInDir)
            }
            if !created.isEmpty {
                self.undoHistory.push(String(localized: "复制副本")) { [weak self] in
                    self?.discard(created, in: affectedDirs, browser: browserToRefresh)
                }
            }
        }
        manager.attachWorkTask(work, to: taskID)
    }

    /// 把从外部拖入或跨栏复制的文件复制到目标目录，统一经 FileTransferManager 管理进度与冲突。
    func copyFiles(
        _ urls: [URL],
        into directory: URL,
        in targetBrowser: BrowserModel? = nil,
        allowSameDirectory: Bool = false
    ) {
        let destinationDirectory = directory.standardizedFileURL
        let filtered = allowSameDirectory
            ? urls
            : urls.filter { !$0.standardizedFileURL.deletingLastPathComponent().hasSameFileLocation(as: destinationDirectory) }
        guard !filtered.isEmpty else { return }

        let browserToRefresh = targetBrowser ?? currentBrowser
        let title = filtered.count == 1
            ? String(localized: "拷贝“\(filtered[0].lastPathComponent)”")
            : String(localized: "拷贝 \(filtered.count) 个项目")
        runTransfer(
            kind: .copy,
            title: title,
            sources: filtered,
            into: destinationDirectory,
            mode: .copy,
            autoRenameOnSameSource: allowSameDirectory,
            browser: browserToRefresh,
            sourceBrowser: nil,
            clearsCutState: false
        )
    }

    /// 把文件移动到目标目录：同卷优先原子移动，跨卷走分块复制+校验后删源。
    func moveFiles(
        _ urls: [URL],
        into directory: URL,
        in targetBrowser: BrowserModel? = nil,
        sourceBrowser: BrowserModel? = nil,
        clearsCutState: Bool = false
    ) {
        guard !urls.isEmpty else { return }
        let destinationDirectory = directory.standardizedFileURL
        let browserToRefresh = targetBrowser ?? currentBrowser
        let title = urls.count == 1
            ? String(localized: "移动“\(urls[0].lastPathComponent)”")
            : String(localized: "移动 \(urls.count) 个项目")
        runTransfer(
            kind: .move,
            title: title,
            sources: urls,
            into: destinationDirectory,
            mode: .move,
            autoRenameOnSameSource: false,
            browser: browserToRefresh,
            sourceBrowser: sourceBrowser,
            clearsCutState: clearsCutState
        )
    }

    private func runTransfer(
        kind: FileTransferManager.Kind,
        title: String,
        sources: [URL],
        into destinationDirectory: URL,
        mode: FileTransferEngine.TransferMode,
        autoRenameOnSameSource: Bool,
        browser: BrowserModel,
        sourceBrowser: BrowserModel?,
        clearsCutState: Bool
    ) {
        let manager = transferManager
        let taskID = manager.beginTask(
            kind: kind,
            title: title,
            totalItems: sources.count,
            currentItemName: sources.first?.lastPathComponent ?? ""
        )

        let sourceParents = Set(sources.map { $0.standardizedFileURL.deletingLastPathComponent() })

        let work = Task { [weak self] in
            let outcome = await Self.runDetachedCancellable {
                await FileTransferEngine.execute(
                    sources: sources,
                    into: destinationDirectory,
                    mode: mode,
                    autoRenameOnSameSource: autoRenameOnSameSource,
                    onProgress: { snapshot in
                        Task { @MainActor in
                            manager.updateProgress(
                                id: taskID,
                                totalItems: snapshot.totalItems,
                                completedItems: snapshot.completedItems,
                                totalBytes: snapshot.totalBytes,
                                completedBytes: snapshot.completedBytes,
                                currentItemName: snapshot.currentItemName
                            )
                        }
                    },
                    resolveConflict: { info in
                        await manager.conflictResolver.resolve(info, taskID: taskID)
                    }
                )
            }

            guard let self else { return }
            let didCancel = outcome.cancelled || Task.isCancelled
            if didCancel {
                manager.finish(id: taskID, state: .cancelled)
            } else if !outcome.failures.isEmpty && outcome.createdURLs.isEmpty && outcome.movedPairs.isEmpty {
                let message = ListFormatter.localizedString(byJoining: outcome.failures)
                manager.finish(id: taskID, state: .failed, errorMessage: message)
                self.presentError(message)
            } else {
                manager.finish(id: taskID, state: .completed)
                if !outcome.failures.isEmpty {
                    let joined = ListFormatter.localizedString(byJoining: outcome.failures)
                    self.presentError(String(localized: "部分项目未能完成：\(joined)"))
                }
            }

            browser.refreshDirectory(destinationDirectory, selecting: outcome.createdURLs.first)
            if mode == .move {
                for parent in sourceParents where !parent.hasSameFileLocation(as: destinationDirectory) {
                    browser.refreshDirectory(parent)
                    if let sourceBrowser, sourceBrowser !== browser {
                        sourceBrowser.refreshDirectory(parent)
                    }
                }
                if clearsCutState && !didCancel {
                    FileClipboard.clearCutState()
                    self.onClipboardChanged?()
                }
                if !outcome.movedPairs.isEmpty {
                    let pairs = outcome.movedPairs
                    let affectedDirs = Array(sourceParents.union([destinationDirectory]))
                    self.undoHistory.push(String(localized: "移动")) { [weak self] in
                        self?.undoMove(
                            pairs,
                            affectedDirectories: affectedDirs,
                            browser: browser,
                            sourceBrowser: sourceBrowser
                        )
                    }
                }
            } else {
                self.recordCopyUndo(kind == .copy ? String(localized: "拷贝") : title, outcome.createdURLs, in: [destinationDirectory], browser: browser)
            }
        }
        manager.attachWorkTask(work, to: taskID)
    }

    // MARK: - Clipboard

    /// ⌘C：把选中的文件写入系统剪贴板并清除剪切态。
    func copyItems(_ urls: [URL]) {
        FileClipboard.write(urls)
        onClipboardChanged?()
    }

    /// ⌘X：把选中的文件写入系统剪贴板并标记为剪切态。
    func cutItems(_ urls: [URL]) {
        FileClipboard.writeCut(urls)
        onClipboardChanged?()
    }

    // MARK: - Finder Tags

    private func enqueueTagMutation(_ operation: @escaping @MainActor () async -> Void) {
        let previous = lastTagMutationTask
        latestTagMutationID &+= 1
        let id = latestTagMutationID
        lastTagMutationTask = Task { @MainActor [weak self] in
            await previous?.value
            await operation()
            if let self, self.latestTagMutationID == id {
                self.lastTagMutationTask = nil
            }
        }
    }

    func setFinderTag(
        _ tagName: String,
        enabled: Bool,
        for entries: [FileEntry],
        in targetBrowser: BrowserModel? = nil,
        onComplete: (@MainActor () -> Void)? = nil
    ) {
        setFinderTag(tagName, enabled: enabled, for: entries.map(\.url), in: targetBrowser, onComplete: onComplete)
    }

    func setFinderTag(
        _ tagName: String,
        enabled: Bool,
        for urls: [URL],
        in targetBrowser: BrowserModel? = nil,
        onComplete: (@MainActor () -> Void)? = nil
    ) {
        let targets = Self.uniqueLocalFileURLs(from: urls)
        guard !targets.isEmpty else { return }
        let browserToRefresh = targetBrowser ?? currentBrowser

        enqueueTagMutation { [weak self] in
            let result = await Task.detached(priority: .userInitiated) {
                () -> (parents: Set<URL>, failures: [String]) in
                var parents = Set<URL>()
                var failures: [String] = []
                for url in targets {
                    do {
                        let existing = try FileInspectorService.readTagsThrowing(for: url)
                        let updated = FileInspectorService.updatingTags(existing, tagName: tagName, enabled: enabled)
                        if updated != existing {
                            try FileInspectorService.writeTags(updated, for: url)
                            parents.insert(url.deletingLastPathComponent().standardizedFileURL)
                        }
                    } catch {
                        failures.append(String(localized: "“\(url.lastPathComponent)”：\(error.localizedDescription)"))
                    }
                }
                return (parents, failures)
            }.value

            guard let self else { return }
            if !result.parents.isEmpty {
                self.refreshDirectoriesAndExpandedSubtrees(result.parents, in: browserToRefresh)
                self.onFileContentChanged?()
                onComplete?()
            }
            if !result.failures.isEmpty {
                let joined = ListFormatter.localizedString(byJoining: result.failures)
                self.presentError(String(localized: "无法更新标签：\(joined)"))
            }
        }
    }

    func clearFinderTags(
        for entries: [FileEntry],
        in targetBrowser: BrowserModel? = nil,
        onComplete: (@MainActor () -> Void)? = nil
    ) {
        clearFinderTags(for: entries.map(\.url), in: targetBrowser, onComplete: onComplete)
    }

    func clearFinderTags(
        for urls: [URL],
        in targetBrowser: BrowserModel? = nil,
        onComplete: (@MainActor () -> Void)? = nil
    ) {
        let targets = Self.uniqueLocalFileURLs(from: urls)
        guard !targets.isEmpty else { return }
        let browserToRefresh = targetBrowser ?? currentBrowser

        enqueueTagMutation { [weak self] in
            let result = await Task.detached(priority: .userInitiated) {
                () -> (parents: Set<URL>, failures: [String]) in
                var parents = Set<URL>()
                var failures: [String] = []
                for url in targets {
                    do {
                        let existing = try FileInspectorService.readTagsThrowing(for: url)
                        if !existing.isEmpty {
                            try FileInspectorService.writeTags([], for: url)
                            parents.insert(url.deletingLastPathComponent().standardizedFileURL)
                        }
                    } catch {
                        failures.append(String(localized: "“\(url.lastPathComponent)”：\(error.localizedDescription)"))
                    }
                }
                return (parents, failures)
            }.value

            guard let self else { return }
            if !result.parents.isEmpty {
                self.refreshDirectoriesAndExpandedSubtrees(result.parents, in: browserToRefresh)
                self.onFileContentChanged?()
                onComplete?()
            }
            if !result.failures.isEmpty {
                let joined = ListFormatter.localizedString(byJoining: result.failures)
                self.presentError(String(localized: "无法清除标签：\(joined)"))
            }
        }
    }

    // MARK: - Quick Actions (Images)

    func rotateImages(
        _ entries: [FileEntry],
        clockwise: Bool,
        in targetBrowser: BrowserModel? = nil
    ) {
        rotateImages(urls: entries.map(\.url), clockwise: clockwise, in: targetBrowser, registerUndo: true)
    }

    func rotateImages(
        urls: [URL],
        clockwise: Bool,
        in targetBrowser: BrowserModel? = nil,
        registerUndo: Bool = true
    ) {
        let targets = Self.uniqueLocalFileURLs(from: urls)
        guard !targets.isEmpty else { return }
        let browserToRefresh = targetBrowser ?? currentBrowser

        Task { [weak self] in
            let result = await Task.detached(priority: .userInitiated) {
                () -> (succeeded: [URL], parents: Set<URL>, failures: [String]) in
                var succeeded: [URL] = []
                var parents = Set<URL>()
                var failures: [String] = []
                for url in targets {
                    do {
                        try QuickActionService.rotateImage(at: url, clockwise: clockwise)
                        succeeded.append(url)
                        parents.insert(url.deletingLastPathComponent().standardizedFileURL)
                    } catch {
                        failures.append(String(localized: "“\(url.lastPathComponent)”：\(error.localizedDescription)"))
                    }
                }
                return (succeeded, parents, failures)
            }.value

            guard let self else { return }
            if !result.succeeded.isEmpty {
                ThumbnailProvider.invalidate(urls: result.succeeded)
                self.refreshDirectoriesAndExpandedSubtrees(result.parents, in: browserToRefresh)
                self.onFileContentChanged?()
                if registerUndo {
                    let undoTargets = result.succeeded
                    let actionTitle = clockwise ? String(localized: "向右旋转图片") : String(localized: "向左旋转图片")
                    self.undoHistory.push(actionTitle) { [weak self] in
                        self?.rotateImages(
                            urls: undoTargets,
                            clockwise: !clockwise,
                            in: browserToRefresh,
                            registerUndo: false
                        )
                    }
                }
            }
            if !result.failures.isEmpty {
                let joined = ListFormatter.localizedString(byJoining: result.failures)
                self.presentError(String(localized: "无法旋转图片：\(joined)"))
            }
        }
    }

    func convertImages(
        _ entries: [FileEntry],
        to format: ImageExportFormat,
        in targetBrowser: BrowserModel? = nil
    ) {
        convertImages(urls: entries.map(\.url), to: format, in: targetBrowser)
    }

    func convertImages(
        urls: [URL],
        to format: ImageExportFormat,
        in targetBrowser: BrowserModel? = nil
    ) {
        let targets = Self.uniqueLocalFileURLs(from: urls)
        guard !targets.isEmpty else { return }
        let browserToRefresh = targetBrowser ?? currentBrowser

        Task { [weak self] in
            let result = await Task.detached(priority: .userInitiated) {
                () -> (created: [URL], parents: Set<URL>, failures: [String]) in
                var created: [URL] = []
                var parents = Set<URL>()
                var failures: [String] = []
                for url in targets {
                    do {
                        let outputURL = try QuickActionService.convertImage(at: url, to: format)
                        created.append(outputURL)
                        parents.insert(outputURL.deletingLastPathComponent().standardizedFileURL)
                    } catch {
                        failures.append(String(localized: "“\(url.lastPathComponent)”：\(error.localizedDescription)"))
                    }
                }
                return (created, parents, failures)
            }.value

            guard let self else { return }
            if !result.created.isEmpty {
                let firstCreated = result.created.first
                self.refreshDirectoriesAndExpandedSubtrees(
                    result.parents,
                    in: browserToRefresh,
                    selecting: firstCreated
                )
                let createdURLs = result.created
                let affectedDirs = Array(result.parents)
                self.undoHistory.push(String(localized: "转换为 \(format.displayName)")) { [weak self] in
                    self?.discard(createdURLs, in: affectedDirs, browser: browserToRefresh)
                }
            }
            if !result.failures.isEmpty {
                let joined = ListFormatter.localizedString(byJoining: result.failures)
                self.presentError(String(localized: "无法转换图片格式：\(joined)"))
            }
        }
    }

    func stripImageMetadata(
        _ entries: [FileEntry],
        in targetBrowser: BrowserModel? = nil
    ) {
        stripImageMetadata(urls: entries.map(\.url), in: targetBrowser)
    }

    func stripImageMetadata(
        urls: [URL],
        in targetBrowser: BrowserModel? = nil
    ) {
        let targets = Self.uniqueLocalFileURLs(from: urls)
        guard !targets.isEmpty else { return }
        let browserToRefresh = targetBrowser ?? currentBrowser

        Task { [weak self] in
            let result = await Task.detached(priority: .userInitiated) {
                () -> (succeeded: [URL], parents: Set<URL>, failures: [String]) in
                var succeeded: [URL] = []
                var parents = Set<URL>()
                var failures: [String] = []
                for url in targets {
                    do {
                        try QuickActionService.stripMetadata(at: url)
                        succeeded.append(url)
                        parents.insert(url.deletingLastPathComponent().standardizedFileURL)
                    } catch {
                        failures.append(String(localized: "“\(url.lastPathComponent)”：\(error.localizedDescription)"))
                    }
                }
                return (succeeded, parents, failures)
            }.value

            guard let self else { return }
            if !result.succeeded.isEmpty {
                ThumbnailProvider.invalidate(urls: result.succeeded)
                self.refreshDirectoriesAndExpandedSubtrees(result.parents, in: browserToRefresh)
                self.onFileContentChanged?()
            }
            if !result.failures.isEmpty {
                let joined = ListFormatter.localizedString(byJoining: result.failures)
                self.presentError(String(localized: "无法清除图片元数据：\(joined)"))
            }
        }
    }

    func setDesktopWallpaper(_ entry: FileEntry, preferredWindow: NSWindow? = nil) {
        setDesktopWallpaper(url: entry.url, preferredWindow: preferredWindow)
    }

    func setDesktopWallpaper(url: URL, preferredWindow: NSWindow? = nil) {
        let screen = preferredWindow?.screen ?? NSScreen.main ?? NSScreen.screens.first
        do {
            try QuickActionService.setDesktopWallpaper(url: url, screen: screen)
        } catch {
            presentError(String(localized: "无法设为桌面壁纸：\(error.localizedDescription)"))
        }
    }

    /// ⌘V：若剪贴板处于有效剪切态则移动，有文件 URL 则拷贝，否则将图片/文本粘贴为文件。
    func paste(
        into directory: URL,
        in targetBrowser: BrowserModel? = nil,
        onClipboardFileCreated: ((FileEntry, Bool) -> Void)? = nil
    ) {
        let cutURLs = FileClipboard.activeCutURLs()
        if !cutURLs.isEmpty {
            onClipboardChanged?()
            moveFiles(cutURLs, into: directory, in: targetBrowser, clearsCutState: true)
            return
        }
        onClipboardChanged?()
        let urls = FileClipboard.readFileURLs()
        if !urls.isEmpty {
            pasteCopiedItems(urls, into: directory, in: targetBrowser)
            return
        }
        pasteClipboardAsFile(into: directory, in: targetBrowser, onCreated: onClipboardFileCreated)
    }

    /// 将剪贴板中的位图图片或非空纯文本异步转码并写入目标目录为文件，支持 ⌘Z 移入废纸篓。
    @discardableResult
    func pasteClipboardAsFile(
        into directory: URL,
        in targetBrowser: BrowserModel? = nil,
        pasteboard: NSPasteboard = .general,
        date: Date = .now,
        reportEmptyContent: Bool = false,
        onCreated: ((FileEntry, Bool) -> Void)? = nil
    ) -> Bool {
        guard let snapshot = FileClipboard.readPasteableSnapshot(from: pasteboard) else {
            if reportEmptyContent {
                onClipboardChanged?()
                presentError(String(localized: "剪贴板中没有可保存的图片或文本内容。"))
            }
            return false
        }
        let browserToRefresh = targetBrowser ?? currentBrowser

        Task { [weak self] in
            let result = await Task.detached(priority: .userInitiated) {
                () -> Result<(URL, ClipboardPastePayload), Error>? in
                guard let payload = snapshot.resolvePayload() else {
                    return nil
                }
                do {
                    let destination = try ClipboardFileContent.write(
                        payload,
                        into: directory,
                        date: date,
                        uniqueURL: { baseName, fileExtension, targetDirectory in
                            Self.uniqueFileURL(baseName: baseName, fileExtension: fileExtension, in: targetDirectory)
                        }
                    )
                    return .success((destination, payload))
                } catch {
                    return .failure(error)
                }
            }.value

            guard let self else { return }
            switch result {
            case nil:
                if reportEmptyContent {
                    self.onClipboardChanged?()
                    self.presentError(String(localized: "剪贴板中没有可保存的图片或文本内容。"))
                }
            case .failure(let error):
                self.presentError(String(localized: "无法粘贴为文件：\(error.localizedDescription)"))
            case .success((let destination, let payload)):
                let entry = FileEntry(
                    url: destination,
                    name: destination.lastPathComponent,
                    isDirectory: false,
                    isPackage: false,
                    isHidden: destination.lastPathComponent.hasPrefix("."),
                    fileSize: Int64(payload.byteCount),
                    modificationDate: .now,
                    contentType: nil
                )
                browserToRefresh.refreshDirectory(directory, selecting: destination)
                self.undoHistory.push(String(localized: "粘贴为文件")) { [weak self] in
                    self?.discard([destination], in: [directory], browser: browserToRefresh)
                }
                onCreated?(entry, payload.shouldBeginInlineRename)
            }
        }
        return true
    }

    /// ⌥⌘V：将剪贴板中的文件移动到此处（Finder 规范）。
    func moveClipboardItems(into directory: URL, in targetBrowser: BrowserModel? = nil) {
        let urls = FileClipboard.readFileURLs()
        guard !urls.isEmpty else { return }
        moveFiles(urls, into: directory, in: targetBrowser, clearsCutState: true)
    }

    func pasteCopiedItems(
        _ urls: [URL],
        into directory: URL,
        in targetBrowser: BrowserModel? = nil
    ) {
        guard !urls.isEmpty else { return }
        copyFiles(urls, into: directory, in: targetBrowser, allowSameDirectory: true)
    }

    func undoLastAction() {
        undoHistory.undo()
    }

    private func recordCopyUndo(
        _ title: String,
        _ created: [URL],
        in directories: [URL],
        browser: BrowserModel
    ) {
        guard !created.isEmpty else { return }
        undoHistory.push(title) { [weak self] in
            self?.discard(created, in: directories, browser: browser)
        }
    }

    // MARK: - Trash & Permanent Delete

    func moveToTrash(_ entry: FileEntry, in targetBrowser: BrowserModel? = nil) {
        moveToTrash([entry], in: targetBrowser)
    }

    /// 批量移到废纸篓：一次 ⌘Z 撤销能将整批文件恢复原位。
    func moveToTrash(_ entries: [FileEntry], in targetBrowser: BrowserModel? = nil) {
        guard !entries.isEmpty else { return }
        let browserToRefresh = targetBrowser ?? currentBrowser
        let originals = entries.map(\.url)
        let parents = Set(originals.map { $0.deletingLastPathComponent().standardizedFileURL })

        Task { [weak self] in
            let result = await Task.detached(priority: .userInitiated) {
                () -> (trashed: [(original: URL, trashed: URL)], failures: [String]) in
                var trashed: [(original: URL, trashed: URL)] = []
                var failures: [String] = []
                for original in originals {
                    var trashedURL: NSURL?
                    do {
                        try FileManager.default.trashItem(at: original, resultingItemURL: &trashedURL)
                        if let resolved = trashedURL as URL? {
                            trashed.append((original: original, trashed: resolved))
                        }
                    } catch {
                        failures.append(String(localized: "“\(original.lastPathComponent)”：\(error.localizedDescription)"))
                    }
                }
                return (trashed, failures)
            }.value

            guard let self else { return }
            for parent in parents {
                browserToRefresh.refreshDirectory(parent)
            }
            if !result.trashed.isEmpty {
                let pairs = result.trashed
                self.undoHistory.push(String(localized: "移到废纸篓")) { [weak self] in
                    self?.restoreTrashedBatch(pairs, browser: browserToRefresh)
                }
            }
            if !result.failures.isEmpty {
                let joined = ListFormatter.localizedString(byJoining: result.failures)
                self.presentError(String(localized: "以下项目无法移到废纸篓：\(joined)"))
            }
        }
    }

    /// 彻底删除（不可撤销），由 FileTransferManager 管理进度与取消。
    func deletePermanently(_ entries: [FileEntry], in targetBrowser: BrowserModel? = nil) {
        deleteURLsPermanently(
            entries.map(\.url),
            title: entries.count == 1
                ? String(localized: "删除“\(entries[0].name)”")
                : String(localized: "删除 \(entries.count) 个项目"),
            in: targetBrowser
        )
    }

    func emptyTrash(in targetBrowser: BrowserModel? = nil) {
        let trashURL = LocationsProvider.trashURL
        let items = (try? FileManager.default.contentsOfDirectory(
            at: trashURL,
            includingPropertiesForKeys: nil,
            options: []
        )) ?? []
        guard !items.isEmpty else { return }
        deleteURLsPermanently(items, title: String(localized: "清倒废纸篓"), in: targetBrowser)
    }

    private func deleteURLsPermanently(
        _ urls: [URL],
        title: String,
        in targetBrowser: BrowserModel?
    ) {
        guard !urls.isEmpty else { return }
        let browserToRefresh = targetBrowser ?? currentBrowser
        let parents = Set(urls.map { $0.deletingLastPathComponent().standardizedFileURL })
        let manager = transferManager
        let taskID = manager.beginTask(
            kind: .delete,
            title: title,
            totalItems: urls.count,
            currentItemName: urls.first?.lastPathComponent ?? ""
        )

        let work = Task { [weak self] in
            var failures: [String] = []
            for (index, url) in urls.enumerated() {
                if Task.isCancelled { break }
                manager.updateProgress(
                    id: taskID,
                    completedItems: index,
                    currentItemName: url.lastPathComponent
                )
                let result = await Self.runDetachedCancellable {
                    Result { try FileManager.default.removeItem(at: url) }
                }
                if case .failure(let error) = result {
                    failures.append(String(localized: "“\(url.lastPathComponent)”：\(error.localizedDescription)"))
                }
            }

            guard let self else { return }
            if Task.isCancelled {
                manager.finish(id: taskID, state: .cancelled)
            } else if !failures.isEmpty {
                let message = ListFormatter.localizedString(byJoining: failures)
                manager.finish(id: taskID, state: .failed, errorMessage: message)
                self.presentError(String(localized: "以下项目未能彻底删除：\(message)"))
            } else {
                manager.finish(id: taskID, state: .completed)
            }

            for parent in parents {
                browserToRefresh.refreshDirectory(parent)
            }
        }
        manager.attachWorkTask(work, to: taskID)
    }

    // MARK: - Creation

    struct NewFolderWithSelectionPlan: Equatable, Sendable {
        let destinationParent: URL
        let itemsToMove: [URL]
    }

    /// 为「用所选项目新建文件夹」生成纯函数规划：
    /// 1. 过滤本地 file URL、排除根目录 `/` 并按标准化路径去重保序；
    /// 2. 剔除同时被选中祖先目录覆盖的后代项，仅移动顶层项；
    /// 3. 同目录取该父目录；跨目录取最深公共祖先并避免落入任何待移动目录内部。
    nonisolated static func planNewFolderWithSelection(
        targets: [URL],
        anchorURL: URL
    ) -> NewFolderWithSelectionPlan? {
        let uniqueItems = uniqueLocalFileURLs(from: targets).filter { $0.path != "/" }
        guard !uniqueItems.isEmpty else { return nil }

        let topLevelItems = uniqueItems.filter { candidate in
            !uniqueItems.contains { ancestor in
                isStrictDescendantPath(candidate, of: ancestor)
            }
        }
        guard !topLevelItems.isEmpty else { return nil }

        var seenParents = Set<String>()
        var uniqueParents: [URL] = []
        for item in topLevelItems {
            let parent = item.deletingLastPathComponent().standardizedFileURL
            if seenParents.insert(parent.path).inserted {
                uniqueParents.append(parent)
            }
        }

        let candidateParent: URL
        if uniqueParents.count == 1 {
            candidateParent = uniqueParents[0]
        } else {
            var commonComponents = uniqueParents[0].pathComponents
            for parent in uniqueParents.dropFirst() {
                let components = parent.pathComponents
                let limit = min(commonComponents.count, components.count)
                var matchCount = 0
                while matchCount < limit && commonComponents[matchCount] == components[matchCount] {
                    matchCount += 1
                }
                commonComponents = Array(commonComponents.prefix(matchCount))
            }
            if commonComponents.isEmpty {
                candidateParent = URL(fileURLWithPath: "/", isDirectory: true)
            } else {
                candidateParent = URL(
                    fileURLWithPath: NSString.path(withComponents: commonComponents),
                    isDirectory: true
                ).standardizedFileURL
            }
        }

        let fallsInsideItem: (URL) -> Bool = { dir in
            topLevelItems.contains { item in
                guard FileTransferEngine.isPlainDirectory(item) else { return false }
                return isSameOrDescendantPath(dir, of: item)
                    || FileTransferEngine.isSelfOrDescendant(source: item, destinationDirectory: dir)
            }
        }

        let canonicalAnchor = canonicalItemURL(for: anchorURL)
        var destinationParent = candidateParent
        if fallsInsideItem(destinationParent) {
            destinationParent = canonicalAnchor.deletingLastPathComponent()
            while destinationParent.path != "/" && fallsInsideItem(destinationParent) {
                destinationParent = destinationParent.deletingLastPathComponent().standardizedFileURL
            }
        }

        return NewFolderWithSelectionPlan(
            destinationParent: destinationParent,
            itemsToMove: topLevelItems
        )
    }

    func createFolder(in directory: URL, in targetBrowser: BrowserModel? = nil) {
        let destination = Self.uniqueFolderURL(in: directory)
        let browserToRefresh = targetBrowser ?? currentBrowser
        do {
            try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: false)
            browserToRefresh.refreshDirectory(directory, selecting: destination)
            undoHistory.push(String(localized: "新建文件夹")) { [weak self] in
                self?.discard([destination], in: [directory], browser: browserToRefresh)
            }
        } catch {
            presentError(String(localized: "无法新建文件夹：\(error.localizedDescription)"))
        }
    }

    func createFolderWithSelection(
        _ entries: [FileEntry],
        anchorEntry: FileEntry,
        in targetBrowser: BrowserModel? = nil,
        onCreated: ((FileEntry) -> Void)? = nil
    ) {
        guard let plan = Self.planNewFolderWithSelection(
            targets: entries.map(\.url),
            anchorURL: anchorEntry.url
        ) else {
            return
        }

        let destinationParent = plan.destinationParent
        let newFolderURL = Self.uniqueFolderURL(in: destinationParent)
        let browserToRefresh = targetBrowser ?? currentBrowser

        do {
            try FileManager.default.createDirectory(at: newFolderURL, withIntermediateDirectories: false)
        } catch {
            presentError(String(localized: "无法新建文件夹：\(error.localizedDescription)"))
            return
        }

        let itemsToMove = plan.itemsToMove
        let sourceParents = Set(itemsToMove.map { $0.deletingLastPathComponent().standardizedFileURL })

        Task { [weak self] in
            let outcome = await Self.runDetachedCancellable {
                await FileTransferEngine.execute(
                    sources: itemsToMove,
                    into: newFolderURL,
                    mode: .move,
                    autoRenameOnSameSource: false,
                    onProgress: { _ in },
                    resolveConflict: { _ in FileConflictDecision(resolution: .keepBoth, applyToAll: true) }
                )
            }

            guard let self else { return }
            if outcome.movedPairs.isEmpty {
                try? FileManager.default.removeItem(at: newFolderURL)
                if !outcome.failures.isEmpty {
                    let joined = ListFormatter.localizedString(byJoining: outcome.failures)
                    self.presentError(String(localized: "无法用所选项目新建文件夹：\(joined)"))
                }
                return
            }

            let affectedDirs = sourceParents.union([destinationParent])
            if !outcome.movedPairs.isEmpty {
                let movedPairs = outcome.movedPairs
                let undoDirs = Array(affectedDirs)
                self.undoHistory.push(String(localized: "用所选项目新建文件夹")) { [weak self] in
                    self?.undoCreateFolderWithSelection(
                        movedPairs: movedPairs,
                        createdFolder: newFolderURL,
                        affectedDirectories: undoDirs,
                        browser: browserToRefresh
                    )
                }
            }

            self.refreshDirectoriesAndExpandedSubtrees(
                affectedDirs,
                in: browserToRefresh,
                selecting: newFolderURL
            )

            let folderEntry = FileEntry(
                url: newFolderURL,
                name: newFolderURL.lastPathComponent,
                isDirectory: true,
                isPackage: false,
                isHidden: newFolderURL.lastPathComponent.hasPrefix("."),
                fileSize: nil,
                modificationDate: .now,
                contentType: .folder
            )
            onCreated?(folderEntry)

            if !outcome.failures.isEmpty {
                let joined = ListFormatter.localizedString(byJoining: outcome.failures)
                self.presentError(String(localized: "部分项目未能移入新文件夹：\(joined)"))
            }
        }
    }

    /// 新建模板文件：防重名递增、自动选中并回调以触发就地行内重命名，支持 ⌘Z 撤销。
    func createFile(
        template: FileTemplate,
        in directory: URL,
        in targetBrowser: BrowserModel? = nil,
        onCreated: ((FileEntry) -> Void)? = nil
    ) {
        let destination = Self.uniqueFileURL(
            baseName: template.baseName,
            fileExtension: template.fileExtension,
            in: directory
        )
        let browserToRefresh = targetBrowser ?? currentBrowser
        let data = Data(template.defaultContents.utf8)

        guard FileManager.default.createFile(atPath: destination.path, contents: data, attributes: nil) else {
            presentError(String(localized: "无法新建文件“\(destination.lastPathComponent)”。"))
            return
        }

        let entry = FileEntry(
            url: destination,
            name: destination.lastPathComponent,
            isDirectory: false,
            isPackage: false,
            isHidden: destination.lastPathComponent.hasPrefix("."),
            fileSize: Int64(data.count),
            modificationDate: .now,
            contentType: nil
        )
        browserToRefresh.refreshDirectory(directory, selecting: destination)
        undoHistory.push(String(localized: "新建文件")) { [weak self] in
            self?.discard([destination], in: [directory], browser: browserToRefresh)
        }
        onCreated?(entry)
    }

    // MARK: - Archive

    /// 把文件/文件夹压缩为 zip，生成在当前目录并选中新压缩包。
    func compress(_ urls: [URL], in targetBrowser: BrowserModel? = nil) {
        guard let directory = urls.first?.deletingLastPathComponent() else { return }
        let destination = ArchiveCompressor.uniqueDestination(for: urls, in: directory)
        let browserToRefresh = targetBrowser ?? currentBrowser
        let manager = transferManager
        let taskID = manager.beginTask(
            kind: .compress,
            title: String(localized: "压缩“\(destination.lastPathComponent)”"),
            totalItems: urls.count,
            currentItemName: destination.lastPathComponent
        )
        let box = ProcessBox()

        let work = Task { [weak self] in
            let result = await withTaskCancellationHandler {
                await Task.detached(priority: .userInitiated) {
                    Result {
                        try ArchiveCompressor.compress(urls, to: destination) { process in
                            box.set(process)
                        }
                    }
                }.value
            } onCancel: {
                box.terminate()
            }

            guard let self else { return }
            switch result {
            case .success:
                manager.finish(id: taskID, state: .completed)
                browserToRefresh.refreshDirectory(directory, selecting: destination)
                self.undoHistory.push(String(localized: "压缩")) { [weak self] in
                    self?.discard([destination], in: [directory], browser: browserToRefresh)
                }
            case .failure(let error):
                if error is CancellationError || Task.isCancelled {
                    manager.finish(id: taskID, state: .cancelled)
                } else {
                    manager.finish(id: taskID, state: .failed, errorMessage: error.localizedDescription)
                    self.presentError(String(localized: "无法压缩：\(error.localizedDescription)"))
                }
            }
        }
        manager.attachWorkTask(work, to: taskID)
    }

    /// 解压到压缩包所在目录（即当前目录）。
    func extractArchive(_ entry: FileEntry, in targetBrowser: BrowserModel? = nil) {
        guard ArchiveExtractor.canExtract(entry.url) else {
            presentError(ArchiveError.unsupportedFormat(entry.name).localizedDescription)
            return
        }

        let directory = entry.url.deletingLastPathComponent()
        let browserToRefresh = targetBrowser ?? currentBrowser
        let manager = transferManager
        let taskID = manager.beginTask(
            kind: .extract,
            title: String(localized: "解压“\(entry.name)”"),
            totalItems: 1,
            currentItemName: entry.name
        )
        let box = ProcessBox()

        let work = Task { [weak self] in
            let result = await withTaskCancellationHandler {
                await Task.detached(priority: .userInitiated) {
                    Result {
                        try ArchiveExtractor.extract(entry.url, into: directory) { process in
                            box.set(process)
                        }
                    }
                }.value
            } onCancel: {
                box.terminate()
            }

            guard let self else { return }
            switch result {
            case .success:
                manager.finish(id: taskID, state: .completed)
                browserToRefresh.refreshDirectory(directory, selecting: entry.url)
            case .failure(let error):
                if error is CancellationError || Task.isCancelled {
                    manager.finish(id: taskID, state: .cancelled)
                } else {
                    manager.finish(id: taskID, state: .failed, errorMessage: error.localizedDescription)
                    self.presentError(String(localized: "无法解压“\(entry.name)”：\(error.localizedDescription)"))
                }
            }
        }
        manager.attachWorkTask(work, to: taskID)
    }

    // MARK: - Undo helpers

    private func refreshDirectoriesAndExpandedSubtrees(
        _ directories: some Sequence<URL>,
        in browser: BrowserModel,
        selecting: URL? = nil
    ) {
        let uniqueDirs = Set(directories.map(\.standardizedFileURL))
        for dir in uniqueDirs {
            DirectoryLoader.shared.invalidate(dir)
            let selectInDir: URL? = {
                guard let selecting,
                      selecting.deletingLastPathComponent().hasSameFileLocation(as: dir)
                else { return nil }
                return selecting
            }()
            browser.refreshDirectory(dir, selecting: selectInDir)
            if browser.expandedDirectories.contains(where: { $0.standardizedFileURL == dir }) {
                browser.reloadExpandedSubtree(dir)
            }
        }
    }

    private func undoCreateFolderWithSelection(
        movedPairs: [FileTransferEngine.MovedPair],
        createdFolder: URL,
        affectedDirectories: [URL],
        browser: BrowserModel
    ) {
        Task { [weak self] in
            let failures = await Task.detached(priority: .userInitiated) {
                () -> [String] in
                let fm = FileManager.default
                var errors: [String] = []
                for pair in movedPairs.reversed() {
                    let sourceParent = pair.source.deletingLastPathComponent()
                    guard Self.itemExistsWithoutFollowingSymlink(at: sourceParent),
                          Self.itemExistsWithoutFollowingSymlink(at: pair.destination)
                    else {
                        continue
                    }
                    if Self.itemExistsWithoutFollowingSymlink(at: pair.source) {
                        errors.append(String(localized: "“\(pair.source.lastPathComponent)”已被占用"))
                        continue
                    }
                    do {
                        if FileTransferEngine.isSameVolume(pair.destination, sourceParent) {
                            try fm.moveItem(at: pair.destination, to: pair.source)
                        } else {
                            try fm.copyItem(at: pair.destination, to: pair.source)
                            try fm.removeItem(at: pair.destination)
                        }
                    } catch {
                        errors.append(String(localized: "“\(pair.destination.lastPathComponent)”：\(error.localizedDescription)"))
                    }
                }
                if Self.itemExistsWithoutFollowingSymlink(at: createdFolder),
                   let remaining = try? fm.contentsOfDirectory(atPath: createdFolder.path),
                   remaining.isEmpty {
                    try? fm.removeItem(at: createdFolder)
                }
                return errors
            }.value

            guard let self else { return }
            self.refreshDirectoriesAndExpandedSubtrees(affectedDirectories, in: browser)
            if !failures.isEmpty {
                let joined = ListFormatter.localizedString(byJoining: failures)
                self.presentError(String(localized: "无法完全撤销新建文件夹：\(joined)"))
            }
        }
    }

    private func discard(_ urls: [URL], in directories: [URL], browser: BrowserModel) {
        Task {
            await Task.detached(priority: .userInitiated) {
                for url in urls {
                    try? FileManager.default.trashItem(at: url, resultingItemURL: nil)
                }
            }.value
            for directory in directories {
                browser.refreshDirectory(directory)
            }
        }
    }

    private func moveBack(
        from url: URL,
        to original: URL,
        in directory: URL,
        browser: BrowserModel,
        refresh: Bool = true
    ) {
        do {
            try FileManager.default.moveItem(at: url, to: original)
            if refresh {
                browser.refreshDirectory(directory, selecting: original)
            }
        } catch {
            presentError(String(localized: "无法撤销：\(error.localizedDescription)"))
        }
    }

    private func undoMove(
        _ pairs: [FileTransferEngine.MovedPair],
        affectedDirectories: [URL],
        browser: BrowserModel,
        sourceBrowser: BrowserModel? = nil
    ) {
        Task { [weak self] in
            let failures = await Task.detached(priority: .userInitiated) {
                () -> [String] in
                let fm = FileManager.default
                var errors: [String] = []
                for pair in pairs.reversed() {
                    let parent = pair.source.deletingLastPathComponent()
                    do {
                        if !fm.fileExists(atPath: parent.path) {
                            try fm.createDirectory(at: parent, withIntermediateDirectories: true)
                        }
                        if fm.fileExists(atPath: pair.source.path) {
                            errors.append(String(localized: "“\(pair.source.lastPathComponent)”已被占用"))
                            continue
                        }
                        if FileTransferEngine.isSameVolume(pair.destination, parent) {
                            try fm.moveItem(at: pair.destination, to: pair.source)
                        } else {
                            try fm.copyItem(at: pair.destination, to: pair.source)
                            try fm.removeItem(at: pair.destination)
                        }
                    } catch {
                        errors.append(String(localized: "“\(pair.destination.lastPathComponent)”：\(error.localizedDescription)"))
                    }
                }
                return errors
            }.value

            guard let self else { return }
            for directory in affectedDirectories {
                browser.refreshDirectory(directory)
                if let sourceBrowser, sourceBrowser !== browser {
                    sourceBrowser.refreshDirectory(directory)
                }
            }
            if !failures.isEmpty {
                let joined = ListFormatter.localizedString(byJoining: failures)
                self.presentError(String(localized: "无法完全撤销移动：\(joined)"))
            }
        }
    }

    private func restoreTrashedBatch(
        _ pairs: [(original: URL, trashed: URL)],
        browser: BrowserModel
    ) {
        var directories = Set<URL>()
        var failures: [String] = []
        let fm = FileManager.default

        for pair in pairs.reversed() {
            if fm.fileExists(atPath: pair.original.path) {
                failures.append(String(localized: "“\(pair.original.lastPathComponent)”已被占用"))
                continue
            }
            do {
                try fm.moveItem(at: pair.trashed, to: pair.original)
                directories.insert(pair.original.deletingLastPathComponent().standardizedFileURL)
            } catch {
                failures.append(String(localized: "“\(pair.original.lastPathComponent)”：\(error.localizedDescription)"))
            }
        }

        for dir in directories {
            let firstInDir = pairs.first { $0.original.deletingLastPathComponent().hasSameFileLocation(as: dir) }?.original
            browser.refreshDirectory(dir, selecting: firstInDir)
        }
        if !failures.isEmpty {
            let joined = ListFormatter.localizedString(byJoining: failures)
            presentError(String(localized: "无法撤销：\(joined)"))
        }
    }

    // MARK: - Naming & Path helpers

    /// 仅规范化父目录（及其最近存在祖先）的符号链接（统一 `/var`↔`/private/var`、`/tmp`↔`/private/tmp`），
    /// 不跟随叶子项自身的符号链接。
    nonisolated static func canonicalItemURL(for url: URL) -> URL {
        let standardized = url.standardizedFileURL
        guard standardized.path != "/" else { return standardized }

        var probe = standardized.deletingLastPathComponent()
        var suffixComponents: [String] = [standardized.lastPathComponent]
        while probe.path != "/" && !itemExistsWithoutFollowingSymlink(at: probe) {
            suffixComponents.append(probe.lastPathComponent)
            probe = probe.deletingLastPathComponent()
        }

        var resolved = probe.resolvingSymlinksInPath().standardizedFileURL
        for component in suffixComponents.reversed() {
            resolved = resolved.appendingPathComponent(component)
        }
        return resolved.standardizedFileURL
    }

    /// 使用 lstat 语义判断路径本身是否存在，避免悬空符号链接被误判为不存在。
    nonisolated static func itemExistsWithoutFollowingSymlink(at url: URL) -> Bool {
        (try? FileManager.default.attributesOfItem(atPath: url.path)) != nil
    }

    nonisolated private static func uniqueLocalFileURLs(from urls: [URL]) -> [URL] {
        var seen = Set<String>()
        var result: [URL] = []
        for url in urls where url.isFileURL {
            let canonical = canonicalItemURL(for: url)
            guard seen.insert(canonical.path).inserted else { continue }
            result.append(canonical)
        }
        return result
    }

    nonisolated private static func isStrictDescendantPath(_ candidate: URL, of ancestor: URL) -> Bool {
        let ancestorPath = ancestor.standardizedFileURL.path
        let candidatePath = candidate.standardizedFileURL.path
        guard candidatePath != ancestorPath else { return false }
        let prefix = ancestorPath.hasSuffix("/") ? ancestorPath : ancestorPath + "/"
        return candidatePath.hasPrefix(prefix)
    }

    nonisolated private static func isSameOrDescendantPath(_ candidate: URL, of ancestor: URL) -> Bool {
        candidate.standardizedFileURL.path == ancestor.standardizedFileURL.path
            || isStrictDescendantPath(candidate, of: ancestor)
    }

    nonisolated static func uniqueCopyURL(for url: URL) -> URL {
        FileImport.uniqueCopyURL(for: url)
    }

    static func uniqueFolderURL(in directory: URL) -> URL {
        let base = String(localized: "未命名文件夹")
        var index = 1
        var result = directory.appendingPathComponent(base)
        while FileManager.default.fileExists(atPath: result.path) {
            index += 1
            result = directory.appendingPathComponent("\(base) \(index)")
        }
        return result
    }

    nonisolated static func uniqueFileURL(baseName: String, fileExtension: String, in directory: URL) -> URL {
        let fm = FileManager.default
        var index = 1
        func candidate(_ idx: Int) -> URL {
            let stem = idx <= 1 ? baseName : "\(baseName) \(idx)"
            let name = fileExtension.isEmpty ? stem : "\(stem).\(fileExtension)"
            return directory.appendingPathComponent(name)
        }
        var result = candidate(index)
        while fm.fileExists(atPath: result.path) {
            index += 1
            result = candidate(index)
        }
        return result
    }
}
