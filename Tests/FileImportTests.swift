import Foundation

@main
struct FileImportTests {
    static func main() {
        let fileManager = FileManager.default
        let base = fileManager.temporaryDirectory
            .appendingPathComponent("FileImportTests-\(UUID().uuidString)", isDirectory: true)
        let source = base.appendingPathComponent("source", isDirectory: true)
        let target = base.appendingPathComponent("target", isDirectory: true)
        try! fileManager.createDirectory(at: source, withIntermediateDirectories: true)
        try! fileManager.createDirectory(at: target, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: base) }

        let first = source.appendingPathComponent("first.txt")
        let second = source.appendingPathComponent("second.txt")
        fileManager.createFile(atPath: first.path, contents: Data("first".utf8))
        fileManager.createFile(atPath: second.path, contents: Data("second".utf8))

        let failures = FileImport.copy([first, second], into: target)
        assert(failures.isEmpty, "Copying new files should succeed")
        assert(fileManager.fileExists(atPath: target.appendingPathComponent("first.txt").path),
               "First file should be copied")
        assert(fileManager.fileExists(atPath: target.appendingPathComponent("second.txt").path),
               "Second file should be copied")

        _ = FileImport.copy([first], into: target)
        let duplicate = target.appendingPathComponent("first 副本.txt")
        assert(fileManager.fileExists(atPath: duplicate.path),
               "Name clash should produce a copy-suffixed file")

        let before = try! fileManager.contentsOfDirectory(atPath: target.path).sorted()
        _ = FileImport.copy([target.appendingPathComponent("first.txt")], into: target)
        let after = try! fileManager.contentsOfDirectory(atPath: target.path).sorted()
        assert(before == after, "Files already in the target directory should be skipped")

        let missing = source.appendingPathComponent("missing.txt")
        let missingFailures = FileImport.copy([missing], into: target)
        assert(missingFailures == ["missing.txt"], "Failed copies should report the file name")

        print("FileImportTests passed")
    }
}
