import AppKit
import SwiftUI

/// 复制/移动遇到同名冲突时的决策弹窗。
struct FileConflictSheet: View {
    let conflict: FileConflictInfo
    let onDecide: (FileConflictDecision) -> Void

    @State private var applyToAll = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.title2)
                    .foregroundStyle(.orange)
                VStack(alignment: .leading, spacing: 2) {
                    Text("“\(conflict.destinationURL.lastPathComponent)”已存在")
                        .font(.headline)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text("目标位置已包含同名项目，请选择处理方式。")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }

            HStack(spacing: 12) {
                fileCard(
                    title: "源文件",
                    url: conflict.sourceURL,
                    isDirectory: conflict.sourceIsDirectory,
                    size: conflict.sourceSize,
                    date: conflict.sourceModificationDate
                )

                Image(systemName: "arrow.right")
                    .foregroundStyle(.tertiary)

                fileCard(
                    title: "目标文件",
                    url: conflict.destinationURL,
                    isDirectory: conflict.destinationIsDirectory,
                    size: conflict.destinationSize,
                    date: conflict.destinationModificationDate
                )
            }

            Toggle("全部应用", isOn: $applyToAll)
                .toggleStyle(.checkbox)

            HStack(spacing: 8) {
                Button("跳过") {
                    onDecide(FileConflictDecision(resolution: .skip, applyToAll: applyToAll))
                }
                .keyboardShortcut(.cancelAction)

                Spacer()

                if conflict.canMerge {
                    Button("合并") {
                        onDecide(FileConflictDecision(resolution: .merge, applyToAll: applyToAll))
                    }
                }

                Button("保留两者") {
                    onDecide(FileConflictDecision(resolution: .keepBoth, applyToAll: applyToAll))
                }
                .keyboardShortcut(.defaultAction)

                Button("替换", role: .destructive) {
                    onDecide(FileConflictDecision(resolution: .replace, applyToAll: applyToAll))
                }
            }
        }
        .padding(20)
        .frame(width: 520)
    }

    private func fileCard(
        title: LocalizedStringKey,
        url: URL,
        isDirectory: Bool,
        size: Int64?,
        date: Date?
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)

            HStack(spacing: 8) {
                Image(nsImage: IconProvider.icon(for: url))
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 32, height: 32)

                VStack(alignment: .leading, spacing: 2) {
                    Text(url.lastPathComponent)
                        .font(.callout.weight(.medium))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(url.deletingLastPathComponent().path)
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }

            Divider()

            VStack(alignment: .leading, spacing: 3) {
                Text("大小：\(isDirectory ? String(localized: "文件夹") : formattedSize(size))")
                Text("修改日期：\(listDateText(date))")
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private func formattedSize(_ size: Int64?) -> String {
        guard let size else { return "--" }
        return ByteCountFormatter.string(fromByteCount: size, countStyle: .file)
    }
}
