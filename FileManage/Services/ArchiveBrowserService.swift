import Foundation

/// 压缩包内的单个条目（文件或虚拟目录）。
struct ArchiveEntry: Identifiable, Hashable, Sendable {
    /// 标准化相对路径（无前导 `/`、目录无尾 `/`），如 `"src/main.swift"`。
    let path: String
    let name: String
    let isDirectory: Bool
    let uncompressedSize: Int64
    let modificationDate: Date?

    var id: String { path }

    var parentPath: String {
        guard let slash = path.lastIndex(of: "/") else { return "" }
        return String(path[..<slash])
    }
}

/// 压缩包目录索引快照：支持按虚拟目录逐级浏览，无需整包提前解压。
struct ArchiveContents: Sendable {
    let archiveURL: URL
    let format: ArchiveFormat
    let allEntries: [ArchiveEntry]
    let totalFiles: Int
    let totalUncompressedBytes: Int64

    /// 返回指定虚拟目录（`""` 表示压缩包根目录）下的直接子项，文件夹排在前面。
    func children(in directoryPath: String) -> [ArchiveEntry] {
        let normalized = Self.normalizePath(directoryPath)
        var byPath: [String: ArchiveEntry] = [:]

        for entry in allEntries {
            if entry.parentPath == normalized {
                byPath[entry.path] = entry
            } else if normalized.isEmpty {
                // 某些压缩包只记录叶子文件路径，补出缺失的顶层虚拟文件夹。
                if let firstSlash = entry.path.firstIndex(of: "/") {
                    let topDir = String(entry.path[..<firstSlash])
                    if byPath[topDir] == nil {
                        byPath[topDir] = ArchiveEntry(
                            path: topDir,
                            name: topDir,
                            isDirectory: true,
                            uncompressedSize: 0,
                            modificationDate: nil
                        )
                    }
                }
            } else {
                let prefix = normalized + "/"
                if entry.path.hasPrefix(prefix) {
                    let remainder = entry.path.dropFirst(prefix.count)
                    if let nextSlash = remainder.firstIndex(of: "/") {
                        let subName = String(remainder[..<nextSlash])
                        let subPath = prefix + subName
                        if byPath[subPath] == nil {
                            byPath[subPath] = ArchiveEntry(
                                path: subPath,
                                name: subName,
                                isDirectory: true,
                                uncompressedSize: 0,
                                modificationDate: nil
                            )
                        }
                    }
                }
            }
        }

        return byPath.values.sorted { lhs, rhs in
            if lhs.isDirectory != rhs.isDirectory {
                return lhs.isDirectory
            }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
    }

    func search(_ query: String) -> [ArchiveEntry] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return children(in: "") }
        return allEntries
            .filter { !$0.isDirectory && $0.path.localizedCaseInsensitiveContains(trimmed) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    static func normalizePath(_ raw: String) -> String {
        var path = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while path.hasPrefix("./") { path.removeFirst(2) }
        while path.hasPrefix("/") { path.removeFirst() }
        while path.hasSuffix("/") { path.removeLast() }
        return path
    }
}

/// 压缩包无感浏览与安全单文件提取服务（支持 zip / tar / tar.gz / tgz / tar.bz2 / tar.xz）。
enum ArchiveBrowserService {

    static func listContents(of archiveURL: URL) async throws -> ArchiveContents {
        try await Task.detached(priority: .userInitiated) {
            try listContentsSync(of: archiveURL)
        }.value
    }

    static func listContentsSync(of archiveURL: URL) throws -> ArchiveContents {
        guard let format = ArchiveExtractor.format(for: archiveURL) else {
            throw ArchiveError.unsupportedFormat(archiveURL.lastPathComponent)
        }

        let entries: [ArchiveEntry]
        switch format {
        case .zip:
            entries = try listZipEntries(archiveURL)
        case .tar:
            entries = try listTarEntries(archiveURL)
        }

        let cleaned = entries.filter { entry in
            !entry.path.isEmpty
                && !entry.path.hasPrefix("__MACOSX/")
                && entry.path != "__MACOSX"
                && !entry.name.hasPrefix("._")
        }

        var fileCount = 0
        var totalBytes: Int64 = 0
        for item in cleaned where !item.isDirectory {
            fileCount += 1
            totalBytes += item.uncompressedSize
        }

        return ArchiveContents(
            archiveURL: archiveURL,
            format: format,
            allEntries: cleaned,
            totalFiles: fileCount,
            totalUncompressedBytes: totalBytes
        )
    }

    /// 将压缩包内的单个文件安全流式提取到目标目录（防路径穿越、防覆盖重名）。
    static func extractSingleFile(
        from archiveURL: URL,
        entryPath: String,
        into destinationDirectory: URL
    ) async throws -> URL {
        try await Task.detached(priority: .userInitiated) {
            try extractSingleFileSync(from: archiveURL, entryPath: entryPath, into: destinationDirectory)
        }.value
    }

    static func extractSingleFileSync(
        from archiveURL: URL,
        entryPath: String,
        into destinationDirectory: URL
    ) throws -> URL {
        guard let format = ArchiveExtractor.format(for: archiveURL) else {
            throw ArchiveError.unsupportedFormat(archiveURL.lastPathComponent)
        }
        let normalized = ArchiveContents.normalizePath(entryPath)
        guard !normalized.isEmpty,
              !normalized.split(separator: "/").contains("..")
        else {
            throw ArchiveError.commandFailed(String(localized: "非法的压缩包条目路径。"))
        }

        let fileName = URL(fileURLWithPath: normalized).lastPathComponent
        var destination = destinationDirectory.standardizedFileURL.appendingPathComponent(fileName)
        if FileManager.default.fileExists(atPath: destination.path) {
            destination = FileImport.uniqueCopyURL(for: destination)
        }

        guard FileManager.default.createFile(atPath: destination.path, contents: nil, attributes: nil),
              let writeHandle = try? FileHandle(forWritingTo: destination) else {
            throw ArchiveError.commandFailed(String(localized: "无法创建目标文件“\(fileName)”。"))
        }

        let process = Process()
        let errorPipe = Pipe()
        process.standardOutput = writeHandle
        process.standardError = errorPipe

        switch format {
        case .zip:
            process.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
            process.arguments = ["-p", archiveURL.path, normalized]
        case .tar:
            process.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
            process.arguments = ["-xOf", archiveURL.path, normalized]
        }

        do {
            try process.run()
            try? writeHandle.close()
            let errorData = errorPipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()

            guard process.terminationStatus == 0 else {
                try? FileManager.default.removeItem(at: destination)
                let msg = String(data: errorData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                throw ArchiveError.commandFailed(msg.isEmpty ? String(localized: "无法提取“\(fileName)”。") : msg)
            }
            return destination
        } catch {
            try? writeHandle.close()
            try? FileManager.default.removeItem(at: destination)
            throw error
        }
    }

    /// 提取单个文件到临时预览目录（供双击/空格预览包内文件使用）。
    static func extractToPreviewCache(from archiveURL: URL, entryPath: String) async throws -> URL {
        let cacheRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("FileManage-ArchivePreview", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: cacheRoot, withIntermediateDirectories: true)
        return try await extractSingleFile(from: archiveURL, entryPath: entryPath, into: cacheRoot)
    }

    // MARK: - Parsers

    private static func listZipEntries(_ archiveURL: URL) throws -> [ArchiveEntry] {
        // `zipinfo -lT` 输出固定列格式：
        // -rw-r--r--  3.0 unx     1234 tx      567 defN 20261215.103000 path/to/file.txt
        let output = try runCommand(
            executable: "/usr/bin/zipinfo",
            arguments: ["-lT", archiveURL.path]
        )
        return parseZipInfoOutput(output)
    }

    static func parseZipInfoOutput(_ output: String) -> [ArchiveEntry] {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd.HHmmss"

        var entries: [ArchiveEntry] = []
        for rawLine in output.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .newlines)
            guard !line.isEmpty else { continue }
            // 条目行以权限字符开头（- / d / l）
            guard let first = line.first, first == "-" || first == "d" || first == "l" else { continue }

            // 匹配前 8 个空白分隔列，保留第 9 列完整文件名（支持文件名含空格）。
            guard let parsed = splitPrefixTokens(line, count: 8) else { continue }
            let perms = parsed.tokens[0]
            let size = Int64(parsed.tokens[3]) ?? 0
            let dateToken = parsed.tokens[7]
            let rawPath = parsed.remainder
            let isDir = perms.hasPrefix("d") || rawPath.hasSuffix("/")
            let normalized = ArchiveContents.normalizePath(rawPath)
            guard !normalized.isEmpty else { continue }

            let name = URL(fileURLWithPath: normalized).lastPathComponent
            entries.append(ArchiveEntry(
                path: normalized,
                name: name,
                isDirectory: isDir,
                uncompressedSize: isDir ? 0 : size,
                modificationDate: formatter.date(from: dateToken)
            ))
        }
        return entries
    }

    private static func listTarEntries(_ archiveURL: URL) throws -> [ArchiveEntry] {
        let output = try runCommand(
            executable: "/usr/bin/tar",
            arguments: ["-tvf", archiveURL.path]
        )
        return parseTarVerboseOutput(output)
    }

    static func parseTarVerboseOutput(_ output: String) -> [ArchiveEntry] {
        var entries: [ArchiveEntry] = []
        for rawLine in output.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .newlines)
            guard !line.isEmpty else { continue }
            guard let first = line.first, first == "-" || first == "d" || first == "l" else { continue }

            // BSD tar -tvf 格式：
            // -rw-r--r--  0 user group    1234 Dec 15 10:30 path/to/file.txt
            guard let parsed = splitPrefixTokens(line, count: 8) else { continue }
            let perms = parsed.tokens[0]
            let size = Int64(parsed.tokens[4]) ?? 0
            var rawPath = parsed.remainder
            if perms.hasPrefix("l"), let arrow = rawPath.range(of: " -> ") {
                rawPath = String(rawPath[..<arrow.lowerBound])
            }
            let isDir = perms.hasPrefix("d") || rawPath.hasSuffix("/")
            let normalized = ArchiveContents.normalizePath(rawPath)
            guard !normalized.isEmpty else { continue }

            let name = URL(fileURLWithPath: normalized).lastPathComponent
            entries.append(ArchiveEntry(
                path: normalized,
                name: name,
                isDirectory: isDir,
                uncompressedSize: isDir ? 0 : size,
                modificationDate: nil
            ))
        }
        return entries
    }

    private static func splitPrefixTokens(_ line: String, count: Int) -> (tokens: [String], remainder: String)? {
        var tokens: [String] = []
        var idx = line.startIndex
        let end = line.endIndex

        while tokens.count < count {
            while idx < end && line[idx].isWhitespace {
                idx = line.index(after: idx)
            }
            guard idx < end else { return nil }
            let start = idx
            while idx < end && !line[idx].isWhitespace {
                idx = line.index(after: idx)
            }
            tokens.append(String(line[start..<idx]))
        }

        while idx < end && line[idx].isWhitespace {
            idx = line.index(after: idx)
        }
        guard idx < end else { return nil }
        return (tokens, String(line[idx..<end]))
    }

    private static func runCommand(executable: String, arguments: [String]) throws -> String {
        let process = Process()
        let outPipe = Pipe()
        let errPipe = Pipe()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardOutput = outPipe
        process.standardError = errPipe

        try process.run()
        let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
        let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()

        guard process.terminationStatus == 0 else {
            let errText = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            throw ArchiveError.commandFailed(errText.isEmpty ? String(localized: "无法读取压缩包目录。") : errText)
        }
        return String(data: outData, encoding: .utf8) ?? String(decoding: outData, as: UTF8.self)
    }
}
