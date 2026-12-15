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
    @State private var dateWidth: CGFloat = 140
    @State private var sizeWidth: CGFloat = 84
    @State private var kindWidth: CGFloat = 110
    @State private var listWidth: CGFloat = 0
    @State private var scrollTarget: URL?
    @State private var anchorView: NSView?
    @State private var typeAhead = TypeAheadController()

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

    private var visibleEntryItems: [FileEntry] {
        rows.compactMap { row in
            if case .entry(let entry) = row.content { return entry }
            return nil
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            content
        }
        .background(
            GeometryReader { geo in
                Color.clear
                    .onAppear { listWidth = geo.size.width }
                    .onChange(of: geo.size.width) { _, width in listWidth = width }
            }
        )
        .background(Color(nsColor: .controlBackgroundColor))
        .onChange(of: browser.focusRequest) { _, request in
            guard let request, request == browser.activeColumn?.id else { return }
            if let tab, let pane, tab.isDualPane, tab.activePane != pane {
                return
            }
            isFocused = true
            browser.focusRequest = nil
        }
        .task(id: browser.activeColumn?.scrollRequest) {
            guard let request = browser.activeColumn?.scrollRequest else { return }
            // 等 List 完成一次布局后再滚动到目标。
            try? await Task.sleep(for: .milliseconds(60))

            let targetRow = rows.firstIndex { row in
                if case .entry(let entry) = row.content { return entry.url.hasSameFileLocation(as: request) }
                return false
            }
            if let targetRow {
                ListScrollHelper.scrollToRow(targetRow, rowCount: rows.count, anchorView: anchorView)
            }
            scrollTarget = request

            if let columnID = browser.activeColumn?.id {
                browser.consumeScrollRequest(in: columnID)
            }
        }
    }

    // MARK: - Header

    private let columnHandleWidth: CGFloat = 7
    private let horizontalInset: CGFloat = 10
    private let minNameWidth: CGFloat = 140
    private let minColumnWidth: CGFloat = 64

    private var header: some View {
        HStack(spacing: 0) {
            sortHeader(.name, title: "名称", alignment: .leading)
                .frame(minWidth: 60, maxWidth: .infinity, alignment: .leading)

            ColumnResizeHandle { startState, dx in
                // 拖动「名称 | 修改日期」分割线：右拖增大名称列、缩小修改日期列，其余列不动。
                let maxDate = max(minColumnWidth, availableFixedBudget - startState.size - startState.kind)
                dateWidth = clamp(startState.date - dx, min: minColumnWidth, max: maxDate)
            } snapshot: {
                (date: dateWidth, size: sizeWidth, kind: kindWidth)
            }
            sortHeader(.modificationDate, title: "修改日期", alignment: .leading)
                .frame(width: dateWidth, alignment: .leading)

            ColumnResizeHandle { startState, dx in
                // 拖动「修改日期 | 大小」分割线：右拖增大修改日期列、等量缩小大小列，名称与种类列不动。
                let minDelta = minColumnWidth - startState.date
                let maxDelta = startState.size - minColumnWidth
                let clamped = clamp(dx, min: min(minDelta, maxDelta), max: max(minDelta, maxDelta))
                dateWidth = startState.date + clamped
                sizeWidth = startState.size - clamped
            } snapshot: {
                (date: dateWidth, size: sizeWidth, kind: kindWidth)
            }
            sortHeader(.size, title: "大小", alignment: .trailing)
                .frame(width: sizeWidth, alignment: .trailing)

            ColumnResizeHandle { startState, dx in
                // 拖动「大小 | 种类」分割线：右拖增大大小列、等量缩小种类列，名称与修改日期列不动。
                let minDelta = minColumnWidth - startState.size
                let maxDelta = startState.kind - minColumnWidth
                let clamped = clamp(dx, min: min(minDelta, maxDelta), max: max(minDelta, maxDelta))
                sizeWidth = startState.size + clamped
                kindWidth = startState.kind - clamped
            } snapshot: {
                (date: dateWidth, size: sizeWidth, kind: kindWidth)
            }
            sortHeader(.kind, title: "种类", alignment: .leading)
                .frame(width: kindWidth, alignment: .leading)
        }
        .padding(.horizontal, horizontalInset)
        .frame(height: 26)
        .background(.bar)
    }

    /// 右侧三列固定宽度总上限，确保「名称」列始终保留最小宽度，绝不撑大窗口。
    private var availableFixedBudget: CGFloat {
        let total = listWidth > 0 ? listWidth : 600
        let chrome = horizontalInset * 2 + columnHandleWidth * 3 + minNameWidth
        return max(minColumnWidth * 3, total - chrome)
    }

    private func clamp(_ value: CGFloat, min lower: CGFloat, max upper: CGFloat) -> CGFloat {
        Swift.min(Swift.max(value, lower), upper)
    }

    private func sortHeader(_ key: FileSortKey, title: String, alignment: Alignment) -> some View {
        Button {
            if browser.sortDescriptor.key == key {
                browser.toggleSortDirection()
            } else {
                browser.setSortKey(key)
            }
        } label: {
            HStack(spacing: 4) {
                if alignment == .trailing {
                    Spacer(minLength: 0)
                }
                Text(title)
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
                if browser.sortDescriptor.key == key {
                    Image(systemName: browser.sortDescriptor.ascending ? "chevron.up" : "chevron.down")
                        .font(.system(size: 8, weight: .bold))
                }
                if alignment != .trailing {
                    Spacer(minLength: 0)
                }
            }
            .foregroundStyle(browser.sortDescriptor.key == key ? .primary : .secondary)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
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
            ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                rowView(row, index: index)
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(ListAnchorReader { view in
            anchorView = view
        })
        .contextMenu { backgroundMenu }
        .onDrop(of: FileItemInteractionModifier.dropTypes, isTargeted: nil) { providers in
            acceptDrop(providers, into: directory, app: app, browser: browser)
        }
        .focused($isFocused)
        .onKeyPress(.space) {
            guard app.renamingContext == nil,
                  !(NSApp.keyWindow?.firstResponder is NSTextView),
                  let selection = browser.activeSelection
            else { return .ignored }
            app.actions.preview(selection)
            return .handled
        }
        .onKeyPress(.return) {
            guard app.renamingContext == nil,
                  !(NSApp.keyWindow?.firstResponder is NSTextView)
            else { return .ignored }
            let entries = browser.activeSelectionEntries
            guard !entries.isEmpty else { return .ignored }
            if settings.returnKeyAction == .rename, entries.count == 1, let single = entries.first {
                app.beginRenaming(single, in: browser)
            } else {
                app.actions.open(entries, in: browser)
            }
            return .handled
        }
        .onKeyPress(.leftArrow) {
            guard app.renamingContext == nil,
                  !(NSApp.keyWindow?.firstResponder is NSTextView),
                  let selection = browser.activeSelection
            else { return .ignored }
            if selection.isBrowsableDirectory, browser.isExpanded(selection.url) {
                browser.toggleExpanded(selection.url)
            } else {
                browser.focusPreviousColumn()
            }
            return .handled
        }
        .onKeyPress(.rightArrow) {
            guard app.renamingContext == nil,
                  !(NSApp.keyWindow?.firstResponder is NSTextView),
                  let selection = browser.activeSelection
            else { return .ignored }
            if selection.isBrowsableDirectory, !browser.isExpanded(selection.url) {
                browser.toggleExpanded(selection.url)
            } else {
                app.actions.open(selection, in: browser)
            }
            return .handled
        }
        .onKeyPress(phases: .down) { press in
            handleTypeAhead(press)
        }
        .scrollPosition(id: $scrollTarget, anchor: .center)
    }

    @ViewBuilder
    private func rowView(_ row: BrowserModel.VisibleRow, index: Int) -> some View {
        let altBackground = (settings.showAlternatingRows && index.isMultiple(of: 2))
            ? Color.primary.opacity(0.025)
            : Color.clear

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
            .listRowInsets(EdgeInsets(top: 1, leading: horizontalInset, bottom: 1, trailing: horizontalInset))
            .listRowSeparator(.hidden)
            .listRowBackground(altBackground)
        case .entry(let entry):
            let isRenaming = app.isInlineRenaming(entry, in: browser)
            entryRow(entry, depth: row.depth, isRenaming: isRenaming)
                .tag(entry.url)
                .id(entry.url)
                .listRowInsets(EdgeInsets(top: 1, leading: horizontalInset, bottom: 1, trailing: horizontalInset))
                .listRowSeparator(.hidden)
                .listRowBackground(altBackground)
                .contextMenu {
                    FileContextMenu(
                        entry: entry,
                        browser: browser,
                        tab: tab,
                        pane: pane,
                        column: browser.activeColumn
                    )
                }
                .fileItemInteraction(
                    entry: entry,
                    browser: browser,
                    column: browser.activeColumn,
                    acceptsDrop: true,
                    isRenaming: isRenaming
                ) {
                    app.actions.open(entry, in: browser)
                }
        }
    }

    private func entryRow(_ entry: FileEntry, depth: Int, isRenaming: Bool) -> some View {
        // 蓝色高亮只出现在列表获得焦点时，此时文字反白；失焦的灰底选中保持正文色。
        let emphasized = isFocused
            && appearsActive
            && browser.activeColumn?.selection.contains(entry.url) == true
        let isCut = app.clipboard.isCut(entry.url)
        let rowOpacity: Double = isCut ? 0.45 : (entry.isHidden ? 0.6 : 1.0)

        return HStack(spacing: 0) {
            HStack(spacing: 5) {
                Color.clear.frame(width: CGFloat(depth) * 16, height: 1)
                disclosure(for: entry, emphasized: emphasized)
                Image(nsImage: IconProvider.icon(for: entry.url))
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .frame(width: settings.iconSize.dimension, height: settings.iconSize.dimension)

                if isRenaming {
                    InlineRenameField(
                        initialName: entry.name,
                        isDirectory: entry.isBrowsableDirectory,
                        onCommit: { newName in app.commitInlineRename(newName) },
                        onCancel: { app.cancelInlineRename() }
                    )
                    .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    Text(entry.displayName(includingExtension: settings.showFileExtensions))
                        .font(.system(size: 13))
                        .foregroundStyle(Color.rowText(emphasized: emphasized))
                        .lineLimit(1)
                        .truncationMode(.middle)

                    if !entry.tagNames.isEmpty {
                        FinderTagDots(tagNames: entry.tagNames)
                    }
                }
                Spacer(minLength: 4)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Spacer().frame(width: columnHandleWidth)
            Text(listDateText(entry.modificationDate, style: settings.dateFormatStyle))
                .foregroundStyle(Color.rowSecondaryText(emphasized: emphasized))
                .monospacedDigit()
                .lineLimit(1)
                .frame(width: dateWidth, alignment: .leading)

            Spacer().frame(width: columnHandleWidth)
            Text(listSizeText(for: entry))
                .foregroundStyle(Color.rowSecondaryText(emphasized: emphasized))
                .monospacedDigit()
                .lineLimit(1)
                .frame(width: sizeWidth, alignment: .trailing)

            Spacer().frame(width: columnHandleWidth)
            Text(listKindText(for: entry))
                .foregroundStyle(Color.rowSecondaryText(emphasized: emphasized))
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(width: kindWidth, alignment: .leading)
        }
        .font(.system(size: 12))
        .opacity(rowOpacity)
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

    private func handleTypeAhead(_ press: KeyPress) -> KeyPress.Result {
        guard app.renamingContext == nil,
              let chars = TypeAheadController.extractCharacter(from: press),
              let columnID = browser.activeColumn?.id
        else { return .ignored }

        let prefix = typeAhead.append(chars)
        guard let matched = TypeAheadController.match(
            prefix: prefix,
            in: visibleEntryItems,
            showsExtension: settings.showFileExtensions
        ) else {
            return .handled
        }

        browser.updateSelection([matched.url], in: columnID)
        if let rowIndex = rows.firstIndex(where: {
            if case .entry(let entry) = $0.content {
                return entry.url.hasSameFileLocation(as: matched.url)
            }
            return false
        }) {
            ListScrollHelper.scrollToRow(rowIndex, rowCount: rows.count, anchorView: anchorView)
        }
        scrollTarget = matched.url
        return .handled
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

    private var backgroundMenu: some View {
        DirectoryBackgroundMenu(directory: directory, browser: browser) {
            browser.reloadAll()
        }
    }
}

// MARK: - Column resize handle

/// 表头列宽拖拽把手：在 `.global` 坐标系下追踪位移，彻底消除局部坐标系跟随视图移动导致的反向与剧烈抖动。
private struct ColumnResizeHandle<Snapshot>: View {
    let onDrag: (Snapshot, CGFloat) -> Void
    let snapshot: () -> Snapshot

    @State private var isHovering = false
    @State private var isDragging = false
    @State private var dragStartX: CGFloat?
    @State private var dragSnapshot: Snapshot?
    @State private var cursorPushed = false

    var body: some View {
        ZStack {
            Color.clear
                .frame(width: 7)
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())

            Rectangle()
                .fill(isHovering || isDragging ? Color.accentColor.opacity(0.8) : Color(nsColor: .separatorColor).opacity(0.4))
                .frame(width: isHovering || isDragging ? 2 : 1)
                .frame(maxHeight: .infinity)
        }
        .onHover { hovering in
            isHovering = hovering
            updateCursor()
        }
        .onDisappear {
            if cursorPushed {
                NSCursor.pop()
                cursorPushed = false
            }
        }
        .gesture(
            DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { value in
                    if dragStartX == nil {
                        dragStartX = value.startLocation.x
                        dragSnapshot = snapshot()
                        isDragging = true
                        updateCursor()
                    }
                    guard let startX = dragStartX, let initial = dragSnapshot else { return }
                    onDrag(initial, value.location.x - startX)
                }
                .onEnded { _ in
                    dragStartX = nil
                    dragSnapshot = nil
                    isDragging = false
                    updateCursor()
                }
        )
    }

    private func updateCursor() {
        let shouldShow = isHovering || isDragging
        if shouldShow && !cursorPushed {
            NSCursor.resizeLeftRight.push()
            cursorPushed = true
        } else if !shouldShow && cursorPushed {
            NSCursor.pop()
            cursorPushed = false
        }
    }
}
