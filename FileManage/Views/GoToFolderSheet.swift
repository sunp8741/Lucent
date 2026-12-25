import SwiftUI

/// 「前往文件夹」弹窗（⌘⇧G）：支持 ~、绝对路径、相对路径、目录子项补全与最近访问路径。
struct GoToFolderSheet: View {
    let currentDirectory: URL
    let recentPaths: [String]
    let onNavigate: (URL) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var input = ""
    @State private var errorMessage: String?
    @FocusState private var isFieldFocused: Bool

    private var completions: [String] {
        PathInputResolver.directoryCompletions(for: input, relativeTo: currentDirectory)
    }

    private var filteredRecentPaths: [String] {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmed.isEmpty else { return recentPaths }
        return recentPaths.filter { $0.lowercased().contains(trimmed) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("前往文件夹")
                .font(.headline)

            Text("输入完整路径、以 ~ 开头的路径，或相对于当前目录的路径。")
                .font(.caption)
                .foregroundStyle(.secondary)

            TextField("例如：~/Downloads 或 /Applications", text: $input)
                .textFieldStyle(.roundedBorder)
                .focused($isFieldFocused)
                .onSubmit(submit)
                .onChange(of: input) { _, _ in errorMessage = nil }
                .onKeyPress(.tab) {
                    guard let first = completions.first else { return .ignored }
                    input = first.hasSuffix("/") ? first : first + "/"
                    return .handled
                }

            if let errorMessage {
                Text(errorMessage)
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            if !completions.isEmpty {
                suggestionSection(title: "补全建议", items: completions, trailingSlashOnFill: true)
            } else if !filteredRecentPaths.isEmpty {
                suggestionSection(title: "最近访问", items: filteredRecentPaths, trailingSlashOnFill: false)
            }

            HStack {
                Spacer()
                Button("取消", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("前往") { submit() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 480)
        .onAppear {
            input = currentDirectory.path
            isFieldFocused = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                NSApp.sendAction(#selector(NSText.selectAll(_:)), to: nil, from: nil)
            }
        }
    }

    private func suggestionSection(title: LocalizedStringKey, items: [String], trailingSlashOnFill: Bool) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(items, id: \.self) { path in
                        Button {
                            if trailingSlashOnFill {
                                input = path.hasSuffix("/") ? path : path + "/"
                                submitPath(path)
                            } else {
                                input = path
                                submitPath(path)
                            }
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "folder")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Text(path)
                                    .font(.callout)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(4)
            }
            .frame(maxHeight: 160)
            .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
    }

    private func submit() {
        submitPath(input)
    }

    private func submitPath(_ raw: String) {
        guard let resolved = PathInputResolver.resolve(raw, relativeTo: currentDirectory) else {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            errorMessage = String(localized: "找不到文件夹：“\(trimmed)”。")
            return
        }
        let target = (resolved.isDirectory && !resolved.isPackage)
            ? resolved.url
            : resolved.url.deletingLastPathComponent()
        onNavigate(target)
        dismiss()
    }
}
