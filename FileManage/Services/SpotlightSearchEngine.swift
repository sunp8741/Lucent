import Foundation
import UniformTypeIdentifiers

/// 基于 macOS 系统 Spotlight 索引（NSMetadataQuery）的毫秒级搜索引擎。
/// 仅用于常规名称/内容/标签索引检索；若需正则或非索引目录则自动回退实时扫描引擎。
enum SpotlightSearchEngine {

    private final class RunnerBox: @unchecked Sendable {
        private let lock = NSLock()
        private var runner: SpotlightQueryRunner?
        private var cancelled = false

        @MainActor
        func attachAndStart(_ runner: SpotlightQueryRunner) {
            lock.lock()
            let alreadyCancelled = cancelled
            if !alreadyCancelled {
                self.runner = runner
            }
            lock.unlock()
            if alreadyCancelled {
                runner.stop()
            } else {
                runner.start()
            }
        }

        func cancel() {
            lock.lock()
            cancelled = true
            let current = runner
            runner = nil
            lock.unlock()
            if let current {
                Task { @MainActor in
                    current.stop()
                }
            }
        }
    }

    static func search(_ request: SearchRequest) -> AsyncStream<SearchEvent> {
        AsyncStream { continuation in
            let box = RunnerBox()
            continuation.onTermination = { _ in
                box.cancel()
            }
            Task { @MainActor in
                let runner = SpotlightQueryRunner(request: request, continuation: continuation)
                box.attachAndStart(runner)
            }
        }
    }

    static func buildPredicate(for request: SearchRequest) -> NSPredicate? {
        let query = request.query.trimmingCharacters(in: .whitespacesAndNewlines)
        var predicates: [NSPredicate] = []

        if let tag = request.tagFilter, !tag.isEmpty {
            predicates.append(NSPredicate(format: "kMDItemUserTags == %@", tag))
        }

        if !query.isEmpty {
            var textPredicates: [NSPredicate] = []
            if request.matchesName {
                textPredicates.append(NSPredicate(format: "kMDItemFSName CONTAINS[cd] %@", query))
            }
            if request.matchesContent {
                textPredicates.append(NSPredicate(format: "kMDItemTextContent CONTAINS[cd] %@", query))
            }
            if textPredicates.count == 1 {
                predicates.append(textPredicates[0])
            } else if textPredicates.count > 1 {
                predicates.append(NSCompoundPredicate(orPredicateWithSubpredicates: textPredicates))
            }
        }

        guard !predicates.isEmpty else { return nil }
        if predicates.count == 1 { return predicates[0] }
        return NSCompoundPredicate(andPredicateWithSubpredicates: predicates)
    }
}

@MainActor
private final class SpotlightQueryRunner {
    private let request: SearchRequest
    private let continuation: AsyncStream<SearchEvent>.Continuation
    private let query = NSMetadataQuery()
    private var observers: [NSObjectProtocol] = []
    private var seenPaths = Set<String>()
    private var emittedCount = 0
    private var stopped = false

    init(request: SearchRequest, continuation: AsyncStream<SearchEvent>.Continuation) {
        self.request = request
        self.continuation = continuation
    }

    func start() {
        guard let predicate = SpotlightSearchEngine.buildPredicate(for: request) else {
            finish(truncated: false)
            return
        }

        query.predicate = predicate
        query.notificationBatchingInterval = 0.15

        if request.isGlobalScope {
            query.searchScopes = [NSMetadataQueryUserHomeScope, "/Applications"]
        } else if !request.roots.isEmpty {
            query.searchScopes = request.roots.map { $0.standardizedFileURL.path }
        } else {
            query.searchScopes = [NSMetadataQueryUserHomeScope]
        }

        let center = NotificationCenter.default
        let progressObs = center.addObserver(
            forName: .NSMetadataQueryGatheringProgress,
            object: query,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.drainResults(isFinal: false)
            }
        }
        let finishObs = center.addObserver(
            forName: .NSMetadataQueryDidFinishGathering,
            object: query,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.drainResults(isFinal: true)
            }
        }
        observers = [progressObs, finishObs]

        guard query.start() else {
            finish(truncated: false)
            return
        }
    }

    func stop() {
        guard !stopped else { return }
        stopped = true
        query.stop()
        let center = NotificationCenter.default
        for observer in observers {
            center.removeObserver(observer)
        }
        observers.removeAll()
    }

    private func drainResults(isFinal: Bool) {
        guard !stopped else { return }
        query.disableUpdates()
        defer { if !stopped { query.enableUpdates() } }

        let count = query.resultCount
        var batch: [SearchHit] = []
        var truncated = false
        let now = Date.now

        for index in 0..<count {
            guard emittedCount < request.limit else {
                truncated = true
                break
            }
            guard let item = query.result(at: index) as? NSMetadataItem,
                  let path = item.value(forAttribute: NSMetadataItemPathKey) as? String
            else { continue }

            let url = URL(fileURLWithPath: path).standardizedFileURL
            let canonical = url.canonicalFilePath
            guard seenPaths.insert(canonical).inserted else { continue }

            if SearchEngine.shouldSkipPath(canonical, ignoreDevFolders: request.ignoreDevFolders, includeHidden: request.includeHidden) {
                continue
            }

            let values = try? url.resourceValues(forKeys: [
                .isDirectoryKey, .isPackageKey, .isHiddenKey,
                .fileSizeKey, .contentModificationDateKey, .contentTypeKey
            ])
            let isDirectory = values?.isDirectory ?? false
            let isPackage = values?.isPackage ?? false
            let isHidden = values?.isHidden ?? url.lastPathComponent.hasPrefix(".")
            if isHidden && !request.includeHidden { continue }

            let contentType = values?.contentType
            let fileSize = isDirectory ? nil : values?.fileSize.map(Int64.init)
            let modDate = values?.contentModificationDate

            guard request.kind == .all || request.kind.matches(contentType: contentType, isDirectory: isDirectory) else { continue }
            guard request.sizeFilter.matches(fileSize: fileSize, isDirectory: isDirectory) else { continue }
            guard request.dateFilter.matches(date: modDate, now: now) else { continue }

            emittedCount += 1
            batch.append(SearchHit(
                url: url,
                name: url.lastPathComponent,
                isDirectory: isDirectory,
                isPackage: isPackage,
                fileSize: fileSize,
                modificationDate: modDate,
                contentType: contentType
            ))
        }

        if !batch.isEmpty {
            continuation.yield(.batch(batch))
        }
        if isFinal || truncated {
            finish(truncated: truncated)
        }
    }

    private func finish(truncated: Bool) {
        let scanned = query.resultCount
        stop()
        continuation.yield(.finished(scanned: scanned, truncated: truncated))
        continuation.finish()
    }
}
