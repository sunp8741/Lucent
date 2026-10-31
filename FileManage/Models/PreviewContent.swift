import AppKit
import Foundation
import PDFKit

struct TextPreviewContent {
    let text: String
    let isMonospaced: Bool
    let isTruncated: Bool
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
    case image(NSImage)
    case pdf(PDFDocument)
    case text(TextPreviewContent)
    case richText(NSAttributedString)
    case spreadsheet(SpreadsheetPreview)
    case folder(FolderPreviewInfo)
    case quickLook(URL)
    case failure(String)
}
