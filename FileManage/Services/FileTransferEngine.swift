import Foundation

/// 文件传输引擎：负责卷判断、目录循环保护、逐项/分块复制、同卷原子移动、
/// 跨卷分块复制+校验后删源、同名冲突处理与取消清理。
enum FileTransferEngine {

    enum TransferMode: Sendable {
        case copy
        case move
    }

    struct ProgressSnapshot: Sendable {
        let totalItems: Int
        let completedItems: Int
        let totalBytes: Int64
        let completedBytes: Int64
        let currentItemName: String
    }

    struct MovedPair: Sendable {
        let source: URL
        let destination: URL
    }

    struct TransferOutcome: Sendable {
        var createdURLs: [URL] = []
        var movedPairs: [MovedPair] = []
        var skippedCount = 0
        var failures: [String] = []
        var cancelled = false
    }

    /// 供单元测试或 UI 使用：记录单次传输中的冲突「全部应用」状态。
    private struct ConflictPolicy {
        var remembered: FileConflictResolution?
        let resolve: @Sendable (FileConflictInfo) async -> FileConflictDecision

        mutating func decision(for info: FileConflictInfo) async -> FileConflictResolution {
            if let remembered {
                if remembered == .merge && !info.canMerge {
                    // 文件夹合并规则不能盲目复用到普通文件冲突上，重新询问用户。
                } else {
                    return remembered
                }
            }
            let reply = await resolve(info)
            if reply.applyToAll {
                remembered = reply.resolution
            }
            return reply.resolution
        }
    }

    // MARK: - Volume & safety checks

    static func volumeIdentifier(for url: URL) -> NSObject? {
        var probe = url.standardizedFileURL
        let fm = FileManager.default
        while !fm.fileExists(atPath: probe.path) {
            let parent = probe.deletingLastPathComponent()
            if parent.path == probe.path { break }
            probe = parent
        }
        guard let values = try? probe.resourceValues(forKeys: [.volumeIdentifierKey]),
              let id = values.volumeIdentifier as? NSObject
        else { return nil }
        return id
    }

    static func isSameVolume(_ lhs: URL, _ rhs: URL) -> Bool {
        guard let lhsID = volumeIdentifier(for: lhs),
              let rhsID = volumeIdentifier(for: rhs)
        else { return false }
        return lhsID.isEqual(rhsID)
    }

    /// 判断目标目录是否就是源目录本身，或其任意子目录（防止循环嵌套）。
    static func isSelfOrDescendant(source: URL, destinationDirectory: URL) -> Bool {
        let src = source.resolvingSymlinksInPath().standardizedFileURL.path
        let dst = destinationDirectory.resolvingSymlinksInPath().standardizedFileURL.path
        if src == dst { return true }
        let prefix = src.hasSuffix("/") ? src : src + "/"
        return dst.hasPrefix(prefix)
    }

    /// 计算拖拽默认行为：同卷默认移动，跨卷默认复制；Option 强制复制，Command 强制移动。
    static func resolveDropMode(
        source: URL,
        destinationDirectory: URL,
        optionPressed: Bool,
        commandPressed: Bool
    ) -> TransferMode {
        if optionPressed { return .copy }
        if commandPressed { return .move }
        return isSameVolume(source, destinationDirectory) ? .move : .copy
    }

    /// 针对整批拖拽 URL 解析传输模式（全部同卷时默认移动，否则默认复制）。
    static func resolveDropMode(
        sources: [URL],
        destinationDirectory: URL,
        optionPressed: Bool,
        commandPressed: Bool
    ) -> TransferMode {
        if optionPressed { return .copy }
        if commandPressed { return .move }
        guard !sources.isEmpty else { return .copy }
        let allSameVolume = sources.allSatisfy { isSameVolume($0, destinationDirectory) }
        return allSameVolume ? .move : .copy
    }

    // MARK: - Totals scan

    static func estimateTotals(
        for urls: [URL],
        mode: TransferMode = .copy,
        destinationDirectory: URL? = nil
    ) -> (items: Int, bytes: Int64) {
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey]
        var totalItems = 0
        var totalBytes: Int64 = 0

        for rawURL in urls {
            if Task.isCancelled { break }
            let url = rawURL.standardizedFileURL

            // 同卷移动走 O(1) 原子 rename，避免递归遍历大目录（如 node_modules）拖慢操作。
            if mode == .move,
               let destinationDirectory,
               isSameVolume(url, destinationDirectory) {
                totalItems += 1
                continue
            }

            let values = try? url.resourceValues(forKeys: Set(keys))
            let isSymlink = values?.isSymbolicLink ?? false
            let isDir = (values?.isDirectory ?? false) && !isSymlink

            if !isDir {
                totalItems += 1
                totalBytes += Int64(values?.fileSize ?? 0)
                continue
            }

            if let enumerator = fm.enumerator(
                at: url,
                includingPropertiesForKeys: keys,
                options: [],
                errorHandler: nil
            ) {
                var foundLeaf = false
                for case let child as URL in enumerator {
                    if Task.isCancelled { break }
                    let childValues = try? child.resourceValues(forKeys: Set(keys))
                    let childSymlink = childValues?.isSymbolicLink ?? false
                    let childDir = (childValues?.isDirectory ?? false) && !childSymlink
                    if !childDir {
                        foundLeaf = true
                        totalItems += 1
                        totalBytes += Int64(childValues?.fileSize ?? 0)
                    }
                }
                if !foundLeaf {
                    totalItems += 1
                }
            } else {
                totalItems += 1
            }
        }
        return (max(totalItems, urls.count), totalBytes)
    }

    // MARK: - Transfer execution

    static func execute(
        sources: [URL],
        into destinationDirectory: URL,
        mode: TransferMode,
        autoRenameOnSameSource: Bool = false,
        chunkSize: Int = 1024 * 1024,
        onProgress: @escaping @Sendable (ProgressSnapshot) -> Void,
        resolveConflict: @escaping @Sendable (FileConflictInfo) async -> FileConflictDecision
    ) async -> TransferOutcome {
        let destDir = destinationDirectory.standardizedFileURL
        let totals = estimateTotals(for: sources, mode: mode, destinationDirectory: destDir)
        var state = ExecutionState(
            totalItems: totals.items,
            totalBytes: totals.bytes,
            chunkSize: max(chunkSize, 4096),
            onProgress: onProgress
        )
        var policy = ConflictPolicy(resolve: resolveConflict)
        var outcome = TransferOutcome()

        onProgress(state.snapshot(currentItemName: sources.first?.lastPathComponent ?? ""))

        for rawSource in sources {
            if Task.isCancelled {
                outcome.cancelled = true
                return outcome
            }
            let source = rawSource.standardizedFileURL
            let name = source.lastPathComponent
            let sourceParent = source.deletingLastPathComponent()

            // 同目录移动是空操作，直接跳过。
            if mode == .move && sourceParent.hasSameFileLocation(as: destDir) {
                outcome.skippedCount += 1
                state.completedItems += 1
                state.emit(currentItemName: name, force: true)
                continue
            }

            // 严禁把文件夹复制或移动到自身或其任意子目录。
            if isPlainDirectory(source) && isSelfOrDescendant(source: source, destinationDirectory: destDir) {
                outcome.failures.append(String(localized: "不能将“\(name)”放入其自身或子文件夹中"))
                state.completedItems += 1
                state.emit(currentItemName: name, force: true)
                continue
            }

            let target = destDir.appendingPathComponent(name)
            do {
                let result = try await transferItem(
                    source: source,
                    destination: target,
                    mode: mode,
                    autoRenameOnSameSource: autoRenameOnSameSource,
                    state: &state,
                    policy: &policy
                )
                outcome.createdURLs.append(contentsOf: result.createdURLs)
                outcome.movedPairs.append(contentsOf: result.movedPairs)
                outcome.skippedCount += result.skippedCount
                outcome.failures.append(contentsOf: result.failures)
                if result.cancelled {
                    outcome.cancelled = true
                    return outcome
                }
            } catch is CancellationError {
                outcome.cancelled = true
                return outcome
            } catch {
                outcome.failures.append(String(localized: "“\(name)”：\(error.localizedDescription)"))
            }
        }

        state.emit(currentItemName: "", force: true)
        return outcome
    }

    // MARK: - Internal helpers

    private struct ExecutionState {
        let totalItems: Int
        let totalBytes: Int64
        let chunkSize: Int
        var completedItems = 0
        var completedBytes: Int64 = 0
        var lastEmitTime: ContinuousClock.Instant = .now - .seconds(1)
        let onProgress: @Sendable (ProgressSnapshot) -> Void

        func snapshot(currentItemName: String) -> ProgressSnapshot {
            ProgressSnapshot(
                totalItems: totalItems,
                completedItems: completedItems,
                totalBytes: totalBytes,
                completedBytes: completedBytes,
                currentItemName: currentItemName
            )
        }

        mutating func emit(currentItemName: String, force: Bool = false) {
            let now = ContinuousClock.now
            if force || now - lastEmitTime >= .milliseconds(40) {
                lastEmitTime = now
                onProgress(snapshot(currentItemName: currentItemName))
            }
        }
    }

    private enum TransferItemError: LocalizedError {
        case sizeMismatch(String)

        var errorDescription: String? {
            switch self {
            case .sizeMismatch(let name): String(localized: "“\(name)”校验失败，复制大小与源文件不一致。")
            }
        }
    }

    private static func transferItem(
        source: URL,
        destination: URL,
        mode: TransferMode,
        autoRenameOnSameSource: Bool,
        state: inout ExecutionState,
        policy: inout ConflictPolicy
    ) async throws -> TransferOutcome {
        try Task.checkCancellation()
        let fm = FileManager.default
        var outcome = TransferOutcome()
        let name = source.lastPathComponent
        state.emit(currentItemName: name, force: true)

        var finalDestination = destination
        var shouldReplaceExisting = false
        let exists = fm.fileExists(atPath: destination.path) || isSymlink(destination)

        if exists {
            if autoRenameOnSameSource && mode == .copy && source.hasSameFileLocation(as: destination) {
                finalDestination = FileImport.uniqueCopyURL(for: destination)
            } else {
                let info = FileConflictInfo.inspect(source: source, destination: destination)
                let resolution = await policy.decision(for: info)
                try Task.checkCancellation()

                switch resolution {
                case .skip:
                    outcome.skippedCount += 1
                    advanceSkippedTotals(for: source, mode: mode, destinationDirectory: destination.deletingLastPathComponent(), state: &state)
                    state.emit(currentItemName: name, force: true)
                    return outcome
                case .keepBoth:
                    finalDestination = FileImport.uniqueCopyURL(for: destination)
                case .replace:
                    shouldReplaceExisting = true
                case .merge:
                    guard info.canMerge else {
                        outcome.skippedCount += 1
                        advanceSkippedTotals(for: source, mode: mode, destinationDirectory: destination.deletingLastPathComponent(), state: &state)
                        return outcome
                    }
                    return try await mergeDirectory(
                        source: source,
                        destination: destination,
                        mode: mode,
                        state: &state,
                        policy: &policy
                    )
                }
            }
        }

        switch mode {
        case .move:
            if isSameVolume(source, finalDestination) {
                try moveSameVolume(source: source, destination: finalDestination, replaceExisting: shouldReplaceExisting)
                state.completedItems += 1
                outcome.movedPairs.append(MovedPair(source: source, destination: finalDestination))
                outcome.createdURLs.append(finalDestination)
            } else {
                try copyEntry(
                    source: source,
                    destination: finalDestination,
                    replaceExisting: shouldReplaceExisting,
                    state: &state
                )
                try Task.checkCancellation()
                try fm.removeItem(at: source)
                outcome.movedPairs.append(MovedPair(source: source, destination: finalDestination))
                outcome.createdURLs.append(finalDestination)
            }
        case .copy:
            try copyEntry(
                source: source,
                destination: finalDestination,
                replaceExisting: shouldReplaceExisting,
                state: &state
            )
            outcome.createdURLs.append(finalDestination)
        }

        state.emit(currentItemName: name, force: true)
        return outcome
    }

    private static func mergeDirectory(
        source: URL,
        destination: URL,
        mode: TransferMode,
        state: inout ExecutionState,
        policy: inout ConflictPolicy
    ) async throws -> TransferOutcome {
        let fm = FileManager.default
        let children = try fm.contentsOfDirectory(at: source, includingPropertiesForKeys: nil, options: [])
        var outcome = TransferOutcome()

        for child in children {
            try Task.checkCancellation()
            let targetChild = destination.appendingPathComponent(child.lastPathComponent)
            do {
                let childOutcome = try await transferItem(
                    source: child,
                    destination: targetChild,
                    mode: mode,
                    autoRenameOnSameSource: false,
                    state: &state,
                    policy: &policy
                )
                outcome.createdURLs.append(contentsOf: childOutcome.createdURLs)
                outcome.movedPairs.append(contentsOf: childOutcome.movedPairs)
                outcome.skippedCount += childOutcome.skippedCount
                outcome.failures.append(contentsOf: childOutcome.failures)
                if childOutcome.cancelled {
                    outcome.cancelled = true
                    return outcome
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                outcome.failures.append(String(localized: "“\(child.lastPathComponent)”：\(error.localizedDescription)"))
            }
        }

        if mode == .move && outcome.skippedCount == 0 && outcome.failures.isEmpty && !Task.isCancelled {
            let remaining = (try? fm.contentsOfDirectory(atPath: source.path)) ?? []
            if remaining.isEmpty {
                try? fm.removeItem(at: source)
            }
        }

        return outcome
    }

    private static func moveSameVolume(source: URL, destination: URL, replaceExisting: Bool) throws {
        let fm = FileManager.default
        guard replaceExisting else {
            try fm.moveItem(at: source, to: destination)
            return
        }

        if !isPlainDirectory(source) && !isPlainDirectory(destination) && !isSymlink(source) && !isSymlink(destination) {
            _ = try fm.replaceItemAt(destination, withItemAt: source)
            return
        }

        let backup = destination.deletingLastPathComponent()
            .appendingPathComponent(".filemanage-backup-\(UUID().uuidString)")
        try fm.moveItem(at: destination, to: backup)
        do {
            try fm.moveItem(at: source, to: destination)
            try? fm.removeItem(at: backup)
        } catch {
            try? fm.moveItem(at: backup, to: destination)
            throw error
        }
    }

    private static func copyEntry(
        source: URL,
        destination: URL,
        replaceExisting: Bool,
        state: inout ExecutionState
    ) throws {
        let fm = FileManager.default
        let staging = destination.deletingLastPathComponent()
            .appendingPathComponent(".filemanage-partial-\(UUID().uuidString)")

        do {
            try copyRecursively(source: source, destination: staging, state: &state)
            try Task.checkCancellation()

            if replaceExisting && (fm.fileExists(atPath: destination.path) || isSymlink(destination)) {
                if !isPlainDirectory(staging) && !isPlainDirectory(destination) && !isSymlink(staging) && !isSymlink(destination) {
                    _ = try fm.replaceItemAt(destination, withItemAt: staging)
                } else {
                    let backup = destination.deletingLastPathComponent()
                        .appendingPathComponent(".filemanage-backup-\(UUID().uuidString)")
                    try fm.moveItem(at: destination, to: backup)
                    do {
                        try fm.moveItem(at: staging, to: destination)
                        try? fm.removeItem(at: backup)
                    } catch {
                        try? fm.moveItem(at: backup, to: destination)
                        throw error
                    }
                }
            } else {
                try fm.moveItem(at: staging, to: destination)
            }
        } catch {
            try? fm.removeItem(at: staging)
            throw error
        }
    }

    private static func copyRecursively(
        source: URL,
        destination: URL,
        state: inout ExecutionState
    ) throws {
        try Task.checkCancellation()
        let fm = FileManager.default

        if isSymlink(source) {
            let linkTarget = try fm.destinationOfSymbolicLink(atPath: source.path)
            try fm.createSymbolicLink(atPath: destination.path, withDestinationPath: linkTarget)
            state.completedItems += 1
            state.emit(currentItemName: source.lastPathComponent)
            return
        }

        if isDirectoryIncludingPackage(source) {
            let attributes = try? fm.attributesOfItem(atPath: source.path)
            try fm.createDirectory(at: destination, withIntermediateDirectories: true, attributes: nil)
            let children = try fm.contentsOfDirectory(at: source, includingPropertiesForKeys: nil, options: [])
            if children.isEmpty {
                state.completedItems += 1
                state.emit(currentItemName: source.lastPathComponent)
            } else {
                for child in children {
                    try copyRecursively(
                        source: child,
                        destination: destination.appendingPathComponent(child.lastPathComponent),
                        state: &state
                    )
                }
            }
            if let permissions = attributes?[.posixPermissions] {
                try? fm.setAttributes([.posixPermissions: permissions], ofItemAtPath: destination.path)
            }
            if let modDate = attributes?[.modificationDate] {
                try? fm.setAttributes([.modificationDate: modDate], ofItemAtPath: destination.path)
            }
            return
        }

        try copyRegularFileChunked(source: source, destination: destination, state: &state)
    }

    private static func copyRegularFileChunked(
        source: URL,
        destination: URL,
        state: inout ExecutionState
    ) throws {
        let fm = FileManager.default
        let attributes = try fm.attributesOfItem(atPath: source.path)
        let expectedSize = (attributes[.size] as? NSNumber)?.int64Value ?? 0

        guard fm.createFile(atPath: destination.path, contents: nil, attributes: nil) else {
            throw CocoaError(.fileWriteUnknown)
        }

        do {
            let reader = try FileHandle(forReadingFrom: source)
            defer { try? reader.close() }
            let writer = try FileHandle(forWritingTo: destination)
            defer { try? writer.close() }

            var written: Int64 = 0
            while true {
                try Task.checkCancellation()
                let chunk: Data? = try autoreleasepool {
                    try reader.read(upToCount: state.chunkSize)
                }
                guard let chunk, !chunk.isEmpty else { break }
                try autoreleasepool {
                    try writer.write(contentsOf: chunk)
                }
                written += Int64(chunk.count)
                state.completedBytes += Int64(chunk.count)
                state.emit(currentItemName: source.lastPathComponent)
            }

            try writer.synchronize()

            if expectedSize > 0 && written != expectedSize {
                throw TransferItemError.sizeMismatch(source.lastPathComponent)
            }
        } catch {
            try? fm.removeItem(at: destination)
            throw error
        }

        var preserved: [FileAttributeKey: Any] = [:]
        if let permissions = attributes[.posixPermissions] { preserved[.posixPermissions] = permissions }
        if let modDate = attributes[.modificationDate] { preserved[.modificationDate] = modDate }
        if !preserved.isEmpty {
            try? fm.setAttributes(preserved, ofItemAtPath: destination.path)
        }

        state.completedItems += 1
        state.emit(currentItemName: source.lastPathComponent)
    }

    private static func advanceSkippedTotals(
        for url: URL,
        mode: TransferMode,
        destinationDirectory: URL,
        state: inout ExecutionState
    ) {
        let skipped = estimateTotals(for: [url], mode: mode, destinationDirectory: destinationDirectory)
        state.completedItems += skipped.items
        state.completedBytes += skipped.bytes
    }

    private static func isSymlink(_ url: URL) -> Bool {
        let values = try? url.resourceValues(forKeys: [.isSymbolicLinkKey])
        return values?.isSymbolicLink ?? false
    }

    private static func isDirectoryIncludingPackage(_ url: URL) -> Bool {
        let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        return (values?.isDirectory ?? false) && !(values?.isSymbolicLink ?? false)
    }

    static func isPlainDirectory(_ url: URL) -> Bool {
        let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey, .isSymbolicLinkKey])
        return (values?.isDirectory ?? false)
            && !(values?.isPackage ?? false)
            && !(values?.isSymbolicLink ?? false)
    }
}
