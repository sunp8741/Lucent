import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// 访达式列表视图：可排序的列头 + 可就地展开的文件夹树。
struct FileListView: View {
    @Environment(AppState.self) private var app
    @Environment(\.appearsActive) private var appearsActive

    let browser: BrowserModel
    var tab: TabItem? = nil
    var pane: TabItem.Pane? = nil

    @FocusState private var isFocused: Bool
    @State private var dateWidth: CGFloat = 130
    @State private var sizeWidth: CGFloat = 90
    @State private var kindWidth: CGFloat = 110
    @State private var dragStartWidth: CGFloat?
    @State private var scrollTarget: URL?

    private var settings: AppSettings { app.settings }

    private var directory: URL {
        browser.activeDirectory ?? browser.rootURL ?? FileManager.default.homeDirectoryForCurrentUser
    }

    private var rows: [BrowserModel.VisibleRow] {
        let all = browser.visibleRows
        guard !settings.showHiddenFiles else { return all }
        return all.filter { row in
            if case .entry(let entry) = row.content { return !entry.isHidden }
            return true
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            content
        }
        .background(Color(nsColor: .controlBackgroundColor))
        .task(id: browser.activeColumn?.scrollRequest) {
            guard let request = browser.activeColumn?.scrollRequest else { return }
            // 等 List 完成一次布局后再滚动到目标。
            try? await Task.sleep(for: .milliseconds(60))

            let targetRow = rows.firstIndex { row in
                if case .entry(let entry) = row.content { return entry.url == request }
                return false
            }
            if let targetRow {
                ListScrollHelper.scrollToRow(targetRow, rowCount: rows.count)
            }
            scrollTarget = request

            if let columnID = browser.activeColumn?.id {
                browser.consumeScrollRequest(in: columnID)
            }
        }
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: 0) {
            sortHeader(.name, title: "名称")
                .frame(maxWidth: .infinity, alignment: .leading)

            resizeHandle(width: $dateWidth)
            sortHeader(.modificationDate, title: "修改日期")
                .frame(width: dateWidth, alignment: .leading)

            resizeHandle(width: $sizeWidth)
            sortHeader(.size, title: "大小")
                .frame(width: sizeWidth, alignment: .leading)

            resizeHandle(width: $kindWidth)
            sortHeader(.kind, title: "种类")
                .frame(width: kindWidth, alignment: .leading)
        }
        .padding(.horizontal, 10)
        .frame(height: 26)
        .background(.thinMaterial)
    }

    private func sortHeader(_ key: FileSortKey, title: String) -> some View {
        Button {
            if browser.sortDescriptor.key == key {
                browser.toggleSortDirection()
            } else {
                browser.setSortKey(key)
            }
        } label: {
            HStack(spacing: 4) {
                Text(title)
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
                if browser.sortDescriptor.key == key {
                    Image(systemName: browser.sortDescriptor.ascending ? "chevron.up" : "chevron.down")
                        .font(.system(size: 8, weight: .bold))
                }
                Spacer(minLength: 0)
            }
            .foregroundStyle(browser.sortDescriptor.key == key ? Color.appText : Color.secondary)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func resizeHandle(width: Binding<CGFloat>) -> some View {
        Rectangle()
            .fill(Color(nsColor: .separatorColor).opacity(0.35))
            .frame(width: 1)
            .frame(maxHeight: .infinity)
            .padding(.horizontal, 3)
            .contentShape(Rectangle())
            .onHover { hovering in
                if hovering {
                    NSCursor.resizeLeftRight.push()
                } else {
                    NSCursor.pop()
                }
            }
            .gesture(
                DragGesture()
                    .onChanged { value in
                        if dragStartWidth == nil { dragStartWidth = width.wrappedValue }
                        guard let start = dragStartWidth else { return }
                        width.wrappedValue = max(60, start + value.translation.width)
                    }
                    .onEnded { _ in dragStartWidth = nil }
            )
    }

    // MARK: - Content

    @ViewBuilder
    private var content: some View {
        if let column = browser.activeColumn, column.isLoading && column.entries.isEmpty {
            VStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                Text("正在读取…")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let message = browser.activeColumn?.errorMessage {
            VStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle")
                    .foregroundStyle(.secondary)
                Text("无法读取文件夹")
                    .font(.callout)
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                Button("重试") { browser.refreshDirectory(directory) }
                    .buttonStyle(.link)
            }
            .padding(16)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contextMenu { backgroundMenu }
        } else if rows.isEmpty {
            VStack(spacing: 10) {
                Image(systemName: "folder")
                    .font(.system(size: 26))
                    .foregroundStyle(.tertiary)
                Text("文件夹为空")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Button("新建文件夹") {
                    app.actions.createFolder(in: directory, in: browser)
                }
                .buttonStyle(.link)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contextMenu { backgroundMenu }
        } else {
            list
        }
    }

    private var list: some View {
        List(selection: selectionBinding) {
            ForEach(rows) { row in
                rowView(row)
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .contextMenu { backgroundMenu }
        .onDrop(of: FileItemInteractionModifier.dropTypes, isTargeted: nil) { providers in
            acceptDrop(providers, into: directory, app: app, browser: browser)
        }
        .focused($isFocused)
        .onKeyPress(.space) {
            guard let selection = browser.activeSelection else { return .ignored }
            app.actions.preview(selection)
            return .handled
        }
        .onKeyPress(.return) {
            guard let selection = browser.activeSelection else { return .ignored }
            app.actions.open(selection, in: browser)
            return .handled
        }
        .onKeyPress(.leftArrow) {
            guard let selection = browser.activeSelection else { return .ignored }
            if selection.isBrowsableDirectory, browser.isExpanded(selection.url) {
                browser.toggleExpanded(selection.url)
            } else {
                browser.focusPreviousColumn()
            }
            return .handled
        }
        .onKeyPress(.rightArrow) {
            guard let selection = browser.activeSelection else { return .ignored }
            if selection.isBrowsableDirectory, !browser.isExpanded(selection.url) {
                browser.toggleExpanded(selection.url)
            } else {
                app.actions.open(selection, in: browser)
            }
            return .handled
        }
        .scrollPosition(id: $scrollTarget, anchor: .center)
    }

    @ViewBuilder
    private func rowView(_ row: BrowserModel.VisibleRow) -> some View {
        switch row.content {
        case .loading:
            HStack(spacing: 6) {
                ProgressView().controlSize(.mini)
                Text("正在读取…")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
            }
            .padding(.leading, CGFloat(row.depth) * 16 + 15)
            .listRowSeparator(.hidden)
        case .entry(let entry):
            entryRow(entry, depth: row.depth)
                .tag(entry.url)
                .id(entry.url)
                .listRowSeparator(.hidden)
                .contextMenu {
                    FileContextMenu(entry: entry, browser: browser, tab: tab, pane: pane)
                }
                .fileItemInteraction(
                    entry: entry,
                    browser: browser,
                    column: browser.activeColumn,
                    acceptsDrop: true
                ) {
                    app.actions.open(entry, in: browser)
                }
        }
    }

    private func entryRow(_ entry: FileEntry, depth: Int) -> some View {
        // 蓝色高亮只出现在列表获得焦点时，此时文字反白；失焦的灰底选中保持正文色。
        let emphasized = isFocused
            && appearsActive
            && browser.activeColumn?.selection.contains(entry.url) == true

        return HStack(spacing: 0) {
            HStack(spacing: 5) {
                Color.clear.frame(width: CGFloat(depth) * 16, height: 1)
                disclosure(for: entry, emphasized: emphasized)
                Image(nsImage: IconProvider.icon(for: entry.url))
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .frame(width: settings.iconSize.dimension, height: settings.iconSize.dimension)
                Text(entry.displayName(includingExtension: settings.showFileExtensions))
                    .font(.system(size: 13))
                    .foregroundStyle(Color.rowText(emphasized: emphasized))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 4)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Text(listDateText(entry.modificationDate))
                .foregroundStyle(Color.rowSecondaryText(emphasized: emphasized))
                .frame(width: dateWidth, alignment: .leading)
            Text(listSizeText(for: entry))
                .foregroundStyle(Color.rowSecondaryText(emphasized: emphasized))
                .frame(width: sizeWidth, alignment: .leading)
            Text(listKindText(for: entry))
                .foregroundStyle(Color.rowSecondaryText(emphasized: emphasized))
                .frame(width: kindWidth, alignment: .leading)
        }
        .font(.system(size: 12))
        .opacity(entry.isHidden ? 0.6 : 1)
        .padding(.vertical, min(settings.iconSize.rowVerticalPadding, 4))
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private func disclosure(for entry: FileEntry, emphasized: Bool) -> some View {
        if entry.isBrowsableDirectory {
            Button {
                browser.toggleExpanded(entry.url)
            } label: {
                Image(systemName: browser.isExpanded(entry.url) ? "chevron.down" : "chevron.right")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(emphasized ? Color.white.opacity(0.85) : Color.secondary)
                    .frame(width: 12, height: 12)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        } else {
            Color.clear.frame(width: 12, height: 12)
        }
    }

    private var selectionBinding: Binding<Set<URL>> {
        Binding(
            get: { browser.activeColumn?.selection ?? [] },
            set: { newValue in
                if let tab, let pane, tab.isDualPane {
                    tab.activePane = pane
                }
                guard let columnID = browser.activeColumn?.id else { return }
                browser.updateSelection(newValue, in: columnID)
            }
        )
    }

    // MARK: - Menus

    @ViewBuilder
    private var backgroundMenu: some View {
        Button("新建文件夹") { app.actions.createFolder(in: directory, in: browser) }
        Button("刷新") { browser.reloadAll() }
        Divider()
        Button("在终端中打开") { app.actions.openInTerminal(directory: directory) }
        Divider()
        Button(settings.showHiddenFiles ? "隐藏隐藏文件" : "显示隐藏文件") {
            settings.showHiddenFiles.toggle()
        }
    }
}
