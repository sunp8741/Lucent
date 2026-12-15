import Foundation

@main
struct FileOperationTests {
    static func main() throws {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("FileOperationTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }

        try testReplace(in: base)
        try testAffix(in: base)
        try testNumbering(in: base)
        try testConflicts(in: base)
        try testApplySwap(in: base)
        try testZip(in: base)
        try testTar(in: base)
        try testCompress(in: base)
        try testDetailedCopy(in: base)

        print("FileOperationTests passed")
    }

    // MARK: - Helpers

    @discardableResult
    static func makeFile(_ name: String, in directory: URL, contents: String = "content") throws -> FileEntry {
        let url = directory.appendingPathComponent(name)
        try contents.write(to: url, atomically: true, encoding: .utf8)
        return FileEntry(url: url, name: name, isDirectory: false, isPackage: false, isHidden: false)
    }

    static func makeEntry(_ url: URL) -> FileEntry {
        FileEntry(
            url: url,
            name: url.lastPathComponent,
            isDirectory: false,
            isPackage: false,
            isHidden: false
        )
    }

    // MARK: - Rules

    static func testReplace(in base: URL) throws {
        let directory = base.appendingPathComponent("replace", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let first = try makeFile("IMG_001.JPG", in: directory)
        let second = try makeFile("IMG_002.JPG", in: directory)

        var rule = BatchRenameRule()
        rule.mode = .replace
        rule.find = "IMG_"
        rule.replaceWith = "照片-"

        let items = try BatchRename.plan(entries: [first, second], rule: rule).get()
        assert(items.map(\.destinationName) == ["照片-001.JPG", "照片-002.JPG"],
               "查找替换应保留扩展名，实际：\(items.map(\.destinationName))")

        var deleteRule = rule
        deleteRule.replaceWith = ""
        let deleted = try BatchRename.plan(entries: [first], rule: deleteRule).get()
        assert(deleted.first?.destinationName == "001.JPG", "替换为空应删除匹配文本")

        // 多段扩展名只去掉最后一段。
        let archive = try makeFile("data.tar.gz", in: directory)
        var prefixRule = BatchRenameRule()
        prefixRule.mode = .affix
        prefixRule.prefix = "old-"
        let renamed = try BatchRename.plan(entries: [archive], rule: prefixRule).get()
        assert(renamed.first?.destinationName == "old-data.tar.gz",
               "多段扩展名应保留 .tar.gz，实际：\(String(describing: renamed.first?.destinationName))")
    }

    static func testAffix(in base: URL) throws {
        let directory = base.appendingPathComponent("affix", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let report = try makeFile("report.pdf", in: directory)
        let folderURL = directory.appendingPathComponent("docs", isDirectory: true)
        try FileManager.default.createDirectory(at: folderURL, withIntermediateDirectories: true)
        let folder = FileEntry(url: folderURL, name: "docs", isDirectory: true, isPackage: false, isHidden: false)

        var rule = BatchRenameRule()
        rule.mode = .affix
        rule.prefix = "备份-"
        rule.suffix = "_v2"

        let items = try BatchRename.plan(entries: [report, folder], rule: rule).get()
        assert(items.map(\.destinationName) == ["备份-report_v2.pdf", "备份-docs_v2"],
               "前后缀应作用于主文件名，文件夹不拆分扩展名：\(items.map(\.destinationName))")
    }

    static func testNumbering(in base: URL) throws {
        let directory = base.appendingPathComponent("numbering", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let entries = try [
            makeFile("a.txt", in: directory),
            makeFile("b.txt", in: directory),
            makeFile("c.txt", in: directory)
        ]

        var rule = BatchRenameRule()
        rule.mode = .numbering
        rule.numberBaseName = "文件"
        rule.startNumber = 1
        rule.numberPadding = 3

        let items = try BatchRename.plan(entries: entries, rule: rule).get()
        assert(items.map(\.destinationName) == ["文件001.txt", "文件002.txt", "文件003.txt"],
               "编号结果错误：\(items.map(\.destinationName))")
    }

    static func testConflicts(in base: URL) throws {
        let directory = base.appendingPathComponent("conflicts", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let first = try makeFile("a0.txt", in: directory)
        let second = try makeFile("a00.txt", in: directory)
        var rule = BatchRenameRule()
        rule.mode = .replace
        rule.find = "0"
        rule.replaceWith = ""

        switch BatchRename.plan(entries: [first, second], rule: rule) {
        case .success(let items):
            assertionFailure("重复目标名应被拒绝：\(items.map(\.destinationName))")
        case .failure(let error):
            guard case .duplicateName = error else {
                assertionFailure("期望 duplicateName，实际：\(error)")
                return
            }
        }

        let target = try makeFile("target.txt", in: directory)
        _ = target
        let source = try makeFile("source.txt", in: directory)
        var renameRule = BatchRenameRule()
        renameRule.mode = .replace
        renameRule.find = "source"
        renameRule.replaceWith = "target"

        switch BatchRename.plan(entries: [source], rule: renameRule) {
        case .success:
            assertionFailure("已存在的目标名应被拒绝")
        case .failure(let error):
            guard case .nameExists = error else {
                assertionFailure("期望 nameExists，实际：\(error)")
                return
            }
        }
    }

    static func testApplySwap(in base: URL) throws {
        let directory = base.appendingPathComponent("swap", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let a = try makeFile("a.txt", in: directory, contents: "A")
        let b = try makeFile("b.txt", in: directory, contents: "B")

        let items = [
            BatchRename.Item(source: a.url, destination: b.url),
            BatchRename.Item(source: b.url, destination: a.url)
        ]
        try BatchRename.apply(items)

        let aContents = try String(contentsOf: a.url, encoding: .utf8)
        let bContents = try String(contentsOf: b.url, encoding: .utf8)
        assert(aContents == "B", "互换后 a.txt 应为 B")
        assert(bContents == "A", "互换后 b.txt 应为 A")
    }

    // MARK: - Archives

    static func run(_ executable: String, _ arguments: [String], cwd: URL? = nil) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.currentDirectoryURL = cwd
        let pipe = Pipe()
        process.standardError = pipe
        try process.run()
        process.waitUntilExit()
        if process.terminationStatus != 0 {
            let message = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            throw NSError(domain: "test", code: Int(process.terminationStatus),
                          userInfo: [NSLocalizedDescriptionKey: message])
        }
    }

    static func testZip(in base: URL) throws {
        let payload = base.appendingPathComponent("zip-payload", isDirectory: true)
        let output = base.appendingPathComponent("zip-output", isDirectory: true)
        try FileManager.default.createDirectory(at: payload, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        try "hello".write(to: payload.appendingPathComponent("hello.txt"), atomically: true, encoding: .utf8)
        let nested = payload.appendingPathComponent("nested", isDirectory: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        try "nested".write(to: nested.appendingPathComponent("inner.txt"), atomically: true, encoding: .utf8)

        let archive = base.appendingPathComponent("sample.zip")
        try run("/usr/bin/zip", ["-qr", archive.path, "."], cwd: payload)
        assert(ArchiveExtractor.canExtract(archive))
        try ArchiveExtractor.extract(archive, into: output)

        assert(FileManager.default.fileExists(atPath: output.appendingPathComponent("hello.txt").path),
               "zip 内文件未解出")
        let hello = try String(contentsOf: output.appendingPathComponent("hello.txt"), encoding: .utf8)
        assert(hello == "hello", "zip 内文件内容不完整")
        assert(FileManager.default.fileExists(atPath: output.appendingPathComponent("nested/inner.txt").path),
               "zip 内嵌套目录未解出")
    }

    static func testTar(in base: URL) throws {
        let payload = base.appendingPathComponent("tar-payload", isDirectory: true)
        let output = base.appendingPathComponent("tar-output", isDirectory: true)
        try FileManager.default.createDirectory(at: payload, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        try "tar-data".write(to: payload.appendingPathComponent("data.txt"), atomically: true, encoding: .utf8)

        let archive = base.appendingPathComponent("sample.tgz")
        try run("/usr/bin/tar", ["-czf", archive.path, "-C", payload.path, "."])
        assert(ArchiveExtractor.canExtract(archive))
        try ArchiveExtractor.extract(archive, into: output)

        let tarData = try String(contentsOf: output.appendingPathComponent("data.txt"), encoding: .utf8)
        assert(tarData == "tar-data", "tar 解压内容不完整")
        assert(!ArchiveExtractor.canExtract(base.appendingPathComponent("plain.txt")),
               "非压缩文件不应被判定为可解压")
    }

    // MARK: - Compress

    static func testCompress(in base: URL) throws {
        let payload = base.appendingPathComponent("compress-payload", isDirectory: true)
        try FileManager.default.createDirectory(at: payload, withIntermediateDirectories: true)
        let first = try makeFile("one.txt", in: payload, contents: "one")
        let second = try makeFile("two.txt", in: payload, contents: "two")
        let folder = payload.appendingPathComponent("folder", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try "inner".write(to: folder.appendingPathComponent("inner.txt"), atomically: true, encoding: .utf8)

        // 单个文件：以文件名命名，压缩包内直接是文件本身。
        let single = ArchiveCompressor.uniqueDestination(for: [first.url], in: payload)
        assert(single.lastPathComponent == "one.zip", "单文件命名错误：\(single.lastPathComponent)")
        try ArchiveCompressor.compress([first.url], to: single)

        let singleOutput = base.appendingPathComponent("compress-single", isDirectory: true)
        try FileManager.default.createDirectory(at: singleOutput, withIntermediateDirectories: true)
        try ArchiveExtractor.extract(single, into: singleOutput)
        let extracted = try String(contentsOf: singleOutput.appendingPathComponent("one.txt"), encoding: .utf8)
        assert(extracted == "one", "单文件压缩内容不完整")

        // 文件夹：压缩包内保留文件夹本身。
        let folderZip = ArchiveCompressor.uniqueDestination(for: [folder], in: payload)
        assert(folderZip.lastPathComponent == "folder.zip", "文件夹命名错误：\(folderZip.lastPathComponent)")
        try ArchiveCompressor.compress([folder], to: folderZip)

        let folderOutput = base.appendingPathComponent("compress-folder", isDirectory: true)
        try FileManager.default.createDirectory(at: folderOutput, withIntermediateDirectories: true)
        try ArchiveExtractor.extract(folderZip, into: folderOutput)
        let inner = try String(
            contentsOf: folderOutput.appendingPathComponent("folder/inner.txt"),
            encoding: .utf8
        )
        assert(inner == "inner", "文件夹压缩应保留目录结构")

        // 多选：统一命名为「归档.zip」。
        let multi = ArchiveCompressor.uniqueDestination(for: [first.url, second.url], in: payload)
        assert(multi.lastPathComponent == "归档.zip", "多选命名错误：\(multi.lastPathComponent)")
        try ArchiveCompressor.compress([first.url, second.url], to: multi)

        let multiOutput = base.appendingPathComponent("compress-multi", isDirectory: true)
        try FileManager.default.createDirectory(at: multiOutput, withIntermediateDirectories: true)
        try ArchiveExtractor.extract(multi, into: multiOutput)
        assert(FileManager.default.fileExists(atPath: multiOutput.appendingPathComponent("one.txt").path))
        assert(FileManager.default.fileExists(atPath: multiOutput.appendingPathComponent("two.txt").path),
               "多选压缩应包含全部文件")

        // 重名递增。
        let again = ArchiveCompressor.uniqueDestination(for: [first.url], in: payload)
        assert(again.lastPathComponent == "one 2.zip", "重名应递增：\(again.lastPathComponent)")
    }

    // MARK: - Copy

    static func testDetailedCopy(in base: URL) throws {
        let source = base.appendingPathComponent("copy-source", isDirectory: true)
        let target = base.appendingPathComponent("copy-target", isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        let file = try makeFile("first.txt", in: source)

        let result = FileImport.copyDetailed([file.url], into: target)
        assert(result.failures.isEmpty)
        assert(result.created.map(\.lastPathComponent) == ["first.txt"],
               "应返回实际创建的副本路径，实际：\(result.created)")

        let missing = source.appendingPathComponent("missing.txt")
        let failed = FileImport.copyDetailed([missing], into: target)
        assert(failed.created.isEmpty && failed.failures == ["missing.txt"],
               "失败项应只进入 failures")
    }
}
