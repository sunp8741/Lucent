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
        var entries: [FileEntry] = [] {
            didSet { entriesRevision &+= 1 }
        }
        private(set) var entriesRevision: UInt64 = 0
        var isLoading = true
        var errorMessage: String?
        var selection: Set<URL> = [] {
            didSet {
                if selection.isEmpty {
                    selectionPaths = []
                } else {
                    var paths = Set<String>(minimumCapacity: selection.count)
                    for url in selection {
                        var p = url.canonicalFilePath
                        p.makeContiguousUTF8()
                        paths.insert(p)
                    }
                    selectionPaths = paths
                }
            }
        }
        private(set) var selectionPaths: Set<String> = []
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

    private func visibleEntryIndex(for column: Column, ordered: [FileEntry]) -> [String: Int] {
        let key = VisibleRowsCacheKey(
            columnID: column.id,
            entriesRevision: column.entriesRevision,
            treeRevision: expansionRevision
        )
        if let cached = cachedVisibleEntryIndex, cached.key == key {
            return cached.index
        }
        var map = Dictionary<String, Int>(minimumCapacity: ordered.count)
        for (idx, entry) in ordered.enumerated() where map[entry.canonicalPath] == nil {
            map[entry.canonicalPath] = idx
        }
        cachedVisibleEntryIndex = (key, map)
        return map
    }

    var activeSelection: FileEntry? {
        guard let column = activeColumn, !column.selectionPaths.isEmpty else { return nil }
        let selectedPaths = column.selectionPaths
        let ordered = visibleEntries
        let indexMap = visibleEntryIndex(for: column, ordered: ordered)
        // 多选时按可见顺序取第一个，作为预览、重命名等单项目操作的落点。
        if selectedPaths.count == 1, let target = selectedPaths.first {
            if let idx = indexMap[target] {
                return ordered[idx]
            }
            if !expandedDirectories.isEmpty {
                return column.entries.first(where: { $0.canonicalPath == target })
            }
            return nil
        }
        var bestIndex: Int?
        for path in selectedPaths {
            if let idx = indexMap[path] {
                if bestIndex == nil || idx < bestIndex! {
                    bestIndex = idx
                }
            }
        }
        if let bestIndex {
            return ordered[bestIndex]
        }
        if !expandedDirectories.isEmpty {
            return column.entries.first(where: { selectedPaths.contains($0.canonicalPath) })
        }
        return nil
    }

    /// 当前列的全部选中条目，按可见顺序排列，供批量文件操作使用。
    var activeSelectionEntries: [FileEntry] {
        guard let column = activeColumn, !column.selectionPaths.isEmpty else { return [] }
        let selectedPaths = column.selectionPaths
        let ordered = visibleEntries
        let indexMap = visibleEntryIndex(for: column, ordered: ordered)
        let hits: [FileEntry]
        if indexMap.count == ordered.count && selectedPaths.count * 4 < ordered.count {
            var matchedIndices: [Int] = []
            matchedIndices.reserveCapacity(selectedPaths.count)
            for path in selectedPaths {
                if let idx = indexMap[path] {
                    matchedIndices.append(idx)
                }
            }
            if matchedIndices.count > 1 {
                matchedIndices.sort()
            }
            hits = matchedIndices.map { ordered[$0] }
        } else {
            hits = ordered.filter { selectedPaths.contains($0.canonicalPath) }
        }
        if !hits.isEmpty || expandedDirectories.isEmpty {
            return hits
        }
        return column.entries.filter { selectedPaths.contains($0.canonicalPath) }
    }

    /// 右键操作目标集合：若目标条目属于选区则返回整批选中项，否则只返回该条目。
    func targetEntries(for entry: FileEntry, in column: Column? = nil) -> [FileEntry] {
        guard let targetColumn = column ?? activeColumn else { return [entry] }
        let selectedPaths = targetColumn.selectionPaths
        guard selectedPaths.contains(entry.canonicalPath) else {
            return [entry]
        }
        if selectedPaths.count == 1 {
            return [entry]
        }

        if targetColumn.id == activeColumn?.id {
            let ordered = visibleEntries
            let indexMap = visibleEntryIndex(for: targetColumn, ordered: ordered)
            if indexMap.count == ordered.count && selectedPaths.count * 4 < ordered.count {
                var matchedIndices: [Int] = []
                matchedIndices.reserveCapacity(selectedPaths.count)
                for path in selectedPaths {
                    if let idx = indexMap[path] {
                        matchedIndices.append(idx)
                    }
                }
                if matchedIndices.count > 1 {
                    matchedIndices.sort()
                }
                let hits = matchedIndices.map { ordered[$0] }
                return hits.isEmpty ? [entry] : hits
            }
            let hits = ordered.filter { selectedPaths.contains($0.canonicalPath) }
            return hits.isEmpty ? [entry] : hits
        }

        let hits = targetColumn.entries.filter { selectedPaths.contains($0.canonicalPath) }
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
        // 若已有缓存，先立即展示缓存内容，再在后台做一次微秒级目录 stat(mtime) 校验：
        // 未变动则直接结束（零扫盘、零二次排序）；若外部发生增删改名则自动失效并重读。
        let cached = loader.cachedSnapshot(for: target)
        expandedDirectories.removeAll()
        childEntries.removeAll()
        loadingExpansions.removeAll()
        expansionLoadGenerations.removeAll()
        var column = Column(url: target)
        if let cached {
            column.entries = Self.entriesSorted(cached.entries, by: sortDescriptor)
        }
        columns = [column]
        activeColumnID = column.id
        if let cached,
           let stamp = cached.stamp,
           ContinuousClock.now - cached.loadedAt < DirectoryLoader.cacheFreshnessTTL {
            verifyCachedColumn(column, cachedStamp: stamp, selecting: selecting)
        } else {
            if cached != nil {
                loader.invalidate(target)
            }
            load(column, selecting: selecting)
        }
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
            case .entry(let entry): entry.canonicalPath
            case .loading(let url): "loading:" + url.path
            }
        }
    }

    private struct VisibleRowsCacheKey: Equatable {
        let columnID: UUID
        let entriesRevision: UInt64
        let treeRevision: UInt64
    }

    private(set) var expansionRevision: UInt64 = 0
    @ObservationIgnored private var expandedDirectoryPaths: Set<String> = []
    @ObservationIgnored private var cachedVisibleRows: (key: VisibleRowsCacheKey, rows: [VisibleRow])?
    @ObservationIgnored private var cachedVisibleEntries: (key: VisibleRowsCacheKey, entries: [FileEntry])?
    @ObservationIgnored private var cachedVisibleEntryIndex: (key: VisibleRowsCacheKey, index: [String: Int])?

    private(set) var expandedDirectories: Set<URL> = [] {
        didSet {
            expandedDirectoryPaths = expandedDirectories.isEmpty
                ? []
                : Set(expandedDirectories.map(\.canonicalFilePath))
            expansionRevision &+= 1
        }
    }
    private var childEntries: [String: [FileEntry]] = [:] {
        didSet { expansionRevision &+= 1 }
    }
    private var loadingExpansions: Set<String> = [] {
        didSet { expansionRevision &+= 1 }
    }
    @ObservationIgnored private var expansionLoadGenerations: [String: Int] = [:]

    /// 当前列的条目加上所有展开节点的子项，按展开顺序扁平化。
    var visibleRows: [VisibleRow] {
        guard let column = activeColumn else { return [] }
        let treeRev = expansionRevision
        let key = VisibleRowsCacheKey(
            columnID: column.id,
            entriesRevision: column.entriesRevision,
            treeRevision: treeRev
        )
        if let cached = cachedVisibleRows, cached.key == key {
            return cached.rows
        }
        let rows: [VisibleRow]
        if expandedDirectories.isEmpty {
            rows = column.entries.map { VisibleRow(content: .entry($0), depth: 0) }
        } else {
            var built: [VisibleRow] = []
            built.reserveCapacity(column.entries.count)
            for entry in column.entries {
                built.append(VisibleRow(content: .entry(entry), depth: 0))
                appendChildren(of: entry, depth: 1, into: &built)
            }
            rows = built
        }
        cachedVisibleRows = (key, rows)
        return rows
    }

    /// 只含已加载的条目，供选中解析与文件操作使用。
    var visibleEntries: [FileEntry] {
        guard let column = activeColumn else { return [] }
        if expandedDirectories.isEmpty {
            return column.entries
        }
        let key = VisibleRowsCacheKey(
            columnID: column.id,
            entriesRevision: column.entriesRevision,
            treeRevision: expansionRevision
        )
        if let cached = cachedVisibleEntries, cached.key == key {
            return cached.entries
        }
        let entries = visibleRows.compactMap { row -> FileEntry? in
            if case .entry(let entry) = row.content { return entry }
            return nil
        }
        cachedVisibleEntries = (key, entries)
        return entries
    }

    private func appendChildren(of entry: FileEntry, depth: Int, into rows: inout [VisibleRow]) {
        guard entry.isBrowsableDirectory, !expandedDirectoryPaths.isEmpty else { return }
        let path = entry.canonicalPath
        guard expandedDirectoryPaths.contains(path) else { return }
        if let children = childEntries[path] {
            for child in children {
                rows.append(VisibleRow(content: .entry(child), depth: depth))
                appendChildren(of: child, depth: depth + 1, into: &rows)
            }
        } else if loadingExpansions.contains(path) {
            rows.append(VisibleRow(content: .loading(entry.url.standardizedFileURL), depth: depth))
        }
    }

    func isExpanded(_ url: URL) -> Bool {
        guard !expandedDirectoryPaths.isEmpty else { return false }
        return expandedDirectoryPaths.contains(url.canonicalFilePath)
    }

    func children(of url: URL) -> [FileEntry]? {
        childEntries[url.canonicalFilePath]
    }

    func toggleExpanded(_ url: URL) {
        let target = url.standardizedFileURL
        let targetPath = target.canonicalFilePath
        if expandedDirectories.contains(target) {
            expandedDirectories.remove(target)
            expansionLoadGenerations[targetPath, default: 0] += 1
            loadingExpansions.remove(targetPath)
            return
        }
        expandedDirectories.insert(target)
        guard !loadingExpansions.contains(targetPath) else { return }

        // 已有缓存时先显示旧内容，同时后台重读，避免折叠期间的改动看不到。
        if childEntries[targetPath] == nil {
            loadingExpansions.insert(targetPath)
        }
        expansionLoadGenerations[targetPath, default: 0] += 1
        let generation = expansionLoadGenerations[targetPath]
        let loader = loader
        loader.invalidate(target)
        Task { [weak self] in
            let result = await loader.entries(for: target)
            guard let self else { return }
            guard self.expansionLoadGenerations[targetPath] == generation else { return }
            self.loadingExpansions.remove(targetPath)
            guard self.expandedDirectories.contains(target) else { return }
            switch result {
            case .success(let entries):
                self.childEntries[targetPath] = sortFileEntries(entries, by: self.sortDescriptor)
                self.pruneSelectionToVisibleEntries()
            case .failure:
                self.childEntries.removeValue(forKey: targetPath)
                self.expandedDirectories.remove(target)
                self.pruneSelectionToVisibleEntries()
            }
        }
    }

    /// 拖拽内容：被拖条目在选中集合里时带上整列（含展开子项）的选择，否则只拖它自己。
    func draggedURLs(for entry: FileEntry, in column: Column?) -> [URL] {
        targetEntries(for: entry, in: column).map(\.url)
    }

    /// 展开子树变化后，把已不存在或已不可见的条目从选中集合里剔除。
    private func pruneSelectionToVisibleEntries() {
        guard let index = columns.firstIndex(where: { $0.id == activeColumnID }) else { return }
        let selection = columns[index].selection
        guard !selection.isEmpty else { return }
        var validPaths = Set<String>(minimumCapacity: columns[index].entries.count)
        for entry in columns[index].entries {
            validPaths.insert(entry.canonicalPath)
        }
        for list in childEntries.values {
            for entry in list {
                validPaths.insert(entry.canonicalPath)
            }
        }
        let valid = selection.filter { validPaths.contains($0.canonicalFilePath) }
        if valid.count != selection.count {
            columns[index].selection = valid
        }
    }

    private func isSameOrDescendant(_ url: URL, of root: URL) -> Bool {
        let path = url.standardizedFileURL.path
        let rootPath = root.standardizedFileURL.path
        let prefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"
        return path == rootPath || path.hasPrefix(prefix)
    }

    /// 重新读取以 `url` 为根的展开子树，已展开节点在重读完成前保留现有子项。
    func reloadExpandedSubtree(_ url: URL) {
        let targetPath = url.canonicalFilePath
        let prefix = targetPath == "/" ? "/" : targetPath + "/"
        let matchesSubtree: (String) -> Bool = { path in
            path == targetPath || path.hasPrefix(prefix)
        }
        let matching = expandedDirectories.filter { matchesSubtree($0.canonicalFilePath) }
        let matchingPaths = Set(matching.map(\.canonicalFilePath))
        // 仅清理已折叠的缓存子树；保留正在展开的子项，避免瞬态退化为 loading 行触发列表回写空选区。
        let staleCollapsed = childEntries.keys.filter {
            matchesSubtree($0) && !matchingPaths.contains($0)
        }
        for key in staleCollapsed { childEntries.removeValue(forKey: key) }

        guard !matching.isEmpty else { return }

        let loader = loader
        for directory in matching {
            let dirPath = directory.canonicalFilePath
            // 目录可能已被删除或改动，必须绕过缓存重新读盘。
            loader.invalidate(directory)
            if childEntries[dirPath] == nil {
                loadingExpansions.insert(dirPath)
            }
            expansionLoadGenerations[dirPath, default: 0] += 1
            let generation = expansionLoadGenerations[dirPath]
            Task { [weak self] in
                let result = await loader.entries(for: directory)
                guard let self else { return }
                guard self.expansionLoadGenerations[dirPath] == generation else { return }
                self.loadingExpansions.remove(dirPath)
                guard self.expandedDirectories.contains(directory) else { return }
                switch result {
                case .success(let entries):
                    self.childEntries[dirPath] = sortFileEntries(entries, by: self.sortDescriptor)
                    self.pruneSelectionToVisibleEntries()
                case .failure:
                    self.childEntries.removeValue(forKey: dirPath)
                    self.expandedDirectories.remove(directory)
                    self.pruneSelectionToVisibleEntries()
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

    /// 用户在某列中选择了一项或多项（或传空集合清空已有选择）：更新选择、截断更深列，并在只选中一个目录时展开下一列。
    func updateSelection(_ selection: Set<URL>, in columnID: UUID) {
        guard let index = columns.firstIndex(where: { $0.id == columnID }) else { return }

        if selection.isEmpty {
            // 对原本就为空的列忽略空集合回写，避免无意义的状态变更。
            guard !columns[index].selection.isEmpty else { return }
            columns[index].selection = []
            if columns.count > index + 1 {
                columns.removeSubrange((index + 1)...)
            }
            // 仅当原活动列已失效（如被截断移除）时才回切到当前列，避免非活动列清空选区抢占 activeColumnID。
            if activeColumnID == nil || !columns.contains(where: { $0.id == activeColumnID }) {
                setActiveColumn(columnID)
            }
            return
        }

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
              let targetPath = columns[index].selectionPaths.first,
              let entry = columns[index].entries.first(where: { $0.canonicalPath == targetPath }),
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

    private static let defaultSortDescriptor = FileSortDescriptor(key: .name, ascending: true)

    private static func entriesSorted(_ entries: [FileEntry], by descriptor: FileSortDescriptor) -> [FileEntry] {
        if descriptor == defaultSortDescriptor {
            return entries
        }
        return sortFileEntries(entries, by: descriptor)
    }

    private func verifyCachedColumn(
        _ column: Column,
        cachedStamp: DirectoryLoader.DirectoryStamp,
        selecting: URL? = nil
    ) {
        let columnID = column.id
        let url = column.url
        guard let loadIndex = columns.firstIndex(where: { $0.id == columnID }) else { return }
        columns[loadIndex].loadGeneration += 1
        let generation = columns[loadIndex].loadGeneration
        let path = url.path

        Task { [weak self] in
            let currentStamp = await Task.detached(priority: .userInitiated) {
                DirectoryLoader.directoryStamp(atPath: path)
            }.value
            guard let self, let index = self.columns.firstIndex(where: { $0.id == columnID }) else { return }
            guard self.columns[index].loadGeneration == generation else { return }

            if currentStamp == cachedStamp {
                if let selecting {
                    let targetPath = selecting.canonicalFilePath
                    if let matchingEntry = self.columns[index].entries.first(where: { $0.canonicalPath == targetPath }) {
                        self.columns[index].selection = [matchingEntry.url]
                        self.columns[index].scrollRequest = matchingEntry.url
                        self.activeColumnID = columnID
                    }
                }
                self.columns[index].isLoading = false
            } else {
                self.loader.invalidate(url)
                self.load(self.columns[index], selecting: selecting)
            }
        }
    }

    private func load(_ column: Column, selecting: URL? = nil) {
        let columnID = column.id
        let url = column.url
        let loader = loader
        let descriptor = sortDescriptor

        guard let loadIndex = columns.firstIndex(where: { $0.id == columnID }) else { return }
        columns[loadIndex].loadGeneration += 1
        let generation = columns[loadIndex].loadGeneration

        Task { [weak self] in
            let result = await loader.entries(for: url)
            let sortedResult: DirectoryLoadResult
            if case .success(let entries) = result, descriptor != Self.defaultSortDescriptor {
                let resorted = await Task.detached(priority: .userInitiated) {
                    sortFileEntries(entries, by: descriptor)
                }.value
                sortedResult = .success(resorted)
            } else {
                sortedResult = result
            }
            guard let self, let index = self.columns.firstIndex(where: { $0.id == columnID }) else { return }
            // 忽略已被后续刷新取代的旧结果。
            guard self.columns[index].loadGeneration == generation else { return }

            switch sortedResult {
            case .success(let entries):
                let sorted = self.sortDescriptor == descriptor
                    ? entries
                    : Self.entriesSorted(entries, by: self.sortDescriptor)
                self.columns[index].entries = sorted
                self.columns[index].errorMessage = nil
                for (key, value) in self.childEntries {
                    self.childEntries[key] = sortFileEntries(value, by: self.sortDescriptor)
                }

                // 新建/重命名后，等条目真正进入列表再落选中，避免 List 在数据刷新时把选中清空。
                if let selecting {
                    let targetPath = selecting.canonicalFilePath
                    if let matchingEntry = sorted.first(where: { $0.canonicalPath == targetPath }) {
                        self.columns[index].selection = [matchingEntry.url]
                        self.columns[index].scrollRequest = matchingEntry.url
                        self.activeColumnID = columnID
                    }
                } else if !self.columns[index].selection.isEmpty {
                    // 刷新后移除已不存在的选中项，保留仍然有效的选择（含展开出来的子项）。
                    var validPaths = Set<String>(minimumCapacity: sorted.count)
                    for entry in sorted {
                        validPaths.insert(entry.canonicalPath)
                    }
                    for list in self.childEntries.values {
                        for entry in list {
                            validPaths.insert(entry.canonicalPath)
                        }
                    }
                    let currentSelection = self.columns[index].selection
                    let valid = currentSelection.filter { validPaths.contains($0.canonicalFilePath) }
                    if valid.count != currentSelection.count {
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
