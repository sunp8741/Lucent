import AppKit
import SwiftUI

/// 交互式压缩包无感浏览视图：
/// 可在空格预览面板内直接使用，也可通过右键「浏览压缩包内容…」作为独立弹窗打开。
/// 支持逐级进入子文件夹、包内搜索、单文件预览与单文件/整包安全提取。
struct ArchiveBrowserView: View {
    let contents: ArchiveContents
    var onExtractAll: (() -> Void)? = nil
    var onPreviewExtractedFile: ((URL) -> Void)? = nil
    var onClose: (() -> Void)? = nil

    @State private var currentPath = ""
    @State private var searchText = ""
    @State private var selection: Set<String> = []
    @State private var statusBanner: String?
    @State private var isExtracting = false

    private var displayedEntries: [ArchiveEntry] {
        if searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return contents.children(in: currentPath)
        }
        return contents.search(searchText)
    }

    private var breadcrumbs: [(title: String, path: String)] {
        var result: [(String, String)] = [(contents.archiveURL.lastPathComponent, "")]
        guard !currentPath.isEmpty else { return result }
        var acc = ""
        for part in currentPath.split(separator: "/") {
            acc = acc.isEmpty ? String(part) : acc + "/" + String(part)
            result.append((String(part), acc))
        }
        return result
    }

    var body: some View {
        VStack(spacing: 0) {
            topBar
            Divider()
            breadcrumbBar
            Divider()
            entryList
            Divider()
            footerBar
        }
        .background(Color(nsColor: .controlBackgroundColor))
    }

    // MARK: - Top bar

    private var topBar: some View {
        HStack(spacing: 10) {
            Image(systemName: "doc.zipper")
                .foregroundStyle(.secondary)

            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                TextField("在压缩包内筛选文件…", text: $searchText)
                    .textFieldStyle(.plain)
                    .font(.callout)
                if !searchText.isEmpty {
                    Button {
                        searchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 6, style: .continuous))

            if let selectedFile = selectedSingleFile {
                Button("提取选中文件…") {
                    extractToChosenFolder(selectedFile)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(isExtracting)
            }

            if let onExtractAll {
                Button("全部解压") {
                    onExtractAll()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }

            if let onClose {
                Button("关闭") {
                    onClose()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 40)
        .background(.bar)
    }

    // MARK: - Breadcrumbs

    private var breadcrumbBar: some View {
        HStack(spacing: 4) {
            if !currentPath.isEmpty && searchText.isEmpty {
                Button {
                    navigateUp()
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 10, weight: .semibold))
                        .frame(width: 20, height: 20)
                }
                .buttonStyle(.plain)
                .help("返回上一级")
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 3) {
                    ForEach(Array(breadcrumbs.enumerated()), id: \.offset) { index, crumb in
                        let isLast = index == breadcrumbs.count - 1
                        Button {
                            searchText = ""
                            currentPath = crumb.path
                            selection.removeAll()
                        } label: {
                            Text(crumb.title)
                                .font(.caption.weight(isLast ? .semibold : .regular))
                                .foregroundStyle(isLast ? .primary : .secondary)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 2)
                                .background(isLast ? Color.primary.opacity(0.06) : Color.clear, in: RoundedRectangle(cornerRadius: 4))
                        }
                        .buttonStyle(.plain)

                        if !isLast {
                            Image(systemName: "chevron.right")
                                .font(.system(size: 8, weight: .semibold))
                                .foregroundStyle(.tertiary)
                        }
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .frame(height: 26)
        .background(Color(nsColor: .windowBackgroundColor).opacity(0.5))
    }

    // MARK: - List

    @ViewBuilder
    private var entryList: some View {
        if displayedEntries.isEmpty {
            VStack(spacing: 8) {
                Image(systemName: "doc.text.magnifyingglass")
                    .font(.system(size: 26))
                    .foregroundStyle(.tertiary)
                Text(searchText.isEmpty ? String(localized: "当前目录为空") : String(localized: "没有匹配的文件"))
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            List(selection: $selection) {
                ForEach(displayedEntries) { item in
                    HStack(spacing: 8) {
                        Image(systemName: item.isDirectory ? "folder.fill" : iconSymbol(for: item.name))
                            .foregroundStyle(item.isDirectory ? Color.accentColor : Color.secondary)
                            .frame(width: 16)

                        VStack(alignment: .leading, spacing: 1) {
                            Text(item.name)
                                .font(.system(size: 13))
                                .lineLimit(1)
                                .truncationMode(.middle)
                            if !searchText.isEmpty && !item.parentPath.isEmpty {
                                Text(item.parentPath)
                                    .font(.caption2)
                                    .foregroundStyle(.tertiary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                        }

                        Spacer(minLength: 8)

                        if !item.isDirectory {
                            Text(formatByteCount(item.uncompressedSize))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        } else {
                            Image(systemName: "chevron.right")
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundStyle(.tertiary)
                        }
                    }
                    .padding(.vertical, 2)
                    .contentShape(Rectangle())
                    .tag(item.path)
                    .simultaneousGesture(
                        TapGesture(count: 2).onEnded {
                            activate(item)
                        }
                    )
                    .contextMenu {
                        if item.isDirectory {
                            Button("打开文件夹") { activate(item) }
                        } else {
                            Button("快速预览") { previewEntry(item) }
                            Button("提取到当前压缩包所在目录") {
                                extractToSameDirectory(item)
                            }
                            Button("提取到其他位置…") {
                                extractToChosenFolder(item)
                            }
                        }
                    }
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
        }
    }

    // MARK: - Footer

    private var footerBar: some View {
        HStack(spacing: 8) {
            Text("共 \(contents.totalFiles) 个文件 · 解压后约 \(formatByteCount(contents.totalUncompressedBytes))")
                .font(.caption)
                .foregroundStyle(.secondary)
                .monospacedDigit()

            Spacer()

            if isExtracting {
                ProgressView().controlSize(.mini)
            }
            if let statusBanner {
                Text(statusBanner)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 26)
        .background(.bar)
    }

    // MARK: - Actions

    private var selectedSingleFile: ArchiveEntry? {
        guard selection.count == 1,
              let path = selection.first,
              let entry = displayedEntries.first(where: { $0.path == path }),
              !entry.isDirectory
        else { return nil }
        return entry
    }

    private func navigateUp() {
        guard !currentPath.isEmpty else { return }
        if let slash = currentPath.lastIndex(of: "/") {
            currentPath = String(currentPath[..<slash])
        } else {
            currentPath = ""
        }
        selection.removeAll()
    }

    private func activate(_ item: ArchiveEntry) {
        if item.isDirectory {
            searchText = ""
            currentPath = item.path
            selection.removeAll()
        } else {
            previewEntry(item)
        }
    }

    private func previewEntry(_ item: ArchiveEntry) {
        isExtracting = true
        statusBanner = String(localized: "正在准备预览“\(item.name)”…")
        Task {
            do {
                let extracted = try await ArchiveBrowserService.extractToPreviewCache(
                    from: contents.archiveURL,
                    entryPath: item.path
                )
                isExtracting = false
                statusBanner = nil
                if let onPreviewExtractedFile {
                    onPreviewExtractedFile(extracted)
                } else {
                    NSWorkspace.shared.open(extracted)
                }
            } catch {
                isExtracting = false
                statusBanner = String(localized: "无法预览：\(error.localizedDescription)")
            }
        }
    }

    private func extractToSameDirectory(_ item: ArchiveEntry) {
        let dir = contents.archiveURL.deletingLastPathComponent()
        extract(item, into: dir)
    }

    private func extractToChosenFolder(_ item: ArchiveEntry) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.prompt = String(localized: "提取到此处")
        guard panel.runModal() == .OK, let dir = panel.url else { return }
        extract(item, into: dir)
    }

    private func extract(_ item: ArchiveEntry, into directory: URL) {
        isExtracting = true
        statusBanner = String(localized: "正在提取“\(item.name)”…")
        Task {
            do {
                let output = try await ArchiveBrowserService.extractSingleFile(
                    from: contents.archiveURL,
                    entryPath: item.path,
                    into: directory
                )
                isExtracting = false
                statusBanner = String(localized: "已提取至 \(output.lastPathComponent)")
            } catch {
                isExtracting = false
                statusBanner = String(localized: "提取失败：\(error.localizedDescription)")
            }
        }
    }

    private func iconSymbol(for fileName: String) -> String {
        let ext = (fileName as NSString).pathExtension.lowercased()
        switch ext {
        case "png", "jpg", "jpeg", "gif", "webp", "heic", "svg": return "photo"
        case "pdf": return "doc.richtext"
        case "swift", "py", "js", "ts", "go", "rs", "json", "html", "css", "sh": return "chevron.left.forwardslash.chevron.right"
        case "mp4", "mov", "m4v": return "film"
        case "mp3", "m4a", "wav", "flac": return "music.note"
        case "zip", "tar", "gz", "tgz", "xz": return "doc.zipper"
        default: return "doc"
        }
    }
}

/// 右键「浏览压缩包内容…」弹出的独立 Sheet 容器。
struct ArchiveBrowserSheet: View {
    let archiveURL: URL
    let onExtractAll: () -> Void
    let onPreviewFile: (URL) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var contents: ArchiveContents?
    @State private var errorMessage: String?

    var body: some View {
        Group {
            if let contents {
                ArchiveBrowserView(
                    contents: contents,
                    onExtractAll: {
                        onExtractAll()
                        dismiss()
                    },
                    onPreviewExtractedFile: onPreviewFile,
                    onClose: { dismiss() }
                )
            } else if let errorMessage {
                VStack(spacing: 12) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.title)
                        .foregroundStyle(.secondary)
                    Text("无法读取压缩包")
                        .font(.headline)
                    Text(errorMessage)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Button("关闭") { dismiss() }
                }
                .padding(24)
            } else {
                VStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text("正在读取压缩包目录…")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .frame(width: 660, height: 480)
        .task(id: archiveURL) {
            do {
                contents = try await ArchiveBrowserService.listContents(of: archiveURL)
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}
