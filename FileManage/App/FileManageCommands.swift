import AppKit
import SwiftUI

/// 由当前窗口提供给主菜单的动作集合。菜单在没有窗口或没有选中项时自动禁用。
struct BrowserCommandActions {
    var hasSelection = false
    var canGoBack = false
    var canGoForward = false
    var canCloseTab = false
    var canUndo = false

    var copySelection: () -> Void = {}
    var pasteSelection: () -> Void = {}
    var undoLastAction: () -> Void = {}
    var openSelection: () -> Void = {}
    var previewSelection: () -> Void = {}
    var revealSelection: () -> Void = {}
    var showInfo: () -> Void = {}
    var beginRename: () -> Void = {}
    var duplicateSelection: () -> Void = {}
    var moveSelectionToTrash: () -> Void = {}
    var copySelectionPath: () -> Void = {}
    var openInTerminal: () -> Void = {}

    var newFolder: () -> Void = {}
    var refresh: () -> Void = {}
    var search: () -> Void = {}
    var goBack: () -> Void = {}
    var goForward: () -> Void = {}
    var goUp: () -> Void = {}
    var toggleHiddenFiles: () -> Void = {}
    var toggleDualPane: () -> Void = {}

    var newTab: () -> Void = {}
    var closeTab: () -> Void = {}
    var selectTabByIndex: (Int) -> Void = { _ in }
    var selectNextTab: () -> Void = {}
    var selectPreviousTab: () -> Void = {}

    var currentViewMode: ViewMode = .list
    var currentSortKey: FileSortKey = .name
    var currentSortAscending = true
    var isDualPane = false
    var setViewMode: (ViewMode) -> Void = { _ in }
    var setSortKey: (FileSortKey) -> Void = { _ in }
    var toggleSortDirection: () -> Void = {}
}

private struct BrowserCommandActionsKey: FocusedValueKey {
    typealias Value = BrowserCommandActions
}

extension FocusedValues {
    var browserActions: BrowserCommandActions? {
        get { self[BrowserCommandActionsKey.self] }
        set { self[BrowserCommandActionsKey.self] = newValue }
    }
}

struct FileManageCommands: Commands {
    @FocusedValue(\.browserActions) private var actions
    @Environment(\.openWindow) private var openWindow

    private var hasSelection: Bool { actions?.hasSelection ?? false }

    /// 焦点在文本输入框（重命名、地址栏、设置项）时，把编辑命令交还给系统文本编辑器。
    private func forwardToTextEditor(_ selector: Selector) -> Bool {
        guard let window = NSApp.keyWindow,
              window.firstResponder is NSTextView
        else { return false }
        return NSApp.sendAction(selector, to: window.firstResponder, from: nil)
    }

    var body: some Commands {
        // 视图切换与排序并入系统「显示」菜单，不新建同名顶级菜单。
        CommandGroup(before: .sidebar) {
            ForEach(availableViewModes(isDualPane: actions?.isDualPane ?? false), id: \.self) { mode in
                Toggle(mode.title, isOn: Binding(
                    get: { actions?.currentViewMode == mode },
                    set: { _ in actions?.setViewMode(mode) }
                ))
                .keyboardShortcut(
                    KeyEquivalent(Character("\(modeShortcutIndex(mode))")),
                    modifiers: [.command, .option]
                )
                .disabled(actions == nil)
            }

            Divider()

            Picker("排序方式", selection: Binding(
                get: { actions?.currentSortKey ?? .name },
                set: { key in actions?.setSortKey(key) }
            )) {
                ForEach(FileSortKey.allCases, id: \.self) { key in
                    Text(key.title).tag(key)
                }
            }
            .disabled(actions == nil)

            Toggle("升序", isOn: Binding(
                get: { actions?.currentSortAscending ?? true },
                set: { _ in actions?.toggleSortDirection() }
            ))
            .disabled(actions == nil)

            Divider()
        }

        // 文件级的拷贝/粘贴/撤销替换系统默认项：
        // 焦点在文本输入框时转交给文本编辑器，否则作用于当前选中的文件。
        CommandGroup(replacing: .pasteboard) {
            Button("剪切") { forwardToTextEditor(#selector(NSText.cut(_:))) }
                .keyboardShortcut("x")
            Button("拷贝") {
                if !forwardToTextEditor(#selector(NSText.copy(_:))) {
                    actions?.copySelection()
                }
            }
            .keyboardShortcut("c")
            Button("粘贴") {
                if !forwardToTextEditor(#selector(NSText.paste(_:))) {
                    actions?.pasteSelection()
                }
            }
            .keyboardShortcut("v")
        }

        CommandGroup(replacing: .undoRedo) {
            Button("撤销") {
                if let textView = NSApp.keyWindow?.firstResponder as? NSTextView {
                    textView.undoManager?.undo()
                } else {
                    actions?.undoLastAction()
                }
            }
            .keyboardShortcut("z")
            .disabled(!(actions?.canUndo ?? false))
        }

        CommandGroup(after: .pasteboard) {
            Divider()
            Button("查找") { actions?.search() }
                .keyboardShortcut("f")
                .disabled(actions == nil)
        }

        CommandGroup(replacing: .newItem) {
            Button("新建窗口") {
                openWindow(id: "main")
            }
            .keyboardShortcut("n")

            Button("新建标签页") {
                actions?.newTab()
            }
            .disabled(actions == nil)

            Button("新建文件夹") {
                actions?.newFolder()
            }
            .keyboardShortcut("n", modifiers: [.command, .shift])
            .disabled(actions == nil)
        }

        CommandGroup(after: .newItem) {
            Divider()
            Button("打开") { actions?.openSelection() }
                .keyboardShortcut("o")
                .disabled(!hasSelection)
            Button("快速查看（空格）") { actions?.previewSelection() }
                .disabled(!hasSelection)
            Button("在访达中显示") { actions?.revealSelection() }
                .disabled(!hasSelection)
            Button("在终端中打开") { actions?.openInTerminal() }
                .disabled(!hasSelection)

            Divider()
            Button("显示简介") { actions?.showInfo() }
                .keyboardShortcut("i")
                .disabled(!hasSelection)
            Button("重新命名") { actions?.beginRename() }
                .disabled(!hasSelection)
            Button("复制副本") { actions?.duplicateSelection() }
                .disabled(!hasSelection)
            Button("拷贝路径") { actions?.copySelectionPath() }
                .keyboardShortcut("c", modifiers: [.command, .option])
                .disabled(!hasSelection)

            Divider()
            Button("移到废纸篓") { actions?.moveSelectionToTrash() }
                .keyboardShortcut(.delete, modifiers: [.command])
                .disabled(!hasSelection)
        }

        CommandMenu("浏览") {
            Button("刷新") { actions?.refresh() }
                .keyboardShortcut("r")
                .disabled(actions == nil)
            Divider()
            Button("后退") { actions?.goBack() }
                .keyboardShortcut("[", modifiers: [.command])
                .disabled(!(actions?.canGoBack ?? false))
            Button("前进") { actions?.goForward() }
                .keyboardShortcut("]", modifiers: [.command])
                .disabled(!(actions?.canGoForward ?? false))
            Button("上级目录") { actions?.goUp() }
                .keyboardShortcut(.upArrow, modifiers: [.command])
                .disabled(actions == nil)
            Divider()
            Button("显示/隐藏隐藏文件") { actions?.toggleHiddenFiles() }
                .disabled(actions == nil)
            Divider()
            Button("切换双栏模式") { actions?.toggleDualPane() }
                .keyboardShortcut("d", modifiers: [.command, .option])
                .disabled(actions == nil)
        }

        CommandMenu("标签页") {
            Button("新建标签页") { actions?.newTab() }
                .keyboardShortcut("t")
                .disabled(actions == nil)

            Button("关闭当前标签页") { actions?.closeTab() }
                .keyboardShortcut("w")
                .disabled(!(actions?.canCloseTab ?? false))

            Divider()

            Button("显示下一个标签页") { actions?.selectNextTab() }
                .keyboardShortcut("]", modifiers: [.command, .shift])
                .disabled(actions == nil)

            Button("显示上一个标签页") { actions?.selectPreviousTab() }
                .keyboardShortcut("[", modifiers: [.command, .shift])
                .disabled(actions == nil)

            Divider()

            ForEach(1...9, id: \.self) { index in
                Button("选择标签页 \(index)") {
                    actions?.selectTabByIndex(index - 1)
                }
                .keyboardShortcut(KeyEquivalent(Character("\(index)")), modifiers: [.command])
                .disabled(actions == nil)
            }
        }
    }
}
