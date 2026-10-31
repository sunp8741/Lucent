import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct BrowserColumnView: View {
    @Environment(AppState.self) private var app

    let column: BrowserModel.Column
    let width: CGFloat
    @FocusState.Binding var focusedColumnID: UUID?
    let onFocusMove: (MoveDirection) -> Void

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
        .background(isFocused ? Color.accentColor.opacity(0.035) : Color.clear)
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
                    app.browser.refreshDirectory(column.url)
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
                    app.actions.createFolder(in: column.url)
                }
                .buttonStyle(.link)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contextMenu { backgroundMenu }
        } else {
            fileList
        }
    }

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
                .simultaneousGesture(
                    TapGesture(count: 2).onEnded {
                        app.actions.open(entry)
                    }
                )
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .contextMenu { backgroundMenu }
        .focused($focusedColumnID, equals: column.id)
        .onKeyPress(.space) {
            guard let selection = app.browser.activeSelection else { return .ignored }
            app.actions.preview(selection)
            return .handled
        }
        .onKeyPress(.return) {
            guard let selection = app.browser.activeSelection else { return .ignored }
            app.actions.open(selection)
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

    private var selectionBinding: Binding<URL?> {
        Binding(
            get: {
                app.browser.columns.first(where: { $0.id == column.id })?.selection
            },
            set: { newValue in
                app.browser.updateSelection(newValue, in: column.id)
                if newValue != nil {
                    focusedColumnID = column.id
                }
            }
        )
    }

    // MARK: - Menus

    @ViewBuilder
    private func contextMenu(for entry: FileEntry) -> some View {
        let items = settings.contextMenuItems.filter(\.isEnabled).filter { item in
            switch item.id {
            case .openWithCommand:
                return entry.isBrowsableDirectory && settings.openCommands.contains(where: \.isRunnable)
            case .addToFavorites:
                return entry.isBrowsableDirectory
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
            Button("重新命名") { app.beginRenaming(entry, in: app.browser) }
        case .duplicate:
            Button("复制副本") { app.actions.duplicate(entry, in: app.browser) }
        case .copyPath:
            Button("拷贝路径") { app.actions.copyPath(entry) }
        case .showInTerminal:
            Button("在终端中打开") { app.actions.openInTerminal(entry) }
        case .moveToTrash:
            Button("移到废纸篓", role: .destructive) { app.actions.moveToTrash(entry, in: app.browser) }
        }
    }

    @ViewBuilder
    private var backgroundMenu: some View {
        Button("新建文件夹") { app.actions.createFolder(in: column.url, in: app.browser) }
        Button("刷新") { app.browser.refreshDirectory(column.url) }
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
