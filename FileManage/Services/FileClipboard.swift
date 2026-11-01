import AppKit
import Foundation

/// 系统剪贴板中的文件读写。以 NSURL 对象写入，与访达及其他应用双向互通。
enum FileClipboard {

    static func write(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.writeObjects(urls.map { $0 as NSURL })
    }

    static func readFileURLs() -> [URL] {
        let options: [NSPasteboard.ReadingOptionKey: Any] = [
            .urlReadingFileURLsOnly: true
        ]
        let objects = NSPasteboard.general.readObjects(
            forClasses: [NSURL.self],
            options: options
        ) ?? []
        return objects.compactMap { ($0 as? URL)?.standardizedFileURL }
    }

    static var hasFileURLs: Bool {
        !readFileURLs().isEmpty
    }
}
