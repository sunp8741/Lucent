import AppKit
import Foundation

@main
enum Phase3ProFeaturesTests {
    @MainActor
    static func main() async {
        print("Running Phase3ProFeaturesTests...")
        testSyntaxHighlightingAndMarkdown()
        await testArchiveBrowsingAndSingleFileExtraction()
        await testDualEngineSearchFilters()
        testWorkspaceSnapshotAndRestore()
        testFinderTagColorMapping()
        print("Phase3ProFeaturesTests passed!")
    }

    // MARK: - Syntax Highlighting & Markdown

    private static func testSyntaxHighlightingAndMarkdown() {
        assert(CodeSyntaxHighlighter.Language.detect(fileExtension: "swift") == .swift)
        assert(CodeSyntaxHighlighter.Language.detect(fileExtension: "tsx") == .typescript)
        assert(CodeSyntaxHighlighter.Language.detect(fileExtension: "py") == .python)
        assert(CodeSyntaxHighlighter.Language.detect(fileExtension: "unknown") == .plain)

        let swiftCode = """
        // Comment line
        struct Demo {
            let count = 42
            let title = "hello"
        }
        """
        let highlighted = CodeSyntaxHighlighter.highlight(swiftCode, language: .swift)
        assert(highlighted.string == swiftCode)
        // Check that multiple distinct foreground colors were applied
        var colors = Set<NSColor>()
        highlighted.enumerateAttribute(.foregroundColor, in: NSRange(location: 0, length: highlighted.length)) { value, _, _ in
            if let color = value as? NSColor {
                colors.insert(color)
            }
        }
        assert(colors.count >= 4, "Expected syntax highlighting to apply multiple colors, got \(colors.count)")

        let md = """
        # Heading 1

        A paragraph with **bold** and `inline`.

        - Item A
        - Item B

        ```swift
        let x = 1
        ```
        """
        let rendered = CodeSyntaxHighlighter.renderMarkdown(md)
        assert(rendered.string.contains("Heading 1"))
        assert(rendered.string.contains("•  Item A"))
        assert(rendered.string.contains("let x = 1"))
    }

    // MARK: - Archive Browser & Single File Extraction

    @MainActor
    private static func testArchiveBrowsingAndSingleFileExtraction() async {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("phase3-archive-\(UUID().uuidString)", isDirectory: true)
        let srcDir = root.appendingPathComponent("payload", isDirectory: true)
        let nestedDir = srcDir.appendingPathComponent("docs", isDirectory: true)
        let outDir = root.appendingPathComponent("extracted", isDirectory: true)
        try! fm.createDirectory(at: nestedDir, withIntermediateDirectories: true)
        try! fm.createDirectory(at: outDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        try! "hello archive".write(to: nestedDir.appendingPathComponent("readme.txt"), atomically: true, encoding: .utf8)
        try! "top level".write(to: srcDir.appendingPathComponent("root.txt"), atomically: true, encoding: .utf8)

        let zipURL = root.appendingPathComponent("sample.zip")
        try! ArchiveCompressor.compress([srcDir], to: zipURL)

        let contents = try! await ArchiveBrowserService.listContents(of: zipURL)
        assert(contents.totalFiles == 2, "Expected 2 files in zip, got \(contents.totalFiles)")
        let topLevel = contents.children(in: "")
        assert(topLevel.contains { $0.name == "payload" && $0.isDirectory }, "Expected payload directory at zip root")

        let docsChildren = contents.children(in: "payload/docs")
        assert(docsChildren.count == 1 && docsChildren[0].name == "readme.txt",
               "Expected readme.txt under payload/docs, got \(docsChildren)")

        let searchHits = contents.search("readme")
        assert(searchHits.count == 1 && searchHits[0].path == "payload/docs/readme.txt")

        // Safe single-file extraction
        let extractedFile = try! await ArchiveBrowserService.extractSingleFile(
            from: zipURL,
            entryPath: "payload/docs/readme.txt",
            into: outDir
        )
        let extractedText = try! String(contentsOf: extractedFile, encoding: .utf8)
        assert(extractedText == "hello archive", "Unexpected extracted content: \(extractedText)")

        // Path traversal must be rejected
        var rejectedTraversal = false
        do {
            _ = try ArchiveBrowserService.extractSingleFileSync(
                from: zipURL,
                entryPath: "../etc/passwd",
                into: outDir
            )
        } catch {
            rejectedTraversal = true
        }
        assert(rejectedTraversal, "Path traversal entryPath must be rejected")
    }

    // MARK: - Dual Engine Search Filters

    @MainActor
    private static func testDualEngineSearchFilters() async {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("phase3-search-\(UUID().uuidString)", isDirectory: true)
        let nodeModules = root.appendingPathComponent("node_modules/pkg", isDirectory: true)
        let src = root.appendingPathComponent("src", isDirectory: true)
        try! fm.createDirectory(at: nodeModules, withIntermediateDirectories: true)
        try! fm.createDirectory(at: src, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        let ignoredFile = nodeModules.appendingPathComponent("target_123.js")
        let keptFile = src.appendingPathComponent("target_456.swift")
        let taggedFile = src.appendingPathComponent("tagged_note.txt")
        try! "console.log(1)".write(to: ignoredFile, atomically: true, encoding: .utf8)
        try! "let a = 1".write(to: keptFile, atomically: true, encoding: .utf8)
        try! "tagged content".write(to: taggedFile, atomically: true, encoding: .utf8)
        try! FileInspectorService.writeTags(["红色"], for: taggedFile)

        // 1. Regex + ignoreDevFolders skips node_modules
        let regexRequest = SearchRequest(
            query: "^target_\\d+\\.",
            roots: [root],
            matchesName: true,
            matchesContent: false,
            kind: .all,
            includeHidden: false,
            engineMode: .auto,
            useRegex: true,
            ignoreDevFolders: true
        )
        assert(!SearchEngine.shouldUseSpotlight(for: regexRequest), "Regex must route to filesystem scanner")
        var regexHits: [SearchHit] = []
        for await event in SearchEngine.search(regexRequest) {
            if case .batch(let batch) = event { regexHits.append(contentsOf: batch) }
        }
        assert(regexHits.count == 1 && regexHits[0].name == "target_456.swift",
               "Expected only src/target_456.swift, got \(regexHits.map(\.name))")

        // 2. Tag filter in filesystem mode
        let tagRequest = SearchRequest(
            query: "",
            roots: [root],
            matchesName: true,
            matchesContent: false,
            kind: .all,
            includeHidden: false,
            engineMode: .filesystem,
            tagFilter: "红色"
        )
        var tagHits: [SearchHit] = []
        for await event in SearchEngine.search(tagRequest) {
            if case .batch(let batch) = event { tagHits.append(contentsOf: batch) }
        }
        assert(tagHits.count == 1 && tagHits[0].name == "tagged_note.txt",
               "Expected tagged_note.txt, got \(tagHits.map(\.name))")

        // 3. Spotlight routing & predicate construction
        let globalSpotlightReq = SearchRequest(
            query: "invoice",
            roots: [],
            matchesName: true,
            matchesContent: false,
            kind: .all,
            includeHidden: false,
            engineMode: .auto,
            isGlobalScope: true
        )
        assert(SearchEngine.shouldUseSpotlight(for: globalSpotlightReq), "Global auto search should use Spotlight")
        assert(SpotlightSearchEngine.buildPredicate(for: globalSpotlightReq) != nil)

        // 4. Size & Date filters
        assert(SearchSizeFilter.under1MB.matches(fileSize: 512, isDirectory: false))
        assert(!SearchSizeFilter.over100MB.matches(fileSize: 512, isDirectory: false))
        assert(SearchDateFilter.today.matches(date: .now))
    }

    // MARK: - Workspaces

    @MainActor
    private static func testWorkspaceSnapshotAndRestore() {
        let fm = FileManager.default
        let dirA = fm.temporaryDirectory.appendingPathComponent("ws-a-\(UUID().uuidString)", isDirectory: true)
        let dirB = fm.temporaryDirectory.appendingPathComponent("ws-b-\(UUID().uuidString)", isDirectory: true)
        try! fm.createDirectory(at: dirA, withIntermediateDirectories: true)
        try! fm.createDirectory(at: dirB, withIntermediateDirectories: true)
        defer {
            try? fm.removeItem(at: dirA)
            try? fm.removeItem(at: dirB)
        }

        let manager = TabManager(initialURL: dirA)
        let tab2 = manager.newTab(url: dirB)
        tab2.isDualPane = true
        tab2.splitRatio = 0.62
        tab2.rightBrowser.navigate(to: dirA)
        tab2.activePane = .right

        let preset = manager.makeWorkspaceSnapshot(name: "开发工作区")
        assert(preset.tabs.count == 2)
        assert(preset.activeTabIndex == 1)
        assert(preset.tabs[1].isDualPane == true)
        assert(abs(preset.tabs[1].splitRatio - 0.62) < 0.01)

        // Persist via AppSettings and reload
        let suite = "dev.sunpeng.FileManage.Phase3Tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let settings = AppSettings(defaults: defaults)
        settings.saveWorkspace(preset)
        let reloaded = AppSettings(defaults: defaults)
        assert(reloaded.workspaces.count == 1)
        assert(reloaded.workspaces[0].name == "开发工作区")

        // Apply to a brand-new TabManager
        let restoredManager = TabManager(initialURL: fm.homeDirectoryForCurrentUser)
        restoredManager.applyWorkspace(reloaded.workspaces[0])
        assert(restoredManager.tabs.count == 2)
        assert(restoredManager.activeTab.isDualPane == true)
        assert(restoredManager.activeTab.activePane == .right)
        assert(restoredManager.activeTab.leftBrowser.rootURL?.hasSameFileLocation(as: dirB) == true)
        assert(restoredManager.activeTab.rightBrowser.rootURL?.hasSameFileLocation(as: dirA) == true)
    }

    private static func testFinderTagColorMapping() {
        assert(FinderTagOption.color(forTagName: "红色") == .red)
        assert(FinderTagOption.color(forTagName: "Red") == .red)
        assert(FinderTagOption.color(forTagName: "蓝色") == .blue)
        assert(FinderTagOption.color(forTagName: "Blue") == .blue)
        assert(FinderTagOption.color(forTagName: "CustomUnknown") == nil)
    }
}
