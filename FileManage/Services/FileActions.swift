import AppKit
import Foundation

enum FileActionError: LocalizedError {
    case emptyName
    case invalidName
    case alreadyExists

    var errorDescription: String? {
        switch self {
        case .emptyName: "名称不能为空。"
        case .invalidName: "名称不能包含“/”。"
        case .alreadyExists: "该名称已存在。"
        }
    }
}

/// 所有文件操作集中在这里，右键菜单、主菜单和快捷操作条共用同一套实现。
@MainActor
final class FileActions {

    private let browserProvider: () -> BrowserModel
    private let previewManager: PreviewManager
    private let undoHistory: UndoHistory

    /// 持有运行中的命令进程，进程结束后自动释放。
    private var runningCommands: [Process] = []

    var presentError: (String) -> Void = { _ in }

    init(
        browserProvider: @escaping () -> BrowserModel,
        preview: PreviewManager,
        undoHistory: UndoHistory? = nil
    ) {
        self.browserProvider = browserProvider
        self.previewManager = preview
        self.undoHistory = undoHistory ?? UndoHistory()
    }

    convenience init(browser: BrowserModel, preview: PreviewManager) {
        self.init(browserProvider: { browser }, preview: preview)
    }

    private var currentBrowser: BrowserModel {
        browserProvider()
    }

    // MARK: - Open / preview

    func open(_ entry: FileEntry, in targetBrowser: BrowserModel? = nil) {
        if entry.isBrowsableDirectory {
            (targetBrowser ?? currentBrowser).navigate(to: entry.url)
        } else {
            NSWorkspace.shared.open(entry.url)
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
                self?.presentError("无法打开“\(entry.name)”：\(error.localizedDescription)")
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
            presentError("无法创建命令输出文件。")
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
            presentError("无法执行命令“\(trimmed)”：\(error.localizedDescription)")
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

    func revealInFinder(_ entry: FileEntry) {
        FinderReveal.reveal(entry.url)
    }

    func copyPath(_ entry: FileEntry) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(entry.url.path, forType: .string)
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
            let message = errorInfo[NSAppleScript.errorMessage] as? String ?? "无法通过访达显示简介。"
            DispatchQueue.main.async {
                self?.presentError(message)
            }
        }
    }

    func openInTerminal(_ entry: FileEntry) {
        openInTerminal(directory: entry.isDirectory ? entry.url : entry.url.deletingLastPathComponent())
    }

    func openInTerminal(directory: URL) {
        guard let terminal = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal") else {
            presentError("未找到“终端”应用。")
            return
        }
        NSWorkspace.shared.open(
            [directory],
            withApplicationAt: terminal,
            configuration: NSWorkspace.OpenConfiguration()
        ) { [weak self] _, error in
            guard let error else { return }
            Task { @MainActor in
                self?.presentError("无法打开终端：\(error.localizedDescription)")
            }
        }
    }

    // MARK: - Mutations

    func rename(_ entry: FileEntry, to newName: String, in targetBrowser: BrowserModel? = nil) throws {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw FileActionError.emptyName }
        guard !trimmed.contains("/") else { throw FileActionError.invalidName }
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
        undoHistory.push("重新命名") { [weak self] in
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

        undoHistory.push("批量重新命名") { [weak self] in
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
        let destination = Self.uniqueCopyURL(for: entry.url)
        let browserToRefresh = targetBrowser ?? currentBrowser

        Task { [weak self] in
            let result = await Task.detached(priority: .userInitiated) {
                Result { try FileManager.default.copyItem(at: entry.url, to: destination) }
            }.value

            guard let self else { return }
            switch result {
            case .success:
                let directory = entry.url.deletingLastPathComponent()
                browserToRefresh.refreshDirectory(directory, selecting: destination)
                self.undoHistory.push("复制副本") { [weak self] in
                    self?.discard([destination], in: directory, browser: browserToRefresh)
                }
            case .failure(let error):
                self.presentError("无法复制“\(entry.name)”：\(error.localizedDescription)")
            }
        }
    }

    /// 把从外部拖入或跨栏复制的文件复制到目标目录；同名时自动加“副本”后缀。
    func copyFiles(
        _ urls: [URL],
        into directory: URL,
        in targetBrowser: BrowserModel? = nil,
        allowSameDirectory: Bool = false
    ) {
        let destinationDirectory = directory.standardizedFileURL
        let browserToRefresh = targetBrowser ?? currentBrowser

        Task { [weak self] in
            let result = await Task.detached(priority: .userInitiated) {
                FileImport.copyDetailed(urls, into: destinationDirectory, allowSameDirectory: allowSameDirectory)
            }.value

            guard let self else { return }
            browserToRefresh.refreshDirectory(destinationDirectory)
            self.recordCopyUndo("拷贝", result.created, in: destinationDirectory, browser: browserToRefresh)
            if !result.failures.isEmpty {
                self.presentError("以下项目无法复制：\(result.failures.map { "“\($0)”" }.joined(separator: "、"))")
            }
        }
    }

    // MARK: - Clipboard

    /// ⌘C：把选中的文件写入系统剪贴板。
    func copyItems(_ urls: [URL]) {
        FileClipboard.write(urls)
    }

    /// ⌘V：把剪贴板中的文件复制到指定目录。
    func paste(into directory: URL, in targetBrowser: BrowserModel? = nil) {
        let urls = FileClipboard.readFileURLs()
        guard !urls.isEmpty else { return }
        pasteCopiedItems(urls, into: directory, in: targetBrowser)
    }

    func pasteCopiedItems(
        _ urls: [URL],
        into directory: URL,
        in targetBrowser: BrowserModel? = nil
    ) {
        guard !urls.isEmpty else { return }
        let destinationDirectory = directory.standardizedFileURL
        let browserToRefresh = targetBrowser ?? currentBrowser

        Task { [weak self] in
            let result = await Task.detached(priority: .userInitiated) {
                FileImport.copyDetailed(urls, into: destinationDirectory, allowSameDirectory: true)
            }.value

            guard let self else { return }
            browserToRefresh.refreshDirectory(destinationDirectory)
            self.recordCopyUndo("粘贴", result.created, in: destinationDirectory, browser: browserToRefresh)
            if !result.failures.isEmpty {
                self.presentError("以下项目无法粘贴：\(result.failures.map { "“\($0)”" }.joined(separator: "、"))")
            }
        }
    }

    func undoLastAction() {
        undoHistory.undo()
    }

    private func recordCopyUndo(
        _ title: String,
        _ created: [URL],
        in directory: URL,
        browser: BrowserModel
    ) {
        guard !created.isEmpty else { return }
        undoHistory.push(title) { [weak self] in
            self?.discard(created, in: directory, browser: browser)
        }
    }

    func moveToTrash(_ entry: FileEntry, in targetBrowser: BrowserModel? = nil) {
        let parent = entry.url.deletingLastPathComponent()
        let browserToRefresh = targetBrowser ?? currentBrowser

        Task { [weak self] in
            let result = await Task.detached(priority: .userInitiated) {
                () -> Result<URL?, Error> in
                var trashedURL: NSURL?
                do {
                    try FileManager.default.trashItem(at: entry.url, resultingItemURL: &trashedURL)
                    return .success(trashedURL as URL?)
                } catch {
                    return .failure(error)
                }
            }.value

            guard let self else { return }
            switch result {
            case .success(let trashedURL):
                browserToRefresh.refreshDirectory(parent)
                if let trashedURL {
                    let original = entry.url
                    self.undoHistory.push("移到废纸篓") { [weak self] in
                        self?.restoreTrashed(trashedURL, to: original, browser: browserToRefresh)
                    }
                }
            case .failure(let error):
                self.presentError("无法移到废纸篓：\(error.localizedDescription)")
            }
        }
    }

    func createFolder(in directory: URL, in targetBrowser: BrowserModel? = nil) {
        let destination = Self.uniqueFolderURL(in: directory)
        let browserToRefresh = targetBrowser ?? currentBrowser
        do {
            try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: false)
            browserToRefresh.refreshDirectory(directory, selecting: destination)
            undoHistory.push("新建文件夹") { [weak self] in
                self?.discard([destination], in: directory, browser: browserToRefresh)
            }
        } catch {
            presentError("无法新建文件夹：\(error.localizedDescription)")
        }
    }

    // MARK: - Archive

    /// 把文件/文件夹压缩为 zip，生成在当前目录并选中新压缩包。
    func compress(_ urls: [URL], in targetBrowser: BrowserModel? = nil) {
        guard let directory = urls.first?.deletingLastPathComponent() else { return }
        let destination = ArchiveCompressor.uniqueDestination(for: urls, in: directory)
        let browserToRefresh = targetBrowser ?? currentBrowser

        Task { [weak self] in
            let result = await Task.detached(priority: .userInitiated) {
                Result { try ArchiveCompressor.compress(urls, to: destination) }
            }.value

            guard let self else { return }
            switch result {
            case .success:
                browserToRefresh.refreshDirectory(directory, selecting: destination)
                self.undoHistory.push("压缩") { [weak self] in
                    self?.discard([destination], in: directory, browser: browserToRefresh)
                }
            case .failure(let error):
                self.presentError("无法压缩：\(error.localizedDescription)")
            }
        }
    }

    /// 解压到压缩包所在目录（即当前目录）。
    func extractArchive(_ entry: FileEntry, in targetBrowser: BrowserModel? = nil) {
        guard ArchiveExtractor.canExtract(entry.url) else {
            presentError(ArchiveError.unsupportedFormat(entry.name).localizedDescription)
            return
        }

        let directory = entry.url.deletingLastPathComponent()
        let browserToRefresh = targetBrowser ?? currentBrowser

        Task { [weak self] in
            let result = await Task.detached(priority: .userInitiated) {
                Result { try ArchiveExtractor.extract(entry.url, into: directory) }
            }.value

            guard let self else { return }
            switch result {
            case .success:
                browserToRefresh.refreshDirectory(directory, selecting: entry.url)
            case .failure(let error):
                self.presentError("无法解压“\(entry.name)”：\(error.localizedDescription)")
            }
        }
    }

    // MARK: - Undo helpers

    private func discard(_ urls: [URL], in directory: URL, browser: BrowserModel) {
        Task {
            await Task.detached(priority: .userInitiated) {
                for url in urls {
                    try? FileManager.default.trashItem(at: url, resultingItemURL: nil)
                }
            }.value
            browser.refreshDirectory(directory)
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
            presentError("无法撤销：\(error.localizedDescription)")
        }
    }

    private func restoreTrashed(_ trashed: URL, to original: URL, browser: BrowserModel) {
        do {
            if FileManager.default.fileExists(atPath: original.path) {
                presentError("无法撤销：“\(original.lastPathComponent)”已被其他文件占用。")
                return
            }
            try FileManager.default.moveItem(at: trashed, to: original)
            browser.refreshDirectory(original.deletingLastPathComponent(), selecting: original)
        } catch {
            presentError("无法撤销：\(error.localizedDescription)")
        }
    }

    // MARK: - Naming helpers

    private nonisolated static func uniqueCopyURL(for url: URL) -> URL {
        FileImport.uniqueCopyURL(for: url)
    }

    private static func uniqueFolderURL(in directory: URL) -> URL {
        let base = "未命名文件夹"
        var index = 1
        var result = directory.appendingPathComponent(base)
        while FileManager.default.fileExists(atPath: result.path) {
            index += 1
            result = directory.appendingPathComponent("\(base) \(index)")
        }
        return result
    }
}
