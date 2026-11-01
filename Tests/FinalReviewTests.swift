import Foundation

@main
enum FinalReviewTests {
    @MainActor
    static func main() async {
        await testDraggedURLsIncludeExpandedChildren()
        await testNavigateInvalidatesStaleCache()
        await testDualPaneNavigationNeverRestoresColumns()
        await testReloadExpandedSubtreeClearsStaleSelection()
        await testReexpandRefreshesContent()
        print("FinalReviewTests passed")
    }

    // MARK: - Helpers

    @MainActor
    static func makeBrowser() -> BrowserModel {
        let suite = "final.\(UUID())"
        return BrowserModel(settings: AppSettings(defaults: UserDefaults(suiteName: suite)!))
    }

    @MainActor
    static func waitUntilLoaded(_ browser: BrowserModel) async {
        for _ in 0..<200 {
            if browser.columns.first?.isLoading == false { return }
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    @MainActor
    static func waitUntil(_ condition: () -> Bool) async {
        for _ in 0..<200 {
            if condition() { return }
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    static func makeTree() -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("final-\(UUID().uuidString)", isDirectory: true)
        let inner = root.appendingPathComponent("inner", isDirectory: true)
        try? FileManager.default.createDirectory(at: inner, withIntermediateDirectories: true)
        try? "a".write(to: inner.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        return root
    }

    // MARK: - Tests

    /// 展开出来的子项参与拖拽，不能因为不在根列条目里就被丢掉。
    @MainActor
    static func testDraggedURLsIncludeExpandedChildren() async {
        let root = makeTree()
        defer { try? FileManager.default.removeItem(at: root) }
        let browser = makeBrowser()
        browser.navigate(to: root)
        await waitUntilLoaded(browser)

        let inner = root.appendingPathComponent("inner", isDirectory: true)
        browser.toggleExpanded(inner)
        await waitUntil { browser.children(of: inner) != nil }

        guard let child = browser.children(of: inner)?.first(where: { $0.name == "a.txt" }) else {
            fatalError("缺少 a.txt")
        }
        browser.updateSelection([child.url], in: browser.columns[0].id)

        let urls = browser.draggedURLs(for: child, in: browser.activeColumn)
        assert(urls.contains { $0.hasSameFileLocation(as: child.url) },
               "展开出来的子项必须能作为拖拽内容，实际 \(urls.map(\.lastPathComponent))")
    }

    /// 已删除的目录重新进入时必须报错，不能把缓存里的旧条目当成有效内容。
    @MainActor
    static func testNavigateInvalidatesStaleCache() async {
        let root = makeTree()
        let other = FileManager.default.temporaryDirectory
            .appendingPathComponent("final-other-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: other)
        }

        let browser = makeBrowser()
        browser.navigate(to: root)
        await waitUntilLoaded(browser)
        assert(browser.columns[0].errorMessage == nil, "前置条件：目录应能读取")

        browser.navigate(to: other)
        await waitUntilLoaded(browser)

        try? FileManager.default.removeItem(at: root)
        browser.navigate(to: root)
        await waitUntilLoaded(browser)

        assert(browser.columns[0].errorMessage != nil,
               "已删除的目录必须显示读取失败，而不是缓存里的旧列表")
    }

    /// 双栏下不允许通过导航恢复出分栏视图。
    @MainActor
    static func testDualPaneNavigationNeverRestoresColumns() async {
        let root = makeTree()
        defer { try? FileManager.default.removeItem(at: root) }
        let browser = makeBrowser()
        let settings = AppSettings(defaults: UserDefaults(suiteName: "final.dual.\(UUID())")!)
        settings.updateViewState(for: root) { $0.viewMode = .columns }

        let dualBrowser = BrowserModel(settings: settings)
        dualBrowser.allowsColumnExpansion = false
        dualBrowser.navigate(to: root)
        await waitUntilLoaded(dualBrowser)

        assert(dualBrowser.viewMode != .columns,
               "双栏下进入记住为分栏的目录，必须降级为列表，实际 \(dualBrowser.viewMode)")
    }

    /// 展开子树刷新后，已消失的子项必须从选中集合里移除。
    @MainActor
    static func testReloadExpandedSubtreeClearsStaleSelection() async {
        let root = makeTree()
        defer { try? FileManager.default.removeItem(at: root) }
        let browser = makeBrowser()
        browser.navigate(to: root)
        await waitUntilLoaded(browser)

        let inner = root.appendingPathComponent("inner", isDirectory: true)
        browser.toggleExpanded(inner)
        await waitUntil { browser.children(of: inner) != nil }

        guard let child = browser.children(of: inner)?.first(where: { $0.name == "a.txt" }) else {
            fatalError("缺少 a.txt")
        }
        browser.updateSelection([child.url], in: browser.columns[0].id)
        assert(!browser.columns[0].selection.isEmpty, "前置条件：子项应被选中")

        try? FileManager.default.removeItem(at: child.url)
        browser.reloadExpandedSubtree(inner)
        await waitUntil { browser.children(of: inner)?.isEmpty == true }

        let staleStillSelected = browser.columns[0].selection.contains {
            $0.hasSameFileLocation(as: child.url)
        }
        assert(!staleStillSelected, "已删除的展开子项不应继续留在选中集合里")
    }

    /// 折叠期间目录被改动，重新展开必须看到新内容。
    @MainActor
    static func testReexpandRefreshesContent() async {
        let root = makeTree()
        defer { try? FileManager.default.removeItem(at: root) }
        let browser = makeBrowser()
        browser.navigate(to: root)
        await waitUntilLoaded(browser)

        let inner = root.appendingPathComponent("inner", isDirectory: true)
        browser.toggleExpanded(inner)
        await waitUntil { browser.children(of: inner) != nil }

        browser.toggleExpanded(inner)
        assert(browser.children(of: inner)?.contains { $0.name == "b.txt" } != true,
               "前置条件：b.txt 尚不存在")

        try? "b".write(to: inner.appendingPathComponent("b.txt"), atomically: true, encoding: .utf8)
        browser.toggleExpanded(inner)
        await waitUntil { browser.children(of: inner)?.contains { $0.name == "b.txt" } == true }

        assert(browser.children(of: inner)?.contains { $0.name == "b.txt" } == true,
               "重新展开时必须重新读取目录，看到折叠期间新增的文件")
    }
}
