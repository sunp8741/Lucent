import Foundation
import Observation

/// 释放空间功能会话状态机：管理磁盘概览、增量扫描、选择态、安全移入废纸篓与撤销恢复。
@MainActor
@Observable
final class ReleaseSpaceSession {
    private(set) var storageOverview: DiskStorageOverview = .empty
    private(set) var isScanning: Bool = false
    private(set) var hasCompletedScan: Bool = false
    private(set) var isCleaning: Bool = false
    private(set) var scanProgress: CleanupScanProgress
    private(set) var categoriesByID: [CleanupCategoryID: CleanupCategoryResult] = [:]
    private(set) var selectedItemIDs: Set<String> = []
    private(set) var activeCategoryID: CleanupCategoryID? = nil
    private(set) var lastFeedback: CleanupFeedbackNotice? = nil

    var onRegisterUndo: ((String, @escaping () -> Void) -> Void)?
    var onRegisterUndoWithID: ((String, UUID, @escaping () -> Void) -> Void)?
    var onInvalidateDirectories: ((Set<URL>) -> Void)?
    var onError: ((String) -> Void)?

    private let scanner: DiskCleanupScanner
    private let storageAnalyzer: DiskStorageAnalyzer
    private let safetyGuard: CleanupSafetyGuard
    private var scanTask: Task<Void, Never>?
    private var overviewTask: Task<Void, Never>?
    private var cleanTask: Task<Void, Never>?
    private var scanGeneration: UInt64 = 0

    init(
        scanner: DiskCleanupScanner = DiskCleanupScanner(),
        storageAnalyzer: DiskStorageAnalyzer = DiskStorageAnalyzer(),
        safetyGuard: CleanupSafetyGuard = CleanupSafetyGuard()
    ) {
        self.scanner = scanner
        self.storageAnalyzer = storageAnalyzer
        self.safetyGuard = safetyGuard
        self.scanProgress = CleanupScanProgress(
            completedLocations: 0,
            totalLocations: DiskCleanupScanner.scanOrder.count,
            currentLocationTitle: "",
            elapsedSeconds: 0
        )
    }

    // MARK: - 派生视图数据

    var safeResults: [CleanupCategoryResult] {
        CleanupCategoryID.safeCategories.compactMap { id in
            guard let result = categoriesByID[id], !result.isEmpty else { return nil }
            return result
        }
    }

    var reviewResults: [CleanupCategoryResult] {
        CleanupCategoryID.reviewCategories.compactMap { id in
            guard let result = categoriesByID[id], !result.isEmpty else { return nil }
            return result
        }
    }

    var emptyCheckedCategories: [CleanupCategoryID] {
        CleanupCategoryID.allCases
            .sorted { $0.sortOrder < $1.sortOrder }
            .filter { id in
                guard let result = categoriesByID[id] else { return false }
                return result.isEmpty
            }
    }

    var safeTotalBytes: Int64 {
        safeResults.reduce(0) { $0 + $1.totalBytes }
    }

    var reviewTotalBytes: Int64 {
        reviewResults.reduce(0) { $0 + $1.totalBytes }
    }

    var totalReclaimableBytes: Int64 {
        safeTotalBytes + reviewTotalBytes
    }

    var allSkippedItems: [SkippedActiveItem] {
        CleanupCategoryID.allCases
            .sorted { $0.sortOrder < $1.sortOrder }
            .flatMap { categoriesByID[$0]?.skippedItems ?? [] }
    }

    // MARK: - 查询方法

    func result(for categoryID: CleanupCategoryID) -> CleanupCategoryResult {
        categoriesByID[categoryID] ?? CleanupCategoryResult(categoryID: categoryID)
    }

    func selectedItems(in categoryID: CleanupCategoryID) -> [CleanupItem] {
        result(for: categoryID).items.filter { selectedItemIDs.contains($0.id) }
    }

    func selectedBytes(in categoryID: CleanupCategoryID) -> Int64 {
        selectedItems(in: categoryID).reduce(0) { $0 + $1.sizeBytes }
    }

    func allSelectedSafeItems() -> [CleanupItem] {
        safeResults.flatMap { category in
            category.items.filter { selectedItemIDs.contains($0.id) }
        }
    }

    func allSelectedSafeBytes() -> Int64 {
        allSelectedSafeItems().reduce(0) { $0 + $1.sizeBytes }
    }

    func isSelected(_ item: CleanupItem) -> Bool {
        selectedItemIDs.contains(item.id)
    }

    // MARK: - 选择态管理

    func toggleSelection(_ item: CleanupItem) {
        if selectedItemIDs.contains(item.id) {
            selectedItemIDs.remove(item.id)
        } else {
            selectedItemIDs.insert(item.id)
        }
    }

    func selectAll(in categoryID: CleanupCategoryID) {
        for item in result(for: categoryID).items {
            selectedItemIDs.insert(item.id)
        }
    }

    func deselectAll(in categoryID: CleanupCategoryID) {
        for item in result(for: categoryID).items {
            selectedItemIDs.remove(item.id)
        }
    }

    func selectItems(_ items: [CleanupItem]) {
        for item in items {
            selectedItemIDs.insert(item.id)
        }
    }

    func deselectItems(_ items: [CleanupItem]) {
        for item in items {
            selectedItemIDs.remove(item.id)
        }
    }

    func selectAllSafeItems() {
        for category in safeResults {
            for item in category.items {
                selectedItemIDs.insert(item.id)
            }
        }
    }

    // MARK: - 详情导航与提示

    func openCategory(_ categoryID: CleanupCategoryID) {
        activeCategoryID = categoryID
    }

    func closeCategory() {
        activeCategoryID = nil
    }

    func dismissFeedback() {
        lastFeedback = nil
    }

    // MARK: - 扫描控制

    func startScanIfNeeded() {
        guard !hasCompletedScan && !isScanning else { return }
        rescan()
    }

    func rescan() {
        guard !isCleaning else { return }
        scanTask?.cancel()
        overviewTask?.cancel()

        scanGeneration &+= 1
        let generation = scanGeneration

        isScanning = true
        hasCompletedScan = false
        categoriesByID = [:]
        selectedItemIDs = []
        lastFeedback = nil
        scanProgress = CleanupScanProgress(
            completedLocations: 0,
            totalLocations: DiskCleanupScanner.scanOrder.count,
            currentLocationTitle: String(localized: "正在分析磁盘空间"),
            elapsedSeconds: 0,
            wasCancelled: false
        )

        refreshStorageOverview()

        let stream = scanner.scanAll()
        scanTask = Task { [weak self] in
            for await event in stream {
                guard let self, self.scanGeneration == generation else { break }
                switch event {
                case .progress(let progress):
                    self.scanProgress = progress
                case .categoryFinished(let categoryResult):
                    self.applyCategoryResult(categoryResult)
                case .completed(let elapsed, let cancelled):
                    self.isScanning = false
                    self.hasCompletedScan = !cancelled
                    self.scanProgress = CleanupScanProgress(
                        completedLocations: cancelled
                            ? self.scanProgress.completedLocations
                            : DiskCleanupScanner.scanOrder.count,
                        totalLocations: DiskCleanupScanner.scanOrder.count,
                        currentLocationTitle: cancelled ? String(localized: "已取消扫描") : String(localized: "扫描完成"),
                        elapsedSeconds: elapsed,
                        wasCancelled: cancelled
                    )
                }
            }
            if let self, self.scanGeneration == generation {
                self.isScanning = false
            }
        }
    }

    func cancelScan() {
        scanTask?.cancel()
        scanTask = nil
        overviewTask?.cancel()
        overviewTask = nil
        scanGeneration &+= 1
        isScanning = false
        scanProgress = CleanupScanProgress(
            completedLocations: scanProgress.completedLocations,
            totalLocations: scanProgress.totalLocations,
            currentLocationTitle: String(localized: "已取消扫描"),
            elapsedSeconds: scanProgress.elapsedSeconds,
            wasCancelled: true
        )
    }

    func refreshStorageOverview() {
        overviewTask?.cancel()
        let analyzer = storageAnalyzer
        overviewTask = Task { [weak self] in
            let overview = await analyzer.analyze()
            guard let self, !Task.isCancelled else { return }
            self.storageOverview = overview
        }
    }

    // MARK: - 安全移入废纸篓与撤销恢复

    func moveItemsToTrash(_ items: [CleanupItem]) {
        guard !items.isEmpty, !isCleaning else { return }
        cleanTask?.cancel()
        cleanTask = Task { [weak self] in
            guard let self else { return }
            _ = await self.performMoveToTrash(items)
        }
    }

    func moveSelectedItemsToTrash(in categoryID: CleanupCategoryID) {
        let items = selectedItems(in: categoryID)
        moveItemsToTrash(items)
    }

    func moveSelectedSafeItemsToTrash() {
        let items = allSelectedSafeItems()
        moveItemsToTrash(items)
    }

    /// 内部可等待的清理执行方法（供单元测试确定性验证，同时供 UI 入口调用）。
    @discardableResult
    func performMoveToTrash(_ items: [CleanupItem]) async -> CleanupExecutionReport {
        // 按 id 去重并保持顺序
        var seen = Set<String>()
        let uniqueItems = items.filter { seen.insert($0.id).inserted }
        guard !uniqueItems.isEmpty else {
            return CleanupExecutionReport(trashedRecords: [], skippedReasons: [], failures: [])
        }

        isCleaning = true
        let guardSnapshot = safetyGuard

        let report = await Task.detached(priority: .userInitiated) {
            Self.executeTrashBatch(uniqueItems, safetyGuard: guardSnapshot)
        }.value

        isCleaning = false
        applyExecutionReport(report)
        return report
    }

    /// 供单元测试直接验证撤销逻辑的辅助入口。
    @discardableResult
    func restoreTrashedRecords(_ records: [TrashedItemRecord], expectedGeneration: UInt64? = nil) async -> Int {
        guard !records.isEmpty else { return 0 }
        let generationAtStart = expectedGeneration ?? scanGeneration
        isCleaning = true
        defer { isCleaning = false }

        let restoredItems = await Task.detached(priority: .userInitiated) {
            var restored: [CleanupItem] = []
            let fm = FileManager.default
            for record in records {
                guard fm.fileExists(atPath: record.trashedURL.path) else { continue }
                guard !fm.fileExists(atPath: record.originalURL.path) else { continue }
                let parentURL = record.originalURL.deletingLastPathComponent()
                if !fm.fileExists(atPath: parentURL.path) {
                    try? fm.createDirectory(at: parentURL, withIntermediateDirectories: true)
                }
                do {
                    try fm.moveItem(at: record.trashedURL, to: record.originalURL)
                    restored.append(record.item)
                } catch {
                    continue
                }
            }
            return restored
        }.value

        guard !restoredItems.isEmpty else {
            lastFeedback = CleanupFeedbackNotice(
                message: String(localized: "无法从废纸篓恢复项目（可能已被清空或原位置已存在同名文件）"),
                freedBytes: 0,
                canUndo: false,
                isError: true
            )
            return 0
        }

        let affectedDirectories = Set(restoredItems.map { $0.url.deletingLastPathComponent().standardizedFileURL })
        onInvalidateDirectories?(affectedDirectories)

        // 若恢复期间或撤销前已发生新一轮重扫，仅完成文件恢复与概览刷新，不将旧条目回插进新扫描结果
        if scanGeneration == generationAtStart {
            for item in restoredItems {
                var category = categoriesByID[item.categoryID] ?? CleanupCategoryResult(categoryID: item.categoryID)
                if !category.items.contains(where: { $0.id == item.id }) {
                    category.items.append(item)
                    category.items.sort { $0.sizeBytes > $1.sizeBytes }
                    categoriesByID[item.categoryID] = category
                }
                if item.categoryID.tier == .safe && item.autoSelectWhenSafe {
                    selectedItemIDs.insert(item.id)
                }
            }
        }

        let restoredBytes = restoredItems.reduce(0) { $0 + $1.sizeBytes }
        lastFeedback = CleanupFeedbackNotice(
            message: String(localized: "已从废纸篓放回 \(restoredItems.count) 项"),
            freedBytes: restoredBytes,
            canUndo: false,
            isError: false
        )

        let analyzer = storageAnalyzer
        let previous = storageOverview
        overviewTask?.cancel()
        overviewTask = Task { [weak self] in
            let updated = await analyzer.refreshQuick(basedOn: previous)
            guard let self, !Task.isCancelled else { return }
            self.storageOverview = updated
        }

        return restoredItems.count
    }

    /// 供测试或外部在无全量扫描时注入单个分类结果（safe 仅勾选 `autoSelectWhenSafe == true` 的项，review 默认不勾选）。
    func applyCategoryResult(_ categoryResult: CleanupCategoryResult) {
        categoriesByID[categoryResult.categoryID] = categoryResult
        if categoryResult.categoryID.tier == .safe {
            for item in categoryResult.items {
                if item.autoSelectWhenSafe {
                    selectedItemIDs.insert(item.id)
                } else {
                    selectedItemIDs.remove(item.id)
                }
            }
        } else {
            // review 分类默认不勾选，必须由用户主动选择
            for item in categoryResult.items {
                selectedItemIDs.remove(item.id)
            }
        }
    }

    // MARK: - 内部执行与反馈

    private func applyExecutionReport(_ report: CleanupExecutionReport) {
        if !report.trashedRecords.isEmpty {
            let trashedIDs = Set(report.trashedRecords.map(\.item.id))
            selectedItemIDs.subtract(trashedIDs)

            var affectedDirs = Set<URL>()
            for record in report.trashedRecords {
                let categoryID = record.item.categoryID
                if var category = categoriesByID[categoryID] {
                    category.items.removeAll { trashedIDs.contains($0.id) }
                    categoriesByID[categoryID] = category
                }
                affectedDirs.insert(record.originalURL.deletingLastPathComponent().standardizedFileURL)
            }

            if !affectedDirs.isEmpty {
                onInvalidateDirectories?(affectedDirs)
            }

            let count = report.trashedRecords.count
            let freed = report.freedBytes
            let formatted = ByteCountFormatter.string(fromByteCount: freed, countStyle: .file)
            let extraIssueCount = report.skippedReasons.count + report.failures.count
            let message = extraIssueCount > 0
                ? String(localized: "已将 \(count) 项移入废纸篓（预计可释放 \(formatted)），另有 \(extraIssueCount) 项被跳过或失败")
                : String(localized: "已将 \(count) 项移入废纸篓（预计可释放 \(formatted)）")

            let undoToken = UUID()
            lastFeedback = CleanupFeedbackNotice(
                message: message,
                freedBytes: freed,
                canUndo: true,
                isError: false,
                undoToken: undoToken
            )

            let recordsToRestore = report.trashedRecords
            let capturedGeneration = scanGeneration
            let actionTitle = count == 1
                ? String(localized: "将「\(recordsToRestore[0].item.name)」移入废纸篓")
                : String(localized: "将 \(count) 项清理内容移入废纸篓")
            let undoClosure: () -> Void = { [weak self] in
                guard let self else { return }
                Task { @MainActor in
                    await self.restoreTrashedRecords(recordsToRestore, expectedGeneration: capturedGeneration)
                }
            }
            if let onRegisterUndoWithID {
                onRegisterUndoWithID(actionTitle, undoToken, undoClosure)
            } else {
                onRegisterUndo?(actionTitle, undoClosure)
            }

            if !report.failures.isEmpty {
                onError?(report.failures.prefix(3).joined(separator: String(localized: "；")))
            }

            let analyzer = storageAnalyzer
            let previous = storageOverview
            overviewTask?.cancel()
            overviewTask = Task { [weak self] in
                let updated = await analyzer.refreshQuick(basedOn: previous)
                guard let self, !Task.isCancelled else { return }
                self.storageOverview = updated
            }
            return
        }

        // 无任何项目被移入废纸篓：全部跳过或失败
        let allMessages = report.failures + report.skippedReasons
        let summary = allMessages.first ?? String(localized: "没有项目符合安全清理条件")
        let isFailure = !report.failures.isEmpty
        lastFeedback = CleanupFeedbackNotice(
            message: isFailure
                ? String(localized: "清理未完成：\(summary)")
                : String(localized: "已跳过所有项目：\(summary)"),
            freedBytes: 0,
            canUndo: false,
            isError: true
        )
        onError?(summary)
    }

    /// 严格在后台执行安全复检与 `trashItem`（fail-closed：绝不回退 `removeItem`）。
    private nonisolated static func executeTrashBatch(
        _ items: [CleanupItem],
        safetyGuard: CleanupSafetyGuard
    ) -> CleanupExecutionReport {
        var trashedRecords: [TrashedItemRecord] = []
        var skippedReasons: [String] = []
        var failures: [String] = []
        let fm = FileManager.default

        for item in items {
            let url = item.url.standardizedFileURL

            // 1. P0-1：严格使用扫描时刻绑定的 TOCTOU 身份快照；缺失则 fail-closed 拒绝，绝不在删除瞬间重新 capture
            guard let expectedIdentity = item.identitySnapshot else {
                skippedReasons.append(String(localized: "\(item.name)：缺少扫描身份快照，已拒绝操作"))
                continue
            }

            // 2. 提取可选 bundleID / appName（覆盖非反向 DNS 命名的应用缓存与日志）
            var bundleID: String?
            var appName: String?
            if url.pathExtension.lowercased() == "app" {
                let info = safetyGuard.readAppBundleInfo(at: url)
                bundleID = info.bundleID
                appName = info.displayName ?? item.name
            } else if item.categoryID == .appCaches {
                if url.pathExtension.lowercased() == "savedstate" {
                    let stripped = url.deletingPathExtension().lastPathComponent
                    bundleID = stripped
                    appName = stripped
                } else if item.usesGroupTagAsSafetyIdentifier, let tag = item.groupTag, !tag.isEmpty {
                    bundleID = tag
                    appName = tag
                } else {
                    bundleID = url.lastPathComponent
                    appName = url.lastPathComponent
                }
            } else if item.categoryID == .logsAndReports {
                if item.usesGroupTagAsSafetyIdentifier, let tag = item.groupTag, !tag.isEmpty {
                    bundleID = tag
                    appName = tag
                } else {
                    bundleID = url.lastPathComponent
                    appName = url.lastPathComponent
                }
            } else if item.categoryID == .appLeftovers || item.categoryID == .browserCaches {
                if item.usesGroupTagAsSafetyIdentifier {
                    bundleID = item.groupTag
                    appName = item.groupTag
                }
            }

            // 3. 删除前最终三重校验（路径四件套 + 运行中应用 + 扫描时刻 TOCTOU 与归属权）
            let decision = safetyGuard.validateBeforeTrash(
                url: url,
                expectedIdentity: expectedIdentity,
                allowsApplicationBundleTrash: item.allowsApplicationBundleTrash,
                bundleID: bundleID,
                appName: appName
            )
            guard decision.isAllowed else {
                let reason = decision.denialReason ?? String(localized: "安全校验未通过")
                skippedReasons.append(String(localized: "\(item.name)：\(reason)"))
                continue
            }

            // 4. 仅调用 trashItem，绝不回退 removeItem（fail-closed）
            do {
                var resultingURL: NSURL?
                try fm.trashItem(at: url, resultingItemURL: &resultingURL)
                guard let trashedURL = resultingURL as URL? else {
                    failures.append(String(localized: "\(item.name)：未能获取废纸篓中的路径"))
                    continue
                }
                trashedRecords.append(TrashedItemRecord(
                    item: item,
                    originalURL: url,
                    trashedURL: trashedURL
                ))
            } catch {
                failures.append(String(localized: "\(item.name)：\(error.localizedDescription)"))
            }
        }

        return CleanupExecutionReport(
            trashedRecords: trashedRecords,
            skippedReasons: skippedReasons,
            failures: failures
        )
    }
}
