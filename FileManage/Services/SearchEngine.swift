import Foundation
import UniformTypeIdentifiers

/// 递归扫描目录并按名称/内容匹配。结果分批回报，随时可取消。
enum SearchEngine {

    /// 单文件内容匹配上限，避免读取视频、磁盘镜像这类大文件。
    static let maxContentBytes = 4 * 1024 * 1024

    private static let batchSize = 64

    /// 全局搜索时跳过的系统与受保护目录：这里不会放用户文件，
    /// 跳过它们既缩短扫描时间，也避免触发媒体资料库等权限弹窗。
    static let skippedSystemPaths: Set<String> = {
        var paths: Set<String> = [
            "/System", "/Library", "/usr", "/bin", "/sbin", "/private",
            "/dev", "/cores", "/Volumes", "/Network",
            "/.Spotlight-V100", "/.fseventsd", "/.DocumentRevisions-V100",
            "/.TemporaryItems", "/.Trashes"
        ]
        let home = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path
        paths.insert(home + "/Library")
        paths.insert(home + "/Music")
        return paths
    }()

    static func search(_ request: SearchRequest) -> AsyncStream<SearchEvent> {
        AsyncStream { continuation in
            let task = Task.detached(priority: .userInitiated) {
                run(request, continuation: continuation)
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    // MARK: - Scanning

    static func run(_ request: SearchRequest, continuation: AsyncStream<SearchEvent>.Continuation) {
        let query = request.query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty, request.matchesName || request.matchesContent else {
            continuation.yield(.finished(scanned: 0, truncated: false))
            continuation.finish()
            return
        }

        let fileManager = FileManager.default
        let keys: [URLResourceKey] = [
            .isDirectoryKey, .isPackageKey, .isHiddenKey,
            .fileSizeKey, .contentModificationDateKey, .contentTypeKey
        ]
        let keySet = Set(keys)

        var options: FileManager.DirectoryEnumerationOptions = [.skipsPackageDescendants]
        if !request.includeHidden {
            options.insert(.skipsHiddenFiles)
        }

        var batch: [SearchHit] = []
        var seenPaths = Set<String>()
        var hitCount = 0
        var scanned = 0
        var truncated = false

        outer: for root in normalizedRoots(request.roots) {
            guard let enumerator = fileManager.enumerator(
                at: root,
                includingPropertiesForKeys: keys,
                options: options,
                errorHandler: { _, _ in true }
            ) else { continue }

            while let url = enumerator.nextObject() as? URL {
                if Task.isCancelled {
                    continuation.finish()
                    return
                }
                scanned += 1

                if skippedSystemPaths.contains(url.standardizedFileURL.path) {
                    enumerator.skipDescendants()
                    continue
                }

                let values = try? url.resourceValues(forKeys: keySet)
                let isDirectory = values?.isDirectory ?? false
                let isPackage = values?.isPackage ?? false
                let isHidden = values?.isHidden ?? url.lastPathComponent.hasPrefix(".")
                if isHidden && !request.includeHidden {
                    if isDirectory { enumerator.skipDescendants() }
                    continue
                }

                let name = url.lastPathComponent
                let contentType = values?.contentType

                var matched = request.matchesName && matches(name, query: query)
                if !matched,
                   request.matchesContent,
                   !isDirectory,
                   !isPackage,
                   let contentType,
                   contentType.conforms(to: .text) {
                    matched = contentsMatch(url, query: query, fileSize: values?.fileSize)
                }
                guard matched else { continue }
                guard request.kind == .all
                    || request.kind.matches(contentType: contentType, isDirectory: isDirectory)
                else { continue }

                guard seenPaths.insert(url.canonicalFilePath).inserted else { continue }

                hitCount += 1
                batch.append(
                    SearchHit(
                        url: url,
                        name: name,
                        isDirectory: isDirectory,
                        isPackage: isPackage,
                        fileSize: isDirectory ? nil : Int64(values?.fileSize ?? 0),
                        modificationDate: values?.contentModificationDate,
                        contentType: contentType
                    )
                )

                if batch.count >= batchSize {
                    continuation.yield(.batch(batch))
                    batch.removeAll(keepingCapacity: true)
                }

                if hitCount >= request.limit {
                    truncated = true
                    break outer
                }
            }
        }

        if !batch.isEmpty {
            continuation.yield(.batch(batch))
        }
        continuation.yield(.finished(scanned: scanned, truncated: truncated))
        continuation.finish()
    }

    // MARK: - Matching

    /// 名称子串匹配，忽略大小写、变音符号与全半角差异。
    static func matches(_ text: String, query: String) -> Bool {
        text.range(
            of: query,
            options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]
        ) != nil
    }

    /// 文本文件内容匹配。二进制文件与超过上限的大文件直接跳过。
    static func contentsMatch(_ url: URL, query: String, fileSize: Int?) -> Bool {
        if let fileSize, fileSize > maxContentBytes { return false }
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }

        guard let data = try? handle.read(upToCount: maxContentBytes + 1),
              data.count <= maxContentBytes
        else { return false }

        // 开头出现 NUL 字节即视为二进制，不做内容匹配。
        if data.prefix(4096).contains(0) { return false }

        guard let text = String(data: data, encoding: .utf8)
            ?? String(data: data, encoding: .isoLatin1)
        else { return false }

        return matches(text, query: query)
    }

    // MARK: - Roots

    /// 去掉重复与父子重叠的范围，避免同一批文件被扫描两次。
    static func normalizedRoots(_ roots: [URL]) -> [URL] {
        var unique: [URL] = []
        var seen = Set<String>()
        for root in roots {
            let standardized = root.standardizedFileURL
            guard seen.insert(standardized.path).inserted else { continue }
            unique.append(standardized)
        }

        let sorted = unique.sorted { $0.path.count < $1.path.count }
        var result: [URL] = []
        for root in sorted {
            let covered = result.contains { parent in
                root.path == parent.path
                    || (parent.path == "/" ? root.path.hasPrefix("/") : root.path.hasPrefix(parent.path + "/"))
            }
            if !covered { result.append(root) }
        }
        return result
    }

    /// 「全局」范围的扫描起点：主目录下的可见子目录 + 应用程序 + 外接卷。
    /// 不直接从根目录枚举，是为了避开 ~/Library、~/Music 等受 TCC 保护的目录，
    /// 否则系统会弹出媒体资料库等权限询问。
    static func globalRoots() -> [URL] {
        let fileManager = FileManager.default
        let home = fileManager.homeDirectoryForCurrentUser
        var roots: [URL] = []

        let excludedNames: Set<String> = ["Library", "Music"]
        let keys: Set<URLResourceKey> = [.isDirectoryKey]
        if let children = try? fileManager.contentsOfDirectory(
            at: home,
            includingPropertiesForKeys: Array(keys),
            options: [.skipsHiddenFiles]
        ) {
            for child in children {
                guard (try? child.resourceValues(forKeys: keys))?.isDirectory == true else { continue }
                guard !excludedNames.contains(child.lastPathComponent) else { continue }
                roots.append(child)
            }
        }

        let applications = URL(fileURLWithPath: "/Applications", isDirectory: true)
        if fileManager.fileExists(atPath: applications.path) {
            roots.append(applications)
        }

        let volumeKeys: Set<URLResourceKey> = [.volumeIsInternalKey, .volumeIsBrowsableKey]
        let volumes = fileManager.mountedVolumeURLs(
            includingResourceValuesForKeys: Array(volumeKeys),
            options: [.skipHiddenVolumes]
        ) ?? []

        for volume in volumes {
            guard let values = try? volume.resourceValues(forKeys: volumeKeys) else { continue }
            guard values.volumeIsBrowsable != false, values.volumeIsInternal == false else { continue }
            roots.append(volume)
        }
        return roots
    }
}
