import AppKit
import QuickLookThumbnailing

/// 文件内容缩略图。尺寸归一到 64 / 128 / 1024 三档，结果按「路径 + 档位」缓存。
@MainActor
enum ThumbnailProvider {
    private static let sizeTiers: [CGFloat] = [64, 128, 1024]
    private static var invalidationGenerations: [String: UInt64] = [:]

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

    static func normalizedCachePath(for url: URL) -> String {
        let standardized = url.standardizedFileURL
        guard standardized.path != "/" else { return "/" }
        var probe = standardized.deletingLastPathComponent()
        var suffixComponents: [String] = [standardized.lastPathComponent]
        while probe.path != "/" && (try? FileManager.default.attributesOfItem(atPath: probe.path)) == nil {
            suffixComponents.append(probe.lastPathComponent)
            probe = probe.deletingLastPathComponent()
        }
        var resolved = probe.resolvingSymlinksInPath().standardizedFileURL
        for component in suffixComponents.reversed() {
            resolved = resolved.appendingPathComponent(component)
        }
        return resolved.standardizedFileURL.path
    }

    static func cacheKey(for url: URL, size: CGFloat) -> String {
        "\(normalizedCachePath(for: url))|\(Int(normalizedSize(size)))"
    }

    static func invalidate(urls: [URL]) {
        var paths = Set<String>()
        for url in urls {
            paths.insert(url.standardizedFileURL.path)
            paths.insert(normalizedCachePath(for: url))
            paths.insert(url.resolvingSymlinksInPath().standardizedFileURL.path)
        }
        for path in paths {
            invalidationGenerations[path, default: 0] &+= 1
            for size in sizeTiers {
                cache.removeObject(forKey: "\(path)|\(Int(size))" as NSString)
            }
        }
    }

    static func cachedImage(for url: URL, size: CGFloat) -> NSImage? {
        cache.object(forKey: cacheKey(for: url, size: size) as NSString)
    }

    static func storeForTesting(_ image: NSImage, for url: URL, size: CGFloat) {
        cache.setObject(image, forKey: cacheKey(for: url, size: size) as NSString)
    }

    static func thumbnail(for url: URL, size: CGFloat) async -> NSImage? {
        let cachePath = normalizedCachePath(for: url)
        let target = normalizedSize(size)
        let key = "\(cachePath)|\(Int(target))" as NSString
        let maxAttempts = 3

        for _ in 0..<maxAttempts {
            guard !Task.isCancelled else { return nil }
            if let cached = cache.object(forKey: key) { return cached }

            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory),
                  !isDirectory.boolValue
            else { return nil }

            let startGeneration = invalidationGenerations[cachePath] ?? 0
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

            guard !Task.isCancelled else { return nil }

            if (invalidationGenerations[cachePath] ?? 0) == startGeneration {
                if let image { cache.setObject(image, forKey: key) }
                return image
            }
            // 未取消但代号已推进：丢弃旧结果，进入下一轮重新生成。
        }

        return nil
    }
}
