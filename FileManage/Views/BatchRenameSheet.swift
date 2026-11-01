import SwiftUI

struct BatchRenameSheet: View {
    let entries: [FileEntry]
    let onRename: (BatchRenameRule) throws -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var rule = BatchRenameRule()
    @State private var errorMessage: String?
    @FocusState private var fieldFocused: Bool

    private var previews: [(entry: FileEntry, name: String)] {
        entries.enumerated().map { index, entry in
            (entry, rule.newName(for: entry, index: index))
        }
    }

    private var hasChanges: Bool {
        previews.contains { $0.name != $0.entry.name }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("批量重新命名（\(entries.count) 个项目）")
                .font(.headline)
            Text("扩展名保持不变，仅修改主文件名。")
                .font(.caption)
                .foregroundStyle(.secondary)

            Picker("规则", selection: $rule.mode) {
                ForEach(BatchRenameMode.allCases) { mode in
                    Text(mode.title).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            ruleFields

            Text("预览")
                .font(.caption)
                .foregroundStyle(.secondary)

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(previews.prefix(200).enumerated()), id: \.offset) { _, item in
                        HStack(spacing: 8) {
                            Text(item.entry.name)
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .frame(maxWidth: .infinity, alignment: .leading)

                            Image(systemName: "arrow.right")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)

                            Text(item.name)
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .foregroundStyle(item.name == item.entry.name ? .secondary : .primary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .font(.callout)
                        .monospaced()
                    }

                    if previews.count > 200 {
                        Text("仅显示前 200 个项目…")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                    }
                }
                .padding(8)
            }
            .frame(height: 190)
            .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 6))

            if let errorMessage {
                Text(errorMessage)
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            HStack {
                Spacer()
                Button("取消", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("重新命名") { submit() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!hasChanges)
            }
        }
        .padding(20)
        .frame(width: 520)
    }

    @ViewBuilder
    private var ruleFields: some View {
        switch rule.mode {
        case .replace:
            HStack(spacing: 10) {
                TextField("查找", text: $rule.find)
                    .textFieldStyle(.roundedBorder)
                    .focused($fieldFocused)
                Image(systemName: "arrow.right")
                    .foregroundStyle(.secondary)
                TextField("替换为（留空即删除）", text: $rule.replaceWith)
                    .textFieldStyle(.roundedBorder)
            }
        case .affix:
            HStack(spacing: 10) {
                TextField("前缀", text: $rule.prefix)
                    .textFieldStyle(.roundedBorder)
                    .focused($fieldFocused)
                TextField("后缀", text: $rule.suffix)
                    .textFieldStyle(.roundedBorder)
            }
        case .numbering:
            HStack(spacing: 10) {
                TextField("名称", text: $rule.numberBaseName)
                    .textFieldStyle(.roundedBorder)
                    .focused($fieldFocused)
                Stepper(value: $rule.startNumber, in: 0...9999) {
                    Text("起始 \(rule.startNumber)")
                        .monospacedDigit()
                }
                .fixedSize()
                Stepper(value: $rule.numberPadding, in: 1...8) {
                    Text("\(rule.numberPadding) 位")
                        .monospacedDigit()
                }
                .fixedSize()
            }
            HStack(spacing: 10) {
                TextField("前缀（可选）", text: $rule.prefix)
                    .textFieldStyle(.roundedBorder)
                TextField("后缀（可选）", text: $rule.suffix)
                    .textFieldStyle(.roundedBorder)
            }
        }
    }

    private func submit() {
        do {
            try onRename(rule)
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
