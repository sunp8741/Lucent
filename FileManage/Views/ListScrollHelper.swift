import AppKit

/// SwiftUI 的 `List` 不响应 `ScrollViewReader.scrollTo` / `scrollPosition(id:)`
/// 的程序化滚动，这里直接对准底层 `NSTableView` 按行号滚动。
enum ListScrollHelper {
    @MainActor
    static func scrollToRow(_ row: Int, rowCount: Int) {
        var tables: [NSTableView] = []
        func walk(_ view: NSView) {
            if let table = view as? NSTableView { tables.append(table) }
            view.subviews.forEach(walk)
        }
        for window in NSApp.windows {
            if let contentView = window.contentView { walk(contentView) }
        }

        let matching = tables.filter { $0.numberOfRows == rowCount }
        for table in matching {
            table.scrollRowToVisible(row)
        }
    }
}
