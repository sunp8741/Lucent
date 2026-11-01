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
}
