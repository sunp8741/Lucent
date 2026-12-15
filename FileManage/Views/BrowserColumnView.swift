import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct BrowserColumnView: View {
    @Environment(AppState.self) private var app
    @Environment(\.appearsActive) private var appearsActive

    let column: BrowserModel.Column
    var width: CGFloat? = 258
    var browser: BrowserModel? = nil
    var tab: TabItem? = nil
    var pane: TabItem.Pane? = nil
    @FocusState.Binding var focusedColumnID: UUID?
    @State private var scrollTarget: URL?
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
        .task(id: column.scrollRequest) {
            guard let request = column.scrollRequest else { return }
            // 选中项可能是刚加载出来的，等 List 完成一次布局后再滚动。
            try? await Task.sleep(for: .milliseconds(60))
            if let row = visibleEntries.firstIndex(where: { $0.url == request }) {
                ListScrollHelper.scrollToRow(row, rowCount: visibleEntries.count)
            }
            scrollTarget = request
            effectiveBrowser.consumeScrollRequest(in: column.id)
        }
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
                    showsExtension: settings.showFileExtensions,
                    isEmphasized: isFocused
                        && appearsActive
                        && column.selection.contains(entry.url)
                )
                .tag(entry.url)
                .id(entry.url)
                .listRowInsets(EdgeInsets(top: 1, leading: 6, bottom: 1, trailing: 8))
                .listRowSeparator(.hidden)
                .contextMenu {
                    FileContextMenu(
                        entry: entry,
                        browser: effectiveBrowser,
                        tab: tab,
                        pane: pane
                    )
                }
                .fileItemInteraction(
                    entry: entry,
                    browser: effectiveBrowser,
                    column: column
                ) {
                    app.actions.open(entry, in: effectiveBrowser)
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .contextMenu { backgroundMenu }
        .onDrop(of: Self.dropContentTypes, isTargeted: nil) { providers in
            acceptDrop(providers, into: column.url, app: app, browser: effectiveBrowser)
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
        .scrollPosition(id: $scrollTarget, anchor: .center)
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

}
