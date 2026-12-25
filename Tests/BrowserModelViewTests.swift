import Foundation

@main
enum BrowserModelViewTests {
    @MainActor
    static func main() async {
        await testDefaultsToList()
        await testListModeDoesNotAppendColumn()
        await testColumnsModeAppendsColumn()
        await testSortAppliesToEntries()
        await testSwitchFromColumnsUsesActiveColumn()
        await testViewStatePersists()
        await testRapidNavigationKeepsLastResult()
        await testClearSelectionInListMode()
        await testClearPrimaryColumnSelectionTruncatesSecondaryColumn()
        await testClearPrimaryColumnSelectionWhenSecondaryActive()
        await testClearSecondaryColumnSelectionPreservesPrimaryColumn()
        await testEmptySelectionOnEmptyInactiveColumnIsNoOp()
        await testReloadExpandedSubtreePreservesChildSelection()
        await testDualPaneMultiSelectionShrinksToEmpty()
        await testClearNonEmptyInactiveSecondaryColumnDoesNotStealActiveColumn()
        await testReloadExpandedSubtreeRespectsDirectoryBoundary()
        await testReloadExpandedSubtreeFailurePrunesNestedSelection()
        print("BrowserModelViewTests passed")
    }

    @MainActor
    static func makeBrowser(_ settings: AppSettings) -> BrowserModel {
        BrowserModel(settings: settings)
    }

    @MainActor
    static func waitUntilLoaded(_ browser: BrowserModel) async {
        for _ in 0..<200 {
            if browser.columns.first?.isLoading == false { return }
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    static func makeFolder(_ name: String, fileCount: Int) -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(name)-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for index in 0..<fileCount {
            let url = dir.appendingPathComponent("f\(index).txt")
            try? String(repeating: "x", count: (index + 1) * 10)
                .write(to: url, atomically: true, encoding: .utf8)
        }
        try? FileManager.default.createDirectory(
            at: dir.appendingPathComponent("folder", isDirectory: true),
            withIntermediateDirectories: true
        )
        return dir
    }

    @MainActor
    static func testDefaultsToList() async {
        let suite = "test.defaults.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = AppSettings(defaults: defaults)
        let browser = makeBrowser(settings)
        let dir = makeFolder("defaults", fileCount: 2)
        defer { try? FileManager.default.removeItem(at: dir) }

        browser.navigate(to: dir)
        await waitUntilLoaded(browser)

        assert(browser.viewMode == .list, "默认应为列表视图，实际 \(browser.viewMode)")
        assert(browser.sortDescriptor == FileSortDescriptor(), "默认排序应为名称升序")
    }

    @MainActor
    static func testListModeDoesNotAppendColumn() async {
        let suite = "test.list.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = AppSettings(defaults: defaults)
        let browser = makeBrowser(settings)
        let dir = makeFolder("list", fileCount: 1)
        defer { try? FileManager.default.removeItem(at: dir) }

        browser.navigate(to: dir)
        await waitUntilLoaded(browser)

        let folderEntry = browser.columns[0].entries.first { $0.name == "folder" }!
        browser.updateSelection([folderEntry.url], in: browser.columns[0].id)
        assert(browser.columns.count == 1, "列表视图下选中文件夹不应追加列")
    }

    @MainActor
    static func testColumnsModeAppendsColumn() async {
        let suite = "test.columns.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = AppSettings(defaults: defaults)
        let browser = makeBrowser(settings)
        let dir = makeFolder("columns", fileCount: 1)
        defer { try? FileManager.default.removeItem(at: dir) }

        browser.navigate(to: dir)
        await waitUntilLoaded(browser)
        browser.setViewMode(.columns)

        let folderEntry = browser.columns[0].entries.first { $0.name == "folder" }!
        browser.updateSelection([folderEntry.url], in: browser.columns[0].id)
        assert(browser.columns.count == 2, "分栏视图下选中文件夹应追加列")
    }

    @MainActor
    static func testSortAppliesToEntries() async {
        let suite = "test.sort.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = AppSettings(defaults: defaults)
        let browser = makeBrowser(settings)
        let dir = makeFolder("sort", fileCount: 3)
        defer { try? FileManager.default.removeItem(at: dir) }

        browser.navigate(to: dir)
        await waitUntilLoaded(browser)
        browser.setSortKey(.size)
        browser.setSortAscending(false)

        let files = browser.columns[0].entries.filter { !$0.isDirectory }
        let sizes = files.compactMap(\.fileSize)
        assert(sizes == sizes.sorted(by: >), "应按大小降序，实际 \(sizes)")
        assert(browser.columns[0].entries.first?.isDirectory == true, "文件夹仍应排最前")
    }

    @MainActor
    static func testSwitchFromColumnsUsesActiveColumn() async {
        let suite = "test.switch.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = AppSettings(defaults: defaults)
        let browser = makeBrowser(settings)
        let dir = makeFolder("switch", fileCount: 1)
        defer { try? FileManager.default.removeItem(at: dir) }

        browser.navigate(to: dir)
        await waitUntilLoaded(browser)
        browser.setViewMode(.columns)

        let folderEntry = browser.columns[0].entries.first { $0.name == "folder" }!
        browser.updateSelection([folderEntry.url], in: browser.columns[0].id)
        await waitUntilLoaded(browser)
        assert(browser.columns.count == 2, "前置条件：应有两列")

        let historyCount = browser.history.count
        let activeURL = browser.activeColumn!.url
        browser.setViewMode(.list)

        assert(browser.rootURL?.standardizedFileURL == activeURL.standardizedFileURL,
               "切换后根目录应为活动列")
        assert(browser.columns.count == 1, "切换后应只剩一列")
        assert(browser.history.count == historyCount, "切换视图不应新增历史记录")
        assert(browser.history[browser.historyIndex].standardizedFileURL == activeURL.standardizedFileURL,
               "历史当前位置应改写为活动列")
    }

    @MainActor
    static func testViewStatePersists() async {
        let suite = "test.persist.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = AppSettings(defaults: defaults)
        let dir = makeFolder("persist", fileCount: 1)
        defer { try? FileManager.default.removeItem(at: dir) }

        let first = makeBrowser(settings)
        first.navigate(to: dir)
        await waitUntilLoaded(first)
        first.setViewMode(.icons)
        first.setSortKey(.kind)

        let second = makeBrowser(settings)
        second.navigate(to: dir)
        await waitUntilLoaded(second)
        assert(second.viewMode == .icons, "新实例应恢复记住的视图模式")
        assert(second.sortDescriptor.key == .kind, "新实例应恢复记住的排序键")
    }

    @MainActor
    static func testRapidNavigationKeepsLastResult() async {
        let suite = "test.rapid.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = AppSettings(defaults: defaults)
        let browser = makeBrowser(settings)
        let first = makeFolder("rapidA", fileCount: 1)
        let second = makeFolder("rapidB", fileCount: 5)
        defer {
            try? FileManager.default.removeItem(at: first)
            try? FileManager.default.removeItem(at: second)
        }

        // 连续导航，不等待第一次加载完成
        browser.navigate(to: first)
        browser.navigate(to: second)
        await waitUntilLoaded(browser)
        try? await Task.sleep(for: .milliseconds(100))

        assert(browser.columns[0].url.standardizedFileURL == second.standardizedFileURL,
               "应停留在最后一次导航的目录")
        assert(browser.columns[0].entries.contains { $0.name == "f4.txt" },
               "过期目录的加载结果不能覆盖当前目录")
    }

    @MainActor
    static func waitUntilAllColumnsLoaded(_ browser: BrowserModel) async {
        for _ in 0..<200 {
            if !browser.columns.isEmpty && browser.columns.allSatisfy({ !$0.isLoading }) { return }
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    @MainActor
    static func testClearSelectionInListMode() async {
        let suite = "test.clear.list.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = AppSettings(defaults: defaults)
        let browser = makeBrowser(settings)
        let dir = makeFolder("clear-list", fileCount: 1)
        defer { try? FileManager.default.removeItem(at: dir) }

        browser.navigate(to: dir)
        await waitUntilLoaded(browser)

        let col0 = browser.columns[0]
        let fileEntry = col0.entries.first { $0.name == "f0.txt" }!
        browser.updateSelection([fileEntry.url], in: col0.id)
        assert(browser.activeSelection?.url == fileEntry.url, "前置条件：文件应被选中")

        browser.updateSelection([], in: col0.id)
        assert(browser.columns[0].selection.isEmpty, "列表模式下清空选区后 selection 应为空")
        assert(browser.activeSelection == nil, "列表模式下清空选区后 activeSelection 应为 nil")
        assert(browser.activeSelectionEntries.isEmpty, "列表模式下清空选区后 activeSelectionEntries 应为空")
    }

    @MainActor
    static func testClearPrimaryColumnSelectionTruncatesSecondaryColumn() async {
        let suite = "test.clear.col0.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = AppSettings(defaults: defaults)
        let browser = makeBrowser(settings)
        let dir = makeFolder("clear-col0", fileCount: 1)
        defer { try? FileManager.default.removeItem(at: dir) }

        browser.navigate(to: dir)
        await waitUntilLoaded(browser)
        browser.setViewMode(.columns)

        let folderEntry = browser.columns[0].entries.first { $0.name == "folder" }!
        browser.updateSelection([folderEntry.url], in: browser.columns[0].id)
        await waitUntilAllColumnsLoaded(browser)
        assert(browser.columns.count == 2, "前置条件：应展开次列")

        browser.updateSelection([], in: browser.columns[0].id)
        assert(browser.columns.count == 1, "清空首列选区后应截断次列")
        assert(browser.columns[0].selection.isEmpty, "清空首列选区后首列 selection 应为空")
    }

    @MainActor
    static func testClearSecondaryColumnSelectionPreservesPrimaryColumn() async {
        let suite = "test.clear.col1.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = AppSettings(defaults: defaults)
        let browser = makeBrowser(settings)
        let dir = makeFolder("clear-col1", fileCount: 1)
        let childURL = dir.appendingPathComponent("folder/child.txt")
        try? "child".write(to: childURL, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: dir) }

        browser.navigate(to: dir)
        await waitUntilLoaded(browser)
        browser.setViewMode(.columns)

        let folderEntry = browser.columns[0].entries.first { $0.name == "folder" }!
        browser.updateSelection([folderEntry.url], in: browser.columns[0].id)
        await waitUntilAllColumnsLoaded(browser)
        assert(browser.columns.count == 2, "前置条件：应有双列")

        let col1ID = browser.columns[1].id
        let childEntry = browser.columns[1].entries.first { $0.name == "child.txt" }!
        browser.updateSelection([childEntry.url], in: col1ID)
        assert(browser.columns[1].selection == [childEntry.url], "前置条件：次列条目应被选中")

        browser.updateSelection([], in: col1ID)
        assert(browser.columns.count == 2, "清空次列选区后应保留双列结构")
        assert(browser.columns[1].selection.isEmpty, "次列 selection 应被清空")
        assert(browser.columns[0].selection == [folderEntry.url], "首列 selection 应保持不变")
        assert(browser.activeColumnID == col1ID, "清空次列选区后 activeColumnID 应仍为次列")
        assert(browser.activeSelection == nil, "清空次列选区后 activeSelection 应为 nil")
    }

    @MainActor
    static func testClearPrimaryColumnSelectionWhenSecondaryActive() async {
        let suite = "test.clear.col0.active1.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = AppSettings(defaults: defaults)
        let browser = makeBrowser(settings)
        let dir = makeFolder("clear-col0-active1", fileCount: 1)
        defer { try? FileManager.default.removeItem(at: dir) }

        browser.navigate(to: dir)
        await waitUntilLoaded(browser)
        browser.setViewMode(.columns)

        let col0ID = browser.columns[0].id
        let folderEntry = browser.columns[0].entries.first { $0.name == "folder" }!
        browser.updateSelection([folderEntry.url], in: col0ID)
        await waitUntilAllColumnsLoaded(browser)
        assert(browser.columns.count == 2, "前置条件：应展开次列")

        let col1ID = browser.columns[1].id
        browser.setActiveColumn(col1ID)
        assert(browser.activeColumnID == col1ID, "前置条件：次列应为活动列")

        browser.updateSelection([], in: col0ID)
        assert(browser.columns.count == 1, "清空首列选区后应截断次列")
        assert(browser.activeColumnID == col0ID, "截断次列后 activeColumnID 应切回首列")
    }

    @MainActor
    static func testEmptySelectionOnEmptyInactiveColumnIsNoOp() async {
        let suite = "test.clear.noop.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = AppSettings(defaults: defaults)
        let browser = makeBrowser(settings)
        let dir = makeFolder("clear-noop", fileCount: 1)
        defer { try? FileManager.default.removeItem(at: dir) }

        browser.navigate(to: dir)
        await waitUntilLoaded(browser)
        browser.setViewMode(.columns)

        let col0ID = browser.columns[0].id
        let folderEntry = browser.columns[0].entries.first { $0.name == "folder" }!
        browser.updateSelection([folderEntry.url], in: col0ID)
        await waitUntilAllColumnsLoaded(browser)
        assert(browser.columns.count == 2, "前置条件：应有双列")
        assert(browser.activeColumnID == col0ID, "前置条件：首列应为活动列")

        let inactiveColID = browser.columns[1].id
        assert(browser.columns[1].selection.isEmpty, "前置条件：次列选区应为空")

        browser.updateSelection([], in: inactiveColID)
        assert(browser.activeColumnID == col0ID, "对空选区非活动列的空写不应抢占 activeColumnID")
        assert(browser.columns.count == 2, "空写 no-op 不应影响列结构")
    }

    @MainActor
    static func testReloadExpandedSubtreePreservesChildSelection() async {
        let suite = "test.reload.subtree.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = AppSettings(defaults: defaults)
        let browser = makeBrowser(settings)
        let dir = makeFolder("reload-subtree", fileCount: 1)
        let folderURL = dir.appendingPathComponent("folder", isDirectory: true)
        let childURL = folderURL.appendingPathComponent("child.txt")
        let addedURL = folderURL.appendingPathComponent("added.txt")
        try? "child".write(to: childURL, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: dir) }

        browser.navigate(to: dir)
        await waitUntilLoaded(browser)

        browser.toggleExpanded(folderURL)
        for _ in 0..<200 {
            if browser.children(of: folderURL) != nil { break }
            try? await Task.sleep(for: .milliseconds(10))
        }
        guard let childEntry = browser.children(of: folderURL)?.first(where: { $0.name == "child.txt" }) else {
            fatalError("缺少 child.txt")
        }

        browser.updateSelection([childEntry.url], in: browser.columns[0].id)
        assert(browser.activeSelection?.url.hasSameFileLocation(as: childEntry.url) == true,
               "前置条件：展开子项应被选中")

        // 新增文件以便确定性等待异步重读完成。
        try? "added".write(to: addedURL, atomically: true, encoding: .utf8)
        browser.reloadExpandedSubtree(folderURL)

        let stillVisibleSync = browser.visibleRows.contains { row in
            if case .entry(let entry) = row.content {
                return entry.url.hasSameFileLocation(as: childEntry.url)
            }
            return false
        }
        let hasLoadingSync = browser.visibleRows.contains { row in
            if case .loading(let loadingURL) = row.content {
                return loadingURL.hasSameFileLocation(as: folderURL)
            }
            return false
        }
        assert(stillVisibleSync, "reloadExpandedSubtree 同步阶段 visibleRows 应仍包含已展开子项")
        assert(!hasLoadingSync, "reloadExpandedSubtree 同步阶段不应瞬态退化为 loading 行")

        for _ in 0..<200 {
            if browser.children(of: folderURL)?.contains(where: { $0.name == "added.txt" }) == true { break }
            try? await Task.sleep(for: .milliseconds(10))
        }
        assert(browser.children(of: folderURL)?.contains(where: { $0.name == "added.txt" }) == true,
               "异步重载后应包含新增的 added.txt")
        assert(browser.columns[0].selection.contains { $0.hasSameFileLocation(as: childEntry.url) },
               "异步重载完成后未删除的子项选区应依然保留")
        assert(browser.activeSelection?.url.hasSameFileLocation(as: childEntry.url) == true,
               "异步重载完成后 activeSelection 应仍指向子项")
    }

    @MainActor
    static func testDualPaneMultiSelectionShrinksToEmpty() async {
        let suite = "test.dual.shrink.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = AppSettings(defaults: defaults)
        let browser = makeBrowser(settings)
        browser.allowsColumnExpansion = false
        let dir = makeFolder("dual-shrink", fileCount: 2)
        defer { try? FileManager.default.removeItem(at: dir) }

        browser.navigate(to: dir)
        await waitUntilLoaded(browser)

        let col0ID = browser.columns[0].id
        let f0 = browser.columns[0].entries.first { $0.name == "f0.txt" }!
        let f1 = browser.columns[0].entries.first { $0.name == "f1.txt" }!

        browser.updateSelection([f0.url, f1.url], in: col0ID)
        assert(browser.columns[0].selection == [f0.url, f1.url], "前置条件：应同时选中两个文件")
        assert(browser.activeSelectionEntries.count == 2, "前置条件：activeSelectionEntries 应有 2 项")

        browser.updateSelection([f1.url], in: col0ID)
        assert(browser.columns[0].selection == [f1.url], "缩减为单选后应只剩 f1.txt")
        assert(browser.activeSelection?.url == f1.url, "缩减为单选后 activeSelection 应为 f1.txt")

        browser.updateSelection([], in: col0ID)
        assert(browser.columns[0].selection.isEmpty, "双栏模式下清空选区后 selection 应为空")
        assert(browser.activeSelection == nil, "双栏模式下清空选区后 activeSelection 应为 nil")
        assert(browser.activeSelectionEntries.isEmpty, "双栏模式下清空选区后 activeSelectionEntries 应为空")
        assert(browser.columns.count == 1, "双栏模式下应保持单列")
    }

    @MainActor
    static func testClearNonEmptyInactiveSecondaryColumnDoesNotStealActiveColumn() async {
        let suite = "test.clear.inactive.nonempty.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = AppSettings(defaults: defaults)
        let browser = makeBrowser(settings)
        let dir = makeFolder("clear-inactive-nonempty", fileCount: 1)
        let childURL = dir.appendingPathComponent("folder/child.txt")
        try? "child".write(to: childURL, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: dir) }

        browser.navigate(to: dir)
        await waitUntilLoaded(browser)
        browser.setViewMode(.columns)

        let col0ID = browser.columns[0].id
        let folderEntry = browser.columns[0].entries.first { $0.name == "folder" }!
        browser.updateSelection([folderEntry.url], in: col0ID)
        await waitUntilAllColumnsLoaded(browser)
        assert(browser.columns.count == 2, "前置条件：应有双列")

        let col1ID = browser.columns[1].id
        let childEntry = browser.columns[1].entries.first { $0.name == "child.txt" }!
        browser.updateSelection([childEntry.url], in: col1ID)
        assert(browser.columns[1].selection == [childEntry.url], "前置条件：次列应选中文件")

        browser.setActiveColumn(col0ID)
        assert(browser.activeColumnID == col0ID, "前置条件：活动列应已切回首列")

        browser.updateSelection([], in: col1ID)
        assert(browser.columns[1].selection.isEmpty, "非活动次列选区应被清空")
        assert(browser.activeColumnID == col0ID, "清空非活动次列选区不应抢占 activeColumnID")
        assert(browser.columns.count == 2, "应保留双列结构")
    }

    @MainActor
    static func testReloadExpandedSubtreeRespectsDirectoryBoundary() async {
        let suite = "test.reload.boundary.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = AppSettings(defaults: defaults)
        let browser = makeBrowser(settings)
        let dir = makeFolder("reload-boundary", fileCount: 0)
        let folderURL = dir.appendingPathComponent("folder", isDirectory: true)
        let siblingURL = dir.appendingPathComponent("folder2", isDirectory: true)
        try? FileManager.default.createDirectory(at: siblingURL, withIntermediateDirectories: true)
        try? "a".write(to: folderURL.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        try? "b".write(to: siblingURL.appendingPathComponent("b.txt"), atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: dir) }

        browser.navigate(to: dir)
        await waitUntilLoaded(browser)

        // 先展开 folder，并展开后折叠 folder2 以保留其缓存条目。
        browser.toggleExpanded(folderURL)
        browser.toggleExpanded(siblingURL)
        for _ in 0..<200 {
            if browser.children(of: folderURL) != nil && browser.children(of: siblingURL) != nil { break }
            try? await Task.sleep(for: .milliseconds(10))
        }
        browser.toggleExpanded(siblingURL)
        assert(!browser.isExpanded(siblingURL), "前置条件：folder2 应已折叠")
        assert(browser.children(of: siblingURL)?.contains { $0.name == "b.txt" } == true,
               "前置条件：folder2 折叠后应仍保留缓存")

        // 对 folder 调用 reloadExpandedSubtree 不应清理同前缀兄弟目录 folder2 的缓存。
        try? "added".write(to: folderURL.appendingPathComponent("added.txt"), atomically: true, encoding: .utf8)
        browser.reloadExpandedSubtree(folderURL)
        assert(browser.children(of: siblingURL)?.contains { $0.name == "b.txt" } == true,
               "reloadExpandedSubtree 不应误伤同前缀兄弟目录 folder2 的缓存")

        for _ in 0..<200 {
            if browser.children(of: folderURL)?.contains(where: { $0.name == "added.txt" }) == true { break }
            try? await Task.sleep(for: .milliseconds(10))
        }
        assert(browser.children(of: folderURL)?.contains(where: { $0.name == "added.txt" }) == true,
               "folder 本身应正常完成重载")
        assert(browser.children(of: siblingURL)?.contains { $0.name == "b.txt" } == true,
               "异步重载后 folder2 的缓存仍应保持不变")
    }

    @MainActor
    static func testReloadExpandedSubtreeFailurePrunesNestedSelection() async {
        let suite = "test.reload.failure.prune.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = AppSettings(defaults: defaults)
        let browser = makeBrowser(settings)
        let dir = makeFolder("reload-failure-prune", fileCount: 0)
        let folderURL = dir.appendingPathComponent("folder", isDirectory: true)
        let subURL = folderURL.appendingPathComponent("sub", isDirectory: true)
        let deepURL = subURL.appendingPathComponent("deep.txt")
        try? FileManager.default.createDirectory(at: subURL, withIntermediateDirectories: true)
        try? "deep".write(to: deepURL, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: dir) }

        browser.navigate(to: dir)
        await waitUntilLoaded(browser)

        browser.toggleExpanded(folderURL)
        for _ in 0..<200 {
            if browser.children(of: folderURL) != nil { break }
            try? await Task.sleep(for: .milliseconds(10))
        }
        browser.toggleExpanded(subURL)
        for _ in 0..<200 {
            if browser.children(of: subURL) != nil { break }
            try? await Task.sleep(for: .milliseconds(10))
        }
        guard let deepEntry = browser.children(of: subURL)?.first(where: { $0.name == "deep.txt" }) else {
            fatalError("缺少 deep.txt")
        }

        browser.updateSelection([deepEntry.url], in: browser.columns[0].id)
        assert(browser.columns[0].selection.contains { $0.hasSameFileLocation(as: deepEntry.url) },
               "前置条件：嵌套子文件应被选中")

        try? FileManager.default.removeItem(at: folderURL)
        browser.reloadExpandedSubtree(folderURL)

        for _ in 0..<200 {
            if !browser.isExpanded(folderURL) && browser.columns[0].selection.isEmpty { break }
            try? await Task.sleep(for: .milliseconds(10))
        }
        assert(!browser.isExpanded(folderURL), "删除并重载失败后 folder 应从 expandedDirectories 移除")
        assert(browser.columns[0].selection.isEmpty, "父目录移除后嵌套子文件的选区应被裁剪为空")
    }
}
