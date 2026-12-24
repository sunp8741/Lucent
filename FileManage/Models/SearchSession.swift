import Foundation
import Observation

/// 搜索窗口的界面状态：持有查询条件、双引擎配置、高级过滤与进行中的任务。
@MainActor
@Observable
final class SearchSession {

    enum SortKey: String, CaseIterable {
        case name
        case location
        case size
        case date

        var title: String {
            switch self {
            case .name: "名称"
            case .location: "位置"
            case .size: "大小"
            case .date: "修改日期"
            }
        }
    }

    var query = "" {
        didSet { if query != oldValue { schedule() } }
    }
    var scope: SearchScope = .currentFolder {
        didSet { if scope != oldValue { schedule(immediate: true) } }
    }
    var engineMode: SearchEngineMode = .auto {
        didSet { if engineMode != oldValue { schedule(immediate: true) } }
    }
    var matchesName = true {
        didSet { if matchesName != oldValue { schedule() } }
    }
    var matchesContent = false {
        didSet { if matchesContent != oldValue { schedule() } }
    }
    var useRegex = false {
        didSet { if useRegex != oldValue { schedule() } }
    }
    var ignoreDevFolders = true {
        didSet { if ignoreDevFolders != oldValue { schedule(immediate: true) } }
    }
    var kind: SearchKindFilter = .all {
        didSet { if kind != oldValue { schedule(immediate: true) } }
    }
    var sizeFilter: SearchSizeFilter = .any {
        didSet { if sizeFilter != oldValue { schedule(immediate: true) } }
    }
    var dateFilter: SearchDateFilter = .any {
        didSet { if dateFilter != oldValue { schedule(immediate: true) } }
    }
    var tagFilter: String? = nil {
        didSet { if tagFilter != oldValue { schedule(immediate: true) } }
    }
    var sortKey: SortKey = .name {
        didSet { if sortKey != oldValue { resort() } }
    }
    var sortAscending = true {
        didSet { if sortAscending != oldValue { resort() } }
    }

    /// 递增后通知界面把焦点还给搜索框。
    private(set) var focusRequest = 0

    private(set) var results: [SearchHit] = []
    private(set) var displayed: [SearchHit] = []
    private(set) var isSearching = false
    private(set) var scannedCount = 0
    private(set) var truncated = false
    private(set) var hasSearched = false
    private(set) var lastUsedSpotlight = false
    private(set) var regexError: String?

    private let appState: AppState
    @ObservationIgnored private var debounceTask: Task<Void, Never>?
    @ObservationIgnored private var searchTask: Task<Void, Never>?
    @ObservationIgnored private var sortTask: Task<Void, Never>?
    @ObservationIgnored private var searchGeneration: UInt64 = 0
    @ObservationIgnored private var sortGeneration: UInt64 = 0
    @ObservationIgnored private var lastBackgroundSortTrigger: ContinuousClock.Instant?
    @ObservationIgnored private var isBackgroundSortRunning = false

    init(appState: AppState) {
        self.appState = appState
    }

    // MARK: - Scope

    var scopeTitle: String {
        switch scope {
        case .currentFolder: "当前路径"
        case .workspace: "当前工作区"
        case .global: "全局"
        case .custom: "所选文件夹"
        }
    }

    var scopeDetail: String {
        switch scope {
        case .currentFolder:
            currentFolderURL?.lastPathComponent ?? "未选择目录"
        case .workspace:
            "\(appState.tabManager.tabs.count) 个标签页"
        case .global:
            "主目录、应用程序与外接卷"
        case .custom(let url):
            (url.path as NSString).abbreviatingWithTildeInPath
        }
    }

    var hasActiveCriteria: Bool {
        !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !(tagFilter ?? "").isEmpty
    }

    func setCustomScope(_ url: URL) {
        scope = .custom(url.standardizedFileURL)
    }

    func applyTagFilter(_ tagName: String) {
        scope = .global
        query = ""
        tagFilter = tagName
        searchNow()
    }

    private var currentFolderURL: URL? {
        appState.browser.activeDirectory ?? appState.browser.rootURL
    }

    private var roots: [URL] {
        switch scope {
        case .currentFolder:
            return currentFolderURL.map { [$0] } ?? []
        case .workspace:
            var urls: [URL] = []
            for tab in appState.tabManager.tabs {
                for browser in [tab.leftBrowser, tab.rightBrowser] {
                    guard let url = browser.activeDirectory ?? browser.rootURL else { continue }
                    urls.append(url)
                }
            }
            return urls
        case .global:
            return SearchEngine.globalRoots()
        case .custom(let url):
            return [url]
        }
    }

    // MARK: - Searching

    func searchNow() {
        startSearch()
    }

    func requestFocus() {
        focusRequest += 1
    }

    func cancel() {
        debounceTask?.cancel()
        searchTask?.cancel()
        searchTask = nil
        sortTask?.cancel()
        sortTask = nil
        searchGeneration &+= 1
        sortGeneration &+= 1
        isBackgroundSortRunning = false
        isSearching = false
    }

    func selectSort(_ key: SortKey) {
        if sortKey == key {
            sortAscending.toggle()
        } else {
            sortKey = key
            sortAscending = true
        }
    }

    private func schedule(immediate: Bool = false) {
        debounceTask?.cancel()
        regexError = nil

        guard hasActiveCriteria else {
            reset()
            return
        }
        let hasQuery = !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if hasQuery && !matchesName && !matchesContent {
            searchTask?.cancel()
            searchTask = nil
            isSearching = false
            results = []
            displayed = []
            return
        }

        debounceTask = Task { [weak self] in
            if !immediate {
                try? await Task.sleep(for: .milliseconds(220))
            }
            guard !Task.isCancelled else { return }
            self?.startSearch()
        }
    }

    private func reset() {
        searchTask?.cancel()
        searchTask = nil
        sortTask?.cancel()
        sortTask = nil
        searchGeneration &+= 1
        sortGeneration &+= 1
        isBackgroundSortRunning = false
        lastBackgroundSortTrigger = nil
        results = []
        displayed = []
        isSearching = false
        scannedCount = 0
        truncated = false
        hasSearched = false
        regexError = nil
    }

    private func startSearch() {
        debounceTask?.cancel()
        searchTask?.cancel()
        sortTask?.cancel()
        sortTask = nil
        searchGeneration &+= 1
        sortGeneration &+= 1
        isBackgroundSortRunning = false
        lastBackgroundSortTrigger = nil
        regexError = nil

        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard hasActiveCriteria else { return }

        if useRegex && !trimmed.isEmpty {
            do {
                _ = try NSRegularExpression(pattern: trimmed, options: [.caseInsensitive])
            } catch {
                regexError = "正则表达式语法无效"
                results = []
                displayed = []
                isSearching = false
                return
            }
        }

        let searchRoots = roots
        guard !searchRoots.isEmpty || scope == .global else {
            results = []
            displayed = []
            isSearching = false
            hasSearched = true
            return
        }

        let request = SearchRequest(
            query: trimmed,
            roots: searchRoots,
            matchesName: matchesName,
            matchesContent: matchesContent,
            kind: kind,
            includeHidden: appState.settings.showHiddenFiles,
            engineMode: engineMode,
            useRegex: useRegex,
            ignoreDevFolders: ignoreDevFolders,
            sizeFilter: sizeFilter,
            dateFilter: dateFilter,
            tagFilter: tagFilter,
            isGlobalScope: scope == .global
        )

        let activeSearchGen = searchGeneration
        lastUsedSpotlight = SearchEngine.shouldUseSpotlight(for: request)
        results = []
        displayed = []
        scannedCount = 0
        truncated = false
        isSearching = true
        hasSearched = true

        searchTask = Task { [weak self] in
            for await event in SearchEngine.search(request) {
                guard let self, !Task.isCancelled, self.searchGeneration == activeSearchGen else { return }
                switch event {
                case .batch(let hits):
                    self.results.append(contentsOf: hits)
                    self.scheduleThrottledSort(for: activeSearchGen)
                case .finished(let scanned, let truncated):
                    self.scannedCount = scanned
                    self.truncated = truncated
                    self.sortTask?.cancel()
                    self.sortTask = nil
                    self.isBackgroundSortRunning = false
                    if self.results.isEmpty {
                        self.displayed = []
                        self.isSearching = false
                    } else {
                        self.sortGeneration &+= 1
                        let finalSortGen = self.sortGeneration
                        let snapshot = self.results
                        let key = self.sortKey
                        let ascending = self.sortAscending
                        let sorted = await Task.detached(priority: .userInitiated) {
                            Self.sortHits(snapshot, key: key, ascending: ascending)
                        }.value
                        guard !Task.isCancelled,
                              self.searchGeneration == activeSearchGen,
                              self.sortGeneration == finalSortGen
                        else { return }
                        self.displayed = sorted
                        self.isSearching = false
                    }
                }
            }
        }
    }

    // MARK: - Sorting

    private func scheduleThrottledSort(for activeSearchGen: UInt64) {
        let now = ContinuousClock.now
        let isFirstDisplay = lastBackgroundSortTrigger == nil
        if !isFirstDisplay {
            guard !isBackgroundSortRunning,
                  let last = lastBackgroundSortTrigger,
                  now - last >= .milliseconds(180)
            else { return }
        }
        lastBackgroundSortTrigger = now
        startBackgroundSort(activeSearchGen: activeSearchGen)
    }

    private func resort() {
        let snapshot = results
        guard snapshot.count > 1 else {
            sortTask?.cancel()
            sortTask = nil
            sortGeneration &+= 1
            isBackgroundSortRunning = false
            displayed = snapshot
            return
        }
        if snapshot.count <= 512 {
            sortTask?.cancel()
            sortTask = nil
            sortGeneration &+= 1
            isBackgroundSortRunning = false
            displayed = Self.sortHits(snapshot, key: sortKey, ascending: sortAscending)
            return
        }
        startBackgroundSort(activeSearchGen: searchGeneration)
    }

    private func startBackgroundSort(activeSearchGen: UInt64) {
        sortTask?.cancel()
        sortGeneration &+= 1
        let targetSortGen = sortGeneration
        let snapshot = results
        let key = sortKey
        let ascending = sortAscending
        isBackgroundSortRunning = true

        sortTask = Task { [weak self] in
            let sorted = await Task.detached(priority: .userInitiated) {
                Self.sortHits(snapshot, key: key, ascending: ascending)
            }.value
            guard let self,
                  !Task.isCancelled,
                  self.searchGeneration == activeSearchGen,
                  self.sortGeneration == targetSortGen
            else { return }
            self.displayed = sorted
            self.isBackgroundSortRunning = false
        }
    }

    nonisolated private static func sortHits(
        _ hits: [SearchHit],
        key: SortKey,
        ascending: Bool
    ) -> [SearchHit] {
        guard hits.count > 1 else { return hits }
        var indices = Array(hits.indices)

        switch key {
        case .name:
            indices.sort { l, r in
                let lhs = hits[l]
                let rhs = hits[r]
                if lhs.name != rhs.name {
                    let order = lhs.name.localizedStandardCompare(rhs.name)
                    if order != .orderedSame {
                        return ascending ? order == .orderedAscending : order == .orderedDescending
                    }
                }
                return lhs.path < rhs.path
            }

        case .location:
            let parents = hits.map(\.parentPath)
            indices.sort { l, r in
                let lp = parents[l]
                let rp = parents[r]
                if lp != rp {
                    let order = lp.localizedStandardCompare(rp)
                    if order != .orderedSame {
                        return ascending ? order == .orderedAscending : order == .orderedDescending
                    }
                }
                return hits[l].path < hits[r].path
            }

        case .size:
            indices.sort { l, r in
                let lhs = hits[l]
                let rhs = hits[r]
                let left = lhs.fileSize ?? -1
                let right = rhs.fileSize ?? -1
                if left != right {
                    return ascending ? left < right : left > right
                }
                return lhs.path < rhs.path
            }

        case .date:
            indices.sort { l, r in
                let lhs = hits[l]
                let rhs = hits[r]
                let left = lhs.modificationDate ?? .distantPast
                let right = rhs.modificationDate ?? .distantPast
                if left != right {
                    return ascending ? left < right : left > right
                }
                return lhs.path < rhs.path
            }
        }

        var sorted: [SearchHit] = []
        sorted.reserveCapacity(hits.count)
        for idx in indices {
            sorted.append(hits[idx])
        }
        return sorted
    }
}
