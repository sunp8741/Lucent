import SwiftUI

struct StatusBarView: View {
    @Environment(AppState.self) private var app
    @State private var availableCapacity: Int64?

    private var activeColumn: BrowserModel.Column? {
        app.browser.activeColumn
    }

    private var activeDirectory: URL {
        app.browser.activeDirectory
            ?? app.browser.rootURL
            ?? FileManager.default.homeDirectoryForCurrentUser
    }

    private var itemCount: Int {
        guard let column = activeColumn else { return 0 }
        if app.settings.showHiddenFiles {
            return column.entries.count
        }
        return column.entries.reduce(into: 0) { count, entry in
            if !entry.isHidden { count += 1 }
        }
    }

    private var selectedEntries: [FileEntry] {
        app.browser.activeSelectionEntries
    }

    private var selectedFileTotalBytes: Int64 {
        selectedEntries.reduce(into: Int64(0)) { sum, entry in
            if !entry.isBrowsableDirectory, let size = entry.fileSize {
                sum += size
            }
        }
    }

    var body: some View {
        @Bindable var settings = app.settings

        HStack(spacing: 6) {
            Text("\(itemCount) 个项目")
                .monospacedDigit()

            selectionSummary

            Spacer(minLength: 8)

            if activeColumn?.isLoading == true {
                ProgressView()
                    .controlSize(.mini)
            }

            if let availableCapacity {
                Text("可用 \(formatByteCount(availableCapacity))")
                    .monospacedDigit()
                    .foregroundStyle(.tertiary)
            }

            Divider()
                .frame(height: 11)
                .padding(.horizontal, 2)

            iconSizeControl(selection: $settings.iconSize)
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 12)
        .frame(height: 24)
        .background(.bar)
        .task(id: activeDirectory.path) {
            let target = activeDirectory
            let capacity = await Task.detached(priority: .utility) {
                FileInspectorService.availableVolumeCapacity(for: target)
            }.value
            guard !Task.isCancelled else { return }
            availableCapacity = capacity
        }
    }

    @ViewBuilder
    private var selectionSummary: some View {
        let count = selectedEntries.count
        if count > 1 {
            Text(verbatim: "·")
                .foregroundStyle(.tertiary)
            if selectedFileTotalBytes > 0 {
                Text("已选 \(count) 项（\(formatByteCount(selectedFileTotalBytes))）")
                    .monospacedDigit()
            } else {
                Text("已选 \(count) 项")
                    .monospacedDigit()
            }
        } else if let selection = selectedEntries.first {
            Text(verbatim: "·")
                .foregroundStyle(.tertiary)
            Text(selection.displayName(includingExtension: app.settings.showFileExtensions))
                .lineLimit(1)
                .truncationMode(.middle)
            if !selection.isBrowsableDirectory, let size = selection.fileSize {
                Text(formatByteCount(size))
                    .foregroundStyle(.tertiary)
                    .monospacedDigit()
            } else {
                Text(listKindText(for: selection))
                    .foregroundStyle(.tertiary)
            }
        }
    }

    private func iconSizeControl(selection: Binding<IconSize>) -> some View {
        HStack(spacing: 2) {
            ForEach(IconSize.allCases) { size in
                let isSelected = selection.wrappedValue == size
                Button {
                    selection.wrappedValue = size
                } label: {
                    Text(size.title)
                        .font(.system(size: 10, weight: isSelected ? .semibold : .regular))
                        .foregroundStyle(isSelected ? .primary : .tertiary)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .background(
                            RoundedRectangle(cornerRadius: 3, style: .continuous)
                                .fill(isSelected ? Color.primary.opacity(0.09) : Color.clear)
                        )
                }
                .buttonStyle(.plain)
                .help("图标大小：\(size.title)")
            }
        }
    }
}
