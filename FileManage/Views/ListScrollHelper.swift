import AppKit
import SwiftUI

/// SwiftUI 的 `List` 不响应 `ScrollViewReader.scrollTo` / `scrollPosition(id:)`
/// 的程序化滚动，这里直接对准对应容器或当前活动窗口内的 `NSTableView` 按行号滚动。
enum ListScrollHelper {
    @MainActor
    static func scrollToRow(
        _ row: Int,
        rowCount: Int,
        in window: NSWindow? = nil,
        anchorView: NSView? = nil
    ) {
        if let anchorView, let table = findTableView(near: anchorView, rowCount: rowCount) {
            table.scrollRowToVisible(row)
            return
        }

        let targetWindow = anchorView?.window ?? window ?? NSApp.keyWindow ?? NSApp.mainWindow
        guard let contentView = targetWindow?.contentView else { return }

        var tables: [NSTableView] = []
        collectTables(in: contentView, into: &tables)

        let matching = tables.filter { $0.numberOfRows == rowCount }
        guard !matching.isEmpty else { return }

        if let responderView = targetWindow?.firstResponder as? NSView,
           let focused = matching.first(where: { $0 === responderView || responderView.isDescendant(of: $0) }) {
            focused.scrollRowToVisible(row)
            return
        }

        if let anchorView,
           let anchorFrame = anchorFrameInWindow(anchorView) {
            let overlapping = matching.filter { table in
                tableFrameInWindow(table).intersects(anchorFrame)
            }
            if let best = overlapping.min(by: { frameDistance($0, to: anchorFrame) < frameDistance($1, to: anchorFrame) }) {
                best.scrollRowToVisible(row)
                return
            }
        }

        // 仅回退到同一窗口中的首个匹配表，避免跨窗口滚错表格。
        if matching.count == 1 {
            matching[0].scrollRowToVisible(row)
        }
    }

    @MainActor
    private static func findTableView(near anchorView: NSView, rowCount: Int) -> NSTableView? {
        guard let anchorFrame = anchorFrameInWindow(anchorView) else { return nil }
        var current: NSView? = anchorView
        while let container = current {
            var tables: [NSTableView] = []
            collectTables(in: container, into: &tables)
            let matches = tables.filter { $0.numberOfRows == rowCount }
            if let best = matches
                .filter({ tableFrameInWindow($0).intersects(anchorFrame) })
                .min(by: { frameDistance($0, to: anchorFrame) < frameDistance($1, to: anchorFrame) }) {
                return best
            }
            current = container.superview
        }
        return nil
    }

    @MainActor
    private static func collectTables(in view: NSView, into tables: inout [NSTableView]) {
        if let table = view as? NSTableView {
            tables.append(table)
        }
        for subview in view.subviews {
            collectTables(in: subview, into: &tables)
        }
    }

    @MainActor
    private static func anchorFrameInWindow(_ view: NSView) -> NSRect? {
        guard view.window != nil else { return nil }
        return view.convert(view.bounds, to: nil)
    }

    @MainActor
    private static func tableFrameInWindow(_ table: NSTableView) -> NSRect {
        let host = table.enclosingScrollView ?? table
        return host.convert(host.bounds, to: nil)
    }

    @MainActor
    private static func frameDistance(_ table: NSTableView, to rect: NSRect) -> CGFloat {
        let frame = tableFrameInWindow(table)
        return abs(frame.midX - rect.midX) + abs(frame.midY - rect.midY)
            + abs(frame.width - rect.width) + abs(frame.height - rect.height)
    }
}

/// 弱持有 NSView，避免 SwiftUI @State 与 ListAnchorReader 闭包形成自环泄漏。
@MainActor
final class WeakNSViewBox {
    weak var view: NSView?
}

/// 捕获 SwiftUI 列表所在区域的 NSView 引用，供 ListScrollHelper 精确定位底层 NSTableView。
struct ListAnchorReader: NSViewRepresentable {
    var onResolve: (NSView?) -> Void

    func makeNSView(context: Context) -> AnchorView {
        let view = AnchorView()
        view.onWindowReady = onResolve
        return view
    }

    func updateNSView(_ nsView: AnchorView, context: Context) {
        nsView.onWindowReady = onResolve
    }

    static func dismantleNSView(_ nsView: AnchorView, coordinator: ()) {
        nsView.onWindowReady = nil
    }

    final class AnchorView: NSView {
        var onWindowReady: ((NSView?) -> Void)?

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            super.viewWillMove(toWindow: newWindow)
            if newWindow == nil {
                onWindowReady?(nil)
                onWindowReady = nil
            }
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil {
                onWindowReady?(self)
            }
        }
    }
}
