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
}
