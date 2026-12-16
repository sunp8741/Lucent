import Foundation
import Observation
/// 列式浏览的状态机：维护若干“列”，每列对应一个目录。
/// 选中文件夹时自动在其右侧追加一列；选中文件时丢弃更深的列。
@MainActor
@Observable
final class BrowserModel {

    struct Column: Identifiable {
        let id: UUID
        let url: URL
        var entries: [FileEntry] = []
        var isLoading = true
        var errorMessage: String?
        var selection: Set<URL> = []
        /// 一次性请求：视图需要把该条目滚动到可见区域（例如“在访达中显示”之后）。
        var scrollRequest: URL?
        var loadGeneration = 0
        /// 分栏视图中该子列是否已记入高频访问，避免在父子列间反复点击虚增计数。
        var hasRecordedVisit = false

        init(url: URL) {
            self.id = UUID()
            self.url = url
        }
    }

    private(set) var columns: [Column] = []
    private(set) var rootURL: URL?
    private(set) var history: [URL] = []
    private(set) var historyIndex = -1
    var activeColumnID: UUID?
    /// 请求视图把键盘焦点移动到某一列（菜单命令使用）。
    var focusRequest: UUID?
    /// 是否在单选目录时自动在右侧追加新列。双栏模式下为 false（单列浏览，双击进入）。
    var allowsColumnExpansion: Bool = true
    /// 当前显示形态。非分栏视图只渲染第一列。
    var viewMode: ViewMode = .list
    var sortDescriptor = FileSortDescriptor()

    @ObservationIgnored private let loader: DirectoryLoader
    @ObservationIgnored private let settings: AppSettings

    init(loader: DirectoryLoader = .shared, settings: AppSettings = .shared) {
        self.loader = loader
        self.settings = settings
    }

    // MARK: - Derived state

    var activeColumn: Column? {
        if let activeColumnID, let column = columns.first(where: { $0.id == activeColumnID }) {
            return column
        }
        return columns.last
    }

    var activeSelection: FileEntry? {
        guard let column = activeColumn, !column.selection.isEmpty else { return nil }
        // 多选时按可见顺序取第一个，作为预览、重命名等单项目操作的落点。
        // 用路径比较而不是 URL 相等：选中项可能来自 reveal 等外部来源，
        // 前缀可能是 /var 而目录读取结果是 /private/var。
        return visibleEntries.first { entry in
            column.selection.contains { $0.hasSameFileLocation(as: entry.url) }
        } ?? column.entries.first { entry in
            column.selection.contains { $0.hasSameFileLocation(as: entry.url) }
        }
    }

    /// 当前列的全部选中条目，按可见顺序排列，供批量文件操作使用。
    var activeSelectionEntries: [FileEntry] {
        guard let column = activeColumn, !column.selection.isEmpty else { return [] }
        let selected = column.selection
        let ordered = visibleEntries
        let hits = ordered.filter { entry in
            selected.contains { $0.hasSameFileLocation(as: entry.url) }
        }
        if !hits.isEmpty {
            return hits
        }
        return column.entries.filter { entry in
            selected.contains { $0.hasSameFileLocation(as: entry.url) }
        }
    }

    /// 右键操作目标集合：若目标条目属于选区则返回整批选中项，否则只返回该条目。
    func targetEntries(for entry: FileEntry, in column: Column? = nil) -> [FileEntry] {
        guard let targetColumn = column ?? activeColumn else { return [entry] }
        let selected = targetColumn.selection
        guard selected.contains(where: { $0.hasSameFileLocation(as: entry.url) }) else {
            return [entry]
        }

        let ordered = targetColumn.id == activeColumn?.id
            ? visibleEntries
            : targetColumn.entries
        let hits = ordered.filter { candidate in
            selected.contains { $0.hasSameFileLocation(as: candidate.url) }
        }
        return hits.isEmpty ? [entry] : hits
    }

    /// 当前列的全部选中项，按可见顺序排列，供拖拽等批量操作使用。
    var activeSelectionURLs: [URL] {
        activeSelectionEntries.map(\.url)
    }

    /// 全选当前可见条目（列表中包含展开子项；分栏/图标视图按传入的可见条目集合）。
    func selectAll(entries: [FileEntry], in columnID: UUID? = nil) {
        let targetID = columnID ?? activeColumn?.id
        guard let targetID,
              let index = columns.firstIndex(where: { $0.id == targetID }),
              !entries.isEmpty
        else { return }
        activeColumnID = targetID
        columns[index].selection = Set(entries.map(\.url))
        if columns.count > index + 1 {
            columns.removeSubrange((index + 1)...)
        }
    }

    var activeDirectory: URL? {
        activeColumn?.url ?? rootURL
    }

    var canGoBack: Bool { historyIndex > 0 }

    var canGoForward: Bool {
        historyIndex >= 0 && historyIndex < history.count - 1
    }

    // MARK: - Navigation

    func navigate(
        to url: URL,
        recordHistory: Bool = true,
        selecting: URL? = nil,
        recordVisit: Bool = true
    ) {
        let target = url.standardizedFileURL

        if recordHistory {
            if historyIndex >= 0, historyIndex < history.count, history[historyIndex] == target {
                // 目标就是当前目录：若带有待选中项，仍需刷新一列以落选中。
                if let selecting, let index = columns.firstIndex(where: { $0.url == target }) {
                    loader.invalidate(target)
                    columns[index].isLoading = columns[index].entries.isEmpty
                    load(columns[index], selecting: selecting)
                }
                return
            }
            if historyIndex + 1 < history.count {
                history.removeSubrange((historyIndex + 1)...)
            }
            history.append(target)
            historyIndex = history.count - 1
            if recordVisit {
                settings.recordDirectoryVisit(target.path)
            }
        }

        rootURL = target
        applyStoredState(for: target)
        // 若已有缓存，先展示缓存内容避免前进/后退白屏闪烁；
        // 同时在后台静默重新读盘，校验目录是否被外部改动或删除。
        let cached = loader.cachedEntries(for: target)
        loader.invalidate(target)
        expandedDirectories.removeAll()
        childEntries.removeAll()
        loadingExpansions.removeAll()
        var column = Column(url: target)
        if let cached {
            column.entries = sortFileEntries(cached, by: sortDescriptor)
        }
        columns = [column]
        activeColumnID = column.id
        load(column, selecting: selecting)
    }

    private func applyStoredState(for url: URL) {
        let state = settings.viewState(for: url)
        // 双栏下每栏半屏宽，分栏视图会退化成单列：记忆里的分栏一律降级。
        viewMode = (!allowsColumnExpansion && state.viewMode == .columns) ? .list : state.viewMode
        sortDescriptor = FileSortDescriptor(key: state.sortKey, ascending: state.sortAscending)
    }

    /// 解析“在访达中显示”的目标：目录进入，文件/包/不存在的路径打开父目录并选中。
    static func revealTarget(for url: URL) -> (directory: URL, selecting: URL?) {
        let target = url.standardizedFileURL
        var isDirectory: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: target.path, isDirectory: &isDirectory)
        let isPackage = (try? target.resourceValues(forKeys: [.isPackageKey]).isPackage) ?? false

        if exists, isDirectory.boolValue, !isPackage {
            return (target, nil)
        }
        return (target.deletingLastPathComponent(), target)
    }

    func reveal(_ url: URL) {
        let target = Self.revealTarget(for: url)
        // 外部应用可能刚创建了目标文件，绕过目录缓存以确保能选中它。
        loader.invalidate(target.directory)
        navigate(to: target.directory, selecting: target.selecting)
    }

    func goBack() {
        guard canGoBack else { return }
        historyIndex -= 1
        navigate(to: history[historyIndex], recordHistory: false)
    }

    func goForward() {
        guard canGoForward else { return }
        historyIndex += 1
        navigate(to: history[historyIndex], recordHistory: false)
    }

    func goToParentDirectory() {
        guard let directory = activeDirectory, directory.path != "/" else { return }
        navigate(to: directory.deletingLastPathComponent())
    }

    /// 让视图把键盘焦点还给当前活动列（预览关闭后使用）。
    func requestFocusForActiveColumn() {
        guard let activeColumnID else { return }
        focusRequest = activeColumnID
    }

    /// Cmd+↑：多列时把焦点移回上一列，否则进入当前目录的上级目录。
    func focusPreviousColumn() {
        let index = columns.firstIndex { $0.id == activeColumnID } ?? (columns.count - 1)
        guard index > 0 else {
            goToParentDirectory()
            return
        }
        let target = columns[index - 1]
        activeColumnID = target.id
        focusRequest = target.id
    }

    /// 当切换为单列浏览时，将列截断到当前活动列并保留其选择。
    func collapseToActiveColumn() {
        if let activeColumnID,
           let index = columns.firstIndex(where: { $0.id == activeColumnID }) {
            columns = [columns[index]]
        } else if let last = columns.last {
            columns = [last]
            activeColumnID = last.id
        }
    }

    // MARK: - Expanded tree

    struct VisibleRow: Identifiable {
        enum Content {
            case entry(FileEntry)
            case loading(URL)
        }
        let content: Content
        let depth: Int

        var id: String {
            switch content {
            case .entry(let entry): entry.url.path
            case .loading(let url): "loading:" + url.path
            }
        }
    }

    private(set) var expandedDirectories: Set<URL> = []
    private var childEntries: [URL: [FileEntry]] = [:]
    private var loadingExpansions: Set<URL> = []

    /// 当前列的条目加上所有展开节点的子项，按展开顺序扁平化。
    var visibleRows: [VisibleRow] {
        guard let column = activeColumn else { return [] }
        var rows: [VisibleRow] = []
        for entry in column.entries {
            rows.append(VisibleRow(content: .entry(entry), depth: 0))
            appendChildren(of: entry, depth: 1, into: &rows)
        }
        return rows
    }

    /// 只含已加载的条目，供选中解析与文件操作使用。
    var visibleEntries: [FileEntry] {
        visibleRows.compactMap { row in
            if case .entry(let entry) = row.content { return entry }
            return nil
        }
    }

    private func appendChildren(of entry: FileEntry, depth: Int, into rows: inout [VisibleRow]) {
        let key = entry.url.standardizedFileURL
        guard entry.isBrowsableDirectory, expandedDirectories.contains(key) else { return }
        if let children = childEntries[key] {
            for child in children {
                rows.append(VisibleRow(content: .entry(child), depth: depth))
                appendChildren(of: child, depth: depth + 1, into: &rows)
            }
        } else if loadingExpansions.contains(key) {
            rows.append(VisibleRow(content: .loading(key), depth: depth))
        }
    }

    func isExpanded(_ url: URL) -> Bool {
        expandedDirectories.contains(url.standardizedFileURL)
    }

    func children(of url: URL) -> [FileEntry]? {
        childEntries[url.standardizedFileURL]
    }

    func toggleExpanded(_ url: URL) {
        let target = url.standardizedFileURL
        if expandedDirectories.contains(target) {
            expandedDirectories.remove(target)
            return
        }
        expandedDirectories.insert(target)
        guard !loadingExpansions.contains(target) else { return }

        // 已有缓存时先显示旧内容，同时后台重读，避免折叠期间的改动看不到。
        if childEntries[target] == nil {
            loadingExpansions.insert(target)
        }
        let loader = loader
        loader.invalidate(target)
        Task { [weak self] in
            let result = await loader.entries(for: target)
            guard let self else { return }
            self.loadingExpansions.remove(target)
            guard self.expandedDirectories.contains(target) else { return }
            switch result {
            case .success(let entries):
                self.childEntries[target] = sortFileEntries(entries, by: self.sortDescriptor)
                self.pruneSelectionToVisibleEntries()
            case .failure:
                self.childEntries.removeValue(forKey: target)
                self.expandedDirectories.remove(target)
            }
        }
    }

    /// 拖拽内容：被拖条目在选中集合里时带上整列（含展开子项）的选择，否则只拖它自己。
    func draggedURLs(for entry: FileEntry, in column: Column?) -> [URL] {
        targetEntries(for: entry, in: column).map(\.url)
    }

    /// 展开子树变化后，把已不存在的条目从选中集合里剔除。
    private func pruneSelectionToVisibleEntries() {
        guard let index = columns.firstIndex(where: { $0.id == activeColumnID }) else { return }
        let candidates = columns[index].entries + childEntries.values.flatMap { $0 }
        let valid = columns[index].selection.filter { selected in
            candidates.contains { $0.url.hasSameFileLocation(as: selected) }
        }
        if valid.count != columns[index].selection.count {
            columns[index].selection = valid
        }
    }

    /// 丢弃并以最新内容重新读取以 `url` 为根的展开子树。
    func reloadExpandedSubtree(_ url: URL) {
        let target = url.standardizedFileURL
        let affected = childEntries.keys.filter { $0.path.hasPrefix(target.path) }
        for key in affected { childEntries.removeValue(forKey: key) }

        let matching = expandedDirectories.filter { $0.path.hasPrefix(target.path) }
        guard !matching.isEmpty else { return }

        let loader = loader
        for directory in matching {
            // 目录可能已被删除或改动，必须绕过缓存重新读盘。
            loader.invalidate(directory)
            loadingExpansions.insert(directory)
            Task { [weak self] in
                let result = await loader.entries(for: directory)
                guard let self else { return }
                self.loadingExpansions.remove(directory)
                guard self.expandedDirectories.contains(directory) else { return }
                switch result {
                case .success(let entries):
                    self.childEntries[directory] = sortFileEntries(entries, by: self.sortDescriptor)
                    self.pruneSelectionToVisibleEntries()
                case .failure:
                    self.childEntries.removeValue(forKey: directory)
                    self.expandedDirectories.remove(directory)
                }
            }
        }
    }

    // MARK: - View mode & sorting

    func setViewMode(_ mode: ViewMode) {
        guard mode != viewMode else { return }

        // 从多列分栏切到其他视图时，以活动列为新的当前目录，且不新增历史记录。
        if viewMode == .columns, mode != .columns, columns.count > 1,
           let active = activeColumn {
            let target = active.url.standardizedFileURL
            rootURL = target
            if historyIndex >= 0, historyIndex < history.count {
                history[historyIndex] = target
            }
            var column = Column(url: target)
            column.selection = active.selection
            columns = [column]
            activeColumnID = column.id
            load(column)
        }

        viewMode = mode
        persistViewState()
    }

    func setSortKey(_ key: FileSortKey) {
        guard key != sortDescriptor.key else { return }
        sortDescriptor = FileSortDescriptor(key: key, ascending: true)
        resortAllColumns()
        persistViewState()
    }

    func setSortAscending(_ ascending: Bool) {
        guard ascending != sortDescriptor.ascending else { return }
        sortDescriptor.ascending = ascending
        resortAllColumns()
        persistViewState()
    }

    func toggleSortDirection() {
        sortDescriptor.ascending.toggle()
        resortAllColumns()
        persistViewState()
    }

    private func resortAllColumns() {
        for index in columns.indices {
            columns[index].entries = sortFileEntries(columns[index].entries, by: sortDescriptor)
        }
        for (key, value) in childEntries {
            childEntries[key] = sortFileEntries(value, by: sortDescriptor)
        }
    }

    private func persistViewState() {
        guard let rootURL else { return }
        settings.updateViewState(for: rootURL) { state in
            state.viewMode = viewMode
            state.sortKey = sortDescriptor.key
            state.sortAscending = sortDescriptor.ascending
        }
    }

    // MARK: - Column selection

    /// 切换当前活动列；分栏视图中首次将焦点切入子列（`index > 0`）时记录一次访问，父子列间反复切换不虚增计数。
    func setActiveColumn(_ id: UUID) {
        guard let index = columns.firstIndex(where: { $0.id == id }) else { return }
        activeColumnID = id
        if viewMode == .columns, index > 0, !columns[index].hasRecordedVisit {
            columns[index].hasRecordedVisit = true
            settings.recordDirectoryVisit(columns[index].url.path)
        }
    }

    /// 用户在某列中选择了一项或多项：更新选择、截断更深列，并在只选中一个目录时展开下一列。
    func updateSelection(_ selection: Set<URL>, in columnID: UUID) {
        guard let index = columns.firstIndex(where: { $0.id == columnID }) else { return }

        // 忽略空集合：List 在数据刷新/失焦时会回写空值，但访达式浏览不需要“点空白清空选中”。
        guard !selection.isEmpty else { return }

        setActiveColumn(columnID)

        if columns[index].selection == selection {
            return
        }

        columns[index].selection = selection

        if columns.count > index + 1 {
            columns.removeSubrange((index + 1)...)
        }

        // 双栏模式下不自动追加展开列，用户只能双击进入目录；非分栏视图同样不追加。
        guard allowsColumnExpansion, viewMode == .columns else { return }

        // 多选时不展开下一列，避免一次选中多个条目时不断追加列。
        guard selection.count == 1,
              let url = selection.first,
              let entry = columns[index].entries.first(where: { $0.url.hasSameFileLocation(as: url) }),
              entry.isBrowsableDirectory
        else { return }

        appendColumn(for: entry.url)
    }

    // MARK: - Loading

    /// 视图完成滚动后调用，清空一次性请求。
    func consumeScrollRequest(in columnID: UUID) {
        guard let index = columns.firstIndex(where: { $0.id == columnID }) else { return }
        columns[index].scrollRequest = nil
    }

    private func appendColumn(for url: URL) {
        let column = Column(url: url)
        columns.append(column)
        load(column)
    }

    private func load(_ column: Column, selecting: URL? = nil) {
        let columnID = column.id
        let url = column.url
        let loader = loader

        guard let loadIndex = columns.firstIndex(where: { $0.id == columnID }) else { return }
        columns[loadIndex].loadGeneration += 1
        let generation = columns[loadIndex].loadGeneration

        Task { [weak self] in
            let result = await loader.entries(for: url)
            guard let self, let index = self.columns.firstIndex(where: { $0.id == columnID }) else { return }
            // 忽略已被后续刷新取代的旧结果。
            guard self.columns[index].loadGeneration == generation else { return }

            switch result {
            case .success(let entries):
                let sorted = sortFileEntries(entries, by: self.sortDescriptor)
                self.columns[index].entries = sorted
                self.columns[index].errorMessage = nil
                for (key, value) in self.childEntries {
                    self.childEntries[key] = sortFileEntries(value, by: self.sortDescriptor)
                }

                // 新建/重命名后，等条目真正进入列表再落选中，避免 List 在数据刷新时把选中清空。
                if let selecting,
                   let matchingEntry = sorted.first(where: { $0.url.hasSameFileLocation(as: selecting) }) {
                    self.columns[index].selection = [matchingEntry.url]
                    self.columns[index].scrollRequest = matchingEntry.url
                    self.activeColumnID = columnID
                    self.activeColumnID = columnID
                } else {
                    // 刷新后移除已不存在的选中项，保留仍然有效的选择（含展开出来的子项）。
                    let candidates = sorted + self.childEntries.values.flatMap { $0 }
                    let valid = self.columns[index].selection.filter { selected in
                        candidates.contains { $0.url.hasSameFileLocation(as: selected) }
                    }
                    if valid.count != self.columns[index].selection.count {
                        self.columns[index].selection = valid
                        if valid.isEmpty, self.columns.count > index + 1 {
                            self.columns.removeSubrange((index + 1)...)
                        }
                    }
                }
            case .failure(let message):
                self.columns[index].entries = []
                self.columns[index].errorMessage = message
            }

            self.columns[index].isLoading = false
        }
    }

    /// 重新读取目录。`selecting` 用于新建/重命名后让新条目保持选中。
    func refreshDirectory(_ url: URL, selecting newSelection: URL? = nil) {
        loader.invalidate(url)
        guard let index = columns.firstIndex(where: {
            $0.url.standardizedFileURL == url.standardizedFileURL
        }) else { return }

        if newSelection != nil, columns.count > index + 1 {
            columns.removeSubrange((index + 1)...)
        }

        columns[index].isLoading = columns[index].entries.isEmpty
        load(columns[index], selecting: newSelection)
    }

    func reloadAll() {
        loader.invalidateAll()
        for index in columns.indices {
            columns[index].isLoading = columns[index].entries.isEmpty
            load(columns[index])
        }
    }
}
