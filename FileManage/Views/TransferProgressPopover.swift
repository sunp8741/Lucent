import SwiftUI

/// 工具栏传输进度环按钮弹出的任务清单浮层。
struct TransferProgressPopover: View {
    let transferManager: FileTransferManager

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("文件传输")
                    .font(.headline)
                Spacer()
                if transferManager.hasCompletedTasks {
                    Button("清除已完成") {
                        transferManager.clearCompleted()
                    }
                    .buttonStyle(.link)
                    .font(.caption)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)

            Divider()

            if transferManager.tasks.isEmpty {
                Text("暂无传输任务")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(24)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(transferManager.tasks) { task in
                            taskRow(task)
                            if task.id != transferManager.tasks.last?.id {
                                Divider().padding(.leading, 40)
                            }
                        }
                    }
                }
                .frame(maxHeight: 300)
            }
        }
        .frame(width: 320)
    }

    private func taskRow(_ task: FileTransferManager.TransferTask) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 8) {
                Image(systemName: task.kind.symbolName)
                    .font(.system(size: 13))
                    .foregroundStyle(statusColor(for: task.state))
                    .frame(width: 18)

                VStack(alignment: .leading, spacing: 2) {
                    Text(task.title)
                        .font(.callout.weight(.medium))
                        .lineLimit(1)
                        .truncationMode(.middle)

                    Text(subtitle(for: task))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }

                Spacer(minLength: 4)

                if task.isRunning {
                    Button {
                        transferManager.cancel(id: task.id)
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help("取消任务")
                } else {
                    Image(systemName: statusSymbol(for: task.state))
                        .foregroundStyle(statusColor(for: task.state))
                }
            }

            if task.isRunning {
                ProgressView(value: task.progress)
                    .progressViewStyle(.linear)
            } else if let error = task.errorMessage, !error.isEmpty {
                Text(error)
                    .font(.caption2)
                    .foregroundStyle(.red)
                    .lineLimit(2)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private func subtitle(for task: FileTransferManager.TransferTask) -> String {
        switch task.state {
        case .running:
            let countText = task.totalItems > 0 ? "\(task.completedItems)/\(task.totalItems)" : ""
            let bytesText = task.totalBytes > 0
                ? "\(ByteCountFormatter.string(fromByteCount: task.completedBytes, countStyle: .file)) / \(ByteCountFormatter.string(fromByteCount: task.totalBytes, countStyle: .file))"
                : ""
            let detail = [countText, bytesText, task.currentItemName]
                .filter { !$0.isEmpty }
                .joined(separator: " · ")
            return detail.isEmpty ? String(localized: "正在准备…") : detail
        case .completed:
            return String(localized: "已完成")
        case .cancelled:
            return String(localized: "已取消")
        case .failed:
            return String(localized: "失败")
        }
    }

    private func statusSymbol(for state: FileTransferManager.State) -> String {
        switch state {
        case .running: "circle.dotted"
        case .completed: "checkmark.circle.fill"
        case .cancelled: "minus.circle.fill"
        case .failed: "exclamationmark.circle.fill"
        }
    }

    private func statusColor(for state: FileTransferManager.State) -> Color {
        switch state {
        case .running: .accentColor
        case .completed: .green
        case .cancelled: .secondary
        case .failed: .red
        }
    }
}
