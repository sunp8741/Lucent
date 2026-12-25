import AppKit
import AVKit
import PDFKit
import QuickLookUI
import SwiftUI

@MainActor
@Observable
final class PreviewModel {
    var state: PreviewState = .loading

    @ObservationIgnored private var loadToken = 0

    func load(entry: FileEntry) async {
        loadToken += 1
        let token = loadToken
        state = .loading

        let result = await PreviewLoader.load(entry: entry)
        guard token == loadToken else { return }
        state = result
    }
}

struct PreviewPanelView: View {
    let entry: FileEntry
    @State private var model = PreviewModel()

    var body: some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(nsColor: .textBackgroundColor))
            .task(id: entry.url) {
                await model.load(entry: entry)
            }
    }

    @ViewBuilder
    private var content: some View {
        switch model.state {
        case .loading:
            VStack(spacing: 12) {
                ProgressView()
                    .controlSize(.large)
                Text("正在加载预览…")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

        case .image(let imageContent):
            ImagePreviewView(content: imageContent)

        case .pdf(let document):
            PDFPreviewView(document: document)

        case .markdown(let markdown):
            MarkdownPreviewView(markdown: markdown)

        case .code(let code):
            CodePreviewView(code: code)

        case .text(let text):
            VStack(spacing: 0) {
                if text.isTruncated {
                    truncationBanner
                }
                AttributedTextView(
                    content: NSAttributedString(
                        string: text.text,
                        attributes: [
                            .font: NSFont.monospacedSystemFont(ofSize: 13, weight: .regular),
                            .foregroundColor: NSColor.labelColor
                        ]
                    )
                )
            }

        case .richText(let attributed):
            AttributedTextView(content: attributed)

        case .spreadsheet(let spreadsheet):
            SpreadsheetPreviewView(spreadsheet: spreadsheet)

        case .media(let media):
            MediaPreviewView(media: media)

        case .archive(let contents):
            ArchiveBrowserView(
                contents: contents,
                onPreviewExtractedFile: { url in
                    let extractedEntry = FileEntry(
                        url: url,
                        name: url.lastPathComponent,
                        isDirectory: false,
                        isPackage: false,
                        isHidden: false
                    )
                    PreviewManager.shared.show(entry: extractedEntry)
                }
            )

        case .folder(let info):
            FolderPreviewView(entry: entry, info: info)

        case .quickLook(let url):
            QuickLookPreviewView(url: url)

        case .failure(let message):
            FailurePreviewView(entry: entry, message: message)
        }
    }

    private var truncationBanner: some View {
        VStack(spacing: 0) {
            Text("文件较大，仅显示前 2 MB 内容。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 18)
                .padding(.vertical, 7)
                .background(.quaternary.opacity(0.35))
            Divider()
        }
    }
}

// MARK: - Image (zoom, fit, 100%, rotate, pixel dimensions)

private struct ImagePreviewView: View {
    let content: ImagePreviewContent

    @State private var zoomScale: CGFloat = 1.0
    @State private var isActualSize = false
    @State private var rotationDegrees: Double = 0

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                if let w = content.pixelWidth, let h = content.pixelHeight {
                    Text(verbatim: "\(w) × \(h)")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Text(verbatim: "·")
                    .foregroundStyle(.tertiary)
                Text(isActualSize
                    ? String(localized: "原始大小 (\(Int(zoomScale * 100))%)")
                    : String(localized: "适应窗口 (\(Int(zoomScale * 100))%)"))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)

                Spacer()

                HStack(spacing: 4) {
                    controlButton("minus.magnifyingglass", help: "缩小") {
                        zoomScale = max(0.25, zoomScale / 1.25)
                    }
                    controlButton("plus.magnifyingglass", help: "放大") {
                        zoomScale = min(6.0, zoomScale * 1.25)
                    }
                    Button(isActualSize ? String(localized: "适应") : "100%") {
                        isActualSize.toggle()
                        zoomScale = 1.0
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)

                    Divider().frame(height: 12).padding(.horizontal, 2)

                    controlButton("rotate.left", help: "逆时针旋转 90°") {
                        withAnimation(.snappy(duration: 0.18)) { rotationDegrees -= 90 }
                    }
                    controlButton("rotate.right", help: "顺时针旋转 90°") {
                        withAnimation(.snappy(duration: 0.18)) { rotationDegrees += 90 }
                    }
                }
            }
            .padding(.horizontal, 14)
            .frame(height: 34)
            .background(.bar)

            Divider()

            GeometryReader { geo in
                ScrollView([.horizontal, .vertical]) {
                    Group {
                        if isActualSize {
                            let targetWidth = CGFloat(content.pixelWidth ?? Int(content.image.size.width)) * zoomScale
                            let targetHeight = CGFloat(content.pixelHeight ?? Int(content.image.size.height)) * zoomScale
                            Image(nsImage: content.image)
                                .resizable()
                                .interpolation(.high)
                                .frame(width: max(1, targetWidth), height: max(1, targetHeight))
                        } else {
                            Image(nsImage: content.image)
                                .resizable()
                                .interpolation(.high)
                                .aspectRatio(contentMode: .fit)
                                .frame(
                                    width: max(1, (geo.size.width - 36) * zoomScale),
                                    height: max(1, (geo.size.height - 36) * zoomScale)
                                )
                        }
                    }
                    .rotationEffect(.degrees(rotationDegrees))
                    .frame(
                        minWidth: geo.size.width,
                        minHeight: geo.size.height
                    )
                }
                .background(Color(nsColor: .underPageBackgroundColor))
                .gesture(
                    MagnificationGesture()
                        .onChanged { value in
                            zoomScale = min(6.0, max(0.25, value))
                        }
                )
            }
        }
    }

    private func controlButton(_ symbol: String, help: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12))
                .frame(width: 24, height: 22)
        }
        .buttonStyle(.plain)
        .help(help)
    }
}

// MARK: - Markdown (Rendered / Source toggle)

private struct MarkdownPreviewView: View {
    let markdown: MarkdownPreviewContent
    @State private var showSource = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text(verbatim: "Markdown")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                if markdown.isTruncated {
                    Text("· 仅显示前 2 MB")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
                Spacer()
                Picker("模式", selection: $showSource) {
                    Text("渲染").tag(false)
                    Text("源码").tag(true)
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .controlSize(.small)
                .frame(width: 110)
            }
            .padding(.horizontal, 14)
            .frame(height: 34)
            .background(.bar)

            Divider()

            if showSource {
                AttributedTextView(
                    content: NSAttributedString(
                        string: markdown.rawText,
                        attributes: [
                            .font: NSFont.monospacedSystemFont(ofSize: 13, weight: .regular),
                            .foregroundColor: NSColor.labelColor
                        ]
                    )
                )
            } else {
                AttributedTextView(content: markdown.rendered)
            }
        }
    }
}

// MARK: - Code (Syntax Highlighted)

private struct CodePreviewView: View {
    let code: CodePreviewContent

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text(code.languageName)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                if code.isTruncated {
                    Text("· 文件较大，仅显示前 2 MB")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
                Spacer()
                Text("\(code.rawText.components(separatedBy: .newlines).count) 行")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 14)
            .frame(height: 32)
            .background(.bar)

            Divider()

            AttributedTextView(content: code.highlighted)
        }
    }
}

// MARK: - Media (AVPlayerView)

private struct MediaPreviewView: NSViewRepresentable {
    let media: MediaPreviewContent

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .inline
        view.showsFullScreenToggleButton = media.isVideo
        let player = AVPlayer(url: media.url)
        context.coordinator.player = player
        context.coordinator.currentURL = media.url
        view.player = player
        player.play()
        return view
    }

    func updateNSView(_ view: AVPlayerView, context: Context) {
        if context.coordinator.currentURL != media.url {
            context.coordinator.player?.pause()
            let player = AVPlayer(url: media.url)
            context.coordinator.player = player
            context.coordinator.currentURL = media.url
            view.player = player
            view.showsFullScreenToggleButton = media.isVideo
            player.play()
        }
    }

    static func dismantleNSView(_ nsView: AVPlayerView, coordinator: Coordinator) {
        coordinator.player?.pause()
        nsView.player = nil
        coordinator.player = nil
    }

    final class Coordinator {
        var player: AVPlayer?
        var currentURL: URL?
    }
}

// MARK: - PDF

private struct PDFPreviewView: NSViewRepresentable {
    let document: PDFDocument

    func makeNSView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.displayMode = .singlePageContinuous
        view.displayDirection = .vertical
        view.pageShadowsEnabled = true
        view.backgroundColor = .textBackgroundColor
        view.document = document
        return view
    }

    func updateNSView(_ view: PDFView, context: Context) {
        if view.document !== document {
            view.document = document
        }
    }
}

// MARK: - Text / attributed text

private struct AttributedTextView: NSViewRepresentable {
    let content: NSAttributedString

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder

        let textView = NSTextView()
        textView.isEditable = false
        textView.isSelectable = true
        textView.isRichText = true
        textView.drawsBackground = false
        textView.usesFindBar = true
        textView.isIncrementalSearchingEnabled = true
        textView.textContainerInset = NSSize(width: 22, height: 18)
        textView.textContainer?.lineFragmentPadding = 0
        textView.textContainer?.widthTracksTextView = true
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.minSize = NSSize(width: 0, height: 0)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)

        scrollView.documentView = textView
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        guard let textView = scrollView.documentView as? NSTextView else { return }
        if textView.attributedString() != content {
            textView.textStorage?.setAttributedString(content)
            textView.scrollRangeToVisible(NSRange(location: 0, length: 0))
        }
    }
}

// MARK: - Spreadsheet

private struct SpreadsheetPreviewView: View {
    let spreadsheet: SpreadsheetPreview

    @State private var selectedSheetID: String

    init(spreadsheet: SpreadsheetPreview) {
        self.spreadsheet = spreadsheet
        _selectedSheetID = State(initialValue: spreadsheet.sheets.first?.id ?? "")
    }

    private var sheet: SpreadsheetSheet? {
        spreadsheet.sheets.first(where: { $0.id == selectedSheetID }) ?? spreadsheet.sheets.first
    }

    private var columnCount: Int {
        let widest = sheet?.rows.map(\.count).max() ?? 1
        return max(1, min(widest, 100))
    }

    private var columnWidths: [CGFloat] {
        guard let sheet else { return [] }
        var widths = [CGFloat](repeating: 88, count: columnCount)
        for row in sheet.rows.prefix(400) {
            for (column, value) in row.enumerated() where column < columnCount && !value.isEmpty {
                widths[column] = max(widths[column], min(320, textWidth(value) + 26))
            }
        }
        return widths
    }

    private func textWidth(_ value: String) -> CGFloat {
        var width: CGFloat = 0
        for scalar in value.unicodeScalars {
            width += scalar.value > 0x2E80 ? 12 : 7
        }
        return width
    }

    var body: some View {
        let widths = columnWidths

        return VStack(spacing: 0) {
            HStack(spacing: 10) {
                if spreadsheet.sheets.count > 1 {
                    Picker("工作表", selection: $selectedSheetID) {
                        ForEach(spreadsheet.sheets) { sheet in
                            Text(sheet.name).tag(sheet.id)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .fixedSize()
                } else if let sheet {
                    Text(sheet.name)
                        .font(.callout.weight(.medium))
                }

                Spacer()

                if spreadsheet.isTruncated {
                    Text("内容较大，仅显示部分行列")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 14)
            .frame(height: 38)
            .background(.quaternary.opacity(0.25))

            Divider()

            ScrollView([.horizontal, .vertical]) {
                if let sheet {
                    LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                        Section {
                            ForEach(Array(sheet.rows.enumerated()), id: \.offset) { index, row in
                                rowView(number: index + 1, cells: row, widths: widths)
                            }
                        } header: {
                            columnHeaderView(widths: widths)
                        }
                    }
                } else {
                    Text("工作表为空")
                        .foregroundStyle(.secondary)
                        .padding(40)
                }
            }
            .background(Color(nsColor: .textBackgroundColor))
        }
    }

    private func columnHeaderView(widths: [CGFloat]) -> some View {
        HStack(spacing: 0) {
            Text(verbatim: "")
                .frame(width: 46, height: 24)
                .background(.quaternary.opacity(0.45))
                .overlay(cellBorder)

            ForEach(0..<columnCount, id: \.self) { column in
                Text(Self.columnName(column))
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: widths[column], height: 24)
                    .overlay(cellBorder)
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private func rowView(number: Int, cells: [String], widths: [CGFloat]) -> some View {
        HStack(spacing: 0) {
            Text(verbatim: "\(number)")
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(.secondary)
                .frame(width: 46, height: 24)
                .background(.quaternary.opacity(0.35))
                .overlay(cellBorder)

            ForEach(0..<columnCount, id: \.self) { column in
                let value = column < cells.count ? cells[column] : ""
                Text(value)
                    .font(.system(size: 12))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(
                        width: widths[column],
                        height: 24,
                        alignment: isNumber(value) ? .trailing : .leading
                    )
                    .padding(.horizontal, 5)
                    .overlay(cellBorder)
                    .help(value)
            }
        }
        .textSelection(.enabled)
    }

    private var cellBorder: some View {
        Rectangle()
            .stroke(Color(nsColor: .separatorColor), lineWidth: 0.5)
    }

    private func isNumber(_ value: String) -> Bool {
        !value.isEmpty && Double(value) != nil
    }

    private static func columnName(_ index: Int) -> String {
        var value = index + 1
        var result = ""
        while value > 0 {
            let remainder = (value - 1) % 26
            result = String(UnicodeScalar(65 + remainder)!) + result
            value = (value - 1) / 26
        }
        return result
    }
}

// MARK: - Folder

private struct FolderPreviewView: View {
    let entry: FileEntry
    let info: FolderPreviewInfo

    var body: some View {
        VStack(spacing: 14) {
            Image(nsImage: IconProvider.icon(for: entry.url))
                .resizable()
                .interpolation(.high)
                .frame(width: 96, height: 96)

            Text(entry.name)
                .font(.title2.weight(.semibold))
                .lineLimit(1)
                .truncationMode(.middle)

            Text("\(info.itemCount) 个项目")
                .font(.callout)
                .foregroundStyle(.secondary)

            Text(entry.url.path)
                .font(.caption)
                .foregroundStyle(.tertiary)
                .lineLimit(1)
                .truncationMode(.middle)
                .padding(.horizontal, 30)

            HStack(spacing: 10) {
                Button("打开") {
                    NSWorkspace.shared.open(entry.url)
                }
                .buttonStyle(.borderedProminent)

                Button("在访达中显示") {
                    FinderReveal.reveal(entry.url)
                }
                .buttonStyle(.bordered)
            }
            .padding(.top, 4)
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .underPageBackgroundColor))
    }
}

// MARK: - Quick Look fallback

private struct QuickLookPreviewView: NSViewRepresentable {
    let url: URL

    final class Coordinator {
        var currentURL: URL?
        var isClosed = false
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> NSView {
        guard let view = QLPreviewView(frame: .zero, style: .normal) else {
            return NSView()
        }
        view.autostarts = true
        view.shouldCloseWithWindow = false
        view.previewItem = url as NSURL
        context.coordinator.currentURL = url
        context.coordinator.isClosed = false
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        guard !context.coordinator.isClosed,
              let view = nsView as? QLPreviewView else { return }
        guard context.coordinator.currentURL != url else { return }
        context.coordinator.currentURL = url
        view.previewItem = url as NSURL
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.isClosed = true
        coordinator.currentURL = nil
        guard let view = nsView as? QLPreviewView else { return }
        view.previewItem = nil
        view.close()
    }
}

// MARK: - Failure

private struct FailurePreviewView: View {
    let entry: FileEntry
    let message: String

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle")
                .font(.system(size: 40))
                .foregroundStyle(.secondary)

            Text("无法预览此文件")
                .font(.headline)

            Text(message.isEmpty ? String(localized: "该格式暂不支持预览。") : message)
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 420)

            Button("用默认应用打开") {
                NSWorkspace.shared.open(entry.url)
            }
            .buttonStyle(.borderedProminent)
            .padding(.top, 4)
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .underPageBackgroundColor))
    }
}
