import Foundation
import Observation

@MainActor
@Observable
final class FileTransferManager {

    enum Kind: String, Sendable {
        case copy
        case move
        case compress
        case extract
        case delete

        var title: String {
            switch self {
            case .copy: String(localized: "拷贝")
            case .move: String(localized: "移动")
            case .compress: String(localized: "压缩")
            case .extract: String(localized: "解压")
            case .delete: String(localized: "删除")
            }
        }

        var symbolName: String {
            switch self {
            case .copy: "doc.on.doc"
            case .move: "arrow.right.doc.on.clipboard"
            case .compress: "archivebox"
            case .extract: "doc.zipper"
            case .delete: "trash"
            }
        }
    }

    enum State: Equatable, Sendable {
        case running
        case completed
        case cancelled
        case failed
    }

    struct TransferTask: Identifiable {
        let id: UUID
        let kind: Kind
        var title: String
        var totalItems: Int
        var completedItems: Int
        var totalBytes: Int64
        var completedBytes: Int64
        var currentItemName: String
        var state: State
        var errorMessage: String?
        @ObservationIgnored var workTask: Task<Void, Never>?

        var progress: Double {
            if state == .completed { return 1.0 }
            if totalBytes > 0 {
                return min(1.0, max(0.0, Double(completedBytes) / Double(totalBytes)))
            }
            if totalItems > 0 {
                return min(1.0, max(0.0, Double(completedItems) / Double(totalItems)))
            }
            return state == .running ? 0.0 : 1.0
        }

        var isRunning: Bool { state == .running }
    }

    private(set) var tasks: [TransferTask] = []
    let conflictResolver = FileConflictResolver()

    var hasTasks: Bool { !tasks.isEmpty }

    var activeTasks: [TransferTask] {
        tasks.filter(\.isRunning)
    }

    var hasActiveTasks: Bool {
        tasks.contains(where: \.isRunning)
    }

    var hasCompletedTasks: Bool {
        tasks.contains { !$0.isRunning }
    }

    var aggregateProgress: Double {
        let active = activeTasks
        guard !active.isEmpty else { return 1.0 }
        let total = active.reduce(0.0) { $0 + $1.progress }
        return min(1.0, max(0.0, total / Double(active.count)))
    }

    @discardableResult
    func beginTask(
        kind: Kind,
        title: String,
        totalItems: Int,
        totalBytes: Int64 = 0,
        currentItemName: String = ""
    ) -> UUID {
        let id = UUID()
        let entry = TransferTask(
            id: id,
            kind: kind,
            title: title,
            totalItems: max(totalItems, 0),
            completedItems: 0,
            totalBytes: max(totalBytes, 0),
            completedBytes: 0,
            currentItemName: currentItemName,
            state: .running,
            errorMessage: nil,
            workTask: nil
        )
        tasks.insert(entry, at: 0)
        return id
    }

    func attachWorkTask(_ workTask: Task<Void, Never>, to id: UUID) {
        guard let index = tasks.firstIndex(where: { $0.id == id }) else { return }
        tasks[index].workTask = workTask
    }

    func updateProgress(
        id: UUID,
        totalItems: Int? = nil,
        completedItems: Int? = nil,
        totalBytes: Int64? = nil,
        completedBytes: Int64? = nil,
        currentItemName: String? = nil
    ) {
        guard let index = tasks.firstIndex(where: { $0.id == id }),
              tasks[index].state == .running
        else { return }

        if let totalItems { tasks[index].totalItems = max(totalItems, 0) }
        if let completedItems { tasks[index].completedItems = max(completedItems, 0) }
        if let totalBytes { tasks[index].totalBytes = max(totalBytes, 0) }
        if let completedBytes { tasks[index].completedBytes = max(completedBytes, 0) }
        if let currentItemName { tasks[index].currentItemName = currentItemName }
    }

    func finish(id: UUID, state: State, errorMessage: String? = nil) {
        conflictResolver.clearCancelled(taskID: id)
        guard let index = tasks.firstIndex(where: { $0.id == id }) else { return }
        if tasks[index].state == .cancelled && state != .cancelled {
            return
        }
        tasks[index].state = state
        tasks[index].errorMessage = errorMessage
        tasks[index].workTask = nil
        if state == .completed {
            tasks[index].completedItems = max(tasks[index].completedItems, tasks[index].totalItems)
            tasks[index].completedBytes = max(tasks[index].completedBytes, tasks[index].totalBytes)
            tasks[index].currentItemName = ""
        }
    }

    func cancel(id: UUID) {
        guard let index = tasks.firstIndex(where: { $0.id == id }),
              tasks[index].state == .running
        else { return }

        tasks[index].state = .cancelled
        tasks[index].currentItemName = String(localized: "正在取消…")
        let workTask = tasks[index].workTask
        tasks[index].workTask = nil
        conflictResolver.cancel(taskID: id)
        workTask?.cancel()
    }

    func clearCompleted() {
        tasks.removeAll { !$0.isRunning }
    }

    func remove(id: UUID) {
        if let task = tasks.first(where: { $0.id == id }), task.isRunning {
            cancel(id: id)
        }
        tasks.removeAll { $0.id == id }
    }
}
