import AppKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: - 右键菜单

/// 文件项的右键菜单。四种视图共用，保证行为一致。
struct FileContextMenu: View {
    @Environment(AppState.self) private var app

    let entry: FileEntry
    let browser: BrowserModel
    var tab: TabItem? = nil
    var pane: TabItem.Pane? = nil
    var column: BrowserModel.Column? = nil

    private var targets: [FileEntry] {
        browser.targetEntries(for: entry, in: column ?? browser.activeColumn)
    }

    var body: some View {
        if let tab, tab.isDualPane, let pane {
            let targetLabel = pane == .left ? "右栏" : "左栏"
            Button("复制到\(targetLabel)") {
                transferSelectionToOtherPane(from: pane, move: false)
            }
            Button("移动到\(targetLabel)") {
                transferSelectionToOtherPane(from: pane, move: true)
            }
            Divider()
        }

        let resolvedTargets = targets
        let settings = app.settings
        let items = settings.contextMenuItems.filter(\.isEnabled).filter { item in
            switch item.id {
            case .openWithCommand:
                return entry.isBrowsableDirectory && settings.openCommands.contains(where: \.isRunnable)
            case .addToFavorites:
                return entry.isBrowsableDirectory
            case .unzip:
                return resolvedTargets.count == 1 && ArchiveExtractor.canExtract(entry.url)
            case .rename:
                return true
            default:
                return true
            }
        }

        let firstDestructiveIndex = items.firstIndex {
            $0.id == .moveToTrash || $0.id == .deleteImmediately
        }
        ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
            if index > 0 && index == firstDestructiveIndex {
                Divider()
            }
            menuItem(item.id, targets: resolvedTargets)
        }
    }

    @ViewBuilder
    private func menuItem(_ item: ContextMenuItemID, targets resolvedTargets: [FileEntry]) -> some View {
        let settings = app.settings
        switch item {
        case .open:
            Button("打开") { app.actions.open(resolvedTargets, in: browser) }
        case .openWith:
            Menu("打开方式") {
                let applications = app.actions.applications(for: entry)
                ForEach(Array(applications.prefix(12)), id: \.self) { application in
                    Button(application.deletingPathExtension().lastPathComponent) {
                        app.actions.open(entry, with: application)
                    }
                }
                if applications.isEmpty {
                    Text("没有可用的应用")
                }
                Divider()
                Button("其他…") { chooseApplication() }
            }
        case .openWithCommand:
            Menu("用命令打开") {
                ForEach(settings.openCommands.filter(\.isRunnable)) { command in
                    Button(command.name.isEmpty ? command.command : command.name) {
                        app.actions.runOpenCommand(command.command, in: entry.url)
                    }
                }
            }
        case .addToFavorites:
            if settings.isFavorite(entry.url) {
                Button("从收藏中移除") { settings.removeFavorite(entry.url) }
            } else {
                Button("添加到收藏") { settings.addFavorite(entry.url) }
            }
        case .quickLook:
            Button("快速查看") { app.actions.preview(entry) }
        case .revealInFinder:
            Button("在访达中显示") { app.actions.revealInFinder(entry) }
        case .getInfo:
            Button("显示简介") { app.openInspector(for: entry, in: browser) }
        case .rename:
            Button("重新命名") { app.beginRenaming(entry, in: browser) }
        case .duplicate:
            Button("复制副本") { app.actions.duplicate(resolvedTargets, in: browser) }
        case .copyPath:
            Button(resolvedTargets.count > 1 ? "拷贝路径（\(resolvedTargets.count) 项）" : "拷贝路径") {
                app.actions.copyPaths(resolvedTargets)
            }
        case .showInTerminal:
            Button("在终端中打开") { app.actions.openInTerminal(entry) }
        case .compress:
            Button("压缩") {
                app.actions.compress(resolvedTargets.map(\.url), in: browser)
            }
        case .unzip:
            Button("浏览压缩包内容…") { app.browsingArchiveEntry = entry }
            Button("解压缩") { app.actions.extractArchive(entry, in: browser) }
        case .moveToTrash:
            Button(resolvedTargets.count > 1 ? "移到废纸篓（\(resolvedTargets.count) 项）" : "移到废纸篓", role: .destructive) {
                app.actions.moveToTrash(resolvedTargets, in: browser)
            }
        case .deleteImmediately:
            Button(resolvedTargets.count > 1 ? "立即删除（\(resolvedTargets.count) 项）…" : "立即删除…", role: .destructive) {
                app.requestPermanentDelete(resolvedTargets, in: browser)
            }
        }
    }

    private func transferSelectionToOtherPane(from currentPane: TabItem.Pane, move: Bool) {
        guard let tab else { return }
        let targetBrowser = currentPane == .left ? tab.rightBrowser : tab.leftBrowser
        guard let destinationDirectory = targetBrowser.activeDirectory ?? targetBrowser.rootURL else { return }

        let urls = targets.map(\.url)
        if move {
            app.actions.moveFiles(urls, into: destinationDirectory, in: targetBrowser, sourceBrowser: browser)
        } else {
            app.actions.copyFiles(urls, into: destinationDirectory, in: targetBrowser, allowSameDirectory: true)
        }
    }

    private func chooseApplication() {
        let panel = NSOpenPanel()
        panel.title = "选择用于打开“\(entry.name)”的应用"
        panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
        panel.allowedContentTypes = [.application]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.canChooseFiles = true

        guard panel.runModal() == .OK, let application = panel.url else { return }
        app.actions.open(entry, with: application)
    }
}

/// 空白区域右键菜单：各浏览视图共用，包含新建文件、新建文件夹、粘贴/移动到此处。
struct DirectoryBackgroundMenu: View {
    @Environment(AppState.self) private var app

    let directory: URL
    let browser: BrowserModel
    let onRefresh: () -> Void

    var body: some View {
        Button("新建文件夹") {
            app.actions.createFolder(in: directory, in: browser)
        }

        Menu("新建文件") {
            ForEach(FileTemplate.allCases) { template in
                Button(template.title) {
                    app.createFile(template: template, in: directory, targetBrowser: browser)
                }
            }
        }

        if app.clipboard.hasCopiedFiles {
            Divider()
            Button("粘贴") {
                app.paste(into: directory, targetBrowser: browser)
            }
            Button("将项目移动到此处") {
                app.actions.moveClipboardItems(into: directory, in: browser)
            }
        } else if app.clipboard.canPasteAsFile {
            Divider()
            Button("将剪贴板内容粘贴为文件") {
                app.pasteClipboardAsFile(in: directory, targetBrowser: browser)
            }
        }

        Divider()

        Button("刷新", action: onRefresh)
        Button("在终端中打开") { app.actions.openInTerminal(directory: directory) }

        Divider()

        Button(app.settings.showHiddenFiles ? "隐藏隐藏文件" : "显示隐藏文件") {
            app.settings.showHiddenFiles.toggle()
        }
    }
}

// MARK: - 拖拽与放置

/// 从拖入的 NSItemProvider 列表中提取本地文件 URL。
func extractDroppedFileURLs(from providers: [NSItemProvider], completion: @escaping @MainActor ([URL]) -> Void) -> Bool {
    guard !providers.isEmpty else { return false }

    let group = DispatchGroup()
    let lock = NSLock()
    var urls: [URL] = []

    for provider in providers {
        group.enter()
        if provider.hasItemConformingToTypeIdentifier(FileDragItem.multiFileType) {
            provider.loadDataRepresentation(forTypeIdentifier: FileDragItem.multiFileType) { data, _ in
                if let data,
                   let paths = try? PropertyListSerialization.propertyList(
                       from: data,
                       options: [],
                       format: nil
                   ) as? [String] {
                    lock.lock()
                    urls.append(contentsOf: paths.map { URL(fileURLWithPath: $0) })
                    lock.unlock()
                }
                group.leave()
            }
        } else {
            _ = provider.loadObject(ofClass: NSURL.self) { object, _ in
                if let url = object as? URL, url.isFileURL {
                    lock.lock()
                    urls.append(url)
                    lock.unlock()
                }
                group.leave()
            }
        }
    }

    group.notify(queue: .main) {
        lock.lock()
        let collected = urls
        lock.unlock()
        MainActor.assumeIsolated {
            completion(collected)
        }
    }
    return true
}

/// 接收从访达、其他应用以及应用内拖入的文件：
/// 同卷默认移动（Option 改为复制）；跨卷默认复制（Command 改为移动）。
@MainActor
func acceptDrop(
    _ providers: [NSItemProvider],
    into directory: URL,
    app: AppState,
    browser: BrowserModel
) -> Bool {
    let flags = NSEvent.modifierFlags
    let optionPressed = flags.contains(.option)
    let commandPressed = flags.contains(.command)

    return extractDroppedFileURLs(from: providers) { urls in
        guard !urls.isEmpty else { return }
        let mode = FileTransferEngine.resolveDropMode(
            sources: urls,
            destinationDirectory: directory,
            optionPressed: optionPressed,
            commandPressed: commandPressed
        )
        switch mode {
        case .move:
            // 同目录移动在 FileTransferEngine 中自动跳过；循环嵌套在引擎中拦截并给出提示。
            app.actions.moveFiles(urls, into: directory, in: browser)
        case .copy:
            app.actions.copyFiles(urls, into: directory, in: browser, allowSameDirectory: true)
        }
    }
}

// MARK: - 双击

struct FileItemInteractionModifier: ViewModifier {
    @Environment(AppState.self) private var app

    let entry: FileEntry
    let browser: BrowserModel
    let column: BrowserModel.Column?
    let acceptsDrop: Bool
    let isRenaming: Bool
    let onActivate: () -> Void

    func body(content: Content) -> some View {
        content
            .onDrag {
                guard !isRenaming else { return NSItemProvider() }
                return FileDragItem.provider(for: browser.draggedURLs(for: entry, in: column))
            }
            .onDrop(of: Self.dropTypes, isTargeted: nil) { providers in
                guard !isRenaming, acceptsDrop, entry.isBrowsableDirectory else { return false }
                return acceptDrop(providers, into: entry.url, app: app, browser: browser)
            }
            .simultaneousGesture(
                TapGesture(count: 2).onEnded {
                    guard !isRenaming else { return }
                    onActivate()
                }
            )
    }

    static let dropTypes: [UTType] = [
        .fileURL,
        UTType(importedAs: FileDragItem.multiFileType)
    ]
}

extension View {
    func fileItemInteraction(
        entry: FileEntry,
        browser: BrowserModel,
        column: BrowserModel.Column?,
        acceptsDrop: Bool = true,
        isRenaming: Bool = false,
        onActivate: @escaping () -> Void
    ) -> some View {
        modifier(FileItemInteractionModifier(
            entry: entry,
            browser: browser,
            column: column,
            acceptsDrop: acceptsDrop,
            isRenaming: isRenaming,
            onActivate: onActivate
        ))
    }
}
