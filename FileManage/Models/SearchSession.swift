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

        lastUsedSpotlight = SearchEngine.shouldUseSpotlight(for: request)
        results = []
        displayed = []
        scannedCount = 0
        truncated = false
        isSearching = true
        hasSearched = true

        searchTask = Task { [weak self] in
            for await event in SearchEngine.search(request) {
                guard let self, !Task.isCancelled else { return }
                switch event {
                case .batch(let hits):
                    self.results.append(contentsOf: hits)
                    self.resort()
                case .finished(let scanned, let truncated):
                    self.scannedCount = scanned
                    self.truncated = truncated
                    self.isSearching = false
                }
            }
        }
    }

    // MARK: - Sorting

    private func resort() {
        let ascending = sortAscending
        displayed = results.sorted { lhs, rhs in
            let order = compare(lhs, rhs)
            if order == .orderedSame {
                return lhs.url.path < rhs.url.path
            }
            return ascending ? order == .orderedAscending : order == .orderedDescending
        }
    }

    private func compare(_ lhs: SearchHit, _ rhs: SearchHit) -> ComparisonResult {
        switch sortKey {
        case .name:
            return lhs.name.localizedStandardCompare(rhs.name)
        case .location:
            return lhs.parentPath.localizedStandardCompare(rhs.parentPath)
        case .size:
            let left = lhs.fileSize ?? -1
            let right = rhs.fileSize ?? -1
            if left == right { return .orderedSame }
            return left < right ? .orderedAscending : .orderedDescending
        case .date:
            let left = lhs.modificationDate ?? .distantPast
            let right = rhs.modificationDate ?? .distantPast
            if left == right { return .orderedSame }
            return left < right ? .orderedAscending : .orderedDescending
        }
    }
}
