import Foundation
import Observation

/// 文件操作的撤销栈。每个条目保存一次「反向操作」，由 ⌘Z 逐条回放。
@MainActor
@Observable
final class UndoHistory {

    struct Action {
        let title: String
        let perform: () -> Void
    }

    private static let limit = 50

    private(set) var actions: [Action] = []

    var canUndo: Bool { !actions.isEmpty }

    var lastTitle: String? { actions.last?.title }

    func push(_ title: String, _ perform: @escaping () -> Void) {
        actions.append(Action(title: title, perform: perform))
        if actions.count > Self.limit {
            actions.removeFirst(actions.count - Self.limit)
        }
    }

    func undo() {
        guard let action = actions.popLast() else { return }
        action.perform()
    }
}
