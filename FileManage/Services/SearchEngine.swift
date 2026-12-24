import Foundation
import UniformTypeIdentifiers

/// 双引擎搜索调度与实时磁盘扫描器：
/// - 支持智能切换 Spotlight（毫秒级）与目录实时遍历；
/// - 实时遍历内置开发依赖目录忽略（.git / node_modules / Pods / .build / target 等）、正则匹配、大小/时间/Finder 标签过滤。
enum SearchEngine {

    /// 单文件内容匹配上限，避免读取视频、磁盘镜像这类大文件。
    static let maxContentBytes = 4 * 1024 * 1024

    private static let initialBatchSize = 64
    private static let steadyBatchSize = 512
    private static let largeBatchSize = 1024

    /// 默认忽略的开发构建与依赖目录名，避免全局/工程搜索被数十万依赖文件拖慢。
    static let ignoredDevDirectoryNames: Set<String> = [
        ".git", "node_modules", "Pods", ".build", "DerivedData",
        "target", "__pycache__", ".venv", "venv", ".next", ".nuxt",
        ".gradle", ".cache", ".parcel-cache"
    ]

    /// 全局搜索时跳过的系统与受保护目录。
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

    /// 判断一次搜索请求是否适合走 Spotlight 索引引擎。
    static func shouldUseSpotlight(for request: SearchRequest) -> Bool {
        switch request.engineMode {
        case .filesystem:
            return false
        case .spotlight:
            return !request.useRegex
        case .auto:
            guard !request.useRegex else { return false }
            // 临时目录（如 /tmp、/var/folders）不被 Spotlight 索引，直接走目录扫描。
            if !request.isGlobalScope {
                let hasUnindexedRoot = request.roots.contains { root in
                    let path = root.resolvingSymlinksInPath().path
                    return path.hasPrefix("/private/tmp")
                        || path.hasPrefix("/tmp")
                        || path.hasPrefix("/private/var/folders")
                        || path.hasPrefix("/var/folders")
                }
                if hasUnindexedRoot { return false }
            }
            return request.isGlobalScope || request.tagFilter != nil
        }
    }

    static func search(_ request: SearchRequest) -> AsyncStream<SearchEvent> {
        if shouldUseSpotlight(for: request) {
            return SpotlightSearchEngine.search(request)
        }
        return AsyncStream { continuation in
            let task = Task.detached(priority: .userInitiated) {
                run(request, continuation: continuation)
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    static func shouldSkipPath(_ path: String, ignoreDevFolders: Bool, includeHidden: Bool) -> Bool {
        if skippedSystemPaths.contains(path) { return true }
        for skipped in skippedSystemPaths where path.hasPrefix(skipped + "/") {
            return true
        }
        if ignoreDevFolders {
            for component in path.split(separator: "/") {
                if ignoredDevDirectoryNames.contains(String(component)) {
                    return true
                }
            }
        }
        if !includeHidden {
            for component in path.split(separator: "/") {
                if component.hasPrefix(".") {
                    return true
                }
            }
        }
        return false
    }

    // MARK: - Scanning

    static func run(_ request: SearchRequest, continuation: AsyncStream<SearchEvent>.Continuation) {
        let query = request.query.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasTagFilter = !(request.tagFilter ?? "").isEmpty
        guard (!query.isEmpty && (request.matchesName || request.matchesContent)) || hasTagFilter else {
            continuation.yield(.finished(scanned: 0, truncated: false))
            continuation.finish()
            return
        }

        let compiledRegex: NSRegularExpression?
        if request.useRegex && !query.isEmpty {
            guard let regex = try? NSRegularExpression(pattern: query, options: [.caseInsensitive]) else {
                continuation.yield(.finished(scanned: 0, truncated: false))
                continuation.finish()
                return
            }
            compiledRegex = regex
        } else {
            compiledRegex = nil
        }

        let fileManager = FileManager.default
        let needsContentType = request.kind != .all || request.matchesContent
        var keys: [URLResourceKey] = [
            .isDirectoryKey, .isPackageKey, .isHiddenKey, .isSymbolicLinkKey,
            .fileSizeKey, .contentModificationDateKey
        ]
        if hasTagFilter {
            keys.append(.tagNamesKey)
        }
        let keySet = Set(keys)
        let dirCheckKeys: Set<URLResourceKey> = [.isDirectoryKey, .isPackageKey]

        var options: FileManager.DirectoryEnumerationOptions = [.skipsPackageDescendants]
        if !request.includeHidden {
            options.insert(.skipsHiddenFiles)
        }

        let roots = normalizedRoots(request.roots)
        let needsDedup = roots.count > 1
        let pureNamePreFilter = !query.isEmpty && request.matchesName && !request.matchesContent
        let asciiQueryLower: [UInt8]? = {
            guard compiledRegex == nil, !query.isEmpty else { return nil }
            let utf8 = Array(query.utf8)
            guard utf8.allSatisfy({ $0 < 0x80 }) else { return nil }
            return utf8.map { ($0 >= 65 && $0 <= 90) ? ($0 &+ 32) : $0 }
        }()

        var batch: [SearchHit] = []
        batch.reserveCapacity(steadyBatchSize)
        var seenPaths = Set<String>()
        var hitCount = 0
        var scanned = 0
        var truncated = false
        var sentFirstBatch = false
        let now = Date.now

        outer: for root in roots {
            let checkSystemSkip = request.isGlobalScope || rootMayContainSkippedSystemPaths(root.path)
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

                if checkSystemSkip && skippedSystemPaths.contains(url.path) {
                    enumerator.skipDescendants()
                    continue
                }

                let name = url.lastPathComponent

                if request.ignoreDevFolders && ignoredDevDirectoryNames.contains(name) {
                    let dirVals = try? url.resourceValues(forKeys: dirCheckKeys)
                    if (dirVals?.isDirectory ?? false) && !(dirVals?.isPackage ?? false) {
                        enumerator.skipDescendants()
                        continue
                    }
                }

                var preMatchedName = false
                if pureNamePreFilter {
                    preMatchedName = matchesFast(
                        name,
                        query: query,
                        regex: compiledRegex,
                        asciiQueryLower: asciiQueryLower
                    )
                    if !preMatchedName {
                        continue
                    }
                }

                let values = try? url.resourceValues(forKeys: keySet)
                let isDirectory = values?.isDirectory ?? false
                let isPackage = values?.isPackage ?? false
                let isSymbolicLink = values?.isSymbolicLink ?? false
                let isHidden = values?.isHidden ?? name.hasPrefix(".")

                if isHidden && !request.includeHidden {
                    if isDirectory { enumerator.skipDescendants() }
                    continue
                }

                if let requiredTag = request.tagFilter, !requiredTag.isEmpty {
                    let tags = values?.tagNames ?? []
                    guard tags.contains(requiredTag) else { continue }
                }

                let fileSize = isDirectory ? nil : Int64(values?.fileSize ?? 0)
                let modDate = values?.contentModificationDate

                guard request.sizeFilter.matches(fileSize: fileSize, isDirectory: isDirectory) else { continue }
                guard request.dateFilter.matches(date: modDate, now: now) else { continue }

                let contentType: UTType?
                if needsContentType {
                    contentType = resolveContentType(
                        for: url,
                        name: name,
                        isDirectory: isDirectory,
                        isPackage: isPackage,
                        isSymbolicLink: isSymbolicLink
                    )
                } else {
                    contentType = nil
                }

                guard request.kind == .all
                    || request.kind.matches(contentType: contentType, isDirectory: isDirectory)
                else { continue }

                var matched: Bool
                if query.isEmpty {
                    matched = true
                } else if pureNamePreFilter {
                    matched = preMatchedName
                } else {
                    matched = request.matchesName && matchesFast(
                        name,
                        query: query,
                        regex: compiledRegex,
                        asciiQueryLower: asciiQueryLower
                    )
                    if !matched,
                       request.matchesContent,
                       !isDirectory,
                       !isPackage,
                       let contentType,
                       contentType.conforms(to: .text) {
                        matched = contentsMatch(url, query: query, regex: compiledRegex, fileSize: values?.fileSize)
                    }
                }
                guard matched else { continue }

                let itemPath = url.path
                if needsDedup {
                    guard seenPaths.insert(itemPath).inserted else { continue }
                }

                let hitType = contentType ?? resolveContentType(
                    for: url,
                    name: name,
                    isDirectory: isDirectory,
                    isPackage: isPackage,
                    isSymbolicLink: isSymbolicLink
                )
                hitCount += 1
                batch.append(
                    SearchHit(
                        url: url,
                        name: name,
                        isDirectory: isDirectory,
                        isPackage: isPackage,
                        fileSize: fileSize,
                        modificationDate: modDate,
                        contentType: hitType,
                        path: itemPath
                    )
                )

                let currentBatchLimit: Int
                if !sentFirstBatch {
                    currentBatchLimit = initialBatchSize
                } else if hitCount >= 2_000 {
                    currentBatchLimit = largeBatchSize
                } else {
                    currentBatchLimit = steadyBatchSize
                }

                if batch.count >= currentBatchLimit {
                    continuation.yield(.batch(batch))
                    batch.removeAll(keepingCapacity: true)
                    sentFirstBatch = true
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

    private static func rootMayContainSkippedSystemPaths(_ rootPath: String) -> Bool {
        if rootPath == "/" || skippedSystemPaths.contains(rootPath) {
            return true
        }
        let prefix = rootPath + "/"
        for skipped in skippedSystemPaths {
            if skipped.hasPrefix(prefix) {
                return true
            }
        }
        return false
    }

    private static func resolveContentType(
        for url: URL,
        name: String,
        isDirectory: Bool,
        isPackage: Bool,
        isSymbolicLink: Bool
    ) -> UTType? {
        if isSymbolicLink {
            return .symbolicLink
        }
        if isDirectory && !isPackage {
            return .folder
        }
        let ext = (name as NSString).pathExtension
        if !ext.isEmpty, let cached = UTTypeCache.type(forFilenameExtension: ext) {
            return cached
        }
        return try? url.resourceValues(forKeys: [.contentTypeKey]).contentType
    }

    private static func matchesFast(
        _ text: String,
        query: String,
        regex: NSRegularExpression?,
        asciiQueryLower: [UInt8]?
    ) -> Bool {
        if let regex {
            return matches(text, query: query, regex: regex)
        }
        if let needle = asciiQueryLower {
            let result: Bool? = text.utf8.withContiguousStorageIfAvailable { buf -> Bool? in
                let hayCount = buf.count
                let needleCount = needle.count
                for i in 0..<hayCount {
                    if buf[i] >= 0x80 { return nil }
                }
                if needleCount > hayCount { return false }
                let first = needle[0]
                let lastStart = hayCount - needleCount
                var i = 0
                while i <= lastStart {
                    let b = buf[i]
                    let lb = (b >= 65 && b <= 90) ? (b &+ 32) : b
                    if lb == first {
                        var j = 1
                        while j < needleCount {
                            let hb = buf[i + j]
                            let lhb = (hb >= 65 && hb <= 90) ? (hb &+ 32) : hb
                            if lhb != needle[j] { break }
                            j += 1
                        }
                        if j == needleCount { return true }
                    }
                    i += 1
                }
                return false
            } ?? nil
            if let fast = result {
                return fast
            }
        }
        return matches(text, query: query, regex: nil)
    }

    // MARK: - Matching

    /// 名称子串或正则匹配。
    static func matches(_ text: String, query: String, regex: NSRegularExpression? = nil) -> Bool {
        if let regex {
            let range = NSRange(location: 0, length: (text as NSString).length)
            return regex.firstMatch(in: text, options: [], range: range) != nil
        }
        return text.range(
            of: query,
            options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]
        ) != nil
    }

    /// 文本文件内容匹配。二进制文件与超过上限的大文件直接跳过。
    static func contentsMatch(
        _ url: URL,
        query: String,
        regex: NSRegularExpression? = nil,
        fileSize: Int?
    ) -> Bool {
        if let fileSize, fileSize > maxContentBytes { return false }
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }

        guard let data = try? handle.read(upToCount: maxContentBytes + 1),
              data.count <= maxContentBytes
        else { return false }

        if data.prefix(4096).contains(0) { return false }

        guard let text = String(data: data, encoding: .utf8)
            ?? String(data: data, encoding: .isoLatin1)
        else { return false }

        return matches(text, query: query, regex: regex)
    }

    // MARK: - Roots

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
