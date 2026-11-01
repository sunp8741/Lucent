import Foundation
import UniformTypeIdentifiers

@main
enum FileMetadataTests {
    static func main() async {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("FileMetadataTests-\(UUID().uuidString)", isDirectory: true)
        let sub = base.appendingPathComponent("sub", isDirectory: true)
        try? FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }

        let text = base.appendingPathComponent("a.txt")
        try? "hello".write(to: text, atomically: true, encoding: .utf8)

        guard case .success(let entries) = await DirectoryLoader.shared.entries(for: base) else {
            fatalError("读取目录失败")
        }

        guard let file = entries.first(where: { $0.name == "a.txt" }) else {
            fatalError("缺少 a.txt")
        }
        assert(file.fileSize == 5, "文件大小应为 5，实际 \(String(describing: file.fileSize))")
        assert(file.modificationDate != nil, "文件应有修改日期")
        assert(file.contentType?.conforms(to: .plainText) == true, "txt 的 UTType 应兼容纯文本")

        guard let folder = entries.first(where: { $0.name == "sub" }) else {
            fatalError("缺少 sub")
        }
        assert(folder.fileSize == nil, "目录大小应为 nil")
        assert(folder.modificationDate != nil, "目录也应有修改日期")

        // 不存在的目录必须返回 failure，而不是空列表
        let missing = base.appendingPathComponent("missing-\(UUID())", isDirectory: true)
        if case .success = await DirectoryLoader.shared.entries(for: missing) {
            fatalError("不存在的目录应返回 failure")
        } else {
            print("  · 不存在的目录返回 failure ✓")
        }

        print("FileMetadataTests passed")
    }
}
