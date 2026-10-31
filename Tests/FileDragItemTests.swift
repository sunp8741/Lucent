import AppKit
import Foundation

@main
struct FileDragItemTests {
    static func main() {
        let fileManager = FileManager.default
        let base = fileManager.temporaryDirectory
            .appendingPathComponent("FileDragItemTests-\(UUID().uuidString)", isDirectory: true)
        try! fileManager.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: base) }

        let first = base.appendingPathComponent("first.txt")
        let second = base.appendingPathComponent("second.txt")
        fileManager.createFile(atPath: first.path, contents: Data("a".utf8))
        fileManager.createFile(atPath: second.path, contents: Data("b".utf8))

        let single = FileDragItem.provider(for: [first])
        assert(single.hasItemConformingToTypeIdentifier("public.file-url"),
               "Single file should expose a file URL")
        assert(!single.registeredTypeIdentifiers.contains(FileDragItem.multiFileType),
               "Single file should not use the multi-file list")

        let multi = FileDragItem.provider(for: [first, second])
        assert(multi.hasItemConformingToTypeIdentifier(FileDragItem.multiFileType),
               "Multiple files should expose the file list type")

        let semaphore = DispatchSemaphore(value: 0)
        var paths: [String] = []
        _ = multi.loadDataRepresentation(forTypeIdentifier: FileDragItem.multiFileType) { data, _ in
            if let data,
               let list = try? PropertyListSerialization.propertyList(
                   from: data,
                   options: [],
                   format: nil
               ) as? [String] {
                paths = list
            }
            semaphore.signal()
        }
        _ = semaphore.wait(timeout: .now() + 5)
        assert(paths == [first.path, second.path],
               "Multi-file list should keep order and absolute paths")

        print("FileDragItemTests passed")
    }
}
