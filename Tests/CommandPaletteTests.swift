import AppKit
import Foundation

@main
enum CommandPaletteTests {
    @MainActor
    static func main() async {
        print("Running CommandPaletteTests...")
        testDirectoryVisitFrecency()
        testAppSettingsFrecencyAndMigration()
        testAppSettingsShortcutPersistence()
        testKeyboardShortcutBindingAndCatalog()
        await testBrowserModelAndColumnVisitTracking()
        testWorkspaceApplyDoesNotInflateVisits()
        testAppStateModalGuardsAndInlineRenameCancellation()
        testFuzzyMatcher()
        testCommandPaletteEngine()
        print("CommandPaletteTests passed!")
    }

    // MARK: - 1. Frecency

    private static func testDirectoryVisitFrecency() {
        let now = Date(timeIntervalSince1970: 1_750_000_000)

        assert(DirectoryVisitRecord.recencyMultiplier(age: -10) == 4.0)
        assert(DirectoryVisitRecord.recencyMultiplier(age: 1_800) == 4.0)       // 30m
        assert(DirectoryVisitRecord.recencyMultiplier(age: 3_600) == 2.5)       // 1h
        assert(DirectoryVisitRecord.recencyMultiplier(age: 86_399) == 2.5)      // <24h
        assert(DirectoryVisitRecord.recencyMultiplier(age: 86_400) == 1.5)      // 1d
        assert(DirectoryVisitRecord.recencyMultiplier(age: 7 * 86_400) == 1.0)  // 7d
        assert(DirectoryVisitRecord.recencyMultiplier(age: 30 * 86_400) == 0.5) // 30d

        let recentOnce = DirectoryVisitRecord(path: "/tmp/a", visitCount: 1, lastVisitedAt: now.addingTimeInterval(-60))
        assert(recentOnce.frecencyScore(at: now) == 4.0)

        let olderMany = DirectoryVisitRecord(path: "/tmp/b", visitCount: 4, lastVisitedAt: now.addingTimeInterval(-3 * 86_400))
        assert(olderMany.frecencyScore(at: now) == 6.0)
        assert(DirectoryVisitRecord.isHigherRanked(olderMany, recentOnce, at: now))

        // 同分确定性排序：先按最近时间降序，再按路径升序
        let tie1 = DirectoryVisitRecord(path: "/tmp/z", visitCount: 2, lastVisitedAt: now.addingTimeInterval(-10))
        let tie2 = DirectoryVisitRecord(path: "/tmp/a", visitCount: 2, lastVisitedAt: now.addingTimeInterval(-10))
        let tieOlder = DirectoryVisitRecord(path: "/tmp/0", visitCount: 2, lastVisitedAt: now.addingTimeInterval(-20))
        assert(DirectoryVisitRecord.isHigherRanked(tie2, tie1, at: now))
        assert(DirectoryVisitRecord.isHigherRanked(tie1, tieOlder, at: now))
    }

    // MARK: - 2. AppSettings Frecency & Migration

    @MainActor
    private static func testAppSettingsFrecencyAndMigration() {
        let suite = "dev.sunpeng.FileManage.CommandPaletteTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        // 冷启动从旧版 recentPaths 迁移
        defaults.set(["/tmp/first", "/tmp/second", "/tmp/first"], forKey: "settings.recentPaths")
        let migratedSettings = AppSettings(defaults: defaults)
        assert(migratedSettings.directoryVisits.count == 2, "Duplicate legacy paths should deduplicate")
        assert(migratedSettings.directoryVisits[0].path == "/tmp/first")
        assert(migratedSettings.directoryVisits[1].path == "/tmp/second")
        assert(migratedSettings.directoryVisits[0].visitCount == 1)
        assert(migratedSettings.directoryVisits[0].lastVisitedAt > migratedSettings.directoryVisits[1].lastVisitedAt)

        // 累加计数与 recentPaths 同步
        let t0 = Date(timeIntervalSince1970: 1_760_000_000)
        migratedSettings.recordDirectoryVisit("/tmp/second", at: t0)
        assert(migratedSettings.recentPaths.first == "/tmp/second", "recordDirectoryVisit should sync recentPaths")
        let secondRecord = migratedSettings.directoryVisits.first { $0.path == "/tmp/second" }
        assert(secondRecord?.visitCount == 2)
        assert(secondRecord?.lastVisitedAt == t0)

        // 删除访问记录
        migratedSettings.removeDirectoryVisit("/tmp/first")
        assert(!migratedSettings.directoryVisits.contains { $0.path == "/tmp/first" })

        // 120 条上限按 Frecency 淘汰最低分
        let capSuite = "dev.sunpeng.FileManage.CapTests.\(UUID().uuidString)"
        let capDefaults = UserDefaults(suiteName: capSuite)!
        defer { capDefaults.removePersistentDomain(forName: capSuite) }

        let capSettings = AppSettings(defaults: capDefaults)
        // 先写入 1 条极高访问频次的目录（即使时间较早也有高 Frecency）
        for _ in 0..<10 {
            capSettings.recordDirectoryVisit("/tmp/vip", at: t0.addingTimeInterval(-10 * 86_400))
        }
        // 写入 1 条 40 天前只访问 1 次的低分目录
        capSettings.recordDirectoryVisit("/tmp/cold", at: t0.addingTimeInterval(-40 * 86_400))
        // 再写入 120 条近期目录触发淘汰
        for i in 0..<120 {
            capSettings.recordDirectoryVisit("/tmp/recent-\(i)", at: t0.addingTimeInterval(Double(i)))
        }
        assert(capSettings.directoryVisits.count == AppSettings.maxDirectoryVisits)
        assert(capSettings.directoryVisits.contains { $0.path == "/tmp/vip" }, "High-frecency VIP folder should survive pruning")
        assert(!capSettings.directoryVisits.contains { $0.path == "/tmp/cold" }, "Lowest-frecency cold folder should be evicted")
    }

    // MARK: - 3. AppSettings Shortcut Persistence

    @MainActor
    private static func testAppSettingsShortcutPersistence() {
        let suite = "dev.sunpeng.FileManage.ShortcutTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let settings = AppSettings(defaults: defaults)
        assert(settings.commandPaletteShortcut == .defaultCommandPalette)
        assert(settings.isRecordingShortcut == false)

        let custom = KeyboardShortcutBinding(key: "p", modifiers: [.command, .option])
        settings.commandPaletteShortcut = custom
        settings.isRecordingShortcut = true

        let reloaded = AppSettings(defaults: defaults)
        assert(reloaded.commandPaletteShortcut == custom)
        assert(reloaded.isRecordingShortcut == false, "isRecordingShortcut must not persist")

        reloaded.resetCommandPaletteShortcut()
        assert(reloaded.commandPaletteShortcut == .defaultCommandPalette)

        // 损坏或非法数据回退默认 ⌘K
        let invalid = KeyboardShortcutBinding(key: "k", modifiers: [])
        defaults.set(try! JSONEncoder().encode(invalid), forKey: "settings.commandPaletteShortcut")
        let recovered = AppSettings(defaults: defaults)
        assert(recovered.commandPaletteShortcut == .defaultCommandPalette)
    }

    // MARK: - 4. KeyboardShortcutBinding & BuiltInShortcutCatalog

    private static func testKeyboardShortcutBindingAndCatalog() {
        let def = KeyboardShortcutBinding.defaultCommandPalette
        assert(def.isValid)
        assert(def.displayString == "⌘K")

        let allMods = KeyboardShortcutBinding(key: "p", modifiers: [.command, .shift, .option, .control, .numericPad])
        assert(allMods.isValid)
        assert(allMods.displayString == "⌃⌥⇧⌘P", "Display order must be ⌃⌥⇧⌘, got \(allMods.displayString)")

        let shiftCmdSpace = KeyboardShortcutBinding(key: "space", modifiers: [.command, .shift])
        assert(shiftCmdSpace.isValid)
        assert(shiftCmdSpace.displayString == "⇧⌘Space")

        // 非法快捷键校验
        assert(!KeyboardShortcutBinding(key: "k", modifiers: []).isValid, "Plain key must be invalid")
        assert(!KeyboardShortcutBinding(key: "k", modifiers: [.shift]).isValid, "Shift-only key must be invalid")
        assert(!KeyboardShortcutBinding(key: "escape", modifiers: [.command]).isValid, "Esc must be invalid")
        assert(!KeyboardShortcutBinding(key: "", modifiers: [.command]).isValid, "Empty key must be invalid")

        // Codable 往返
        let encoded = try! JSONEncoder().encode(allMods)
        let decoded = try! JSONDecoder().decode(KeyboardShortcutBinding.self, from: encoded)
        assert(decoded == allMods)
        assert(decoded.modifiersRawValue == NSEvent.ModifierFlags([.control, .option, .shift, .command]).rawValue)

        // 内置与系统冲突检测
        let cmdF = KeyboardShortcutBinding(key: "f", modifiers: .command)
        assert(BuiltInShortcutCatalog.conflictMessage(for: cmdF)?.contains("聚焦搜索") == true)

        let cmdQ = KeyboardShortcutBinding(key: "q", modifiers: .command)
        assert(BuiltInShortcutCatalog.conflictMessage(for: cmdQ) != nil)

        let cmdComma = KeyboardShortcutBinding(key: ",", modifiers: .command)
        assert(BuiltInShortcutCatalog.conflictMessage(for: cmdComma) != nil)

        let optCmdD = KeyboardShortcutBinding(key: "d", modifiers: [.command, .option])
        assert(BuiltInShortcutCatalog.conflictMessage(for: optCmdD) != nil)

        // 可用快捷键不应冲突
        assert(BuiltInShortcutCatalog.conflictMessage(for: def) == nil)
        assert(BuiltInShortcutCatalog.conflictMessage(for: KeyboardShortcutBinding(key: "p", modifiers: [.command, .option])) == nil)
        assert(BuiltInShortcutCatalog.conflictMessage(for: shiftCmdSpace) == nil)

        // swiftUIKeyEquivalent：F1~F12 应精确映射到功能键标量，不得落回字母 "f"
        let expectedFunctionKeys: [(String, Int)] = [
            ("f1", NSF1FunctionKey), ("f2", NSF2FunctionKey), ("f3", NSF3FunctionKey),
            ("f4", NSF4FunctionKey), ("f5", NSF5FunctionKey), ("f6", NSF6FunctionKey),
            ("f7", NSF7FunctionKey), ("f8", NSF8FunctionKey), ("f9", NSF9FunctionKey),
            ("f10", NSF10FunctionKey), ("f11", NSF11FunctionKey), ("f12", NSF12FunctionKey)
        ]
        for (name, scalarValue) in expectedFunctionKeys {
            let binding = KeyboardShortcutBinding(key: name, modifiers: [.command])
            assert(binding.isValid, "\(name) with ⌘ should be valid")
            let expected = Character(UnicodeScalar(scalarValue)!)
            assert(binding.swiftUIKeyEquivalent.character == expected,
                   "\(name) should map to function key scalar, got \(binding.swiftUIKeyEquivalent.character)")
            assert(binding.swiftUIKeyEquivalent.character != "f",
                   "\(name) must never fall back to letter 'f'")
        }

        // 其他特殊键的 swiftUIKeyEquivalent 断言
        assert(KeyboardShortcutBinding(key: "space", modifiers: [.command]).swiftUIKeyEquivalent == .space)
        assert(KeyboardShortcutBinding(key: "return", modifiers: [.command]).swiftUIKeyEquivalent == .return)
        assert(KeyboardShortcutBinding(key: "tab", modifiers: [.command]).swiftUIKeyEquivalent == .tab)
        assert(KeyboardShortcutBinding(key: "delete", modifiers: [.command]).swiftUIKeyEquivalent == .delete)
        assert(KeyboardShortcutBinding(key: "up", modifiers: [.command]).swiftUIKeyEquivalent == .upArrow)

        // NSEvent 匹配
        if let event = NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [.command],
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            characters: "k",
            charactersIgnoringModifiers: "k",
            isARepeat: false,
            keyCode: 40
        ) {
            assert(def.matches(event), "⌘K should match synthetic ⌘K event")
            assert(!shiftCmdSpace.matches(event), "⇧⌘Space should not match ⌘K event")
        }
    }

    // MARK: - 5. BrowserModel & Column View Visit Tracking

    @MainActor
    private static func testBrowserModelAndColumnVisitTracking() async {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("CommandPaletteVisitTests-\(UUID().uuidString)", isDirectory: true)
        let subA = base.appendingPathComponent("SubA", isDirectory: true)
        let subB = base.appendingPathComponent("SubB", isDirectory: true)
        let nestedFile = subA.appendingPathComponent("hello.txt")
        try! FileManager.default.createDirectory(at: subA, withIntermediateDirectories: true)
        try! FileManager.default.createDirectory(at: subB, withIntermediateDirectories: true)
        try! "hi".write(to: nestedFile, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: base) }

        let suite = "dev.sunpeng.FileManage.VisitTrackTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = AppSettings(defaults: defaults)

        // TabItem 初始化默认不记访问，切双栏初始化右栏不记访问
        let tab = TabItem(url: base, settings: settings)
        assert(settings.directoryVisits.isEmpty, "Initial TabItem load must not inflate visits")
        tab.isDualPane = true
        assert(settings.directoryVisits.isEmpty, "Enabling dual pane must not inflate visits")
        tab.isDualPane = false

        // 普通导航记录访问；重复导航到当前目录不重复计数；前进/后退不重复计数
        let browser = tab.leftBrowser
        browser.navigate(to: subA)
        assert(settings.directoryVisits.first(where: { $0.path == subA.standardizedFileURL.path })?.visitCount == 1)
        browser.navigate(to: subA)
        assert(settings.directoryVisits.first(where: { $0.path == subA.standardizedFileURL.path })?.visitCount == 1)

        browser.navigate(to: subB)
        assert(settings.directoryVisits.first(where: { $0.path == subB.standardizedFileURL.path })?.visitCount == 1)

        browser.goBack()
        assert(settings.directoryVisits.first(where: { $0.path == subA.standardizedFileURL.path })?.visitCount == 1,
               "goBack must not increment visit count")
        browser.goForward()
        assert(settings.directoryVisits.first(where: { $0.path == subB.standardizedFileURL.path })?.visitCount == 1,
               "goForward must not increment visit count")

        // 分栏视图：在父列划过文件夹展开子列不记录；焦点切入子列（index > 0）才记录一次
        let colSuite = "dev.sunpeng.FileManage.ColVisitTests.\(UUID().uuidString)"
        let colDefaults = UserDefaults(suiteName: colSuite)!
        defer { colDefaults.removePersistentDomain(forName: colSuite) }
        let colSettings = AppSettings(defaults: colDefaults)

        let colBrowser = BrowserModel(settings: colSettings)
        colBrowser.navigate(to: base, recordVisit: false)
        colBrowser.setViewMode(.columns)

        // 等待根目录异步加载完成
        for _ in 0..<40 {
            if let first = colBrowser.columns.first, !first.isLoading { break }
            try? await Task.sleep(for: .milliseconds(20))
        }
        guard let rootCol = colBrowser.columns.first else {
            fatalError("Expected root column")
        }

        // 在父列选中 SubA：展开第 2 列但 activeColumnID 仍在父列 -> 不记录 SubA
        colBrowser.updateSelection([subA], in: rootCol.id)
        assert(colBrowser.columns.count == 2, "Selecting folder in column 0 should append column 1")
        assert(colSettings.directoryVisits.isEmpty, "Previewing sibling folder in parent column must not record visit")

        // 切入第 2 列（通过 setActiveColumn，模拟点击或按 → 进入子列）-> 记录 SubA 一次
        let childColID = colBrowser.columns[1].id
        for _ in 0..<40 {
            if colBrowser.columns.count > 1, !colBrowser.columns[1].isLoading { break }
            try? await Task.sleep(for: .milliseconds(20))
        }
        colBrowser.setActiveColumn(childColID)
        assert(colSettings.directoryVisits.first(where: { $0.path == subA.standardizedFileURL.path })?.visitCount == 1,
               "Entering child column via setActiveColumn should record visit once")

        // 在同一子列内选中条目，以及在父子列间反复来回切换 -> 不虚增计数
        colBrowser.updateSelection([nestedFile], in: childColID)
        colBrowser.setActiveColumn(rootCol.id)
        colBrowser.setActiveColumn(childColID)
        assert(colSettings.directoryVisits.first(where: { $0.path == subA.standardizedFileURL.path })?.visitCount == 1,
               "Toggling focus back and forth between parent and child columns must not inflate visit count")
    }

    // MARK: - 5b. TabManager.applyWorkspace & AppState Modal Guards

    @MainActor
    private static func testWorkspaceApplyDoesNotInflateVisits() {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("CommandPaletteWorkspaceTests-\(UUID().uuidString)", isDirectory: true)
        let leftDir = base.appendingPathComponent("WSLeft", isDirectory: true)
        let rightDir = base.appendingPathComponent("WSRight", isDirectory: true)
        try! FileManager.default.createDirectory(at: leftDir, withIntermediateDirectories: true)
        try! FileManager.default.createDirectory(at: rightDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }

        let leftPath = leftDir.standardizedFileURL.path
        let rightPath = rightDir.standardizedFileURL.path
        let sharedSettings = AppSettings.shared
        sharedSettings.removeDirectoryVisit(leftPath)
        sharedSettings.removeDirectoryVisit(rightPath)
        defer {
            sharedSettings.removeDirectoryVisit(leftPath)
            sharedSettings.removeDirectoryVisit(rightPath)
        }

        let manager = TabManager(initialURL: base)
        let preset = WorkspacePreset(
            name: "测试工作区",
            tabs: [
                WorkspaceTabSnapshot(
                    leftPath: leftPath,
                    leftViewMode: .list,
                    leftSort: FileSortDescriptor(),
                    isDualPane: true,
                    splitRatio: 0.5,
                    activePane: .right,
                    rightPath: rightPath,
                    rightViewMode: .icons,
                    rightSort: FileSortDescriptor()
                )
            ],
            activeTabIndex: 0
        )
        manager.applyWorkspace(preset)

        assert(!sharedSettings.directoryVisits.contains { $0.path == leftPath },
               "applyWorkspace left pane restore must not record visit")
        assert(!sharedSettings.directoryVisits.contains { $0.path == rightPath },
               "applyWorkspace right pane restore must not record visit")
    }

    @MainActor
    private static func testAppStateModalGuardsAndInlineRenameCancellation() {
        let app = AppState()
        assert(!app.hasBlockingModalSheet)
        assert(!app.isCommandPalettePresented)

        // errorMessage 存在时阻断呼出面板
        app.errorMessage = "操作失败测试"
        assert(app.hasBlockingModalSheet, "errorMessage should block command palette")
        app.presentCommandPalette()
        assert(!app.isCommandPalettePresented, "Palette must not present while error alert is shown")
        app.errorMessage = nil

        // 模态 Sheet 存在时阻断呼出面板
        app.isGoToFolderPresented = true
        assert(app.hasBlockingModalSheet)
        app.presentCommandPalette()
        assert(!app.isCommandPalettePresented)
        app.isGoToFolderPresented = false

        // 行内重命名激活时呼出面板应先自动取消重命名，并递增 presentationID
        let dummyURL = FileManager.default.temporaryDirectory.appendingPathComponent("rename-test.txt")
        let dummyEntry = FileEntry(
            url: dummyURL,
            name: "rename-test.txt",
            isDirectory: false,
            isPackage: false,
            isHidden: false
        )
        app.renamingContext = RenamingContext(entry: dummyEntry, targetBrowser: app.browser)
        let idBefore = app.commandPalettePresentationID
        app.presentCommandPalette()
        assert(app.renamingContext == nil, "Presenting palette must cancel active inline rename")
        assert(app.isCommandPalettePresented)
        assert(app.commandPalettePresentationID == idBefore + 1, "presentationID should increment on present")

        app.dismissCommandPalette(restoreFocus: false)
        assert(!app.isCommandPalettePresented)
    }

    // MARK: - 6. FuzzyMatcher

    private static func testFuzzyMatcher() {
        // 精确 > 前缀 > 中间子序列
        let exact = FuzzyMatcher.match(query: "Views", in: "Views")!
        let prefix = FuzzyMatcher.match(query: "Views", in: "ViewsController")!
        let mid = FuzzyMatcher.match(query: "Views", in: "MyOldViewsArchive")!
        assert(exact.score > prefix.score, "Exact match should outrank prefix")
        assert(prefix.score > mid.score, "Prefix match should outrank middle match")

        // 大小写不敏感子序列
        let dl = FuzzyMatcher.match(query: "dl", in: "Downloads")
        assert(dl != nil)
        let highlightedDL = dl!.matchedRanges.map { String("Downloads"[$0]) }.joined()
        assert(highlightedDL.lowercased() == "dl", "Highlighted chars should be dl, got \(highlightedDL)")

        // 多词空格分词匹配
        let multi = FuzzyMatcher.match(query: "fm vw", in: "FileManage/Views")
        assert(multi != nil, "Multi-token query 'fm vw' should match 'FileManage/Views'")
        assert(!multi!.matchedRanges.isEmpty)
        for i in 1..<multi!.matchedRanges.count {
            assert(multi!.matchedRanges[i - 1].upperBound <= multi!.matchedRanges[i].lowerBound,
                   "Merged ranges must be sorted and non-overlapping")
        }

        // 词边界加分：FileManage 对 fm 的边界命中应高于随机散落匹配
        let boundary = FuzzyMatcher.match(query: "fm", in: "FileManage")!
        let scattered = FuzzyMatcher.match(query: "fm", in: "afooxxmb")!
        assert(boundary.score > scattered.score)

        // 中文匹配与高亮
        let cjk = FuzzyMatcher.match(query: "双栏", in: "开启双栏模式")!
        let cjkHighlighted = cjk.matchedRanges.map { String("开启双栏模式"[$0]) }.joined()
        assert(cjkHighlighted == "双栏")

        // 不匹配返回 nil
        assert(FuzzyMatcher.match(query: "xyz", in: "Downloads") == nil)

        // 超长文本（n > 256 走 matchGreedily 路径）与高亮区间边界安全
        let longPrefix = String(repeating: "abc/", count: 70) // 280 chars
        let longTarget = longPrefix + "TargetFolderName"
        assert(longTarget.count > 256)
        let longMatch = FuzzyMatcher.match(query: "targetname", in: longTarget)
        assert(longMatch != nil, "Long target (>256 chars) should match via greedy fallback")
        for range in longMatch!.matchedRanges {
            assert(range.lowerBound >= longTarget.startIndex && range.upperBound <= longTarget.endIndex)
            assert(range.lowerBound < range.upperBound)
        }
        let longExtracted = longMatch!.matchedRanges.map { String(longTarget[$0]) }.joined().lowercased()
        assert(longExtracted == "targetname", "Greedy matched text should equal query, got \(longExtracted)")

        // 组合字符（e + U+0301 vs é）与大小写展开 Unicode（İ）高亮范围不越界
        let decomposed = "Cafe\u{0301}Menu"
        let precomposedMatch = FuzzyMatcher.match(query: "café", in: decomposed)
        assert(precomposedMatch != nil, "Canonical equivalent 'café' should match decomposed 'Cafe\\u{0301}Menu'")
        for range in precomposedMatch!.matchedRanges {
            assert(range.lowerBound >= decomposed.startIndex && range.upperBound <= decomposed.endIndex)
        }
        let precomposed = "CaféMenu"
        let decomposedMatch = FuzzyMatcher.match(query: "cafe\u{0301}", in: precomposed)
        assert(decomposedMatch != nil, "Decomposed 'cafe\\u{0301}' should match precomposed 'CaféMenu'")
        for range in decomposedMatch!.matchedRanges {
            assert(range.lowerBound >= precomposed.startIndex && range.upperBound <= precomposed.endIndex)
        }

        let turkish = "İstanbul"
        let turkishMatch = FuzzyMatcher.match(query: "İst", in: turkish)
        assert(turkishMatch != nil, "Turkish 'İst' should match 'İstanbul'")
        for range in turkishMatch!.matchedRanges {
            assert(range.lowerBound >= turkish.startIndex && range.upperBound <= turkish.endIndex)
        }
    }

    // MARK: - 7. CommandPaletteEngine

    private static func testCommandPaletteEngine() {
        // 前缀解析
        let pAction = CommandPaletteEngine.parseQuery("> dual", selectedCategory: .all)
        assert(pAction.effectiveCategory == .action && pAction.searchText == "dual" && pAction.prefixMatched)

        let pTab = CommandPaletteEngine.parseQuery("  @docs", selectedCategory: .all)
        assert(pTab.effectiveCategory == .openTab && pTab.searchText == "docs" && pTab.prefixMatched)

        let pWork = CommandPaletteEngine.parseQuery("#dev", selectedCategory: .all)
        assert(pWork.effectiveCategory == .workspace && pWork.searchText == "dev" && pWork.prefixMatched)

        let pFav = CommandPaletteEngine.parseQuery("*code", selectedCategory: .all)
        assert(pFav.effectiveCategory == .favorite && pFav.searchText == "code" && pFav.prefixMatched)

        let pNone = CommandPaletteEngine.parseQuery("views", selectedCategory: .frequentFolder)
        assert(pNone.effectiveCategory == .frequentFolder && pNone.searchText == "views" && !pNone.prefixMatched)

        // 构建测试快照
        let now = Date(timeIntervalSince1970: 1_760_000_000)
        let home = "/Users/tester"
        let sharedFavPath = "/Users/tester/Code/FileManage"
        let favOnlyPath = "/Users/tester/Documents"
        let missingPath = "/Users/tester/DeletedFolder"
        let hotPath = "/Users/tester/Downloads"

        let tabActiveID = UUID()
        let tabOtherID = UUID()

        let workspace = WorkspacePreset(
            name: "开发工作区",
            tabs: [
                WorkspaceTabSnapshot(
                    leftPath: sharedFavPath,
                    leftViewMode: .list,
                    leftSort: FileSortDescriptor(),
                    isDualPane: true,
                    splitRatio: 0.5,
                    activePane: .left,
                    rightPath: hotPath,
                    rightViewMode: .list,
                    rightSort: FileSortDescriptor()
                )
            ],
            activeTabIndex: 0
        )

        let snapshot = CommandPaletteSnapshot(
            openTabs: [
                .init(id: tabActiveID, title: "Home", path: home, isActive: true),
                .init(id: tabOtherID, title: "Downloads", path: hotPath, isActive: false)
            ],
            directoryVisits: [
                DirectoryVisitRecord(path: sharedFavPath, visitCount: 8, lastVisitedAt: now.addingTimeInterval(-120)),
                DirectoryVisitRecord(path: hotPath, visitCount: 3, lastVisitedAt: now.addingTimeInterval(-300)),
                DirectoryVisitRecord(path: missingPath, visitCount: 2, lastVisitedAt: now.addingTimeInterval(-600))
            ],
            favorites: [
                FavoriteLocation(path: sharedFavPath, name: "FileManage"),
                FavoriteLocation(path: favOnlyPath, name: "文稿")
            ],
            workspaces: [workspace],
            environment: .init(
                isDualPane: true,
                canCloseActiveTab: false,
                showHiddenFiles: true,
                showInspector: false,
                showPathBar: true,
                showStatusBar: true,
                currentViewMode: .list
            ),
            existingPaths: [
                sharedFavPath: true,
                hotPath: true,
                favOnlyPath: true,
                missingPath: false
            ],
            homePath: home
        )

        // 空输入「全部」视图：分组顺序 & 去重 & 非当前标签排前
        let emptyAll = CommandPaletteEngine.results(for: "", category: .all, snapshot: snapshot, now: now)
        assert(emptyAll.map(\.category) == [.openTab, .frequentFolder, .favorite, .workspace, .action])
        assert(emptyAll[0].items.first?.id == "tab:\(tabOtherID.uuidString)", "Non-active tab should rank before active tab")
        assert(emptyAll[0].items.last?.badge == "当前")

        // 收藏与高频目录在「全部」中不重复出现
        let folderPathsInEmptyAll: [String] = emptyAll
            .filter { $0.category == .frequentFolder || $0.category == .favorite }
            .flatMap(\.items)
            .compactMap {
                if case .openFolder(let url) = $0.payload { return url.standardizedFileURL.path }
                return nil
            }
        assert(folderPathsInEmptyAll.filter { $0 == sharedFavPath }.count == 1,
               "Shared favorite+frequent path must be deduplicated in .all")

        // 切换到单分类胶囊时各自完整展示
        let favOnly = CommandPaletteEngine.results(for: "", category: .favorite, snapshot: snapshot, now: now)
        assert(favOnly.first?.items.count == 2)
        let freqOnly = CommandPaletteEngine.results(for: "", category: .frequentFolder, snapshot: snapshot, now: now)
        assert(freqOnly.first?.items.count == 3)

        // 失效路径标注
        let missingItem = freqOnly.first?.items.first {
            if case .openFolder(let url) = $0.payload { return url.standardizedFileURL.path == missingPath }
            return false
        }
        assert(missingItem?.isAvailable == false)
        assert(missingItem?.badge == "路径不存在")

        // 非空查询：收藏与高频去重且保留收藏身份
        let searchFM = CommandPaletteEngine.results(for: "FileManage", category: .all, snapshot: snapshot, now: now)
        let fmItems = searchFM.flatMap(\.items).filter {
            if case .openFolder(let url) = $0.payload { return url.standardizedFileURL.path == sharedFavPath }
            return false
        }
        assert(fmItems.count == 1, "Shared favorite+frequent folder should appear once in search")
        assert(fmItems.first?.category == .favorite)

        // 前缀操作搜索 & 动态环境状态
        let dualSearch = CommandPaletteEngine.results(for: ">dual", category: .all, snapshot: snapshot, now: now)
        let dualItem = dualSearch.flatMap(\.items).first
        assert(dualItem?.title == "关闭双栏模式", "Action title should reflect active dual pane state")

        let colViewSearch = CommandPaletteEngine.results(for: ">column", category: .all, snapshot: snapshot, now: now)
        let colViewItem = colViewSearch.flatMap(\.items).first
        assert(colViewItem?.isAvailable == false, "Column view action should be disabled in dual pane mode")

        let closeTabSearch = CommandPaletteEngine.results(for: ">close tab", category: .all, snapshot: snapshot, now: now)
        assert(closeTabSearch.flatMap(\.items).first?.isAvailable == false, "Close tab should be disabled when single tab")

        // 跨字段多词匹配（父路径 "Code" + 目录名 "FileManage"）与去重断言
        let crossField = CommandPaletteEngine.results(for: "Code FileManage", category: .all, snapshot: snapshot, now: now)
        let crossFolderItems = crossField.flatMap(\.items).filter {
            if case .openFolder(let url) = $0.payload { return url.standardizedFileURL.path == sharedFavPath }
            return false
        }
        assert(crossFolderItems.count == 1, "Cross-field multi-token query should match and deduplicate shared folder")
        assert(crossFolderItems.first?.category == .favorite, "Deduplicated folder should keep favorite identity")
        assert(!(crossFolderItems.first?.titleMatchedRanges.isEmpty ?? true), "Title matched ranges should be populated")
        assert(!(crossFolderItems.first?.subtitleMatchedRanges.isEmpty ?? true), "Subtitle matched ranges should be populated")

        // 工作区副标题包含替换当前标签提示
        let wsSearch = CommandPaletteEngine.results(for: "#开发", category: .all, snapshot: snapshot, now: now)
        assert(wsSearch.flatMap(\.items).first?.subtitle.contains("替换当前标签") == true)
    }
}
