import AppKit
import QuickLookThumbnailing

/// 文件内容缩略图。尺寸归一到 64 / 128 / 1024 三档，结果按「路径 + 档位」缓存。
@MainActor
enum ThumbnailProvider {
    private static let cache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 2000
        cache.totalCostLimit = 128 * 1024 * 1024
        return cache
    }()

    static func normalizedSize(_ size: CGFloat) -> CGFloat {
        switch size {
        case ..<96: 64
        case ..<384: 128
        default: 1024
        }
    }

    static func cacheKey(for url: URL, size: CGFloat) -> String {
        "\(url.standardizedFileURL.path)|\(Int(normalizedSize(size)))"
    }

    static func thumbnail(for url: URL, size: CGFloat) async -> NSImage? {
        let key = cacheKey(for: url, size: size) as NSString
        if let cached = cache.object(forKey: key) { return cached }

        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory),
              !isDirectory.boolValue
        else { return nil }

        let target = normalizedSize(size)
        let request = QLThumbnailGenerator.Request(
            fileAt: url,
            size: CGSize(width: target, height: target),
            scale: 1,
            representationTypes: .thumbnail
        )

        let image: NSImage? = await withCheckedContinuation { continuation in
            QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { representation, _ in
                if let representation {
                    let cgImage = representation.cgImage
                    continuation.resume(returning: NSImage(
                        cgImage: cgImage,
                        size: NSSize(width: cgImage.width, height: cgImage.height)
                    ))
                } else {
                    continuation.resume(returning: nil)
                }
            }
        }

        if let image { cache.setObject(image, forKey: key) }
        return image
    }
}
