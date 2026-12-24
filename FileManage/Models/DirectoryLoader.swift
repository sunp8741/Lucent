import Darwin
import Foundation
import UniformTypeIdentifiers

enum DirectoryLoadResult: Sendable {
    case success([FileEntry])
    case failure(String)
}

/// 目录读取器：所有 IO 在后台线程完成，结果按目录缓存。
/// 同一目录反复进出（列视图的常见操作）时直接命中缓存。
final class DirectoryLoader: @unchecked Sendable {
    static let shared = DirectoryLoader()

    struct DirectoryStamp: Equatable, Sendable {
        let inode: UInt64
        let mtimeSec: Int
        let mtimeNsec: Int
    }

    struct CachedSnapshot: Sendable {
        let entries: [FileEntry]
        let stamp: DirectoryStamp?
        let loadedAt: ContinuousClock.Instant
    }

    /// 缓存命中后免全量重扫的新鲜期（秒）：
    /// - 目录结构变更（增删改名）通过纳秒级 `st_mtimespec` 即时发现；
    /// - APFS 原地编辑已有文件（大小/修改日期/标签）不更新父目录 `mtime`，超过新鲜期后后台静默刷新，避免陈旧快照永久滞留。
    static let cacheFreshnessTTL: Duration = .seconds(5)

    private final class Box: NSObject {
        let entries: [FileEntry]
        let stamp: DirectoryStamp?
        let loadedAt: ContinuousClock.Instant
        init(_ entries: [FileEntry], stamp: DirectoryStamp?, loadedAt: ContinuousClock.Instant) {
            self.entries = entries
            self.stamp = stamp
            self.loadedAt = loadedAt
        }
    }

    private static let userTagsXattrName = "com.apple.metadata:_kMDItemUserTags"
    private static let ioQueue = DispatchQueue(
        label: "dev.sunpeng.FileManage.DirectoryLoader.io",
        qos: .userInitiated,
        attributes: .concurrent
    )

    private let cache = NSCache<NSURL, Box>()

    private init() {
        cache.countLimit = 128
        cache.totalCostLimit = 96 * 1024 * 1024
    }

    func cachedEntries(for url: URL) -> [FileEntry]? {
        let key = url.standardizedFileURL
        return cache.object(forKey: key as NSURL)?.entries
    }

    func cachedSnapshot(for url: URL) -> CachedSnapshot? {
        let key = url.standardizedFileURL
        guard let box = cache.object(forKey: key as NSURL) else { return nil }
        return CachedSnapshot(entries: box.entries, stamp: box.stamp, loadedAt: box.loadedAt)
    }

    func entries(for url: URL) async -> DirectoryLoadResult {
        let key = url.standardizedFileURL
        if let cached = cache.object(forKey: key as NSURL) {
            return .success(cached.entries)
        }

        // 在独立并发 GCD 队列执行同步文件 IO 与批量 getxattr，避免阻塞 Swift 并发协作线程池。
        let loaded: (result: DirectoryLoadResult, stamp: DirectoryStamp?) = await withCheckedContinuation { continuation in
            Self.ioQueue.async {
                continuation.resume(returning: Self.loadWithStamp(url: key))
            }
        }

        if case .success(let entries) = loaded.result {
            cache.setObject(
                Box(entries, stamp: loaded.stamp, loadedAt: ContinuousClock.now),
                forKey: key as NSURL,
                cost: Self.estimatedMemoryCost(of: entries)
            )
        }
        return loaded.result
    }

    func invalidate(_ url: URL) {
        cache.removeObject(forKey: url.standardizedFileURL as NSURL)
    }

    func invalidateAll() {
        cache.removeAllObjects()
    }

    /// 轻量读取目录的 inode + 纳秒级 mtime，用于验证缓存是否被外部增删改名。
    static func directoryStamp(atPath path: String) -> DirectoryStamp? {
        var st = stat()
        let rc = path.withCString { cPath in
            stat(cPath, &st)
        }
        guard rc == 0 else { return nil }
        return DirectoryStamp(
            inode: st.st_ino,
            mtimeSec: st.st_mtimespec.tv_sec,
            mtimeNsec: st.st_mtimespec.tv_nsec
        )
    }

    // MARK: - Background loading

    private static func estimatedMemoryCost(of entries: [FileEntry]) -> Int {
        // 剥离 _FileCache 后每条 FileEntry（含结构槽位、干净 URL、路径/名称字符串及堆分配器开销）
        // 实测约 800-900 B，按 960 B + 路径字节数计费，确保 96 MB 上限真实生效。
        var total = 4096
        for entry in entries {
            total += 960 + entry.canonicalPath.utf8.count * 2
        }
        return total
    }

    private static func loadWithStamp(url: URL) -> (result: DirectoryLoadResult, stamp: DirectoryStamp?) {
        do {
            let parentPath = url.path
            let parentPrefix = parentPath == "/" ? "/" : parentPath + "/"
            let stamp = directoryStamp(atPath: parentPath)

            // 刻意不请求 .tagNamesKey（避免逐文件走 DesktopServices/Metadata）
            // 与 .contentTypeKey（改用扩展名 UTType 共享缓存，但先检查 .isSymbolicLinkKey 保持符号链接类型准确）。
            let keys: Set<URLResourceKey> = [
                .isDirectoryKey, .isPackageKey, .isSymbolicLinkKey,
                .fileSizeKey, .contentModificationDateKey
            ]
            let fileURLs = try FileManager.default.contentsOfDirectory(
                at: url,
                includingPropertiesForKeys: Array(keys),
                options: []
            )

            let count = fileURLs.count
            var names: [String] = []
            var canonicalPaths: [String] = []
            var isDirs = [Bool](repeating: false, count: count)
            var isPackages = [Bool](repeating: false, count: count)
            var fileSizes = [Int64?](repeating: nil, count: count)
            var modDates = [Date?](repeating: nil, count: count)
            var contentTypes = [UTType?](repeating: nil, count: count)
            names.reserveCapacity(count)
            canonicalPaths.reserveCapacity(count)

            for i in 0..<count {
                let fileURL = fileURLs[i]
                let values = try? fileURL.resourceValues(forKeys: keys)
                var name = fileURL.lastPathComponent
                name.makeContiguousUTF8()
                let isDirectory = values?.isDirectory ?? false
                let isPackage = values?.isPackage ?? false
                let isSymbolicLink = values?.isSymbolicLink ?? false
                let canonicalPath = parentPrefix + name

                names.append(name)
                canonicalPaths.append(canonicalPath)
                isDirs[i] = isDirectory
                isPackages[i] = isPackage
                fileSizes[i] = isDirectory ? nil : Int64(values?.fileSize ?? 0)
                modDates[i] = values?.contentModificationDate

                if isSymbolicLink {
                    contentTypes[i] = .symbolicLink
                } else if isDirectory && !isPackage {
                    contentTypes[i] = .folder
                } else {
                    let ext = (name as NSString).pathExtension
                    if !ext.isEmpty, let cached = UTTypeCache.type(forFilenameExtension: ext) {
                        contentTypes[i] = cached
                    } else {
                        contentTypes[i] = try? fileURL.resourceValues(forKeys: [.contentTypeKey]).contentType
                    }
                }
            }

            // 批量探测 Finder 标签：大目录按 6 路并发执行轻量 getxattr（每线程复用 512B 栈缓冲区，零逐文件堆分配）。
            var tagsByIndex = [[String]](repeating: [], count: count)
            if count >= 512 {
                let workers = 6
                let chunk = (count + workers - 1) / workers
                tagsByIndex.withUnsafeMutableBufferPointer { tagBuf in
                    let tagPtr = tagBuf.baseAddress!
                    canonicalPaths.withUnsafeBufferPointer { pathBuf in
                        let pathPtr = pathBuf.baseAddress!
                        DispatchQueue.concurrentPerform(iterations: workers) { w in
                            let lo = w * chunk
                            let hi = min(lo + chunk, count)
                            guard lo < hi else { return }
                            withUnsafeTemporaryAllocation(of: UInt8.self, capacity: 512) { scratch in
                                let scratchBase = scratch.baseAddress!
                                for i in lo..<hi {
                                    let tags = readFinderTags(atPath: pathPtr[i], buffer: scratchBase, bufferSize: 512)
                                    if !tags.isEmpty {
                                        tagPtr[i] = tags
                                    }
                                }
                            }
                        }
                    }
                }
            } else if count > 0 {
                withUnsafeTemporaryAllocation(of: UInt8.self, capacity: 512) { scratch in
                    let scratchBase = scratch.baseAddress!
                    for i in 0..<count {
                        let tags = readFinderTags(atPath: canonicalPaths[i], buffer: scratchBase, bufferSize: 512)
                        if !tags.isEmpty {
                            tagsByIndex[i] = tags
                        }
                    }
                }
            }

            var entries: [FileEntry] = []
            entries.reserveCapacity(count)

            for i in 0..<count {
                let name = names[i]
                let canonicalPath = canonicalPaths[i]
                let isDirectory = isDirs[i]
                // 重新构造不含 _FileCache / 3×CFDictionary 资源的干净 URL，大幅降低缓存常驻内存。
                let cleanURL = URL(fileURLWithPath: canonicalPath, isDirectory: isDirectory)
                entries.append(
                    FileEntry(
                        url: cleanURL,
                        name: name,
                        isDirectory: isDirectory,
                        isPackage: isPackages[i],
                        isHidden: name.hasPrefix("."),
                        fileSize: fileSizes[i],
                        modificationDate: modDates[i],
                        contentType: contentTypes[i],
                        tagNames: tagsByIndex[i],
                        canonicalPath: canonicalPath
                    )
                )
            }

            // 文件夹优先，其余按本地化名称排序（与访达一致的分组直觉）。
            let sorted = sortFileEntries(entries, by: FileSortDescriptor(key: .name, ascending: true))
            return (.success(sorted), stamp)
        } catch {
            return (.failure(error.localizedDescription), nil)
        }
    }

    /// 轻量探测 Finder 标签扩展属性：绝大多数无标签文件单次 `getxattr` 直接返回 -1，跳过 DesktopServices 重链路。
    static func readFinderTags(atPath path: String) -> [String] {
        withUnsafeTemporaryAllocation(of: UInt8.self, capacity: 512) { scratch in
            readFinderTags(atPath: path, buffer: scratch.baseAddress!, bufferSize: 512)
        }
    }

    private static func readFinderTags(
        atPath path: String,
        buffer: UnsafeMutablePointer<UInt8>,
        bufferSize: Int
    ) -> [String] {
        path.withCString { cPath in
            let size = getxattr(cPath, userTagsXattrName, buffer, bufferSize, 0, 0)
            if size <= 0 {
                if size == -1 && errno == ERANGE {
                    let needed = getxattr(cPath, userTagsXattrName, nil, 0, 0, 0)
                    guard needed > 0 else { return [] }
                    var heapBuf = [UInt8](repeating: 0, count: needed)
                    let read = getxattr(cPath, userTagsXattrName, &heapBuf, needed, 0, 0)
                    guard read > 0 else { return [] }
                    return parseFinderTagPlist(Data(heapBuf.prefix(read)))
                }
                return []
            }
            return parseFinderTagPlist(Data(bytes: buffer, count: size))
        }
    }

    private static func parseFinderTagPlist(_ data: Data) -> [String] {
        guard let rawTags = try? PropertyListSerialization.propertyList(
            from: data,
            options: [],
            format: nil
        ) as? [String] else {
            return []
        }
        return rawTags.compactMap { raw -> String? in
            let name: Substring
            if let newline = raw.firstIndex(of: "\n") {
                name = raw[..<newline]
            } else {
                name = raw[...]
            }
            return name.isEmpty ? nil : String(name)
        }
    }
}
