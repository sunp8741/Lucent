import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct BrowserColumnView: View {
    @Environment(AppState.self) private var app

    let column: BrowserModel.Column
    var width: CGFloat? = 258
    var browser: BrowserModel? = nil
    var tab: TabItem? = nil
    var pane: TabItem.Pane? = nil
    @FocusState.Binding var focusedColumnID: UUID?
    let onFocusMove: (MoveDirection) -> Void

    private var effectiveBrowser: BrowserModel {
        browser ?? app.browser
    }

    private var settings: AppSettings { app.settings }

    private var isFocused: Bool { focusedColumnID == column.id }

    private var visibleEntries: [FileEntry] {
        if settings.showHiddenFiles {
            return column.entries
        }
        return column.entries.filter { !$0.isHidden }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            content
        }
        .frame(width: width)
        .frame(maxWidth: width == nil ? .infinity : nil, maxHeight: .infinity)
        .background(isFocused ? Color.accentColor.opacity(0.035) : Color.clear)
        .simultaneousGesture(
            TapGesture().onEnded {
                if let tab, let pane, tab.isDualPane {
                    tab.activePane = pane
                }
            }
        )
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: 6) {
            Image(nsImage: IconProvider.icon(for: column.url))
                .resizable()
                .interpolation(.high)
                .frame(width: 16, height: 16)

            Text(FileManager.default.displayName(atPath: column.url.path))
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
                .truncationMode(.middle)

            Spacer(minLength: 4)

            if column.isLoading && !column.entries.isEmpty {
                ProgressView()
                    .controlSize(.mini)
            }

            Menu {
                backgroundMenu
            } label: {
                Image(systemName: "ellipsis.circle")
                    .foregroundStyle(.secondary)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("文件夹操作")
        }
        .padding(.horizontal, 10)
        .frame(height: 34)
        .background(.thinMaterial)
    }

    // MARK: - Content

    @ViewBuilder
    private var content: some View {
        if column.isLoading && column.entries.isEmpty {
            VStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                Text("正在读取…")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let message = column.errorMessage {
            VStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle")
                    .foregroundStyle(.secondary)
                Text("无法读取文件夹")
                    .font(.callout)
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                Button("重试") {
                    effectiveBrowser.refreshDirectory(column.url)
                }
                .buttonStyle(.link)
            }
            .padding(16)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contextMenu { backgroundMenu }
        } else if visibleEntries.isEmpty {
            VStack(spacing: 10) {
                Image(systemName: "folder")
                    .font(.system(size: 26))
                    .foregroundStyle(.tertiary)
                Text("文件夹为空")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Button("新建文件夹") {
                    app.actions.createFolder(in: column.url, in: effectiveBrowser)
                }
                .buttonStyle(.link)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contextMenu { backgroundMenu }
        } else {
            fileList
        }
    }

    private static let dropContentTypes: [UTType] = [
        .fileURL,
        UTType(importedAs: FileDragItem.multiFileType)
    ]

    private var fileList: some View {
        List(selection: selectionBinding) {
            ForEach(visibleEntries) { entry in
                FileRowView(
                    entry: entry,
                    iconSize: settings.iconSize,
                    showsExtension: settings.showFileExtensions
                )
                .tag(entry.url)
                .listRowInsets(EdgeInsets(top: 1, leading: 6, bottom: 1, trailing: 8))
                .listRowSeparator(.hidden)
                .contextMenu { contextMenu(for: entry) }
                .onDrag {
                    FileDragItem.provider(for: draggedURLs(for: entry))
                }
                .onDrop(of: Self.dropContentTypes, isTargeted: nil) { providers in
                    guard entry.isBrowsableDirectory else { return false }
                    return acceptDrop(providers, into: entry.url)
                }
                .simultaneousGesture(
                    TapGesture(count: 2).onEnded {
                        app.actions.open(entry, in: effectiveBrowser)
                    }
                )
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .contextMenu { backgroundMenu }
        .onDrop(of: Self.dropContentTypes, isTargeted: nil) { providers in
            acceptDrop(providers, into: column.url)
        }
        .focused($focusedColumnID, equals: column.id)
        .onKeyPress(.space) {
            guard let selection = effectiveBrowser.activeSelection else { return .ignored }
            app.actions.preview(selection)
            return .handled
        }
        .onKeyPress(.return) {
            guard let selection = effectiveBrowser.activeSelection else { return .ignored }
            app.actions.open(selection, in: effectiveBrowser)
            return .handled
        }
        .onKeyPress(.leftArrow) {
            onFocusMove(.left)
            return .handled
        }
        .onKeyPress(.rightArrow) {
            onFocusMove(.right)
            return .handled
        }
    }

    // MARK: - Dragging

    /// 拖拽已选中的行时带上整列选择，否则只拖拽被拖的那一行。
    private func draggedURLs(for entry: FileEntry) -> [URL] {
        let selected = effectiveBrowser.columns
            .first(where: { $0.id == column.id })?
            .selection ?? []
        guard selected.contains(entry.url) else { return [entry.url] }
        return column.entries.map(\.url).filter { selected.contains($0) }
    }

    /// 接收从访达或其他应用、以及左右两栏拖入的文件，复制到目标目录。
    private func acceptDrop(_ providers: [NSItemProvider], into directory: URL) -> Bool {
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
            guard !urls.isEmpty else { return }
            app.actions.copyFiles(urls, into: directory, in: effectiveBrowser, allowSameDirectory: true)
        }
        return true
    }

    private var selectionBinding: Binding<Set<URL>> {
        Binding(
            get: {
                effectiveBrowser.columns.first(where: { $0.id == column.id })?.selection ?? []
            },
            set: { newValue in
                if let tab, let pane, tab.isDualPane {
                    tab.activePane = pane
                }
                effectiveBrowser.updateSelection(newValue, in: column.id)
                if !newValue.isEmpty {
                    focusedColumnID = column.id
                }
            }
        )
    }

    // MARK: - Menus

    @ViewBuilder
    private func contextMenu(for entry: FileEntry) -> some View {
        if let tab, tab.isDualPane, let pane {
            if pane == .left {
                Button("复制到右栏") {
                    copySelectionToOtherPane(for: entry, from: .left)
                }
            } else {
                Button("复制到左栏") {
                    copySelectionToOtherPane(for: entry, from: .right)
                }
            }
            Divider()
        }

        let items = settings.contextMenuItems.filter(\.isEnabled).filter { item in
            switch item.id {
            case .openWithCommand:
                return entry.isBrowsableDirectory && settings.openCommands.contains(where: \.isRunnable)
            case .addToFavorites:
                return entry.isBrowsableDirectory
            case .unzip:
                return ArchiveExtractor.canExtract(entry.url)
            default:
                return true
            }
        }

        ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
            if item.id == .moveToTrash && index > 0 && index == items.count - 1 {
                Divider()
            }
            menuItem(item.id, entry: entry)
        }
    }

    @ViewBuilder
    private func menuItem(_ item: ContextMenuItemID, entry: FileEntry) -> some View {
        switch item {
        case .open:
            Button("打开") { app.actions.open(entry) }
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
                Button("其他…") { chooseApplication(for: entry) }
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
            Button("显示简介") { app.actions.showInfo(entry) }
        case .rename:
            Button("重新命名") { app.beginRenaming(entry, in: effectiveBrowser) }
        case .duplicate:
            Button("复制副本") { app.actions.duplicate(entry, in: effectiveBrowser) }
        case .copyPath:
            Button("拷贝路径") { app.actions.copyPath(entry) }
        case .showInTerminal:
            Button("在终端中打开") { app.actions.openInTerminal(entry) }
        case .unzip:
            Button("解压缩") { app.actions.extractArchive(entry, in: effectiveBrowser) }
        case .moveToTrash:
            Button("移到废纸篓", role: .destructive) { app.actions.moveToTrash(entry, in: effectiveBrowser) }
        }
    }

    private func copySelectionToOtherPane(for entry: FileEntry, from currentPane: TabItem.Pane) {
        guard let tab else { return }
        let targetBrowser = currentPane == .left ? tab.rightBrowser : tab.leftBrowser
        guard let destinationDirectory = targetBrowser.activeDirectory ?? targetBrowser.rootURL else { return }

        let urls = draggedURLs(for: entry)
        app.actions.copyFiles(urls, into: destinationDirectory, in: targetBrowser, allowSameDirectory: true)
    }

    @ViewBuilder
    private var backgroundMenu: some View {
        Button("新建文件夹") { app.actions.createFolder(in: column.url, in: effectiveBrowser) }
        Button("刷新") { effectiveBrowser.refreshDirectory(column.url) }
        Divider()
        Button("在终端中打开") { app.actions.openInTerminal(directory: column.url) }
        Divider()
        Button(settings.showHiddenFiles ? "隐藏隐藏文件" : "显示隐藏文件") {
            settings.showHiddenFiles.toggle()
        }
    }

    private func chooseApplication(for entry: FileEntry) {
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
