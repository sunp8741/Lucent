import AppKit
import SwiftUI

/// 原生右侧检查器面板（⌘I）：彻底取代 AppleScript 调访达简介。
/// 展示缩略图、Finder 彩色标签读写、基础元数据、文件夹递归大小、图片尺寸、POSIX 权限与 SHA-256 校验和。
struct InspectorPanelView: View {
    @Environment(AppState.self) private var app
    var isCompactWidth: Bool = false

    private var panelWidth: CGFloat { isCompactWidth ? 252 : 268 }
    private var contentPadding: CGFloat { isCompactWidth ? 12 : 14 }

    private struct InspectorTaskKey: Equatable {
        let url: URL
        let revision: Int
    }

    @State private var metadata: FileInspectorMetadata?
    @State private var thumbnail: NSImage?
    @State private var folderSummary: FolderSizeSummary?
    @State private var isCalculatingFolderSize = false
    @State private var sha256: String?
    @State private var isCalculatingHash = false
    @State private var copiedHash = false
    @State private var activeTags: [String] = []

    private var selectedEntries: [FileEntry] {
        app.browser.activeSelectionEntries
    }

    private var targetURL: URL {
        selectedEntries.first?.url
            ?? app.browser.activeDirectory
            ?? app.browser.rootURL
            ?? FileManager.default.homeDirectoryForCurrentUser
    }

    var body: some View {
        VStack(spacing: 0) {
            panelHeader
            Divider()

            if selectedEntries.count > 1 {
                multiSelectionView(entries: selectedEntries)
            } else {
                singleItemView
            }
        }
        .frame(width: panelWidth)
        .frame(maxHeight: .infinity)
        .background(Color(nsColor: .windowBackgroundColor))
        .clipped()
        .task(id: InspectorTaskKey(url: targetURL, revision: app.fileContentRevision)) {
            guard selectedEntries.count <= 1 else { return }
            await reloadSingleItem(url: targetURL)
        }
    }

    // MARK: - Header

    private var panelHeader: some View {
        HStack {
            Text(selectedEntries.count > 1 ? String(localized: "多项简介") : String(localized: "简介"))
                .font(.subheadline.weight(.semibold))
            Spacer()
            Button {
                withAnimation(.snappy(duration: 0.18)) {
                    app.settings.showInspector = false
                }
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 20, height: 20)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("关闭检查器 (⌘I)")
        }
        .padding(.horizontal, 12)
        .frame(height: 30)
        .background(.bar)
    }

    // MARK: - Single item

    private var singleItemView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                heroSection
                Divider()
                tagsSection
                Divider()
                infoSection
                if let metadata, !(metadata.isDirectory && !metadata.isPackage) {
                    Divider()
                    checksumSection(url: metadata.url)
                }
            }
            .padding(contentPadding)
        }
    }

    private var heroSection: some View {
        VStack(spacing: 8) {
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.primary.opacity(0.04))

                if let thumbnail {
                    Image(nsImage: thumbnail)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                        .padding(10)
                } else {
                    Image(nsImage: IconProvider.icon(for: targetURL))
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                        .frame(width: 68, height: 68)
                }
            }
            .frame(height: 112)
            .frame(maxWidth: .infinity)

            Text(metadata?.name ?? targetURL.lastPathComponent)
                .font(.callout.weight(.semibold))
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .truncationMode(.middle)

            if let metadata {
                Text(subtitleText(for: metadata))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }

            HStack(spacing: isCompactWidth ? 4 : 6) {
                if let entry = selectedEntries.first {
                    quickButton("快速查看", systemImage: "eye") {
                        app.actions.preview(entry)
                    }
                    quickButton("拷贝路径", systemImage: "doc.on.doc") {
                        app.actions.copyPath(entry)
                    }
                } else {
                    quickButton("拷贝路径", systemImage: "doc.on.doc") {
                        let pasteboard = NSPasteboard.general
                        pasteboard.clearContents()
                        pasteboard.setString(targetURL.path, forType: .string)
                    }
                }
                quickButton("访达", systemImage: "folder") {
                    FinderReveal.reveal(targetURL)
                }
            }
            .padding(.top, 2)
        }
    }

    private func quickButton(_ title: LocalizedStringKey, systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .font(.caption)
                .lineLimit(1)
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
    }

    private func subtitleText(for metadata: FileInspectorMetadata) -> String {
        if metadata.isDirectory && !metadata.isPackage {
            if let folderSummary {
                return String(localized: "\(metadata.kind) · \(folderSummary.itemCount) 项 · \(formatByteCount(folderSummary.totalBytes))")
            }
            return isCalculatingFolderSize ? String(localized: "\(metadata.kind) · 正在计算…") : metadata.kind
        }
        if let size = metadata.fileSize {
            return "\(metadata.kind) · \(formatByteCount(size))"
        }
        return metadata.kind
    }

    // MARK: - Tags

    private var tagsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("标签")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)

            HStack(spacing: 8) {
                ForEach(FinderTagOption.standardTags) { tag in
                    let isSelected = activeTags.contains(tag.name)
                    Button {
                        toggleTag(tag.name)
                    } label: {
                        ZStack {
                            Circle()
                                .fill(tag.swiftUIColor)
                                .frame(width: 14, height: 14)
                            if isSelected {
                                Circle()
                                    .strokeBorder(Color.primary.opacity(0.65), lineWidth: 2)
                                    .frame(width: 20, height: 20)
                            }
                        }
                        .frame(width: 22, height: 22)
                        .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .help(isSelected ? String(localized: "移除“\(tag.name)”标签") : String(localized: "添加“\(tag.name)”标签"))
                }
            }

            if !activeTags.isEmpty {
                HStack(spacing: 4) {
                    ForEach(activeTags, id: \.self) { tagName in
                        Text(tagName)
                            .font(.caption2)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.primary.opacity(0.07), in: Capsule())
                    }
                }
            }
        }
    }

    // MARK: - Info grid

    private var infoSection: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text("详细信息")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)

            if let metadata {
                infoRow("种类", value: metadata.kind)

                if metadata.isDirectory && !metadata.isPackage {
                    if let folderSummary {
                        infoRow("大小", value: String(localized: "\(formatByteCount(folderSummary.totalBytes))（\(folderSummary.itemCount) 项）"))
                    } else if isCalculatingFolderSize {
                        HStack {
                            Text("大小")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .frame(width: 58, alignment: .leading)
                            ProgressView().controlSize(.mini)
                            Text("计算中…")
                                .font(.caption)
                                .foregroundStyle(.tertiary)
                        }
                    }
                } else if let size = metadata.fileSize {
                    infoRow("大小", value: String(localized: "\(formatByteCount(size))（\(size) 字节）"))
                }

                if let dims = metadata.formattedDimensions {
                    infoRow("尺寸", value: metadata.colorModel.map { "\(dims) · \($0)" } ?? dims)
                }

                infoRow("创建时间", value: formattedInspectorDate(metadata.creationDate))
                infoRow("修改时间", value: formattedInspectorDate(metadata.modificationDate))
                if let opened = metadata.lastOpenedDate {
                    infoRow("上次打开", value: formattedInspectorDate(opened))
                }
                infoRow("权限", value: metadata.formattedPermissions, monospaced: true)
                infoRow(
                    "位置",
                    value: (metadata.url.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath
                )
            } else {
                ProgressView()
                    .controlSize(.small)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
            }
        }
    }

    private func infoRow(_ label: LocalizedStringKey, value: String, monospaced: Bool = false) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(width: 58, alignment: .leading)

            Text(value)
                .font(monospaced ? .caption.monospaced() : .caption)
                .monospacedDigit()
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: - Checksum

    private func checksumSection(url: URL) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("校验和 (SHA-256)")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                if let sha256 {
                    Button(copiedHash ? String(localized: "已拷贝") : String(localized: "拷贝")) {
                        let pb = NSPasteboard.general
                        pb.clearContents()
                        pb.setString(sha256, forType: .string)
                        copiedHash = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                            copiedHash = false
                        }
                    }
                    .buttonStyle(.link)
                    .font(.caption)
                }
            }

            if let sha256 {
                Text(sha256)
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            } else if isCalculatingHash {
                HStack(spacing: isCompactWidth ? 4 : 6) {
                    ProgressView().controlSize(.mini)
                    Text("正在计算 SHA-256…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } else {
                Button("计算 SHA-256") {
                    calculateHash(for: url)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
    }

    // MARK: - Multi-selection

    private func multiSelectionView(entries: [FileEntry]) -> some View {
        let dirCount = entries.filter(\.isBrowsableDirectory).count
        let fileCount = entries.count - dirCount
        let totalFileBytes = entries.reduce(into: Int64(0)) { sum, entry in
            if !entry.isBrowsableDirectory, let size = entry.fileSize {
                sum += size
            }
        }

        return ScrollView {
            VStack(spacing: 14) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color.primary.opacity(0.04))
                    Image(systemName: "doc.on.doc.fill")
                        .font(.system(size: 38))
                        .foregroundStyle(.secondary)
                }
                .frame(height: 96)

                Text("已选择 \(entries.count) 个项目")
                    .font(.callout.weight(.semibold))
                    .monospacedDigit()

                VStack(alignment: .leading, spacing: 6) {
                    infoRow("文件数", value: String(localized: "\(fileCount) 个"))
                    infoRow("文件夹数", value: String(localized: "\(dirCount) 个"))
                    if totalFileBytes > 0 {
                        infoRow("文件总计", value: formatByteCount(totalFileBytes))
                    }
                }
                .padding(.top, 4)

                Divider()

                VStack(spacing: 8) {
                    if let first = entries.first {
                        Button("批量重新命名…") {
                            app.beginRenaming(first, in: app.browser)
                        }
                        .frame(maxWidth: .infinity)
                    }
                    Button("压缩为 ZIP") {
                        app.actions.compress(entries.map(\.url), in: app.browser)
                    }
                    .frame(maxWidth: .infinity)
                    Button("拷贝全部路径") {
                        app.actions.copyPaths(entries)
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
            .padding(contentPadding)
        }
    }

    // MARK: - Actions & Loading

    private func reloadSingleItem(url: URL) async {
        metadata = nil
        thumbnail = nil
        folderSummary = nil
        isCalculatingFolderSize = false
        sha256 = nil
        isCalculatingHash = false
        copiedHash = false

        let loaded = await FileInspectorService.loadMetadata(for: url)
        guard !Task.isCancelled else { return }
        metadata = loaded
        activeTags = loaded.tags

        if !(loaded.isDirectory && !loaded.isPackage) {
            let thumb = await ThumbnailProvider.thumbnail(for: url, size: 256)
            guard !Task.isCancelled else { return }
            thumbnail = thumb
        } else {
            isCalculatingFolderSize = true
            let summary = await FileInspectorService.calculateFolderSize(for: url)
            guard !Task.isCancelled else { return }
            folderSummary = summary
            isCalculatingFolderSize = false
        }
    }

    private func toggleTag(_ tagName: String) {
        var updated = activeTags
        if let idx = updated.firstIndex(of: tagName) {
            updated.remove(at: idx)
        } else {
            updated.append(tagName)
        }
        do {
            try FileInspectorService.writeTags(updated, for: targetURL)
            activeTags = updated
            app.browser.refreshDirectory(targetURL.deletingLastPathComponent())
        } catch {
            app.errorMessage = String(localized: "无法更新标签：\(error.localizedDescription)")
        }
    }

    private func calculateHash(for url: URL) {
        isCalculatingHash = true
        copiedHash = false
        Task {
            do {
                let hash = try await FileInspectorService.computeSHA256(for: url)
                guard !Task.isCancelled, targetURL.hasSameFileLocation(as: url) else { return }
                sha256 = hash
            } catch {
                if !(error is CancellationError) {
                    app.errorMessage = String(localized: "无法计算校验和：\(error.localizedDescription)")
                }
            }
            isCalculatingHash = false
        }
    }

    private func formattedInspectorDate(_ date: Date?) -> String {
        guard let date else { return "--" }
        return date.formatted(
            .dateTime.year().month(.twoDigits).day(.twoDigits).hour(.twoDigits(amPM: .omitted)).minute(.twoDigits)
        )
    }
}
