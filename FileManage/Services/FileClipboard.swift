import AppKit
import Foundation

/// 系统剪贴板中的文件读写及剪切状态机。
/// 以 NSURL 对象写入，与访达及其他应用双向互通；剪切态记录写入时的 changeCount，
/// 一旦系统剪贴板被外部改动则自动失效。
@MainActor
enum FileClipboard {

    private(set) static var cutURLs: [URL] = []
    private(set) static var cutChangeCount: Int?
    private static var cutPasteboardName: NSPasteboard.Name?

    static func write(_ urls: [URL], pasteboard: NSPasteboard = .general) {
        guard !urls.isEmpty else { return }
        let standardized = urls.map(\.standardizedFileURL)
        pasteboard.clearContents()
        pasteboard.writeObjects(standardized.map { $0 as NSURL })
        clearCutState()
    }

    static func writeCut(_ urls: [URL], pasteboard: NSPasteboard = .general) {
        guard !urls.isEmpty else { return }
        let standardized = urls.map(\.standardizedFileURL)
        pasteboard.clearContents()
        pasteboard.writeObjects(standardized.map { $0 as NSURL })
        cutURLs = standardized
        cutChangeCount = pasteboard.changeCount
        cutPasteboardName = pasteboard.name
    }

    /// 校验剪切态是否仍与写入时的剪贴板版本一致；若被外部改动则自动清除。
    static func validateCutState(pasteboard: NSPasteboard = .general) {
        guard let recorded = cutChangeCount else {
            if !cutURLs.isEmpty { cutURLs = [] }
            return
        }
        guard cutPasteboardName == nil || cutPasteboardName == pasteboard.name else {
            return
        }
        if pasteboard.changeCount != recorded {
            clearCutState()
        }
    }

    static func activeCutURLs(pasteboard: NSPasteboard = .general) -> [URL] {
        validateCutState(pasteboard: pasteboard)
        return cutURLs
    }

    static func isCut(_ url: URL, pasteboard: NSPasteboard = .general) -> Bool {
        validateCutState(pasteboard: pasteboard)
        return cutURLs.contains { $0.hasSameFileLocation(as: url) }
    }

    static func clearCutState() {
        cutURLs = []
        cutChangeCount = nil
        cutPasteboardName = nil
    }

    static func readFileURLs(pasteboard: NSPasteboard = .general) -> [URL] {
        let options: [NSPasteboard.ReadingOptionKey: Any] = [
            .urlReadingFileURLsOnly: true
        ]
        let objects = pasteboard.readObjects(
            forClasses: [NSURL.self],
            options: options
        ) ?? []
        return objects.compactMap { ($0 as? URL)?.standardizedFileURL }
    }

    static func hasFileURLs(in pasteboard: NSPasteboard = .general) -> Bool {
        !readFileURLs(pasteboard: pasteboard).isEmpty
    }

    static var hasFileURLs: Bool {
        hasFileURLs(in: .general)
    }

    /// 剪贴板无文件 URL 且存在位图图片或非空纯文本时返回 true（只读探测，不修改剪贴板）。
    static func hasPasteableContent(in pasteboard: NSPasteboard = .general) -> Bool {
        guard !hasFileURLs(in: pasteboard) else { return false }
        if pasteboard.availableType(from: ClipboardFileContent.rasterImageTypes) != nil {
            return true
        }
        if let text = pasteboard.string(forType: .string),
           text.contains(where: { !$0.isWhitespace }) {
            return true
        }
        return false
    }

    /// 在主线程同步抓取剪贴板原始位图与文本快照，供后台线程安全解码与落盘（只读，不修改剪贴板）。
    static func readPasteableSnapshot(from pasteboard: NSPasteboard = .general) -> ClipboardPasteSnapshot? {
        guard !hasFileURLs(in: pasteboard) else { return nil }

        var imageCandidates: [ClipboardPasteSnapshot.ImageCandidate] = []
        for type in ClipboardFileContent.rasterImageTypes {
            if let data = pasteboard.data(forType: type) {
                imageCandidates.append(.init(data: data, isPNG: type == .png))
                // 命中带有效 PNG 魔数的数据即短路，避免触发来源应用惰性合成未压缩 .tiff。
                if type == .png, ClipboardFileContent.hasPNGSignature(data) {
                    break
                }
            }
        }

        let text: String?
        if let rawText = pasteboard.string(forType: .string),
           rawText.contains(where: { !$0.isWhitespace }) {
            text = rawText
        } else {
            text = nil
        }

        guard !imageCandidates.isEmpty || text != nil else { return nil }
        return ClipboardPasteSnapshot(imageCandidates: imageCandidates, text: text)
    }

    /// 按「位图图片 > 非空纯文本」优先级读取剪贴板可落盘内容；存在文件 URL 时一律返回 nil。
    static func readPasteableContent(from pasteboard: NSPasteboard = .general) -> ClipboardPastePayload? {
        readPasteableSnapshot(from: pasteboard)?.resolvePayload()
    }
}
