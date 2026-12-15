import AppKit
import Foundation
import PDFKit

struct ImagePreviewContent {
    let image: NSImage
    let pixelWidth: Int?
    let pixelHeight: Int?
}

struct TextPreviewContent {
    let text: String
    let isMonospaced: Bool
    let isTruncated: Bool
}

struct CodePreviewContent {
    let rawText: String
    let highlighted: NSAttributedString
    let languageName: String
    let isTruncated: Bool
}

struct MarkdownPreviewContent {
    let rawText: String
    let rendered: NSAttributedString
    let isTruncated: Bool
}

struct MediaPreviewContent {
    let url: URL
    let isVideo: Bool
}

struct SpreadsheetSheet: Identifiable {
    let id: String
    let name: String
    let rows: [[String]]
}

struct SpreadsheetPreview {
    let sheets: [SpreadsheetSheet]
    let isTruncated: Bool
}

struct FolderPreviewInfo {
    let itemCount: Int
}

enum PreviewState {
    case loading
    case image(ImagePreviewContent)
    case pdf(PDFDocument)
    case markdown(MarkdownPreviewContent)
    case code(CodePreviewContent)
    case text(TextPreviewContent)
    case richText(NSAttributedString)
    case spreadsheet(SpreadsheetPreview)
    case media(MediaPreviewContent)
    case archive(ArchiveContents)
    case folder(FolderPreviewInfo)
    case quickLook(URL)
    case failure(String)
}
