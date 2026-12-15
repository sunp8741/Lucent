import AppKit

/// 文件图标缓存。NSWorkspace 本身也有缓存，这里再包一层，
/// 避免每次视图更新都重新创建 NSImage 引用。
@MainActor
enum IconProvider {
    private static let cache: NSCache<NSURL, NSImage> = {
        let cache = NSCache<NSURL, NSImage>()
        cache.countLimit = 1000
        return cache
    }()

    static func icon(for url: URL) -> NSImage {
        if let cached = cache.object(forKey: url as NSURL) {
            return cached
        }
        let image = NSWorkspace.shared.icon(forFile: url.path)
        cache.setObject(image, forKey: url as NSURL)
        return image
    }
}
