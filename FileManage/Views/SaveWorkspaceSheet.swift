import SwiftUI

/// 保存当前窗口所有标签页与双栏布局为工作区预设。
struct SaveWorkspaceSheet: View {
    let tabCount: Int
    let dualPaneCount: Int
    let onSave: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @FocusState private var isFocused: Bool

    private var summary: String {
        if dualPaneCount > 0 {
            return String(localized: "将保存当前窗口的 \(tabCount) 个标签页（含 \(dualPaneCount) 个双栏布局）及其视图与排序状态。")
        }
        return String(localized: "将保存当前窗口的 \(tabCount) 个标签页及其视图与排序状态。")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("保存当前工作区")
                .font(.headline)

            Text(summary)
                .font(.caption)
                .foregroundStyle(.secondary)

            TextField("例如：日常开发、素材整理、发布审核", text: $name)
                .textFieldStyle(.roundedBorder)
                .focused($isFocused)
                .onSubmit(submit)

            HStack {
                Spacer()
                Button("取消", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("保存") { submit() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 420)
        .onAppear { isFocused = true }
    }

    private func submit() {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        onSave(trimmed)
        dismiss()
    }
}
