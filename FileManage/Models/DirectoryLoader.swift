import Foundation

enum DirectoryLoadResult: Sendable {
    case success([FileEntry])
    case failure(String)
}

/// 目录读取器：所有 IO 在后台线程完成，结果按目录缓存。
/// 同一目录反复进出（列视图的常见操作）时直接命中缓存。
final class DirectoryLoader: @unchecked Sendable {
    static let shared = DirectoryLoader()

    private final class Box: NSObject {
        let entries: [FileEntry]
        init(_ entries: [FileEntry]) { self.entries = entries }
    }

    private let cache = NSCache<NSURL, Box>()

    private init() {
        cache.countLimit = 128
        cache.totalCostLimit = 96 * 1024 * 1024
    }

    func cachedEntries(for url: URL) -> [FileEntry]? {
        let key = url.standardizedFileURL
        return cache.object(forKey: key as NSURL)?.entries
    }

    func entries(for url: URL) async -> DirectoryLoadResult {
        let key = url.standardizedFileURL
        if let cached = cache.object(forKey: key as NSURL) {
            return .success(cached.entries)
        }

        let result = await Task.detached(priority: .userInitiated) {
            Self.load(url: key)
        }.value

        if case .success(let entries) = result {
            cache.setObject(Box(entries), forKey: key as NSURL, cost: entries.count * 96)
        }
        return result
    }

    func invalidate(_ url: URL) {
        cache.removeObject(forKey: url.standardizedFileURL as NSURL)
    }

    func invalidateAll() {
        cache.removeAllObjects()
    }

    // MARK: - Background loading

    private static func load(url: URL) -> DirectoryLoadResult {
        do {
            let keys: Set<URLResourceKey> = [
                .isDirectoryKey, .isPackageKey,
                .fileSizeKey, .contentModificationDateKey, .contentTypeKey, .tagNamesKey
            ]
            let fileURLs = try FileManager.default.contentsOfDirectory(
                at: url,
                includingPropertiesForKeys: Array(keys),
                options: []
            )

            var entries: [FileEntry] = []
            entries.reserveCapacity(fileURLs.count)

            for fileURL in fileURLs {
                let values = try? fileURL.resourceValues(forKeys: keys)
                let name = fileURL.lastPathComponent
                let isDirectory = values?.isDirectory ?? false
                entries.append(
                    FileEntry(
                        url: fileURL,
                        name: name,
                        isDirectory: isDirectory,
                        isPackage: values?.isPackage ?? false,
                        isHidden: name.hasPrefix("."),
                        fileSize: isDirectory ? nil : Int64(values?.fileSize ?? 0),
                        modificationDate: values?.contentModificationDate,
                        contentType: values?.contentType,
                        tagNames: values?.tagNames ?? []
                    )
                )
            }

            // 文件夹优先，其余按本地化名称排序（与访达一致的分组直觉）。
            entries.sort { lhs, rhs in
                if lhs.isBrowsableDirectory != rhs.isBrowsableDirectory {
                    return lhs.isBrowsableDirectory
                }
                return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
            }

            return .success(entries)
        } catch {
            return .failure(error.localizedDescription)
        }
    }
}
