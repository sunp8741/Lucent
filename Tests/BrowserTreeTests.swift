import Foundation

@main
enum BrowserTreeTests {
    @MainActor
    static func main() async {
        await testExpandAndCollapse()
        await testExpandedChildIsSelectable()
        await testCollapseRestoresRows()
        await testNavigateClearsTree()
        await testReloadDropsMissingNode()
        await testEmptyDirectoryHasNoRows()
        print("BrowserTreeTests passed")
    }

    @MainActor
    static func waitUntilLoaded(_ browser: BrowserModel) async {
        for _ in 0..<200 {
            if browser.columns.first?.isLoading == false { return }
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    @MainActor
    static func waitUntilChildLoaded(_ browser: BrowserModel, _ url: URL) async {
        for _ in 0..<200 {
            if browser.children(of: url) != nil { return }
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    static func makeTree() -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("tree-\(UUID().uuidString)", isDirectory: true)
        let inner = root.appendingPathComponent("inner", isDirectory: true)
        let deep = inner.appendingPathComponent("deep", isDirectory: true)
        try? FileManager.default.createDirectory(at: deep, withIntermediateDirectories: true)
        try? "a".write(to: inner.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        try? "b".write(to: deep.appendingPathComponent("b.txt"), atomically: true, encoding: .utf8)
        try? "z".write(to: root.appendingPathComponent("z.txt"), atomically: true, encoding: .utf8)
        return root
    }

    @MainActor
    static func makeBrowser() -> BrowserModel {
        let suite = "test.tree.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        return BrowserModel(settings: AppSettings(defaults: defaults))
    }

    @MainActor
    static func testExpandAndCollapse() async {
        let root = makeTree()
        defer { try? FileManager.default.removeItem(at: root) }
        let browser = makeBrowser()
        browser.navigate(to: root)
        await waitUntilLoaded(browser)

        let inner = root.appendingPathComponent("inner", isDirectory: true)
        assert(browser.visibleRows.count == 2, "初始应有 inner 与 z.txt 两行")

        browser.toggleExpanded(inner)
        await waitUntilChildLoaded(browser, inner)

        let rows = browser.visibleRows
        assert(rows.count == 4, "展开后应有 4 行（inner、deep、a.txt、z.txt），实际 \(rows.count)")
        assert(rows[1].depth == 1, "子项深度应为 1")
        guard case .entry(let firstChild) = rows[1].content else {
            fatalError("第二行应为真实条目")
        }
        assert(firstChild.name == "deep", "文件夹应排在文件之前，实际 \(firstChild.name)")

        browser.toggleExpanded(inner)
        assert(browser.visibleRows.count == 2, "折叠后应恢复 2 行")
    }

    @MainActor
    static func testExpandedChildIsSelectable() async {
        let root = makeTree()
        defer { try? FileManager.default.removeItem(at: root) }
        let browser = makeBrowser()
        browser.navigate(to: root)
        await waitUntilLoaded(browser)

        let inner = root.appendingPathComponent("inner", isDirectory: true)
        browser.toggleExpanded(inner)
        await waitUntilChildLoaded(browser, inner)

        let childURL = inner.appendingPathComponent("a.txt")
        browser.updateSelection([childURL], in: browser.columns[0].id)

        assert(browser.activeSelection?.url.hasSameFileLocation(as: childURL) == true,
               "展开的子项必须能被 activeSelection 解析")
        assert(browser.activeSelectionURLs.count == 1, "展开的子项必须计入 activeSelectionURLs")
    }

    @MainActor
    static func testCollapseRestoresRows() async {
        let root = makeTree()
        defer { try? FileManager.default.removeItem(at: root) }
        let browser = makeBrowser()
        browser.navigate(to: root)
        await waitUntilLoaded(browser)

        let inner = root.appendingPathComponent("inner", isDirectory: true)
        let deep = inner.appendingPathComponent("deep", isDirectory: true)
        browser.toggleExpanded(inner)
        await waitUntilChildLoaded(browser, inner)
        browser.toggleExpanded(deep)
        await waitUntilChildLoaded(browser, deep)
        assert(browser.visibleRows.count == 5, "两级展开应有 5 行（inner、deep、b.txt、a.txt、z.txt）")

        browser.toggleExpanded(inner)
        assert(browser.visibleRows.count == 2, "折叠父节点应同时隐藏子树")
    }

    @MainActor
    static func testNavigateClearsTree() async {
        let root = makeTree()
        defer { try? FileManager.default.removeItem(at: root) }
        let browser = makeBrowser()
        browser.navigate(to: root)
        await waitUntilLoaded(browser)

        let inner = root.appendingPathComponent("inner", isDirectory: true)
        browser.toggleExpanded(inner)
        await waitUntilChildLoaded(browser, inner)

        browser.navigate(to: inner)
        await waitUntilLoaded(browser)
        assert(browser.expandedDirectories.isEmpty, "导航后应清空展开状态")
        assert(browser.visibleRows.count == browser.columns[0].entries.count, "导航后不应残留子项")
    }

    @MainActor
    static func testReloadDropsMissingNode() async {
        let root = makeTree()
        defer { try? FileManager.default.removeItem(at: root) }
        let browser = makeBrowser()
        browser.navigate(to: root)
        await waitUntilLoaded(browser)

        let inner = root.appendingPathComponent("inner", isDirectory: true)
        browser.toggleExpanded(inner)
        await waitUntilChildLoaded(browser, inner)
        assert(browser.expandedDirectories.contains(inner), "前置条件：节点应已展开")

        try? FileManager.default.removeItem(at: inner)
        browser.reloadExpandedSubtree(inner)
        await waitUntilLoaded(browser)
        try? await Task.sleep(for: .milliseconds(100))

        assert(!browser.expandedDirectories.contains(inner), "被删除的展开节点应自动移除")
        let hasLoading = browser.visibleRows.contains {
            if case .loading = $0.content { return true }
            return false
        }
        assert(!hasLoading, "不应残留 loading 行")
    }

    @MainActor
    static func testEmptyDirectoryHasNoRows() async {
        let empty = FileManager.default.temporaryDirectory
            .appendingPathComponent("empty-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: empty) }

        let browser = makeBrowser()
        browser.navigate(to: empty)
        await waitUntilLoaded(browser)

        assert(browser.visibleRows.isEmpty, "空目录不应有任何行")
        assert(browser.visibleEntries.isEmpty, "空目录不应有可见条目")
        assert(browser.activeSelection == nil, "空目录不应有选中项")
    }
}
