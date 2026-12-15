import AppKit
import SwiftUI

/// 就地行内重命名输入框（包装 NSTextField）：
/// 进入编辑态自动获得焦点；普通文件只选中主文件名，文件夹或无扩展名文件全选。
/// Return 提交、Esc 取消、失焦自动提交。
struct InlineRenameField: NSViewRepresentable {
    let initialName: String
    let isDirectory: Bool
    var alignment: NSTextAlignment = .left
    var font: NSFont = .systemFont(ofSize: 13)
    let onCommit: (String) -> Bool
    let onCancel: () -> Void

    /// 计算进入行内重命名时的默认选中范围。
    static func initialSelectionRange(for name: String, isDirectory: Bool) -> NSRange {
        let fullLength = (name as NSString).length
        guard !isDirectory, fullLength > 0 else {
            return NSRange(location: 0, length: fullLength)
        }
        // 类似 .gitignore 的隐藏文件不视为带扩展名，默认全选。
        if name.hasPrefix(".") && !name.dropFirst().contains(".") {
            return NSRange(location: 0, length: fullLength)
        }
        let stem = (name as NSString).deletingPathExtension
        let stemLength = (stem as NSString).length
        guard stemLength > 0, stemLength < fullLength else {
            return NSRange(location: 0, length: fullLength)
        }
        return NSRange(location: 0, length: stemLength)
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeNSView(context: Context) -> RenameTextField {
        let textField = RenameTextField()
        textField.stringValue = initialName
        textField.isBordered = true
        textField.isBezeled = true
        textField.bezelStyle = .roundedBezel
        textField.focusRingType = .default
        textField.drawsBackground = true
        textField.backgroundColor = .textBackgroundColor
        textField.textColor = .labelColor
        textField.font = font
        textField.alignment = alignment
        textField.lineBreakMode = .byTruncatingMiddle
        textField.usesSingleLineMode = true
        textField.cell?.isScrollable = true
        textField.cell?.wraps = false
        textField.delegate = context.coordinator

        let initialSelection = Self.initialSelectionRange(for: initialName, isDirectory: isDirectory)
        textField.onMoveToWindow = { [weak textField, weak coordinator = context.coordinator] in
            guard let textField, let coordinator else { return }
            coordinator.focusAndSelect(textField, range: initialSelection)
        }
        return textField
    }

    func updateNSView(_ nsView: RenameTextField, context: Context) {
        context.coordinator.parent = self
        nsView.font = font
        nsView.alignment = alignment
        if !context.coordinator.didFocus, nsView.window != nil {
            let range = Self.initialSelectionRange(for: initialName, isDirectory: isDirectory)
            context.coordinator.focusAndSelect(nsView, range: range)
        }
    }

    final class RenameTextField: NSTextField {
        var onMoveToWindow: (() -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil {
                onMoveToWindow?()
            }
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: InlineRenameField
        var didFocus = false
        private var finished = false
        private var isCommitting = false
        private var suppressBlurCommit = false

        init(_ parent: InlineRenameField) {
            self.parent = parent
        }

        func focusAndSelect(_ textField: NSTextField, range: NSRange) {
            guard !didFocus, let window = textField.window else { return }
            didFocus = true
            DispatchQueue.main.async { [weak textField, weak window] in
                guard let textField, let window else { return }
                window.makeFirstResponder(textField)
                if let editor = textField.currentEditor() as? NSTextView {
                    let maxLength = (editor.string as NSString).length
                    let safeLocation = min(range.location, maxLength)
                    let safeLength = min(range.length, maxLength - safeLocation)
                    editor.selectedRange = NSRange(location: safeLocation, length: safeLength)
                }
            }
        }

        func controlTextDidChange(_ obj: Notification) {
            suppressBlurCommit = false
        }

        func control(
            _ control: NSControl,
            textView: NSTextView,
            doCommandBy commandSelector: Selector
        ) -> Bool {
            if commandSelector == #selector(NSResponder.insertNewline(_:)) {
                commit(control)
                return true
            }
            if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
                finished = true
                parent.onCancel()
                return true
            }
            return false
        }

        func controlTextDidEndEditing(_ obj: Notification) {
            guard !finished, !isCommitting, !suppressBlurCommit,
                  let textField = obj.object as? NSTextField
            else { return }
            commit(textField)
        }

        private func commit(_ control: NSControl) {
            guard !finished, !isCommitting else { return }
            isCommitting = true
            let value = control.stringValue
            let succeeded = parent.onCommit(value)
            isCommitting = false
            if succeeded {
                finished = true
                suppressBlurCommit = false
            } else {
                // 校验失败后会弹出错误提示夺取焦点，抑制随后的失焦重复提交，保留编辑态让用户修改。
                suppressBlurCommit = true
                DispatchQueue.main.async { [weak control] in
                    guard let control, let window = control.window else { return }
                    window.makeFirstResponder(control)
                }
            }
        }
    }
}
