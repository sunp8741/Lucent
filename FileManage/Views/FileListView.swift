import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// 访达式列表视图：可排序的列头 + 基于原生 NSTableView 真虚拟化复用的可展开文件夹树。
struct FileListView: View {
    @Environment(AppState.self) private var app

    let browser: BrowserModel
    var tab: TabItem? = nil
    var pane: TabItem.Pane? = nil

    @State private var dateWidth: CGFloat = 140
    @State private var sizeWidth: CGFloat = 84
    @State private var kindWidth: CGFloat = 110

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
        GeometryReader { geo in
            let layout = FileListColumnLayout.compute(
                availableWidth: geo.size.width,
                preferredDateWidth: dateWidth,
                preferredSizeWidth: sizeWidth,
                preferredKindWidth: kindWidth,
                horizontalInset: horizontalInset,
                handleWidth: columnHandleWidth
            )

            VStack(spacing: 0) {
                header(layout: layout)
                Divider()
                content(layout: layout)
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .background(Color(nsColor: .controlBackgroundColor))
            .clipped()
        }
    }

    // MARK: - Header

    private let columnHandleWidth: CGFloat = 7
    private let horizontalInset: CGFloat = 10
    private let minColumnWidth: CGFloat = FileListColumnLayout.minColumnWidth
    private let minDateWidth: CGFloat = FileListColumnLayout.minDateWidth

    private func header(layout: FileListColumnLayout) -> some View {
        HStack(spacing: 0) {
            sortHeader(.name, title: "名称", alignment: .leading)
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)

            if layout.showsDate {
                ColumnResizeHandle { startState, dx in
                    // 拖动「名称 | 修改日期」分割线：右拖增大名称列、缩小修改日期列，其余列不动。
                    let otherFixed = (layout.showsSize ? startState.size : 0) + (layout.showsKind ? startState.kind : 0)
                    let maxDate = max(minDateWidth, layout.availableFixedBudget - otherFixed)
                    dateWidth = clamp(startState.date - dx, min: minDateWidth, max: maxDate)
                } snapshot: {
                    (date: layout.dateWidth, size: layout.sizeWidth, kind: layout.kindWidth)
                }
                sortHeader(.modificationDate, title: "修改日期", alignment: .leading)
                    .frame(width: layout.dateWidth, alignment: .leading)
            }

            if layout.showsSize {
                ColumnResizeHandle { startState, dx in
                    if layout.showsDate {
                        // 拖动「修改日期 | 大小」分割线：右拖增大修改日期列、等量缩小大小列。
                        let minDelta = minDateWidth - startState.date
                        let maxDelta = startState.size - minColumnWidth
                        let clamped = clamp(dx, min: min(minDelta, maxDelta), max: max(minDelta, maxDelta))
                        dateWidth = startState.date + clamped
                        sizeWidth = startState.size - clamped
                    } else {
                        // 仅显示「名称 | 大小」时：右拖增大名称列、缩小大小列。
                        let maxSize = max(minColumnWidth, layout.availableFixedBudget)
                        sizeWidth = clamp(startState.size - dx, min: minColumnWidth, max: maxSize)
                    }
                } snapshot: {
                    (date: layout.dateWidth, size: layout.sizeWidth, kind: layout.kindWidth)
                }
                sortHeader(.size, title: "大小", alignment: .trailing)
                    .frame(width: layout.sizeWidth, alignment: .trailing)
            }

            if layout.showsKind {
                ColumnResizeHandle { startState, dx in
                    // 拖动「大小 | 种类」分割线：右拖增大大小列、等量缩小种类列。
                    let minDelta = minColumnWidth - startState.size
                    let maxDelta = startState.kind - minColumnWidth
                    let clamped = clamp(dx, min: min(minDelta, maxDelta), max: max(minDelta, maxDelta))
                    sizeWidth = startState.size + clamped
                    kindWidth = startState.kind - clamped
                } snapshot: {
                    (date: layout.dateWidth, size: layout.sizeWidth, kind: layout.kindWidth)
                }
                sortHeader(.kind, title: "种类", alignment: .leading)
                    .frame(width: layout.kindWidth, alignment: .leading)
            }
        }
        .padding(.horizontal, horizontalInset)
        .frame(height: 26)
        .background(.bar)
    }

    private func clamp(_ value: CGFloat, min lower: CGFloat, max upper: CGFloat) -> CGFloat {
        Swift.min(Swift.max(value, lower), upper)
    }

    private func sortHeader(_ key: FileSortKey, title: LocalizedStringKey, alignment: Alignment) -> some View {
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
    private func content(layout: FileListColumnLayout) -> some View {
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
            let activeColumn = browser.activeColumn
            let renamingPath: String? = {
                guard let ctx = app.renamingContext, ctx.targetBrowser === browser else { return nil }
                return ctx.entry.canonicalPath
            }()
            FileListTableView(
                app: app,
                browser: browser,
                tab: tab,
                pane: pane,
                directory: directory,
                rows: rows,
                dataFingerprint: FileListDataFingerprint(
                    columnID: activeColumn?.id,
                    entriesRevision: activeColumn?.entriesRevision ?? 0,
                    expansionRevision: browser.expansionRevision,
                    showHiddenFiles: settings.showHiddenFiles
                ),
                selectionPaths: activeColumn?.selectionPaths ?? [],
                scrollRequest: activeColumn?.scrollRequest,
                focusRequest: browser.focusRequest,
                renamingPath: renamingPath,
                cutURLs: app.clipboard.cutURLs,
                layout: FileListTableLayout(
                    horizontalInset: horizontalInset,
                    columnHandleWidth: columnHandleWidth,
                    columns: layout
                ),
                appearance: FileListAppearance(
                    iconSize: settings.iconSize,
                    showFileExtensions: settings.showFileExtensions,
                    dateFormatStyle: settings.dateFormatStyle,
                    showAlternatingRows: settings.showAlternatingRows
                )
            )
        }
    }


    // MARK: - Menus

    private var backgroundMenu: some View {
        DirectoryBackgroundMenu(directory: directory, browser: browser) {
            browser.reloadAll()
        }
    }
}

// MARK: - AppKit Virtualized Table View

private struct FileListDataFingerprint: Equatable {
    let columnID: UUID?
    let entriesRevision: UInt64
    let expansionRevision: UInt64
    let showHiddenFiles: Bool
}

private struct FileListTableLayout: Equatable {
    let horizontalInset: CGFloat
    let columnHandleWidth: CGFloat
    let columns: FileListColumnLayout
}

private struct FileListAppearance: Equatable {
    let iconSize: IconSize
    let showFileExtensions: Bool
    let dateFormatStyle: DateFormatStyle
    let showAlternatingRows: Bool

    var rowHeight: CGFloat {
        max(iconSize.dimension, 18) + min(iconSize.rowVerticalPadding, 4) * 2 + 2
    }
}

private struct FileListTableView: NSViewRepresentable {
    let app: AppState
    let browser: BrowserModel
    let tab: TabItem?
    let pane: TabItem.Pane?
    let directory: URL
    let rows: [BrowserModel.VisibleRow]
    let dataFingerprint: FileListDataFingerprint
    let selectionPaths: Set<String>
    let scrollRequest: URL?
    let focusRequest: UUID?
    let renamingPath: String?
    let cutURLs: [URL]
    let layout: FileListTableLayout
    let appearance: FileListAppearance

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder

        let tableView = FileListNSTableView()
        tableView.headerView = nil
        tableView.style = .plain
        tableView.backgroundColor = .clear
        tableView.usesAlternatingRowBackgroundColors = false
        tableView.intercellSpacing = NSSize(width: 0, height: 0)
        tableView.rowHeight = appearance.rowHeight
        tableView.allowsMultipleSelection = true
        tableView.allowsEmptySelection = false
        tableView.allowsColumnSelection = false
        tableView.allowsColumnReordering = false
        tableView.allowsColumnResizing = false
        tableView.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        tableView.focusRingType = .none
        tableView.draggingDestinationFeedbackStyle = .regular

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("main"))
        column.resizingMask = .autoresizingMask
        tableView.addTableColumn(column)

        tableView.registerForDraggedTypes([
            .fileURL,
            NSPasteboard.PasteboardType(FileDragItem.multiFileType)
        ])
        tableView.setDraggingSourceOperationMask([.copy, .move], forLocal: true)
        tableView.setDraggingSourceOperationMask([.copy, .move], forLocal: false)

        let coordinator = context.coordinator
        coordinator.tableView = tableView
        tableView.dataSource = coordinator
        tableView.delegate = coordinator
        tableView.target = coordinator
        tableView.doubleAction = #selector(Coordinator.handleDoubleClick(_:))
        tableView.coordinator = coordinator

        scrollView.documentView = tableView
        coordinator.sync(from: self)
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        context.coordinator.sync(from: self)
    }

    static func dismantleNSView(_ scrollView: NSScrollView, coordinator: Coordinator) {
        if let tableView = scrollView.documentView as? FileListNSTableView {
            tableView.dataSource = nil
            tableView.delegate = nil
            tableView.target = nil
            tableView.doubleAction = nil
            tableView.coordinator = nil
        }
        coordinator.tearDown()
    }

    @MainActor
    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
        weak var tableView: FileListNSTableView?
        weak var app: AppState?
        weak var browser: BrowserModel?
        weak var tab: TabItem?
        var pane: TabItem.Pane?
        var directory: URL = FileManager.default.homeDirectoryForCurrentUser

        var rows: [BrowserModel.VisibleRow] = []
        private var rowIndexByPath: [String: Int] = [:]
        private var lastDataFingerprint: FileListDataFingerprint?
        private var lastLayout: FileListTableLayout?
        private var lastAppearance: FileListAppearance?
        private var lastAppliedSelectionPaths: Set<String> = []
        private var pendingSelectionPaths: Set<String>?
        private var selectionDispatchGeneration: UInt64 = 0
        private var lastRenamingPath: String?
        private var lastCutPaths: Set<String> = []
        private var isSyncingSelection = false
        private let typeAhead = TypeAheadController()

        private var layout = FileListTableLayout(
            horizontalInset: 10,
            columnHandleWidth: 7,
            columns: FileListColumnLayout.compute(
                availableWidth: 800,
                preferredDateWidth: 140,
                preferredSizeWidth: 84,
                preferredKindWidth: 110
            )
        )
        private var appearance = FileListAppearance(
            iconSize: .small,
            showFileExtensions: true,
            dateFormatStyle: .relative,
            showAlternatingRows: false
        )
        private var renamingPath: String?
        private var cutPaths: Set<String> = []

        func tearDown() {
            selectionDispatchGeneration &+= 1
            pendingSelectionPaths = nil
            rows = []
            rowIndexByPath = [:]
            tableView = nil
            app = nil
            browser = nil
            tab = nil
        }

        func sync(from view: FileListTableView) {
            self.app = view.app
            self.browser = view.browser
            self.tab = view.tab
            self.pane = view.pane
            self.directory = view.directory

            guard let tableView else { return }

            let dataChanged = lastDataFingerprint != view.dataFingerprint
            let layoutChanged = lastLayout != view.layout
            let compactDateChanged = lastLayout?.columns.usesCompactDate != view.layout.columns.usesCompactDate
            let appearanceChanged = lastAppearance != view.appearance || compactDateChanged
            let renamingChanged = lastRenamingPath != view.renamingPath
            let newCutPaths = view.cutURLs.isEmpty ? Set<String>() : Set(view.cutURLs.map(\.canonicalFilePath))
            let cutChanged = lastCutPaths != newCutPaths

            self.layout = view.layout
            self.appearance = view.appearance
            self.renamingPath = view.renamingPath
            self.cutPaths = newCutPaths

            if appearanceChanged && tableView.rowHeight != view.appearance.rowHeight {
                tableView.rowHeight = view.appearance.rowHeight
            }

            if dataChanged {
                self.rows = view.rows
                self.rowIndexByPath = [:]
                self.lastDataFingerprint = view.dataFingerprint
                self.lastLayout = view.layout
                self.lastAppearance = view.appearance
                self.lastRenamingPath = view.renamingPath
                self.lastCutPaths = newCutPaths
                self.selectionDispatchGeneration &+= 1
                self.pendingSelectionPaths = nil

                isSyncingSelection = true
                tableView.reloadData()
                isSyncingSelection = false
                applySelection(view.selectionPaths, force: true)
            } else {
                if appearanceChanged || renamingChanged || cutChanged {
                    self.lastAppearance = view.appearance
                    self.lastRenamingPath = view.renamingPath
                    self.lastCutPaths = newCutPaths
                    self.lastLayout = view.layout
                    reconfigureVisibleRows()
                } else if layoutChanged {
                    self.lastLayout = view.layout
                    relayoutVisibleRows()
                }

                if let pending = pendingSelectionPaths {
                    if view.selectionPaths == pending {
                        pendingSelectionPaths = nil
                    }
                } else if view.selectionPaths != lastAppliedSelectionPaths {
                    applySelection(view.selectionPaths, force: false)
                }
            }

            if renamingChanged, let targetPath = view.renamingPath, let idx = indexForPath(targetPath) {
                tableView.scrollRowToVisible(idx)
                reconfigureVisibleRows()
            }

            if let request = view.scrollRequest {
                let targetPath = request.canonicalFilePath
                if let idx = indexForPath(targetPath) {
                    tableView.scrollRowToVisible(idx)
                }
                if let columnID = view.browser.activeColumn?.id {
                    DispatchQueue.main.async { [weak browser = view.browser] in
                        browser?.consumeScrollRequest(in: columnID)
                    }
                }
            }

            if let focusRequest = view.focusRequest, focusRequest == view.browser.activeColumn?.id {
                let matchesPane: Bool
                if let tab = view.tab, let pane = view.pane, tab.isDualPane {
                    matchesPane = tab.activePane == pane
                } else {
                    matchesPane = true
                }
                if matchesPane {
                    DispatchQueue.main.async { [weak tableView, weak browser = view.browser] in
                        if let tableView, let window = tableView.window {
                            window.makeFirstResponder(tableView)
                        }
                        if browser?.focusRequest == focusRequest {
                            browser?.focusRequest = nil
                        }
                    }
                }
            }
        }

        private func indexForPath(_ canonicalPath: String) -> Int? {
            if rowIndexByPath.isEmpty && !rows.isEmpty {
                var map = Dictionary<String, Int>(minimumCapacity: rows.count)
                for (i, row) in rows.enumerated() {
                    if case .entry(let entry) = row.content, map[entry.canonicalPath] == nil {
                        map[entry.canonicalPath] = i
                    }
                }
                rowIndexByPath = map
            }
            return rowIndexByPath[canonicalPath]
        }

        private func applySelection(_ selectionPaths: Set<String>, force: Bool) {
            guard let tableView else { return }
            guard force || selectionPaths != lastAppliedSelectionPaths else { return }
            lastAppliedSelectionPaths = selectionPaths

            var indexSet = IndexSet()
            if !selectionPaths.isEmpty {
                for path in selectionPaths {
                    if let idx = indexForPath(path) {
                        indexSet.insert(idx)
                    }
                }
            }
            guard tableView.selectedRowIndexes != indexSet else { return }
            isSyncingSelection = true
            tableView.selectRowIndexes(indexSet, byExtendingSelection: false)
            isSyncingSelection = false
        }

        private func reconfigureVisibleRows() {
            guard let tableView else { return }
            tableView.enumerateAvailableRowViews { [weak self] rowView, row in
                guard let self, row >= 0, row < self.rows.count else { return }
                if let customRowView = rowView as? FileListTableRowView {
                    let isAlt = self.appearance.showAlternatingRows && row.isMultiple(of: 2)
                    if customRowView.isAlternatingRow != isAlt {
                        customRowView.isAlternatingRow = isAlt
                        customRowView.needsDisplay = true
                    }
                }
                guard let cell = rowView.view(atColumn: 0) else { return }
                if let entryCell = cell as? FileListRowCellView,
                   case .entry(let entry) = self.rows[row].content {
                    self.configureEntryCell(entryCell, entry: entry, depth: self.rows[row].depth)
                }
            }
        }

        private func relayoutVisibleRows() {
            guard let tableView else { return }
            let currentLayout = layout
            tableView.enumerateAvailableRowViews { rowView, _ in
                if let entryCell = rowView.view(atColumn: 0) as? FileListRowCellView {
                    entryCell.applyLayout(currentLayout)
                }
            }
        }

        private func configureEntryCell(_ cell: FileListRowCellView, entry: FileEntry, depth: Int) {
            let isExpanded = browser?.isExpanded(entry.url) ?? false
            let isCut = cutPaths.contains(entry.canonicalPath)
            let isRenaming = renamingPath == entry.canonicalPath
            cell.configure(
                entry: entry,
                depth: depth,
                isExpanded: isExpanded,
                isCut: isCut,
                isRenaming: isRenaming,
                layout: layout,
                appearance: appearance,
                onToggleExpand: { [weak self] in
                    self?.browser?.toggleExpanded(entry.url)
                },
                onRenameCommit: { [weak self] newName in
                    guard let self, self.renamingPath == entry.canonicalPath else { return true }
                    return self.app?.commitInlineRename(newName) ?? true
                },
                onRenameCancel: { [weak self] in
                    guard let self, self.renamingPath == entry.canonicalPath else { return }
                    self.app?.cancelInlineRename()
                }
            )
        }

        // MARK: - NSTableViewDataSource

        func numberOfRows(in tableView: NSTableView) -> Int {
            rows.count
        }

        func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
            let id = NSUserInterfaceItemIdentifier("FileListRowView")
            let rowView = (tableView.makeView(withIdentifier: id, owner: nil) as? FileListTableRowView)
                ?? FileListTableRowView()
            rowView.identifier = id
            rowView.isAlternatingRow = appearance.showAlternatingRows && row.isMultiple(of: 2)
            return rowView
        }

        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            guard row >= 0, row < rows.count else { return nil }
            let item = rows[row]
            switch item.content {
            case .loading:
                let id = NSUserInterfaceItemIdentifier("FileListLoadingCell")
                let cell = (tableView.makeView(withIdentifier: id, owner: nil) as? FileListLoadingCellView)
                    ?? FileListLoadingCellView()
                cell.identifier = id
                cell.configure(depth: item.depth, horizontalInset: layout.horizontalInset)
                return cell

            case .entry(let entry):
                let id = NSUserInterfaceItemIdentifier("FileListEntryCell")
                let cell = (tableView.makeView(withIdentifier: id, owner: nil) as? FileListRowCellView)
                    ?? FileListRowCellView()
                cell.identifier = id
                configureEntryCell(cell, entry: entry, depth: item.depth)
                return cell
            }
        }

        func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
            guard row >= 0, row < rows.count else { return false }
            if case .entry = rows[row].content { return true }
            return false
        }

        func tableView(_ tableView: NSTableView, didRemove rowView: NSTableRowView, forRow row: Int) {
            if let entryCell = rowView.view(atColumn: 0) as? FileListRowCellView,
               let activePath = entryCell.activeUnfinishedRenamePath,
               activePath == renamingPath {
                entryCell.cancelRenameDueToRemoval()
            }
        }

        func tableViewSelectionDidChange(_ notification: Notification) {
            guard !isSyncingSelection,
                  let tableView,
                  let browser,
                  let columnID = browser.activeColumn?.id
            else { return }

            let selectedIndexes = tableView.selectedRowIndexes
            var selectedURLs = Set<URL>(minimumCapacity: selectedIndexes.count)
            var selectedPaths = Set<String>(minimumCapacity: selectedIndexes.count)
            for idx in selectedIndexes where idx >= 0 && idx < rows.count {
                if case .entry(let entry) = rows[idx].content {
                    selectedURLs.insert(entry.url)
                    selectedPaths.insert(entry.canonicalPath)
                }
            }

            // 与 BrowserModel.updateSelection 契约保持一致：访达式列表不允许清空已有选中，
            // 若出现空选中（如点击空白区域或 ⌘-取消唯一选中项），异步恢复表格高亮，避免视觉与模型失步。
            if selectedURLs.isEmpty {
                guard !lastAppliedSelectionPaths.isEmpty else { return }
                let pathsToRestore = lastAppliedSelectionPaths
                selectionDispatchGeneration &+= 1
                let gen = selectionDispatchGeneration
                pendingSelectionPaths = pathsToRestore
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.selectionDispatchGeneration == gen else { return }
                    self.pendingSelectionPaths = nil
                    self.applySelection(pathsToRestore, force: true)
                }
                return
            }

            lastAppliedSelectionPaths = selectedPaths
            pendingSelectionPaths = selectedPaths
            selectionDispatchGeneration &+= 1
            let gen = selectionDispatchGeneration

            // 使用单调代数守卫异步回写选区，既彻底避免 NSTableView delegate 重入警告，
            // 又确保快速连按方向键或双栏切焦期间旧的异步写回不会回退/覆盖最新选中。
            DispatchQueue.main.async { [weak self, weak browser] in
                guard let self, self.selectionDispatchGeneration == gen else { return }
                self.pendingSelectionPaths = nil
                if let tab = self.tab, let pane = self.pane, tab.isDualPane {
                    tab.activePane = pane
                }
                browser?.updateSelection(selectedURLs, in: columnID)
            }
        }

        // MARK: - Actions & Keyboard

        @objc func handleDoubleClick(_ sender: Any?) {
            guard let tableView, let app, let browser, app.renamingContext == nil else { return }
            let row = tableView.clickedRow
            guard row >= 0, row < rows.count else { return }
            if case .entry(let entry) = rows[row].content {
                app.actions.open(entry, in: browser)
            }
        }

        func activateDualPaneIfNeeded() {
            if let tab, let pane, tab.isDualPane, tab.activePane != pane {
                tab.activePane = pane
            }
        }

        func selectAllEntries() {
            guard let browser, let columnID = browser.activeColumn?.id else { return }
            let entries = rows.compactMap { row -> FileEntry? in
                if case .entry(let entry) = row.content { return entry }
                return nil
            }
            guard !entries.isEmpty else { return }
            browser.selectAll(entries: entries, in: columnID)
        }

        func handleKeyDown(_ event: NSEvent) -> Bool {
            guard let app, let browser,
                  app.renamingContext == nil,
                  !(tableView?.window?.firstResponder is NSTextView)
            else { return false }

            let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])

            switch event.keyCode {
            case 49 where modifiers.isEmpty: // Space
                guard let selection = browser.activeSelection else { return false }
                app.actions.preview(selection)
                return true

            case 36 where modifiers.isEmpty, 76 where modifiers.isEmpty: // Return / Enter
                let entries = browser.activeSelectionEntries
                guard !entries.isEmpty else { return false }
                if app.settings.returnKeyAction == .rename, entries.count == 1, let single = entries.first {
                    app.beginRenaming(single, in: browser)
                } else {
                    app.actions.open(entries, in: browser)
                }
                return true

            case 123 where modifiers.isEmpty: // Left Arrow
                guard let selection = browser.activeSelection else { return false }
                if selection.isBrowsableDirectory, browser.isExpanded(selection.url) {
                    browser.toggleExpanded(selection.url)
                } else {
                    browser.focusPreviousColumn()
                }
                return true

            case 124 where modifiers.isEmpty: // Right Arrow
                guard let selection = browser.activeSelection else { return false }
                if selection.isBrowsableDirectory, !browser.isExpanded(selection.url) {
                    browser.toggleExpanded(selection.url)
                } else {
                    app.actions.open(selection, in: browser)
                }
                return true

            default:
                break
            }

            // Type-ahead 快速定位（排除 ⌘/⌃/⌥ 快捷键、方向键/功能键与空格）
            let blocked: NSEvent.ModifierFlags = [.command, .control, .option]
            guard event.modifierFlags.intersection(blocked).isEmpty,
                  let chars = event.characters,
                  !chars.isEmpty,
                  chars != " ",
                  chars.unicodeScalars.allSatisfy({
                      !CharacterSet.controlCharacters.contains($0)
                          && !CharacterSet.newlines.contains($0)
                          && !($0.value >= 0xF700 && $0.value <= 0xF8FF)
                  }),
                  let columnID = browser.activeColumn?.id
            else {
                return false
            }

            let prefix = typeAhead.append(chars)
            let visibleEntries = rows.compactMap { row -> FileEntry? in
                if case .entry(let entry) = row.content { return entry }
                return nil
            }
            guard let matched = TypeAheadController.match(
                prefix: prefix,
                in: visibleEntries,
                showsExtension: app.settings.showFileExtensions
            ) else {
                return true
            }
            browser.updateSelection([matched.url], in: columnID)
            if let idx = indexForPath(matched.canonicalPath) {
                tableView?.scrollRowToVisible(idx)
            }
            return true
        }

        // MARK: - Drag & Drop

        func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> (any NSPasteboardWriting)? {
            guard app?.renamingContext == nil, row >= 0, row < rows.count else { return nil }
            if case .entry(let entry) = rows[row].content {
                return entry.url as NSURL
            }
            return nil
        }

        func tableView(
            _ tableView: NSTableView,
            validateDrop info: any NSDraggingInfo,
            proposedRow row: Int,
            proposedDropOperation dropOperation: NSTableView.DropOperation
        ) -> NSDragOperation {
            let pb = info.draggingPasteboard
            guard pb.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
                || pb.types?.contains(NSPasteboard.PasteboardType(FileDragItem.multiFileType)) == true
            else {
                return []
            }

            if dropOperation == .on, row >= 0, row < rows.count,
               case .entry(let entry) = rows[row].content,
               entry.isBrowsableDirectory {
                return NSEvent.modifierFlags.contains(.option) ? .copy : .move
            }

            tableView.setDropRow(-1, dropOperation: .on)
            return NSEvent.modifierFlags.contains(.option) ? .copy : .move
        }

        func tableView(
            _ tableView: NSTableView,
            acceptDrop info: any NSDraggingInfo,
            row: Int,
            dropOperation: NSTableView.DropOperation
        ) -> Bool {
            guard let app, let browser else { return false }
            let targetDir: URL
            if dropOperation == .on, row >= 0, row < rows.count,
               case .entry(let entry) = rows[row].content,
               entry.isBrowsableDirectory {
                targetDir = entry.url
            } else {
                targetDir = directory
            }

            let urls = extractDraggedFileURLs(from: info.draggingPasteboard)
            guard !urls.isEmpty else { return false }

            let flags = NSEvent.modifierFlags
            let mode = FileTransferEngine.resolveDropMode(
                sources: urls,
                destinationDirectory: targetDir,
                optionPressed: flags.contains(.option),
                commandPressed: flags.contains(.command)
            )
            switch mode {
            case .move:
                app.actions.moveFiles(urls, into: targetDir, in: browser)
            case .copy:
                app.actions.copyFiles(urls, into: targetDir, in: browser, allowSameDirectory: true)
            }
            return true
        }

        private func extractDraggedFileURLs(from pasteboard: NSPasteboard) -> [URL] {
            if let urls = pasteboard.readObjects(
                forClasses: [NSURL.self],
                options: [.urlReadingFileURLsOnly: true]
            ) as? [URL], !urls.isEmpty {
                return urls
            }
            let multiType = NSPasteboard.PasteboardType(FileDragItem.multiFileType)
            if let paths = pasteboard.propertyList(forType: multiType) as? [String] {
                return paths.map { URL(fileURLWithPath: $0) }
            }
            return []
        }

        // MARK: - Context Menus

        func makeMenu(for event: NSEvent) -> NSMenu? {
            guard let tableView, let app, let browser else { return nil }
            activateDualPaneIfNeeded()
            let point = tableView.convert(event.locationInWindow, from: nil)
            let row = tableView.row(at: point)
            if row >= 0, row < rows.count, case .entry(let entry) = rows[row].content {
                return buildEntryMenu(for: entry, app: app, browser: browser)
            }
            return buildBackgroundMenu(app: app, browser: browser)
        }

        private func buildEntryMenu(for entry: FileEntry, app: AppState, browser: BrowserModel) -> NSMenu {
            let menu = NSMenu()
            let resolvedTargets = browser.targetEntries(for: entry, in: browser.activeColumn)
            let settings = app.settings

            if let tab, tab.isDualPane, let pane {
                let copyTitle = pane == .left ? String(localized: "复制到右栏") : String(localized: "复制到左栏")
                let moveTitle = pane == .left ? String(localized: "移动到右栏") : String(localized: "移动到左栏")
                menu.addItem(makeMenuItem(copyTitle) { [weak self] in
                    self?.transferToOtherPane(targets: resolvedTargets, from: pane, move: false)
                })
                menu.addItem(makeMenuItem(moveTitle) { [weak self] in
                    self?.transferToOtherPane(targets: resolvedTargets, from: pane, move: true)
                })
                menu.addItem(.separator())
            }

            let items = settings.contextMenuItems.filter(\.isEnabled).filter { item in
                switch item.id {
                case .openWithCommand:
                    return entry.isBrowsableDirectory && settings.openCommands.contains(where: \.isRunnable)
                case .addToFavorites:
                    return entry.isBrowsableDirectory
                case .copy, .cut:
                    return !resolvedTargets.isEmpty
                case .newFolderWithSelection, .finderTags, .share, .airDrop:
                    return resolvedTargets.contains { $0.url.isFileURL }
                case .quickActions:
                    return !QuickActionService.availableCategories(for: resolvedTargets).isEmpty
                case .unzip:
                    return resolvedTargets.count == 1 && ArchiveExtractor.canExtract(entry.url)
                default:
                    return true
                }
            }

            let visibleIDs = items.map(\.id)

            for (index, item) in items.enumerated() {
                if ContextMenuItemID.needsDivider(before: index, in: visibleIDs) {
                    menu.addItem(.separator())
                }
                switch item.id {
                case .open:
                    menu.addItem(makeMenuItem(String(localized: "打开")) {
                        app.actions.open(resolvedTargets, in: browser)
                    })
                case .openWith:
                    let sub = NSMenu()
                    let applications = app.actions.applications(for: entry)
                    for application in applications.prefix(12) {
                        let title = application.deletingPathExtension().lastPathComponent
                        sub.addItem(makeMenuItem(title) {
                            app.actions.open(entry, with: application)
                        })
                    }
                    if applications.isEmpty {
                        let empty = NSMenuItem(title: String(localized: "没有可用的应用"), action: nil, keyEquivalent: "")
                        empty.isEnabled = false
                        sub.addItem(empty)
                    }
                    sub.addItem(.separator())
                    sub.addItem(makeMenuItem(String(localized: "其他…")) { [weak self] in
                        self?.chooseApplication(for: entry, app: app)
                    })
                    let parent = NSMenuItem(title: String(localized: "打开方式"), action: nil, keyEquivalent: "")
                    parent.submenu = sub
                    menu.addItem(parent)
                case .openWithCommand:
                    let sub = NSMenu()
                    for command in settings.openCommands.filter(\.isRunnable) {
                        let title = command.name.isEmpty ? command.command : command.name
                        sub.addItem(makeMenuItem(title) {
                            app.actions.runOpenCommand(command.command, in: entry.url)
                        })
                    }
                    let parent = NSMenuItem(title: String(localized: "用命令打开"), action: nil, keyEquivalent: "")
                    parent.submenu = sub
                    menu.addItem(parent)
                case .addToFavorites:
                    if settings.isFavorite(entry.url) {
                        menu.addItem(makeMenuItem(String(localized: "从收藏中移除")) { settings.removeFavorite(entry.url) })
                    } else {
                        menu.addItem(makeMenuItem(String(localized: "添加到收藏")) { settings.addFavorite(entry.url) })
                    }
                case .quickLook:
                    menu.addItem(makeMenuItem(String(localized: "快速查看")) { app.actions.preview(entry) })
                case .revealInFinder:
                    menu.addItem(makeMenuItem(String(localized: "在访达中显示")) { app.actions.revealInFinder(entry) })
                case .getInfo:
                    menu.addItem(makeMenuItem(String(localized: "显示简介")) { app.openInspector(for: entry, in: browser) })
                case .copy:
                    let title = resolvedTargets.count > 1 ? String(localized: "拷贝（\(resolvedTargets.count) 项）") : String(localized: "拷贝")
                    menu.addItem(makeMenuItem(title) {
                        app.actions.copyItems(resolvedTargets.map(\.url))
                    })
                case .cut:
                    let title = resolvedTargets.count > 1 ? String(localized: "剪切（\(resolvedTargets.count) 项）") : String(localized: "剪切")
                    menu.addItem(makeMenuItem(title) {
                        app.actions.cutItems(resolvedTargets.map(\.url))
                    })
                case .rename:
                    menu.addItem(makeMenuItem(String(localized: "重新命名")) { app.beginRenaming(entry, in: browser) })
                case .duplicate:
                    menu.addItem(makeMenuItem(String(localized: "复制副本")) { app.actions.duplicate(resolvedTargets, in: browser) })
                case .newFolderWithSelection:
                    let title = resolvedTargets.count > 1 ? String(localized: "用所选项目新建文件夹（\(resolvedTargets.count) 项）") : String(localized: "用所选项目新建文件夹")
                    menu.addItem(makeMenuItem(title) {
                        app.createFolderWithSelection(resolvedTargets, anchorEntry: entry, targetBrowser: browser)
                    })
                case .copyPath:
                    let title = resolvedTargets.count > 1 ? String(localized: "拷贝路径（\(resolvedTargets.count) 项）") : String(localized: "拷贝路径")
                    menu.addItem(makeMenuItem(title) { app.actions.copyPaths(resolvedTargets) })
                case .finderTags:
                    let fileTargets = resolvedTargets.filter { $0.url.isFileURL }
                    let sub = NSMenu()
                    for option in FinderTagOption.standardTags {
                        let allHaveTag = !fileTargets.isEmpty && fileTargets.allSatisfy { $0.tagNames.contains(option.name) }
                        let tagItem = makeMenuItem(option.name) {
                            app.actions.setFinderTag(option.name, enabled: !allHaveTag, for: fileTargets, in: browser)
                        }
                        tagItem.state = allHaveTag ? .on : .off
                        tagItem.image = option.dotImage
                        sub.addItem(tagItem)
                    }
                    if fileTargets.contains(where: { !$0.tagNames.isEmpty }) {
                        sub.addItem(.separator())
                        sub.addItem(makeMenuItem(String(localized: "清除所有标签")) {
                            app.actions.clearFinderTags(for: fileTargets, in: browser)
                        })
                    }
                    let title = fileTargets.count > 1 ? String(localized: "标签（\(fileTargets.count) 项）") : String(localized: "标签")
                    let parent = NSMenuItem(title: title, action: nil, keyEquivalent: "")
                    parent.submenu = sub
                    menu.addItem(parent)
                case .quickActions:
                    let categories = QuickActionService.availableCategories(for: resolvedTargets)
                    if categories.contains(.image) {
                        let sub = NSMenu()
                        sub.addItem(makeMenuItem(String(localized: "向左旋转")) {
                            app.actions.rotateImages(resolvedTargets, clockwise: false, in: browser)
                        })
                        sub.addItem(makeMenuItem(String(localized: "向右旋转")) {
                            app.actions.rotateImages(resolvedTargets, clockwise: true, in: browser)
                        })
                        if !ImageExportFormat.supportedFormats.isEmpty {
                            let convertSub = NSMenu()
                            for format in ImageExportFormat.supportedFormats {
                                convertSub.addItem(makeMenuItem(String(localized: "转换为 \(format.displayName)")) {
                                    app.actions.convertImages(resolvedTargets, to: format, in: browser)
                                })
                            }
                            let convertItem = NSMenuItem(title: String(localized: "转换格式"), action: nil, keyEquivalent: "")
                            convertItem.submenu = convertSub
                            sub.addItem(convertItem)
                        }
                        sub.addItem(makeMenuItem(String(localized: "清除元数据（EXIF/位置）")) {
                            app.actions.stripImageMetadata(resolvedTargets, in: browser)
                        })
                        if resolvedTargets.count == 1, let single = resolvedTargets.first {
                            sub.addItem(.separator())
                            sub.addItem(makeMenuItem(String(localized: "设为桌面壁纸")) {
                                app.actions.setDesktopWallpaper(single, preferredWindow: AppWindows.shared.window(for: app))
                            })
                        }
                        let title = resolvedTargets.count > 1 ? String(localized: "快捷操作（\(resolvedTargets.count) 项）") : String(localized: "快捷操作")
                        let parent = NSMenuItem(title: title, action: nil, keyEquivalent: "")
                        parent.submenu = sub
                        menu.addItem(parent)
                    }
                case .showInTerminal:
                    menu.addItem(makeMenuItem(String(localized: "在终端中打开")) { app.actions.openInTerminal(entry) })
                case .compress:
                    menu.addItem(makeMenuItem(String(localized: "压缩")) { app.actions.compress(resolvedTargets.map(\.url), in: browser) })
                case .unzip:
                    menu.addItem(makeMenuItem(String(localized: "浏览压缩包内容…")) { app.browsingArchiveEntry = entry })
                    menu.addItem(makeMenuItem(String(localized: "解压缩")) { app.actions.extractArchive(entry, in: browser) })
                case .share:
                    let title = resolvedTargets.count > 1 ? String(localized: "共享（\(resolvedTargets.count) 项）…") : String(localized: "共享…")
                    menu.addItem(makeMenuItem(title) {
                        app.actions.share(resolvedTargets, preferredWindow: AppWindows.shared.window(for: app))
                    })
                case .airDrop:
                    let title = resolvedTargets.count > 1 ? String(localized: "隔空投送（\(resolvedTargets.count) 项）") : String(localized: "隔空投送")
                    let airDropItem = makeMenuItem(title) {
                        app.actions.sendViaAirDrop(resolvedTargets, preferredWindow: AppWindows.shared.window(for: app))
                    }
                    airDropItem.isEnabled = app.actions.canAirDrop(resolvedTargets)
                    menu.addItem(airDropItem)
                case .moveToTrash:
                    let title = resolvedTargets.count > 1 ? String(localized: "移到废纸篓（\(resolvedTargets.count) 项）") : String(localized: "移到废纸篓")
                    menu.addItem(makeMenuItem(title) { app.actions.moveToTrash(resolvedTargets, in: browser) })
                case .deleteImmediately:
                    let title = resolvedTargets.count > 1 ? String(localized: "立即删除（\(resolvedTargets.count) 项）…") : String(localized: "立即删除…")
                    menu.addItem(makeMenuItem(title) { app.requestPermanentDelete(resolvedTargets, in: browser) })
                }
            }
            return menu
        }

        private func buildBackgroundMenu(app: AppState, browser: BrowserModel) -> NSMenu {
            let menu = NSMenu()
            let currentDir = directory

            menu.addItem(makeMenuItem(String(localized: "新建文件夹")) {
                app.actions.createFolder(in: currentDir, in: browser)
            })

            let newFileSub = NSMenu()
            for template in FileTemplate.allCases {
                newFileSub.addItem(makeMenuItem(template.title) {
                    app.createFile(template: template, in: currentDir, targetBrowser: browser)
                })
            }
            let newFileItem = NSMenuItem(title: String(localized: "新建文件"), action: nil, keyEquivalent: "")
            newFileItem.submenu = newFileSub
            menu.addItem(newFileItem)

            if app.clipboard.hasCopiedFiles {
                menu.addItem(.separator())
                menu.addItem(makeMenuItem(String(localized: "粘贴")) {
                    app.paste(into: currentDir, targetBrowser: browser)
                })
                menu.addItem(makeMenuItem(String(localized: "将项目移动到此处")) {
                    app.actions.moveClipboardItems(into: currentDir, in: browser)
                })
            } else if app.clipboard.canPasteAsFile {
                menu.addItem(.separator())
                menu.addItem(makeMenuItem(String(localized: "将剪贴板内容粘贴为文件")) {
                    app.pasteClipboardAsFile(in: currentDir, targetBrowser: browser)
                })
            }

            menu.addItem(.separator())
            menu.addItem(makeMenuItem(String(localized: "刷新")) { browser.reloadAll() })
            menu.addItem(makeMenuItem(String(localized: "在终端中打开")) { app.actions.openInTerminal(directory: currentDir) })
            menu.addItem(.separator())
            let toggleHiddenTitle = app.settings.showHiddenFiles ? String(localized: "隐藏隐藏文件") : String(localized: "显示隐藏文件")
            menu.addItem(makeMenuItem(toggleHiddenTitle) {
                app.settings.showHiddenFiles.toggle()
            })
            return menu
        }

        private func makeMenuItem(_ title: String, action: @escaping @MainActor () -> Void) -> NSMenuItem {
            let item = FileListClosureMenuItem(title: title, handler: action)
            return item
        }

        private func transferToOtherPane(targets: [FileEntry], from currentPane: TabItem.Pane, move: Bool) {
            guard let tab, let app, let browser else { return }
            let targetBrowser = currentPane == .left ? tab.rightBrowser : tab.leftBrowser
            guard let destinationDirectory = targetBrowser.activeDirectory ?? targetBrowser.rootURL else { return }
            let urls = targets.map(\.url)
            if move {
                app.actions.moveFiles(urls, into: destinationDirectory, in: targetBrowser, sourceBrowser: browser)
            } else {
                app.actions.copyFiles(urls, into: destinationDirectory, in: targetBrowser, allowSameDirectory: true)
            }
        }

        private func chooseApplication(for entry: FileEntry, app: AppState) {
            let panel = NSOpenPanel()
            panel.title = String(localized: "选择用于打开“\(entry.name)”的应用")
            panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
            panel.allowedContentTypes = [.application]
            panel.allowsMultipleSelection = false
            panel.canChooseDirectories = false
            panel.canChooseFiles = true
            guard panel.runModal() == .OK, let application = panel.url else { return }
            app.actions.open(entry, with: application)
        }
    }
}

private final class FileListClosureMenuItem: NSMenuItem {
    private let handler: @MainActor () -> Void

    init(title: String, handler: @escaping @MainActor () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(invokeHandler), keyEquivalent: "")
        self.target = self
    }

    required init(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    @objc private func invokeHandler() {
        MainActor.assumeIsolated {
            handler()
        }
    }
}

private final class FileListNSTableView: NSTableView {
    weak var coordinator: FileListTableView.Coordinator?

    override func mouseDown(with event: NSEvent) {
        coordinator?.activateDualPaneIfNeeded()
        super.mouseDown(with: event)
    }

    override func becomeFirstResponder() -> Bool {
        coordinator?.activateDualPaneIfNeeded()
        return super.becomeFirstResponder()
    }

    override func keyDown(with event: NSEvent) {
        if coordinator?.handleKeyDown(event) == true {
            return
        }
        super.keyDown(with: event)
    }

    override func selectAll(_ sender: Any?) {
        coordinator?.selectAllEntries()
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        coordinator?.makeMenu(for: event)
    }
}

private final class FileListTableRowView: NSTableRowView {
    var isAlternatingRow = false

    override func drawBackground(in dirtyRect: NSRect) {
        super.drawBackground(in: dirtyRect)
        if !isSelected && isAlternatingRow {
            NSColor.labelColor.withAlphaComponent(0.025).setFill()
            dirtyRect.fill()
        }
    }
}

private final class FileListLoadingCellView: NSTableCellView {
    private let spinner = NSProgressIndicator()
    private let label = NSTextField(labelWithString: String(localized: "正在读取…"))
    private var depth: Int = 0
    private var horizontalInset: CGFloat = 10

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        spinner.style = .spinning
        spinner.controlSize = .mini
        spinner.isIndeterminate = true
        spinner.startAnimation(nil)

        label.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        label.textColor = .secondaryLabelColor
        label.lineBreakMode = .byTruncatingTail

        addSubview(spinner)
        addSubview(label)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(depth: Int, horizontalInset: CGFloat) {
        self.depth = depth
        self.horizontalInset = horizontalInset
        spinner.startAnimation(nil)
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let x = horizontalInset + CGFloat(depth) * 16 + 15
        let h = bounds.height
        spinner.frame = NSRect(x: x, y: (h - 12) / 2, width: 12, height: 12)
        label.sizeToFit()
        label.frame = NSRect(
            x: x + 18,
            y: (h - label.frame.height) / 2,
            width: max(0, bounds.width - x - 24),
            height: label.frame.height
        )
    }
}

private final class FileListRowCellView: NSTableCellView, NSTextFieldDelegate {
    private static let chevronRightImage: NSImage? = {
        let cfg = NSImage.SymbolConfiguration(pointSize: 8, weight: .bold)
        return NSImage(systemSymbolName: "chevron.right", accessibilityDescription: nil)?.withSymbolConfiguration(cfg)
    }()
    private static let chevronDownImage: NSImage? = {
        let cfg = NSImage.SymbolConfiguration(pointSize: 8, weight: .bold)
        return NSImage(systemSymbolName: "chevron.down", accessibilityDescription: nil)?.withSymbolConfiguration(cfg)
    }()

    private let disclosureButton = NSButton()
    private let iconImageView = NSImageView()
    private let nameLabel = NSTextField(labelWithString: "")
    private let tagDotsView = FinderTagDotsNSView()
    private let dateLabel = NSTextField(labelWithString: "")
    private let sizeLabel = NSTextField(labelWithString: "")
    private let kindLabel = NSTextField(labelWithString: "")

    private var renameField: NSTextField?
    private var renamingEntryPath: String?
    private var renameFinished = false
    private var renameCommitting = false
    private var renameSuppressBlur = false
    private var onToggleExpand: (() -> Void)?
    private var onRenameCommit: ((String) -> Bool)?
    private var onRenameCancel: (() -> Void)?

    var activeUnfinishedRenamePath: String? {
        guard renameField != nil, !renameFinished else { return nil }
        return renamingEntryPath
    }

    func cancelRenameDueToRemoval() {
        guard renameField != nil, !renameFinished else {
            removeRenameFieldIfNeeded()
            return
        }
        renameFinished = true
        let cancel = onRenameCancel
        removeRenameFieldIfNeeded()
        DispatchQueue.main.async {
            cancel?()
        }
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        if renameField != nil && !renameFinished {
            cancelRenameDueToRemoval()
        } else {
            removeRenameFieldIfNeeded()
        }
    }

    private var depth: Int = 0
    private var iconDimension: CGFloat = 16
    private var columnLayout = FileListTableLayout(
        horizontalInset: 10,
        columnHandleWidth: 7,
        columns: FileListColumnLayout.compute(
            availableWidth: 800,
            preferredDateWidth: 140,
            preferredSizeWidth: 84,
            preferredKindWidth: 110
        )
    )

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)

        disclosureButton.isBordered = false
        disclosureButton.bezelStyle = .inline
        disclosureButton.imagePosition = .imageOnly
        disclosureButton.imageScaling = .scaleNone
        disclosureButton.target = self
        disclosureButton.action = #selector(disclosureClicked)

        iconImageView.imageScaling = .scaleProportionallyUpOrDown

        nameLabel.font = .systemFont(ofSize: 13)
        nameLabel.lineBreakMode = .byTruncatingMiddle
        nameLabel.maximumNumberOfLines = 1
        nameLabel.cell?.truncatesLastVisibleLine = true

        let monoFont = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        dateLabel.font = monoFont
        dateLabel.alignment = .left
        dateLabel.lineBreakMode = .byClipping
        dateLabel.maximumNumberOfLines = 1

        sizeLabel.font = monoFont
        sizeLabel.alignment = .right
        sizeLabel.lineBreakMode = .byClipping
        sizeLabel.maximumNumberOfLines = 1

        kindLabel.font = .systemFont(ofSize: 12)
        kindLabel.alignment = .left
        kindLabel.lineBreakMode = .byTruncatingTail
        kindLabel.maximumNumberOfLines = 1

        addSubview(disclosureButton)
        addSubview(iconImageView)
        addSubview(nameLabel)
        addSubview(tagDotsView)
        addSubview(dateLabel)
        addSubview(sizeLabel)
        addSubview(kindLabel)
        applyColors()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var backgroundStyle: NSView.BackgroundStyle {
        didSet {
            if oldValue != backgroundStyle {
                applyColors()
            }
        }
    }

    private func applyColors() {
        let emphasized = backgroundStyle == .emphasized
        nameLabel.textColor = emphasized ? .white : .labelColor
        let secondary: NSColor = emphasized ? NSColor.white.withAlphaComponent(0.85) : .secondaryLabelColor
        dateLabel.textColor = secondary
        sizeLabel.textColor = secondary
        kindLabel.textColor = secondary
        disclosureButton.contentTintColor = secondary
    }

    func configure(
        entry: FileEntry,
        depth: Int,
        isExpanded: Bool,
        isCut: Bool,
        isRenaming: Bool,
        layout: FileListTableLayout,
        appearance: FileListAppearance,
        onToggleExpand: @escaping () -> Void,
        onRenameCommit: @escaping (String) -> Bool,
        onRenameCancel: @escaping () -> Void
    ) {
        self.depth = depth
        self.iconDimension = appearance.iconSize.dimension
        self.columnLayout = layout
        self.onToggleExpand = onToggleExpand
        self.onRenameCommit = onRenameCommit
        self.onRenameCancel = onRenameCancel

        alphaValue = isCut ? 0.45 : (entry.isHidden ? 0.6 : 1.0)

        if entry.isBrowsableDirectory {
            disclosureButton.isHidden = false
            disclosureButton.image = isExpanded ? Self.chevronDownImage : Self.chevronRightImage
        } else {
            disclosureButton.isHidden = true
        }

        iconImageView.image = IconProvider.icon(for: entry)
        nameLabel.stringValue = entry.displayName(includingExtension: appearance.showFileExtensions)
        tagDotsView.tagNames = entry.tagNames
        tagDotsView.isHidden = isRenaming || tagDotsView.colors.isEmpty
        dateLabel.stringValue = listDateText(
            entry.modificationDate,
            style: appearance.dateFormatStyle,
            compact: layout.columns.usesCompactDate
        )
        sizeLabel.stringValue = listSizeText(for: entry)
        kindLabel.stringValue = listKindText(for: entry)

        if isRenaming {
            nameLabel.isHidden = true
            attachRenameFieldIfNeeded(for: entry)
        } else {
            nameLabel.isHidden = false
            removeRenameFieldIfNeeded()
        }

        applyColors()
        needsLayout = true
    }

    func applyLayout(_ layout: FileListTableLayout) {
        guard columnLayout != layout else { return }
        columnLayout = layout
        needsLayout = true
    }

    @objc private func disclosureClicked() {
        onToggleExpand?()
    }

    private func attachRenameFieldIfNeeded(for entry: FileEntry) {
        if let existing = renameField, renamingEntryPath == entry.canonicalPath {
            if existing.window?.firstResponder !== existing.currentEditor() {
                focusRenameField(existing, for: entry)
            }
            return
        }
        if renameField != nil {
            removeRenameFieldIfNeeded()
        }
        let field = NSTextField()
        field.stringValue = entry.name
        field.isBordered = true
        field.isBezeled = true
        field.bezelStyle = .roundedBezel
        field.focusRingType = .default
        field.drawsBackground = true
        field.backgroundColor = .textBackgroundColor
        field.textColor = .labelColor
        field.font = .systemFont(ofSize: 13)
        field.alignment = .left
        field.lineBreakMode = .byTruncatingMiddle
        field.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        field.delegate = self

        renamingEntryPath = entry.canonicalPath
        renameFinished = false
        renameCommitting = false
        renameSuppressBlur = false
        addSubview(field)
        renameField = field
        focusRenameField(field, for: entry)
    }

    private func focusRenameField(_ field: NSTextField, for entry: FileEntry) {
        let range = InlineRenameField.initialSelectionRange(
            for: entry.name,
            isDirectory: entry.isBrowsableDirectory
        )
        DispatchQueue.main.async { [weak field] in
            guard let field, let window = field.window else { return }
            window.makeFirstResponder(field)
            if let editor = field.currentEditor() as? NSTextView {
                let maxLength = (editor.string as NSString).length
                let safeLoc = min(range.location, maxLength)
                let safeLen = min(range.length, maxLength - safeLoc)
                editor.selectedRange = NSRange(location: safeLoc, length: safeLen)
            }
        }
    }

    private func removeRenameFieldIfNeeded() {
        renamingEntryPath = nil
        guard let field = renameField else { return }
        field.delegate = nil
        field.removeFromSuperview()
        renameField = nil
    }

    func controlTextDidChange(_ obj: Notification) {
        renameSuppressBlur = false
    }

    func control(
        _ control: NSControl,
        textView: NSTextView,
        doCommandBy commandSelector: Selector
    ) -> Bool {
        if commandSelector == #selector(NSResponder.insertNewline(_:)) {
            commitRename(control)
            return true
        }
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            renameFinished = true
            onRenameCancel?()
            return true
        }
        return false
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        guard !renameFinished, !renameCommitting, !renameSuppressBlur,
              let field = obj.object as? NSTextField
        else { return }
        commitRename(field)
    }

    private func commitRename(_ control: NSControl) {
        guard !renameFinished, !renameCommitting else { return }
        renameCommitting = true
        let succeeded = onRenameCommit?(control.stringValue) ?? true
        renameCommitting = false
        if succeeded {
            renameFinished = true
            renameSuppressBlur = false
        } else {
            renameSuppressBlur = true
            DispatchQueue.main.async { [weak control] in
                guard let control, let window = control.window else { return }
                window.makeFirstResponder(control)
            }
        }
    }

    override func layout() {
        super.layout()
        let w = bounds.width
        let h = bounds.height
        let inset = columnLayout.horizontalInset
        let gap = columnLayout.columnHandleWidth
        let cols = columnLayout.columns

        let textH: CGFloat = 16
        let textY = floor((h - textH) / 2)

        var cursorX = w - inset
        if cols.showsKind {
            kindLabel.isHidden = false
            cursorX -= cols.kindWidth
            kindLabel.frame = NSRect(x: cursorX, y: textY, width: cols.kindWidth, height: textH)
            cursorX -= gap
        } else {
            kindLabel.isHidden = true
        }

        if cols.showsSize {
            sizeLabel.isHidden = false
            cursorX -= cols.sizeWidth
            sizeLabel.frame = NSRect(x: cursorX, y: textY, width: cols.sizeWidth, height: textH)
            cursorX -= gap
        } else {
            sizeLabel.isHidden = true
        }

        if cols.showsDate {
            dateLabel.isHidden = false
            cursorX -= cols.dateWidth
            dateLabel.frame = NSRect(x: cursorX, y: textY, width: cols.dateWidth, height: textH)
            cursorX -= gap
        } else {
            dateLabel.isHidden = true
        }

        let nameRight = max(inset + 40, cursorX - 4)

        var x = inset + CGFloat(depth) * 16
        disclosureButton.frame = NSRect(x: x, y: floor((h - 12) / 2), width: 12, height: 12)
        x += 12 + 5

        iconImageView.frame = NSRect(
            x: x,
            y: floor((h - iconDimension) / 2),
            width: iconDimension,
            height: iconDimension
        )
        x += iconDimension + 5

        let availNameWidth = max(0, nameRight - x)
        if let renameField {
            let fieldH: CGFloat = min(h - 2, 20)
            renameField.frame = NSRect(x: x, y: floor((h - fieldH) / 2), width: availNameWidth, height: fieldH)
        } else {
            let nameH: CGFloat = 17
            let nameY = floor((h - nameH) / 2)
            if tagDotsView.isHidden {
                nameLabel.frame = NSRect(x: x, y: nameY, width: availNameWidth, height: nameH)
            } else {
                let dotsWidth = tagDotsView.intrinsicWidth
                let dotsGap: CGFloat = 5
                let maxLabelW = max(0, availNameWidth - dotsWidth - dotsGap)
                // 使用 cellSize 而非 intrinsicContentSize：后者会扣除 NSTextField 的 alignmentRectInsets（左右各 2pt），
                // 直接赋给 frame.width 会导致所有文件名比实际渲染宽度窄 4pt 而被异常截断。
                let neededW = ceil(
                    nameLabel.cell?.cellSize(
                        forBounds: NSRect(x: 0, y: 0, width: .greatestFiniteMagnitude, height: nameH)
                    ).width ?? nameLabel.fittingSize.width
                )
                let labelW = min(maxLabelW, neededW)
                nameLabel.frame = NSRect(x: x, y: nameY, width: labelW, height: nameH)
                tagDotsView.frame = NSRect(
                    x: x + labelW + dotsGap,
                    y: floor((h - 9) / 2),
                    width: dotsWidth,
                    height: 9
                )
            }
        }
    }
}

private final class FinderTagDotsNSView: NSView {
    var colors: [NSColor] = []

    var tagNames: [String] = [] {
        didSet {
            guard tagNames != oldValue else { return }
            colors = Array(tagNames.compactMap(FinderTagOption.nsColor(forTagName:)).prefix(3))
            needsDisplay = true
        }
    }

    var intrinsicWidth: CGFloat {
        guard !colors.isEmpty else { return 0 }
        return 7.5 + CGFloat(colors.count - 1) * 5.0 + 1.5
    }

    override func draw(_ dirtyRect: NSRect) {
        guard !colors.isEmpty else { return }
        let diameter: CGFloat = 7.5
        let step: CGFloat = 5.0
        let y = (bounds.height - diameter) / 2
        let strokeColor = NSColor.controlBackgroundColor

        for (index, color) in colors.enumerated() {
            let rect = NSRect(x: 0.75 + CGFloat(index) * step, y: y, width: diameter, height: diameter)
            let path = NSBezierPath(ovalIn: rect)
            color.setFill()
            path.fill()
            strokeColor.setStroke()
            path.lineWidth = 0.75
            path.stroke()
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
