import AppKit
import Foundation

@main
enum ThumbnailProviderTests {
    @MainActor
    static func main() async {
        testSizeNormalization()
        await testFolderReturnsNil()
        await testMissingFileReturnsNil()
        print("ThumbnailProviderTests passed")
    }

    @MainActor
    static func testSizeNormalization() {
        assert(ThumbnailProvider.normalizedSize(16) == 64, "小尺寸应归一到 64")
        assert(ThumbnailProvider.normalizedSize(96) == 128, "中尺寸应归一到 128")
        assert(ThumbnailProvider.normalizedSize(512) == 1024, "大尺寸应归一到 1024")
        let a = ThumbnailProvider.cacheKey(for: URL(fileURLWithPath: "/tmp/a.png"), size: 64)
        let b = ThumbnailProvider.cacheKey(for: URL(fileURLWithPath: "/tmp/a.png"), size: 70)
        assert(a == b, "同一归一档位应共用缓存 key")
    }

    @MainActor
    static func testFolderReturnsNil() async {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("thumb-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let image = await ThumbnailProvider.thumbnail(for: dir, size: 128)
        assert(image == nil, "目录不生成缩略图")
    }

    @MainActor
    static func testMissingFileReturnsNil() async {
        let url = URL(fileURLWithPath: "/tmp/definitely-missing-\(UUID()).png")
        let image = await ThumbnailProvider.thumbnail(for: url, size: 128)
        assert(image == nil, "不存在的文件返回 nil")
    }
}
