import AppKit
import Foundation
import PDFKit
import UniformTypeIdentifiers

/// 按文件类型选择渲染方式：图片、PDF、文本、Word、Excel 直接读取内容；
/// 其余类型回退到系统 Quick Look 生成器（QLPreviewView）。
enum PreviewLoader {

    private static let maxTextBytes = 2 * 1024 * 1024

    private static let richTextExtensions: Set<String> = [
        "doc", "docx", "rtf", "rtfd", "wordml"
    ]

    static func load(entry: FileEntry) async -> PreviewState {
        if entry.isBrowsableDirectory {
            let count = await Task.detached(priority: .userInitiated) {
                (try? FileManager.default.contentsOfDirectory(atPath: entry.url.path).count) ?? 0
            }.value
            return .folder(FolderPreviewInfo(itemCount: count))
        }

        let url = entry.url
        return await Task.detached(priority: .userInitiated) {
            loadFile(url)
        }.value
    }

    // MARK: - File loading

    private static func loadFile(_ url: URL) -> PreviewState {
        let ext = url.pathExtension.lowercased()
        let values = try? url.resourceValues(forKeys: [.contentTypeKey, .fileSizeKey])
        let type = values?.contentType ?? UTType(filenameExtension: ext)
        let fileSize = values?.fileSize ?? 0

        // PDF
        if ext == "pdf" || type?.conforms(to: .pdf) == true {
            if let document = PDFDocument(url: url) {
                return .pdf(document)
            }
        }

        // 图片
        if type?.conforms(to: .image) == true {
            if let image = NSImage(contentsOf: url) {
                return .image(image)
            }
        }

        // Word / RTF
        if richTextExtensions.contains(ext) {
            if let attributed = loadRichText(url: url) {
                return .richText(attributed)
            }
        }

        // Excel（xlsx / xlsm）
        if ext == "xlsx" || ext == "xlsm" {
            if let spreadsheet = XLSXLoader.load(url: url) {
                return .spreadsheet(spreadsheet)
            }
            return .quickLook(url)
        }

        // 文本类
        if isTextType(type: type, ext: ext) {
            if let text = loadText(url: url, ext: ext, fileSize: fileSize) {
                return .text(text)
            }
        }

        return .quickLook(url)
    }

    private static func isTextType(type: UTType?, ext: String) -> Bool {
        if type?.conforms(to: .text) == true {
            return true
        }
        let known: Set<String> = [
            "txt", "json", "md", "markdown", "csv", "tsv", "xml", "plist", "log",
            "yaml", "yml", "toml", "ini", "conf", "sh", "zsh", "bash",
            "swift", "py", "js", "ts", "jsx", "tsx", "css", "scss", "sql",
            "html", "htm", "rtf"
        ]
        return known.contains(ext)
    }

    // MARK: - Rich text

    private static func loadRichText(url: URL) -> NSAttributedString? {
        guard let attributed = try? NSAttributedString(
            url: url,
            options: [:],
            documentAttributes: nil
        ), attributed.length > 0 else {
            return nil
        }

        let mutable = NSMutableAttributedString(attributedString: attributed)
        let range = NSRange(location: 0, length: mutable.length)

        // 文档自带的黑色字/白色底在深色模式下会不可读，统一改为系统语义色。
        mutable.enumerateAttribute(.foregroundColor, in: range) { _, range, _ in
            mutable.addAttribute(.foregroundColor, value: NSColor.labelColor, range: range)
        }
        mutable.enumerateAttribute(.backgroundColor, in: range) { _, range, _ in
            mutable.removeAttribute(.backgroundColor, range: range)
        }
        return mutable
    }

    // MARK: - Plain text

    private static func loadText(url: URL, ext: String, fileSize: Int) -> TextPreviewContent? {
        let isTruncated = fileSize > maxTextBytes
        let data: Data
        if isTruncated {
            data = readPrefix(url: url, maxBytes: maxTextBytes) ?? Data()
        } else {
            data = (try? Data(contentsOf: url)) ?? Data()
        }

        if data.isEmpty {
            return TextPreviewContent(text: "（空文件）", isMonospaced: true, isTruncated: false)
        }

        if ext == "plist",
           let object = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
           let xml = try? PropertyListSerialization.data(fromPropertyList: object, format: .xml, options: 0),
           let string = String(data: xml, encoding: .utf8) {
            return TextPreviewContent(text: string, isMonospaced: true, isTruncated: isTruncated)
        }

        var string = decodeText(data)

        if ext == "json",
           let object = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]),
           let pretty = try? JSONSerialization.data(
               withJSONObject: object,
               options: [.prettyPrinted, .withoutEscapingSlashes]
           ),
           let prettyString = String(data: pretty, encoding: .utf8) {
            string = prettyString
        }

        return TextPreviewContent(text: string, isMonospaced: true, isTruncated: isTruncated)
    }

    private static func readPrefix(url: URL, maxBytes: Int) -> Data? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        return try? handle.read(upToCount: maxBytes)
    }

    private static func decodeText(_ data: Data) -> String {
        if data.starts(with: [0xEF, 0xBB, 0xBF]), let string = String(data: data.dropFirst(3), encoding: .utf8) {
            return string
        }
        if let string = String(data: data, encoding: .utf8) {
            return string
        }
        // 截断可能切断多字节字符，去掉末尾 1~3 字节再试。
        if data.count > 3 {
            for cut in 1...3 {
                if let string = String(data: data.dropLast(cut), encoding: .utf8) {
                    return string
                }
            }
        }
        if let string = String(data: data, encoding: .utf16) {
            return string
        }
        let gb18030 = String.Encoding(
            rawValue: CFStringConvertEncodingToNSStringEncoding(
                CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)
            )
        )
        if let string = String(data: data, encoding: gb18030) {
            return string
        }
        if let string = String(data: data, encoding: .isoLatin1) {
            return string
        }
        return String(decoding: data, as: UTF8.self)
    }
}
