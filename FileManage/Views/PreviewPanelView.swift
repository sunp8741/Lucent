import AppKit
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

        case .image(let image):
            ImagePreviewView(image: image)

        case .pdf(let document):
            PDFPreviewView(document: document)

        case .text(let text):
            VStack(spacing: 0) {
                if text.isTruncated {
                    Text("文件较大，仅显示前 2 MB 内容。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 18)
                        .padding(.vertical, 8)
                        .background(.quaternary.opacity(0.35))
                    Divider()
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

        case .folder(let info):
            FolderPreviewView(entry: entry, info: info)

        case .quickLook(let url):
            QuickLookPreviewView(url: url)

        case .failure(let message):
            FailurePreviewView(entry: entry, message: message)
        }
    }
}

// MARK: - Image

private struct ImagePreviewView: View {
    let image: NSImage

    var body: some View {
        Image(nsImage: image)
            .resizable()
            .interpolation(.high)
            .aspectRatio(contentMode: .fit)
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(nsColor: .underPageBackgroundColor))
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
        let storage = textView.textStorage
        let current = storage?.string
        if current != content.string {
            storage?.setAttributedString(content)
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
            Text("")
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
            Text("\(number)")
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
                    NSWorkspace.shared.activateFileViewerSelecting([entry.url])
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

    func makeNSView(context: Context) -> NSView {
        guard let view = QLPreviewView(frame: .zero, style: .normal) else {
            return NSView()
        }
        view.autostarts = true
        view.shouldCloseWithWindow = true
        view.previewItem = url as NSURL
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        guard let view = nsView as? QLPreviewView else { return }
        view.previewItem = url as NSURL
        view.refreshPreviewItem()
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

            Text(message.isEmpty ? "该格式暂不支持预览。" : message)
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
