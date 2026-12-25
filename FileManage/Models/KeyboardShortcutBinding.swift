import AppKit
import Foundation
import SwiftUI

/// 可持久化、可校验冲突的快捷键绑定（当前用于全局快速跳转面板呼出热键）。
struct KeyboardShortcutBinding: Codable, Hashable, Sendable {
    static let supportedModifierMask: NSEvent.ModifierFlags = [.control, .option, .shift, .command]

    /// 默认快速跳转面板快捷键：⌘K。
    static let defaultCommandPalette = KeyboardShortcutBinding(key: "k", modifiers: .command)

    /// 规范化键名，如 "k", "p", "space", "/", "return", "up", "f1"。
    var key: String
    /// 仅保留 control / option / shift / command 四位掩码。
    var modifiersRawValue: UInt

    init(key: String, modifiersRawValue: UInt) {
        self.key = Self.normalizeKeyName(key)
        self.modifiersRawValue = NSEvent.ModifierFlags(rawValue: modifiersRawValue)
            .intersection(Self.supportedModifierMask)
            .rawValue
    }

    init(key: String, modifiers: NSEvent.ModifierFlags) {
        self.init(key: key, modifiersRawValue: modifiers.rawValue)
    }

    var modifiers: NSEvent.ModifierFlags {
        NSEvent.ModifierFlags(rawValue: modifiersRawValue)
            .intersection(Self.supportedModifierMask)
    }

    /// 合法性校验：
    /// - 键名非空且不为保留取消键（Esc）或独立修饰键；
    /// - 必须至少包含 ⌘ / ⌥ / ⌃ 之一，禁止纯字母或仅 ⇧+字母劫持正常输入。
    var isValid: Bool {
        let normalized = Self.normalizeKeyName(key)
        guard !normalized.isEmpty else { return false }
        guard normalized != "escape" else { return false }
        let primaryModifiers: NSEvent.ModifierFlags = [.command, .option, .control]
        guard !modifiers.intersection(primaryModifiers).isEmpty else { return false }
        return Self.isSupportedKeyName(normalized)
    }

    /// 遵循 macOS 菜单标准顺序的展示文案：⌃ → ⌥ → ⇧ → ⌘ + 键名。
    var displayString: String {
        var result = ""
        let flags = modifiers
        if flags.contains(.control) { result += "⌃" }
        if flags.contains(.option) { result += "⌥" }
        if flags.contains(.shift) { result += "⇧" }
        if flags.contains(.command) { result += "⌘" }
        result += Self.displayKeyTitle(for: key)
        return result
    }

    var swiftUIKeyEquivalent: KeyEquivalent {
        switch Self.normalizeKeyName(key) {
        case "space": .space
        case "return": .return
        case "tab": .tab
        case "escape": .escape
        case "delete": .delete
        case "forwarddelete": .deleteForward
        case "up": .upArrow
        case "down": .downArrow
        case "left": .leftArrow
        case "right": .rightArrow
        case "f1": KeyEquivalent(Character(UnicodeScalar(NSF1FunctionKey)!))
        case "f2": KeyEquivalent(Character(UnicodeScalar(NSF2FunctionKey)!))
        case "f3": KeyEquivalent(Character(UnicodeScalar(NSF3FunctionKey)!))
        case "f4": KeyEquivalent(Character(UnicodeScalar(NSF4FunctionKey)!))
        case "f5": KeyEquivalent(Character(UnicodeScalar(NSF5FunctionKey)!))
        case "f6": KeyEquivalent(Character(UnicodeScalar(NSF6FunctionKey)!))
        case "f7": KeyEquivalent(Character(UnicodeScalar(NSF7FunctionKey)!))
        case "f8": KeyEquivalent(Character(UnicodeScalar(NSF8FunctionKey)!))
        case "f9": KeyEquivalent(Character(UnicodeScalar(NSF9FunctionKey)!))
        case "f10": KeyEquivalent(Character(UnicodeScalar(NSF10FunctionKey)!))
        case "f11": KeyEquivalent(Character(UnicodeScalar(NSF11FunctionKey)!))
        case "f12": KeyEquivalent(Character(UnicodeScalar(NSF12FunctionKey)!))
        default:
            if let first = Self.normalizeKeyName(key).first {
                KeyEquivalent(first)
            } else {
                KeyEquivalent("k")
            }
        }
    }

    var swiftUIModifiers: EventModifiers {
        var result: EventModifiers = []
        let flags = modifiers
        if flags.contains(.command) { result.insert(.command) }
        if flags.contains(.option) { result.insert(.option) }
        if flags.contains(.shift) { result.insert(.shift) }
        if flags.contains(.control) { result.insert(.control) }
        return result
    }

    /// 精确匹配 AppKit 键盘事件（基于无修饰基准键与四位修饰键掩码，不受中文输入法状态影响）。
    func matches(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown,
              let candidate = Self.from(event: event)
        else { return false }
        return candidate == self
    }

    /// 从 `NSEvent` 解析快捷键绑定；若为纯修饰键或无法识别按键则返回 `nil`。
    static func from(event: NSEvent) -> KeyboardShortcutBinding? {
        guard event.type == .keyDown,
              let keyName = normalizedKey(from: event)
        else { return nil }
        let flags = event.modifierFlags.intersection(supportedModifierMask)
        return KeyboardShortcutBinding(key: keyName, modifiers: flags)
    }

    static func normalizeKeyName(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if trimmed.isEmpty, raw == " " {
            return "space"
        }
        switch trimmed {
        case " ", "space", "spacebar":
            return "space"
        case "\r", "\n", "return", "enter":
            return "return"
        case "\t", "tab":
            return "tab"
        case "\u{1B}", "esc", "escape":
            return "escape"
        case "\u{7F}", "backspace", "delete":
            return "delete"
        case "forwarddelete", "del":
            return "forwarddelete"
        case "up", "uparrow":
            return "up"
        case "down", "downarrow":
            return "down"
        case "left", "leftarrow":
            return "left"
        case "right", "rightarrow":
            return "right"
        default:
            return trimmed
        }
    }

    private static func isSupportedKeyName(_ key: String) -> Bool {
        switch key {
        case "space", "return", "tab", "delete", "forwarddelete",
             "up", "down", "left", "right",
             "f1", "f2", "f3", "f4", "f5", "f6", "f7", "f8", "f9", "f10", "f11", "f12":
            return true
        default:
            guard key.count == 1, let scalar = key.unicodeScalars.first else { return false }
            return scalar.value >= 0x21 && scalar.value <= 0x7E
        }
    }

    private static func displayKeyTitle(for rawKey: String) -> String {
        let normalized = normalizeKeyName(rawKey)
        switch normalized {
        case "space": return "Space"
        case "return": return "↩"
        case "tab": return "⇥"
        case "escape": return "⎋"
        case "delete": return "⌫"
        case "forwarddelete": return "⌦"
        case "up": return "↑"
        case "down": return "↓"
        case "left": return "←"
        case "right": return "→"
        case "f1", "f2", "f3", "f4", "f5", "f6", "f7", "f8", "f9", "f10", "f11", "f12":
            return normalized.uppercased()
        default:
            return normalized.uppercased()
        }
    }

    private static func normalizedKey(from event: NSEvent) -> String? {
        if let special = specialKeyName(forKeyCode: event.keyCode) {
            return special
        }

        // 优先使用无修饰键状态下的基准字符，避免 ⇧/⌥ 改写符号或产生死键。
        if let base = event.characters(byApplyingModifiers: []),
           let ascii = extractPrintableASCII(from: base) {
            return ascii
        }

        if let ignoring = event.charactersIgnoringModifiers,
           let ascii = extractPrintableASCII(from: ignoring) {
            return unshiftUSSymbolIfNeeded(ascii)
        }

        // 兜底：中文输入法或特殊布局下按物理 ANSI keyCode 解析字母数字与常见符号。
        return ansiKeyName(forKeyCode: event.keyCode)
    }

    private static func extractPrintableASCII(from string: String) -> String? {
        guard string.count == 1, let scalar = string.unicodeScalars.first else { return nil }
        if scalar.value == 0x20 { return "space" }
        guard scalar.value >= 0x21 && scalar.value <= 0x7E else { return nil }
        return String(scalar).lowercased()
    }

    private static func unshiftUSSymbolIfNeeded(_ key: String) -> String {
        switch key {
        case "!": "1"
        case "@": "2"
        case "#": "3"
        case "$": "4"
        case "%": "5"
        case "^": "6"
        case "&": "7"
        case "*": "8"
        case "(": "9"
        case ")": "0"
        case "_": "-"
        case "+": "="
        case "{": "["
        case "}": "]"
        case "|": "\\"
        case ":": ";"
        case "\"": "'"
        case "<": ","
        case ">": "."
        case "?": "/"
        case "~": "`"
        default: key
        }
    }

    private static func specialKeyName(forKeyCode keyCode: UInt16) -> String? {
        switch keyCode {
        case 49: "space"
        case 36, 76: "return"
        case 48: "tab"
        case 53: "escape"
        case 51: "delete"
        case 117: "forwarddelete"
        case 126: "up"
        case 125: "down"
        case 123: "left"
        case 124: "right"
        case 122: "f1"
        case 120: "f2"
        case 99: "f3"
        case 118: "f4"
        case 96: "f5"
        case 97: "f6"
        case 98: "f7"
        case 100: "f8"
        case 101: "f9"
        case 109: "f10"
        case 103: "f11"
        case 111: "f12"
        default: nil
        }
    }

    private static func ansiKeyName(forKeyCode keyCode: UInt16) -> String? {
        switch keyCode {
        case 0: "a"
        case 1: "s"
        case 2: "d"
        case 3: "f"
        case 4: "h"
        case 5: "g"
        case 6: "z"
        case 7: "x"
        case 8: "c"
        case 9: "v"
        case 11: "b"
        case 12: "q"
        case 13: "w"
        case 14: "e"
        case 15: "r"
        case 16: "y"
        case 17: "t"
        case 18: "1"
        case 19: "2"
        case 20: "3"
        case 21: "4"
        case 22: "6"
        case 23: "5"
        case 24: "="
        case 25: "9"
        case 26: "7"
        case 27: "-"
        case 28: "8"
        case 29: "0"
        case 30: "]"
        case 31: "o"
        case 32: "u"
        case 33: "["
        case 34: "i"
        case 35: "p"
        case 37: "l"
        case 38: "j"
        case 39: "'"
        case 40: "k"
        case 41: ";"
        case 42: "\\"
        case 43: ","
        case 44: "/"
        case 45: "n"
        case 46: "m"
        case 47: "."
        case 50: "`"
        default: nil
        }
    }
}

/// 内置快捷键统一目录：同时驱动设置页只读展示与自定义快捷键冲突检测，消除双份文案漂移。
enum BuiltInShortcutCatalog {
    enum Group: String, CaseIterable, Identifiable, Sendable {
        case navigation
        case workspace
        case file

        var id: String { rawValue }

        var title: String {
            switch self {
            case .navigation: String(localized: "导航")
            case .workspace: String(localized: "标签页、双栏与视图")
            case .file: String(localized: "文件操作")
            }
        }
    }

    struct BindingSpec: Hashable, Sendable {
        let binding: KeyboardShortcutBinding
        let label: String
    }

    struct Entry: Identifiable, Hashable, Sendable {
        let id: String
        let group: Group
        let title: String
        let displayKeys: String
        let specs: [BindingSpec]

        var bindings: [KeyboardShortcutBinding] {
            specs.map(\.binding)
        }
    }

    static let entries: [Entry] = [
        // 1. 导航
        Entry(
            id: "nav.backForward",
            group: .navigation,
            title: String(localized: "后退 / 前进"),
            displayKeys: "⌘[  /  ⌘]",
            specs: [
                BindingSpec(binding: .init(key: "[", modifiers: .command), label: String(localized: "后退")),
                BindingSpec(binding: .init(key: "]", modifiers: .command), label: String(localized: "前进"))
            ]
        ),
        Entry(
            id: "nav.up",
            group: .navigation,
            title: String(localized: "上级目录"),
            displayKeys: "⌘↑",
            specs: [
                BindingSpec(binding: .init(key: "up", modifiers: .command), label: String(localized: "上级目录"))
            ]
        ),
        Entry(
            id: "nav.goToFolder",
            group: .navigation,
            title: String(localized: "前往文件夹"),
            displayKeys: "⇧⌘G",
            specs: [
                BindingSpec(binding: .init(key: "g", modifiers: [.command, .shift]), label: String(localized: "前往文件夹"))
            ]
        ),
        Entry(
            id: "nav.editLocation",
            group: .navigation,
            title: String(localized: "编辑路径栏"),
            displayKeys: "⌘L",
            specs: [
                BindingSpec(binding: .init(key: "l", modifiers: .command), label: String(localized: "编辑路径栏"))
            ]
        ),
        Entry(
            id: "nav.connectToServer",
            group: .navigation,
            title: String(localized: "连接服务器"),
            displayKeys: "⌘E",
            specs: [
                BindingSpec(binding: .init(key: "e", modifiers: .command), label: String(localized: "连接服务器"))
            ]
        ),
        Entry(
            id: "nav.commonLocations",
            group: .navigation,
            title: String(localized: "主目录 / 桌面 / 文稿 / 下载 / 应用"),
            displayKeys: "⇧⌘H / D / O / ⌥⌘L / ⇧⌘A",
            specs: [
                BindingSpec(binding: .init(key: "h", modifiers: [.command, .shift]), label: String(localized: "前往主目录")),
                BindingSpec(binding: .init(key: "d", modifiers: [.command, .shift]), label: String(localized: "前往桌面")),
                BindingSpec(binding: .init(key: "o", modifiers: [.command, .shift]), label: String(localized: "前往文稿")),
                BindingSpec(binding: .init(key: "l", modifiers: [.command, .option]), label: String(localized: "前往下载")),
                BindingSpec(binding: .init(key: "a", modifiers: [.command, .shift]), label: String(localized: "前往应用程序"))
            ]
        ),
        Entry(
            id: "nav.refresh",
            group: .navigation,
            title: String(localized: "刷新当前目录"),
            displayKeys: "⌘R",
            specs: [
                BindingSpec(binding: .init(key: "r", modifiers: .command), label: String(localized: "刷新"))
            ]
        ),
        Entry(
            id: "nav.hiddenFiles",
            group: .navigation,
            title: String(localized: "显示 / 隐藏隐藏文件"),
            displayKeys: "⇧⌘.",
            specs: [
                BindingSpec(binding: .init(key: ".", modifiers: [.command, .shift]), label: String(localized: "显示/隐藏隐藏文件"))
            ]
        ),

        // 2. 标签页、双栏与视图
        Entry(
            id: "ws.tabs",
            group: .workspace,
            title: String(localized: "新建 / 关闭标签页"),
            displayKeys: "⌘T  /  ⌘W",
            specs: [
                BindingSpec(binding: .init(key: "t", modifiers: .command), label: String(localized: "新建标签页")),
                BindingSpec(binding: .init(key: "w", modifiers: .command), label: String(localized: "关闭当前标签页"))
            ]
        ),
        Entry(
            id: "ws.switchTabs",
            group: .workspace,
            title: String(localized: "切换上 / 下一个标签页"),
            displayKeys: "⇧⌘[  /  ⇧⌘]",
            specs: [
                BindingSpec(binding: .init(key: "[", modifiers: [.command, .shift]), label: String(localized: "上一个标签页")),
                BindingSpec(binding: .init(key: "]", modifiers: [.command, .shift]), label: String(localized: "下一个标签页"))
            ]
        ),
        Entry(
            id: "ws.tabIndex",
            group: .workspace,
            title: String(localized: "直接切换到第 1~9 个标签页"),
            displayKeys: "⌘1 ~ ⌘9",
            specs: (1...9).map { index in
                BindingSpec(
                    binding: .init(key: "\(index)", modifiers: .command),
                    label: String(localized: "选择标签页 \(index)")
                )
            }
        ),
        Entry(
            id: "ws.saveWorkspace",
            group: .workspace,
            title: String(localized: "保存当前工作区"),
            displayKeys: "⇧⌘S",
            specs: [
                BindingSpec(binding: .init(key: "s", modifiers: [.command, .shift]), label: String(localized: "保存当前工作区"))
            ]
        ),
        Entry(
            id: "ws.dualPane",
            group: .workspace,
            title: String(localized: "开启 / 关闭双栏模式"),
            displayKeys: "⌥⌘D",
            specs: [
                BindingSpec(binding: .init(key: "d", modifiers: [.command, .option]), label: String(localized: "切换双栏模式"))
            ]
        ),
        Entry(
            id: "ws.dualPaneFocus",
            group: .workspace,
            title: String(localized: "双栏间切换焦点"),
            displayKeys: "Tab",
            specs: []
        ),
        Entry(
            id: "ws.viewModes",
            group: .workspace,
            title: String(localized: "图标 / 列表 / 分栏 / 画廊视图"),
            displayKeys: "⌥⌘1 ~ ⌥⌘4",
            specs: [
                BindingSpec(binding: .init(key: "1", modifiers: [.command, .option]), label: String(localized: "图标视图")),
                BindingSpec(binding: .init(key: "2", modifiers: [.command, .option]), label: String(localized: "列表视图")),
                BindingSpec(binding: .init(key: "3", modifiers: [.command, .option]), label: String(localized: "分栏视图")),
                BindingSpec(binding: .init(key: "4", modifiers: [.command, .option]), label: String(localized: "画廊视图"))
            ]
        ),
        Entry(
            id: "ws.search",
            group: .workspace,
            title: String(localized: "聚焦搜索"),
            displayKeys: "⌘F",
            specs: [
                BindingSpec(binding: .init(key: "f", modifiers: .command), label: String(localized: "聚焦搜索"))
            ]
        ),

        // 3. 文件操作
        Entry(
            id: "file.openAndNew",
            group: .file,
            title: String(localized: "打开 / 新建文件夹"),
            displayKeys: "⌘O  /  ⇧⌘N",
            specs: [
                BindingSpec(binding: .init(key: "o", modifiers: .command), label: String(localized: "打开选中项")),
                BindingSpec(binding: .init(key: "n", modifiers: [.command, .shift]), label: String(localized: "新建文件夹"))
            ]
        ),
        Entry(
            id: "file.quickLook",
            group: .file,
            title: String(localized: "快速查看"),
            displayKeys: "Space",
            specs: []
        ),
        Entry(
            id: "file.inspector",
            group: .file,
            title: String(localized: "显示 / 隐藏简介检查器"),
            displayKeys: "⌘I",
            specs: [
                BindingSpec(binding: .init(key: "i", modifiers: .command), label: String(localized: "显示/隐藏简介"))
            ]
        ),
        Entry(
            id: "file.clipboard",
            group: .file,
            title: String(localized: "拷贝 / 剪切 / 粘贴 / 全选"),
            displayKeys: "⌘C / ⌘X / ⌘V / ⌘A",
            specs: [
                BindingSpec(binding: .init(key: "c", modifiers: .command), label: String(localized: "拷贝")),
                BindingSpec(binding: .init(key: "x", modifiers: .command), label: String(localized: "剪切")),
                BindingSpec(binding: .init(key: "v", modifiers: .command), label: String(localized: "粘贴")),
                BindingSpec(binding: .init(key: "a", modifiers: .command), label: String(localized: "全选"))
            ]
        ),
        Entry(
            id: "file.moveHere",
            group: .file,
            title: String(localized: "将剪贴板项目移动到此处"),
            displayKeys: "⌥⌘V",
            specs: [
                BindingSpec(binding: .init(key: "v", modifiers: [.command, .option]), label: String(localized: "将项目移动到此处"))
            ]
        ),
        Entry(
            id: "file.copyPath",
            group: .file,
            title: String(localized: "拷贝路径"),
            displayKeys: "⌥⌘C",
            specs: [
                BindingSpec(binding: .init(key: "c", modifiers: [.command, .option]), label: String(localized: "拷贝路径"))
            ]
        ),
        Entry(
            id: "file.delete",
            group: .file,
            title: String(localized: "移到废纸篓 / 立即删除"),
            displayKeys: "⌘⌫  /  ⌥⌘⌫",
            specs: [
                BindingSpec(binding: .init(key: "delete", modifiers: .command), label: String(localized: "移到废纸篓")),
                BindingSpec(binding: .init(key: "delete", modifiers: [.command, .option]), label: String(localized: "立即删除"))
            ]
        ),
        Entry(
            id: "file.undo",
            group: .file,
            title: String(localized: "撤销文件操作"),
            displayKeys: "⌘Z",
            specs: [
                BindingSpec(binding: .init(key: "z", modifiers: .command), label: String(localized: "撤销"))
            ]
        )
    ]

    /// macOS 系统级或应用顶级保留快捷键。
    static let systemReservedSpecs: [BindingSpec] = [
        BindingSpec(binding: .init(key: "q", modifiers: .command), label: String(localized: "退出应用")),
        BindingSpec(binding: .init(key: "h", modifiers: .command), label: String(localized: "隐藏应用")),
        BindingSpec(binding: .init(key: "h", modifiers: [.command, .option]), label: String(localized: "隐藏其他应用")),
        BindingSpec(binding: .init(key: "m", modifiers: .command), label: String(localized: "最小化窗口")),
        BindingSpec(binding: .init(key: ",", modifiers: .command), label: String(localized: "打开偏好设置")),
        BindingSpec(binding: .init(key: "n", modifiers: .command), label: String(localized: "新建窗口")),
        BindingSpec(binding: .init(key: "w", modifiers: .command), label: String(localized: "关闭窗口/标签页")),
        BindingSpec(binding: .init(key: "tab", modifiers: .command), label: String(localized: "切换应用"))
    ]

    static func entries(in group: Group) -> [Entry] {
        entries.filter { $0.group == group }
    }

    /// 校验候选快捷键是否与内置或系统快捷键冲突；若冲突返回本地化的提示文案。
    static func conflictMessage(for candidate: KeyboardShortcutBinding) -> String? {
        for entry in entries {
            if let hit = entry.specs.first(where: { $0.binding == candidate }) {
                return String(localized: "与「\(hit.label)」(\(candidate.displayString)) 冲突，请换一个组合键")
            }
        }
        if let reserved = systemReservedSpecs.first(where: { $0.binding == candidate }) {
            return String(localized: "与系统快捷键「\(reserved.label)」(\(candidate.displayString)) 冲突，请换一个组合键")
        }
        return nil
    }
}
