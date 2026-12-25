import AppKit
import Foundation
import ImageIO
import PDFKit
import UniformTypeIdentifiers

/// 按文件类型选择最优原生渲染方式：
/// 图片（含像素信息）、PDF、Markdown 富文本/源码、代码语法高亮、音视频原生播放、
/// 压缩包交互式直览、Word、Excel、纯文本；其余回退到系统 Quick Look（QLPreviewView）。
enum PreviewLoader {

    private static let maxTextBytes = 2 * 1024 * 1024

    private static let richTextExtensions: Set<String> = [
        "doc", "docx", "rtf", "rtfd", "wordml"
    ]

    private static let markdownExtensions: Set<String> = [
        "md", "markdown", "mdown", "mkd"
    ]

    private static let videoExtensions: Set<String> = [
        "mp4", "mov", "m4v", "webm"
    ]

    private static let audioExtensions: Set<String> = [
        "mp3", "m4a", "wav", "aac", "flac", "aiff", "caf"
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

        // 压缩包直接进入交互式目录浏览
        if ArchiveExtractor.canExtract(url) {
            if let contents = try? ArchiveBrowserService.listContentsSync(of: url) {
                return .archive(contents)
            }
        }

        // PDF
        if ext == "pdf" || type?.conforms(to: .pdf) == true {
            if let document = PDFDocument(url: url) {
                return .pdf(document)
            }
        }

        // 图片（附带原始像素尺寸）
        if type?.conforms(to: .image) == true {
            if let image = NSImage(contentsOf: url) {
                let dims = readPixelDimensions(url: url)
                return .image(ImagePreviewContent(
                    image: image,
                    pixelWidth: dims?.width,
                    pixelHeight: dims?.height
                ))
            }
        }

        // 音视频原生播放
        if videoExtensions.contains(ext) || type?.conforms(to: .mpeg4Movie) == true || type?.conforms(to: .quickTimeMovie) == true {
            return .media(MediaPreviewContent(url: url, isVideo: true))
        }
        if audioExtensions.contains(ext) || type?.conforms(to: .audio) == true {
            return .media(MediaPreviewContent(url: url, isVideo: false))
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

        // Markdown 渲染 + 源码双视图
        if markdownExtensions.contains(ext) {
            if let text = loadText(url: url, ext: ext, fileSize: fileSize) {
                let rendered = CodeSyntaxHighlighter.renderMarkdown(text.text)
                return .markdown(MarkdownPreviewContent(
                    rawText: text.text,
                    rendered: rendered,
                    isTruncated: text.isTruncated
                ))
            }
        }

        // 代码与结构化文本（语法高亮）
        let detectedLang = CodeSyntaxHighlighter.Language.detect(fileExtension: ext)
        if detectedLang != .plain {
            if let text = loadText(url: url, ext: ext, fileSize: fileSize) {
                let highlighted = CodeSyntaxHighlighter.highlight(text.text, language: detectedLang)
                return .code(CodePreviewContent(
                    rawText: text.text,
                    highlighted: highlighted,
                    languageName: detectedLang.displayName,
                    isTruncated: text.isTruncated
                ))
            }
        }

        // 纯文本类
        if isTextType(type: type, ext: ext) {
            if let text = loadText(url: url, ext: ext, fileSize: fileSize) {
                return .text(text)
            }
        }

        return .quickLook(url)
    }

    private static func readPixelDimensions(url: URL) -> (width: Int, height: Int)? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
              let h = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue,
              w > 0, h > 0
        else { return nil }
        return (w, h)
    }

    private static func isTextType(type: UTType?, ext: String) -> Bool {
        if type?.conforms(to: .text) == true {
            return true
        }
        let known: Set<String> = [
            "txt", "json", "md", "markdown", "csv", "tsv", "xml", "plist", "log",
            "yaml", "yml", "toml", "ini", "conf", "sh", "zsh", "bash", "env",
            "swift", "py", "js", "ts", "jsx", "tsx", "css", "scss", "sql",
            "html", "htm", "rtf", "gitignore", "dockerfile"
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
            return TextPreviewContent(text: String(localized: "（空文件）"), isMonospaced: true, isTruncated: false)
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
