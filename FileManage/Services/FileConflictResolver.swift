import Foundation
import Observation

enum FileConflictResolution: String, Sendable, Equatable {
    case replace
    case skip
    case keepBoth
    case merge
}

struct FileConflictDecision: Sendable, Equatable {
    let resolution: FileConflictResolution
    let applyToAll: Bool
}

struct FileConflictInfo: Identifiable, Sendable {
    let id: UUID
    let sourceURL: URL
    let destinationURL: URL
    let sourceIsDirectory: Bool
    let destinationIsDirectory: Bool
    let sourceSize: Int64?
    let destinationSize: Int64?
    let sourceModificationDate: Date?
    let destinationModificationDate: Date?

    /// 只有源与目标都是普通文件夹（非 .app 等包）时才允许合并。
    var canMerge: Bool {
        sourceIsDirectory && destinationIsDirectory
    }

    init(
        id: UUID = UUID(),
        sourceURL: URL,
        destinationURL: URL,
        sourceIsDirectory: Bool,
        destinationIsDirectory: Bool,
        sourceSize: Int64?,
        destinationSize: Int64?,
        sourceModificationDate: Date?,
        destinationModificationDate: Date?
    ) {
        self.id = id
        self.sourceURL = sourceURL
        self.destinationURL = destinationURL
        self.sourceIsDirectory = sourceIsDirectory
        self.destinationIsDirectory = destinationIsDirectory
        self.sourceSize = sourceSize
        self.destinationSize = destinationSize
        self.sourceModificationDate = sourceModificationDate
        self.destinationModificationDate = destinationModificationDate
    }

    static func inspect(source: URL, destination: URL) -> FileConflictInfo {
        let keys: Set<URLResourceKey> = [
            .isDirectoryKey,
            .isPackageKey,
            .isSymbolicLinkKey,
            .fileSizeKey,
            .contentModificationDateKey
        ]
        let srcValues = try? source.resourceValues(forKeys: keys)
        let dstValues = try? destination.resourceValues(forKeys: keys)

        let srcPlainDir = (srcValues?.isDirectory ?? false)
            && !(srcValues?.isPackage ?? false)
            && !(srcValues?.isSymbolicLink ?? false)
        let dstPlainDir = (dstValues?.isDirectory ?? false)
            && !(dstValues?.isPackage ?? false)
            && !(dstValues?.isSymbolicLink ?? false)

        return FileConflictInfo(
            sourceURL: source,
            destinationURL: destination,
            sourceIsDirectory: srcPlainDir,
            destinationIsDirectory: dstPlainDir,
            sourceSize: srcPlainDir ? nil : srcValues?.fileSize.map(Int64.init),
            destinationSize: dstPlainDir ? nil : dstValues?.fileSize.map(Int64.init),
            sourceModificationDate: srcValues?.contentModificationDate,
            destinationModificationDate: dstValues?.contentModificationDate
        )
    }
}

/// 异步同名冲突仲裁器：后台传输任务通过 `withCheckedContinuation` 挂起等待用户决策，
/// 不阻塞主线程；同时支持多任务排队与取消唤醒，避免 continuation 泄漏。
@MainActor
@Observable
final class FileConflictResolver {

    struct PendingConflict: Identifiable {
        let taskID: UUID?
        let info: FileConflictInfo
        let continuation: CheckedContinuation<FileConflictDecision, Never>
        var id: UUID { info.id }
    }

    private(set) var queue: [PendingConflict] = []
    @ObservationIgnored private var cancelledTaskIDs: Set<UUID> = []

    var currentConflict: PendingConflict? {
        queue.first
    }

    /// 供单元测试或自动化流程注入自定义决策逻辑；nil 时挂起并等待弹窗响应。
    @ObservationIgnored var decisionHandler: ((FileConflictInfo) async -> FileConflictDecision)?

    func resolve(_ info: FileConflictInfo, taskID: UUID? = nil) async -> FileConflictDecision {
        if Task.isCancelled {
            return FileConflictDecision(resolution: .skip, applyToAll: true)
        }
        if let taskID, cancelledTaskIDs.contains(taskID) {
            return FileConflictDecision(resolution: .skip, applyToAll: true)
        }
        if let decisionHandler {
            return await decisionHandler(info)
        }
        let conflictID = info.id
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if Task.isCancelled || (taskID.map { cancelledTaskIDs.contains($0) } ?? false) {
                    continuation.resume(returning: FileConflictDecision(resolution: .skip, applyToAll: true))
                    return
                }
                queue.append(PendingConflict(taskID: taskID, info: info, continuation: continuation))
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.cancel(conflictID: conflictID)
            }
        }
    }

    func respond(_ decision: FileConflictDecision, for conflictID: UUID) {
        guard let index = queue.firstIndex(where: { $0.id == conflictID }) else { return }
        let pending = queue.remove(at: index)
        pending.continuation.resume(returning: decision)
    }

    func cancel(conflictID: UUID) {
        guard let index = queue.firstIndex(where: { $0.id == conflictID }) else { return }
        let pending = queue.remove(at: index)
        pending.continuation.resume(returning: FileConflictDecision(resolution: .skip, applyToAll: true))
    }

    func cancel(taskID: UUID) {
        cancelledTaskIDs.insert(taskID)
        var remaining: [PendingConflict] = []
        var cancelled: [PendingConflict] = []
        for pending in queue {
            if pending.taskID == taskID {
                cancelled.append(pending)
            } else {
                remaining.append(pending)
            }
        }
        queue = remaining
        for pending in cancelled {
            pending.continuation.resume(returning: FileConflictDecision(resolution: .skip, applyToAll: true))
        }
    }

    func clearCancelled(taskID: UUID) {
        cancelledTaskIDs.remove(taskID)
    }

    func cancelAll() {
        let cancelled = queue
        queue.removeAll()
        for pending in cancelled {
            pending.continuation.resume(returning: FileConflictDecision(resolution: .skip, applyToAll: true))
        }
    }
}
