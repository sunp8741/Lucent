import Foundation

@main
enum DualPaneTests {
    static func main() async {
        print("Running DualPaneTests...")
        testInitialState()
        testDualPaneToggle()
        testColumnExpansionDisabledInDualPane()
        testTabIsolation()
        testFocusSwitching()
        testCollapseToActiveColumn()
        await testCrossPaneCopyAndFileImport()
        testDoubleClickEntersDirectoryInDualPane()
        print("DualPaneTests passed!")
    }

    @MainActor
    private static func testCrossPaneCopyAndFileImport() async {
        let leftDir = FileManager.default.temporaryDirectory.appendingPathComponent("left-\(UUID().uuidString)")
        let rightDir = FileManager.default.temporaryDirectory.appendingPathComponent("right-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: leftDir, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: rightDir, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: leftDir)
            try? FileManager.default.removeItem(at: rightDir)
        }

        // 在左栏创建一个源文件
        let sourceFile = leftDir.appendingPathComponent("sample.txt")
        try? "Hello Dual Pane".write(to: sourceFile, atomically: true, encoding: .utf8)

        let tab = TabItem(url: leftDir)
        tab.isDualPane = true
        tab.rightBrowser.navigate(to: rightDir)

        // 模拟「复制到右栏」：源文件复制到右栏
        let failures = FileImport.copy([sourceFile], into: rightDir)
        assert(failures.isEmpty, "复制到右栏不应有失败项")

        let copiedFile = rightDir.appendingPathComponent("sample.txt")
        assert(FileManager.default.fileExists(atPath: copiedFile.path), "右栏应该包含复制过来的文件")

        // 再次复制，验证自动生成副本
        let failures2 = FileImport.copy([sourceFile], into: rightDir)
        assert(failures2.isEmpty)
        let duplicateFile = rightDir.appendingPathComponent("sample 副本.txt")
        assert(FileManager.default.fileExists(atPath: duplicateFile.path), "再次复制应生成副本文件")
    }

    @MainActor
    private static func testDoubleClickEntersDirectoryInDualPane() {
        let baseDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let subDir = baseDir.appendingPathComponent("MySubFolder")
        try? FileManager.default.createDirectory(at: subDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: baseDir) }

        let tab = TabItem(url: baseDir)
        tab.isDualPane = true

        let browser = tab.leftBrowser
        let entry = FileEntry(
            url: subDir,
            name: "MySubFolder",
            isDirectory: true,
            isPackage: false,
            isHidden: false
        )

        // 模拟双击进入目录：open 操作会将该 browser 导航至子目录
        let actions = FileActions(browser: browser, preview: PreviewManager.shared)
        actions.open(entry, in: browser)

        assert(browser.rootURL?.standardizedFileURL == subDir.standardizedFileURL, "双击文件夹后 browser 根目录应进入该子文件夹")
        assert(browser.columns.count == 1, "双栏模式下进入子目录后依然只有 1 列")
    }

    @MainActor
    private static func testInitialState() {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let tab = TabItem(url: tempDir)
        assert(!tab.isDualPane, "默认不应开启双栏")
        assert(tab.activePane == .left, "默认活动栏位应为左栏")
        assert(tab.browser === tab.leftBrowser, "单栏模式下 browser 应返回 leftBrowser")
        assert(tab.splitRatio == 0.5, "默认分割比例应为 0.5")
        assert(tab.leftBrowser.allowsColumnExpansion, "单栏模式下左栏允许展开列")
    }

    @MainActor
    private static func testDualPaneToggle() {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let tab = TabItem(url: tempDir)
        tab.toggleDualPane()

        assert(tab.isDualPane, "调用 toggleDualPane 后应开启双栏")
        assert(!tab.leftBrowser.allowsColumnExpansion, "开启双栏后左栏禁止自动展开列")
        assert(!tab.rightBrowser.allowsColumnExpansion, "开启双栏后右栏禁止自动展开列")
        assert(tab.rightBrowser.rootURL?.standardizedFileURL == tempDir.standardizedFileURL, "右栏应默认导航到左栏所在目录")

        tab.toggleDualPane()
        assert(!tab.isDualPane, "再次调用 toggleDualPane 后应关闭双栏")
        assert(tab.leftBrowser.allowsColumnExpansion, "关闭双栏后左栏应恢复允许展开列")
        assert(tab.activePane == .left, "关闭双栏后焦点应回到左栏")
    }

    @MainActor
    private static func testColumnExpansionDisabledInDualPane() {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let subDir = tempDir.appendingPathComponent("SubFolder")
        try? FileManager.default.createDirectory(at: subDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let tab = TabItem(url: tempDir)
        tab.isDualPane = true

        let browser = tab.leftBrowser
        assert(!browser.allowsColumnExpansion, "双栏模式下禁止展开列")

        // 构造一个包含子目录的列
        let col = BrowserModel.Column(url: tempDir)
        let subEntry = FileEntry(
            url: subDir,
            name: "SubFolder",
            isDirectory: true,
            isPackage: false,
            isHidden: false
        )
        var updatedCol = col
        updatedCol.entries = [subEntry]

        // 注入到 browser 中以测试 updateSelection
        // 通过反射或者公开属性验证：
        // 模拟单击选择子目录
        browser.updateSelection([subDir], in: browser.columns[0].id)

        // 验证：在双栏模式下，单击文件夹不能追加新列
        assert(browser.columns.count == 1, "双栏模式下单击文件夹不应追加列，当前列数：\(browser.columns.count)")
    }

    @MainActor
    private static func testTabIsolation() {
        let tempDir1 = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let tempDir2 = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try? FileManager.default.createDirectory(at: tempDir1, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: tempDir2, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: tempDir1)
            try? FileManager.default.removeItem(at: tempDir2)
        }

        let tabManager = TabManager(initialURL: tempDir1)
        let tab1 = tabManager.tabs[0]
        let tab2 = tabManager.newTab(url: tempDir2, selectImmediately: false)

        // Tab1 开启双栏并调整比例
        tab1.isDualPane = true
        tab1.splitRatio = 0.65
        tab1.activePane = .right

        // Tab2 应完全不受影响
        assert(!tab2.isDualPane, "Tab2 双栏状态应独立不受 Tab1 影响")
        assert(tab2.splitRatio == 0.5, "Tab2 分割比例应保持默认")
        assert(tab2.activePane == .left, "Tab2 焦点栏位应保持默认")

        // 切换标签
        tabManager.selectTab(id: tab2.id)
        assert(!tabManager.activeTab.isDualPane, "切换到 Tab2 时应显示为单栏")

        tabManager.selectTab(id: tab1.id)
        assert(tabManager.activeTab.isDualPane, "切换回 Tab1 时应保留双栏状态")
        assert(tabManager.activeTab.splitRatio == 0.65, "切换回 Tab1 时应保留分割比例")
        assert(tabManager.activeTab.activePane == .right, "切换回 Tab1 时应保留右栏焦点")
    }

    @MainActor
    private static func testFocusSwitching() {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let tab = TabItem(url: tempDir)
        tab.isDualPane = true

        assert(tab.activePane == .left)
        assert(tab.browser === tab.leftBrowser, "左栏活动时 tab.browser 为 leftBrowser")

        tab.activePane = .right
        assert(tab.browser === tab.rightBrowser, "右栏活动时 tab.browser 为 rightBrowser")
    }

    @MainActor
    private static func testCollapseToActiveColumn() {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let browser = BrowserModel()
        browser.navigate(to: tempDir)

        browser.collapseToActiveColumn()
        assert(browser.columns.count == 1, "collapseToActiveColumn 应保持 1 列")
    }
}
