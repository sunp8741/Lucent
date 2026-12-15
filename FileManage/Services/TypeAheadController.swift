import AppKit
import Foundation
import SwiftUI

/// 直接打字快速定位（Type-ahead）状态机：
/// 连续输入字符拼成查询前缀，超过 resetInterval（默认 0.8s）自动重置。
@MainActor
final class TypeAheadController {

    let resetInterval: TimeInterval
    private(set) var buffer = ""
    private var lastInputTime: Date?

    init(resetInterval: TimeInterval = 0.8) {
        self.resetInterval = resetInterval
    }

    @discardableResult
    func append(_ text: String, now: Date = .now) -> String {
        if let lastInputTime, now.timeIntervalSince(lastInputTime) > resetInterval {
            buffer = ""
        }
        lastInputTime = now
        buffer.append(text)
        return buffer
    }

    func reset() {
        buffer = ""
        lastInputTime = nil
    }

    static func match(
        prefix: String,
        in entries: [FileEntry],
        showsExtension: Bool = true
    ) -> FileEntry? {
        guard !prefix.isEmpty else { return nil }
        let lowered = prefix.lowercased()
        return entries.first { entry in
            let displayName = entry.displayName(includingExtension: showsExtension).lowercased()
            return displayName.hasPrefix(lowered) || entry.name.lowercased().hasPrefix(lowered)
        }
    }

    static func matchIndex(
        prefix: String,
        in entries: [FileEntry],
        showsExtension: Bool = true
    ) -> Int? {
        guard let hit = match(prefix: prefix, in: entries, showsExtension: showsExtension) else {
            return nil
        }
        return entries.firstIndex { $0.url.hasSameFileLocation(as: hit.url) }
    }

    /// 过滤带 ⌘/⌃/⌥ 修饰键的快捷键、空格预览以及非可打印控制字符。
    static func extractCharacter(from press: KeyPress) -> String? {
        if NSApp.keyWindow?.firstResponder is NSTextView {
            return nil
        }
        let blockedModifiers: EventModifiers = [.command, .control, .option]
        guard press.modifiers.intersection(blockedModifiers).isEmpty else {
            return nil
        }
        let chars = press.characters
        guard !chars.isEmpty, chars != " " else { return nil }
        guard chars.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) && !CharacterSet.newlines.contains($0) }) else {
            return nil
        }
        return chars
    }
}
