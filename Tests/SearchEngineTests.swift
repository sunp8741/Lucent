import Foundation

@main
enum SearchEngineTests {

    static func main() async {
        let root = makeTree()
        defer { try? FileManager.default.removeItem(at: root) }

        await testNameMatch(root)
        await testRecursiveMatch(root)
        await testContentMatch(root)
        await testKindFilter(root)
        await testHiddenFiles(root)
        await testPackageContentsSkipped(root)
        await testLimitTruncates(root)
        await testEmptyQuery(root)

        print("SearchEngineTests passed")
    }

    // MARK: - Cases

    static func testNameMatch(_ root: URL) async {
        let (hits, _) = await collect(request(root, query: "ALPHA"))
        assert(hits.count == 1, "名称匹配应忽略大小写，实际 \(hits.count)")
        assert(hits.first?.name == "alpha.txt", "命中项应为 alpha.txt")
    }

    static func testRecursiveMatch(_ root: URL) async {
        let (hits, _) = await collect(request(root, query: "find-me"))
        assert(hits.count == 1, "应递归搜索子目录，实际 \(hits.count)")
        assert(hits.first?.url.path.hasSuffix("/sub/find-me.txt") == true, "应命中子目录文件")
    }

    static func testContentMatch(_ root: URL) async {
        var req = request(root, query: "needle")
        req.matchesName = false
        req.matchesContent = true
        let (hits, _) = await collect(req)
        assert(hits.count == 1, "内容匹配应找到 1 个文件，实际 \(hits.count)")
        assert(hits.first?.name == "content.txt", "应命中 content.txt")
    }

    static func testKindFilter(_ root: URL) async {
        var req = request(root, query: ".")
        req.kind = .images
        let (hits, _) = await collect(req)
        assert(hits.allSatisfy { $0.url.pathExtension.lowercased() == "png" }, "种类过滤应只返回图片")
        assert(hits.contains { $0.name == "Beta.PNG" }, "应包含 Beta.PNG")
    }

    static func testHiddenFiles(_ root: URL) async {
        let (visible, _) = await collect(request(root, query: "hidden-file"))
        assert(visible.isEmpty, "默认应排除隐藏文件")

        var req = request(root, query: "hidden-file")
        req.includeHidden = true
        let (hidden, _) = await collect(req)
        assert(hidden.count == 1, "包含隐藏文件时应命中 1 个，实际 \(hidden.count)")
    }

    static func testPackageContentsSkipped(_ root: URL) async {
        let (hits, _) = await collect(request(root, query: "inside-bundle"))
        assert(hits.isEmpty, "包内部文件不应参与搜索")
    }

    static func testLimitTruncates(_ root: URL) async {
        var req = request(root, query: "txt")
        req.limit = 1
        let (hits, truncated) = await collect(req)
        assert(hits.count == 1, "限制为 1 时应只返回 1 项，实际 \(hits.count)")
        assert(truncated, "超过限制应标记截断")
    }

    static func testEmptyQuery(_ root: URL) async {
        let (hits, _) = await collect(request(root, query: "   "))
        assert(hits.isEmpty, "空查询不应返回结果")
    }

    // MARK: - Helpers

    static func request(_ root: URL, query: String) -> SearchRequest {
        SearchRequest(
            query: query,
            roots: [root],
            matchesName: true,
            matchesContent: false,
            kind: .all,
            includeHidden: false
        )
    }

    static func collect(_ request: SearchRequest) async -> (hits: [SearchHit], truncated: Bool) {
        var hits: [SearchHit] = []
        var truncated = false
        for await event in SearchEngine.search(request) {
            switch event {
            case .batch(let batch):
                hits.append(contentsOf: batch)
            case .finished(_, let value):
                truncated = value
            }
        }
        return (hits, truncated)
    }

    static func makeTree() -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("search-tests-\(UUID().uuidString)", isDirectory: true)
        let fileManager = FileManager.default
        try? fileManager.createDirectory(at: root, withIntermediateDirectories: true)
        try? fileManager.createDirectory(
            at: root.appendingPathComponent("sub", isDirectory: true),
            withIntermediateDirectories: true
        )
        try? fileManager.createDirectory(
            at: root.appendingPathComponent("bundle.app/Contents", isDirectory: true),
            withIntermediateDirectories: true
        )

        write("alpha.txt", in: root, contents: "alpha")
        write("content.txt", in: root, contents: "this file contains a needle")
        write("find-me.txt", in: root.appendingPathComponent("sub"), contents: "nested")
        write(".hidden-file.txt", in: root, contents: "secret")
        write("Beta.PNG", in: root, contents: "png")
        write("inside-bundle.txt", in: root.appendingPathComponent("bundle.app/Contents"), contents: "nope")

        return root
    }

    static func write(_ name: String, in directory: URL, contents: String) {
        try? contents.write(
            to: directory.appendingPathComponent(name),
            atomically: true,
            encoding: .utf8
        )
    }
}
