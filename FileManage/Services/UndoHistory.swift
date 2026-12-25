import Foundation
import Observation

/// 文件操作的撤销栈。每个条目保存一次「反向操作」，由 ⌘Z 逐条回放。
@MainActor
@Observable
final class UndoHistory {

    struct Action {
        let id: UUID
        let title: String
        let perform: () -> Void
    }

    private static let limit = 50

    private(set) var actions: [Action] = []

    var canUndo: Bool { !actions.isEmpty }

    var lastTitle: String? { actions.last?.title }

    var lastActionID: UUID? { actions.last?.id }

    @discardableResult
    func push(_ title: String, id: UUID = UUID(), _ perform: @escaping () -> Void) -> UUID {
        actions.append(Action(id: id, title: title, perform: perform))
        if actions.count > Self.limit {
            actions.removeFirst(actions.count - Self.limit)
        }
        return id
    }

    func undo() {
        guard let action = actions.popLast() else { return }
        action.perform()
    }

    @discardableResult
    func undoIfTop(id: UUID) -> Bool {
        guard actions.last?.id == id else { return false }
        undo()
        return true
    }
}
