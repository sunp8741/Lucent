import SwiftUI

struct RenameSheet: View {
    let entry: FileEntry
    let onRename: (String) throws -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var errorMessage: String?
    @FocusState private var fieldFocused: Bool

    init(entry: FileEntry, onRename: @escaping (String) throws -> Void) {
        self.entry = entry
        self.onRename = onRename
        _name = State(initialValue: entry.name)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("重新命名")
                .font(.headline)

            Text(entry.url.deletingLastPathComponent().path)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)

            TextField("名称", text: $name)
                .textFieldStyle(.roundedBorder)
                .focused($fieldFocused)
                .onSubmit(submit)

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
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 400)
        .onAppear { fieldFocused = true }
    }

    private func submit() {
        do {
            try onRename(name)
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
