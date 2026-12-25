import AppKit
import Foundation

/// 零依赖轻量级代码语法高亮与 Markdown 富文本渲染引擎。
/// 全部使用 macOS 原生自适应语义色，浅色/深色模式下自动清晰可读。
enum CodeSyntaxHighlighter {

    /// 超过该字节数时不执行词法着色，降级为纯等宽文本以保证大文件秒开。
    static let maxHighlightBytes = 256 * 1024

    enum Language: String, Sendable {
        case swift
        case python
        case javascript
        case typescript
        case go
        case rust
        case cLike
        case shell
        case json
        case yaml
        case markup
        case css
        case sql
        case plain

        var displayName: String {
            switch self {
            case .swift: "Swift"
            case .python: "Python"
            case .javascript: "JavaScript"
            case .typescript: "TypeScript"
            case .go: "Go"
            case .rust: "Rust"
            case .cLike: "C / C++ / Java"
            case .shell: "Shell"
            case .json: "JSON"
            case .yaml: "YAML"
            case .markup: "HTML / XML"
            case .css: "CSS"
            case .sql: "SQL"
            case .plain: String(localized: "纯文本")
            }
        }

        static func detect(fileExtension ext: String) -> Language {
            switch ext.lowercased() {
            case "swift": .swift
            case "py", "pyi": .python
            case "js", "mjs", "cjs", "jsx": .javascript
            case "ts", "tsx", "mts": .typescript
            case "go": .go
            case "rs": .rust
            case "c", "h", "cpp", "cc", "cxx", "hpp", "m", "mm", "java", "kt", "cs": .cLike
            case "sh", "zsh", "bash", "fish": .shell
            case "json", "jsonc": .json
            case "yml", "yaml", "toml": .yaml
            case "html", "htm", "xml", "svg", "plist", "xcconfig": .markup
            case "css", "scss", "less": .css
            case "sql": .sql
            default: .plain
            }
        }
    }

    static func highlight(_ source: String, language: Language) -> NSAttributedString {
        let baseFont = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 3

        let attributed = NSMutableAttributedString(
            string: source,
            attributes: [
                .font: baseFont,
                .foregroundColor: NSColor.labelColor,
                .paragraphStyle: paragraph
            ]
        )

        guard language != .plain, source.utf8.count <= maxHighlightBytes else {
            return attributed
        }

        let fullRange = NSRange(location: 0, length: attributed.length)

        // 1. 关键字
        if let kwPattern = keywordPattern(for: language) {
            applyRegex(kwPattern, color: .systemPink, options: language == .sql ? [.caseInsensitive] : [], to: attributed, in: fullRange)
        }

        // 2. 类型/注解（首字母大写的标识符或 @属性）
        switch language {
        case .swift, .typescript, .go, .rust, .cLike:
            applyRegex("\\b[A-Z][A-Za-z0-9_]*\\b", color: .systemTeal, to: attributed, in: fullRange)
            applyRegex("@[A-Za-z_][A-Za-z0-9_]*", color: .systemPurple, to: attributed, in: fullRange)
        case .json:
            applyRegex("\"([^\"\\\\]|\\\\.)*\"(?=\\s*:)", color: .systemBlue, to: attributed, in: fullRange)
        case .yaml:
            applyRegex("^[ \\t]*[A-Za-z0-9_.-]+(?=\\s*:)", color: .systemBlue, options: [.anchorsMatchLines], to: attributed, in: fullRange)
        case .markup:
            applyRegex("</?[A-Za-z0-9:_-]+|/?>", color: .systemBlue, to: attributed, in: fullRange)
            applyRegex("\\b[A-Za-z0-9:_-]+(?==)", color: .systemTeal, to: attributed, in: fullRange)
        case .css:
            applyRegex("[.#]?[A-Za-z0-9_-]+(?=\\s*\\{)", color: .systemBlue, to: attributed, in: fullRange)
            applyRegex("\\b[a-z-]+(?=\\s*:)", color: .systemTeal, to: attributed, in: fullRange)
        default:
            break
        }

        // 3. 数字常量
        applyRegex("\\b(?:0x[0-9a-fA-F]+|\\d+(?:\\.\\d+)?)\\b", color: .systemIndigo, to: attributed, in: fullRange)

        // 4. 字符串字面量（后着色以覆盖内部关键字误匹配）
        if language == .json {
            applyRegex("(?<=:)\\s*\"([^\"\\\\]|\\\\.)*\"", color: .systemRed, to: attributed, in: fullRange)
        } else {
            applyRegex("\"([^\"\\\\]|\\\\.)*\"|'([^'\\\\]|\\\\.)*'", color: .systemRed, to: attributed, in: fullRange)
        }

        // 5. 注释（最后着色，优先级最高）
        switch language {
        case .python, .shell, .yaml:
            applyRegex("#[^\\n]*", color: .secondaryLabelColor, to: attributed, in: fullRange)
        case .sql:
            applyRegex("--[^\\n]*", color: .secondaryLabelColor, to: attributed, in: fullRange)
            applyRegex("/\\*[\\s\\S]*?\\*/", color: .secondaryLabelColor, to: attributed, in: fullRange)
        case .markup:
            applyRegex("<!--[\\s\\S]*?-->", color: .secondaryLabelColor, to: attributed, in: fullRange)
        case .css:
            applyRegex("/\\*[\\s\\S]*?\\*/", color: .secondaryLabelColor, to: attributed, in: fullRange)
        case .json, .plain:
            break
        default:
            applyRegex("//[^\\n]*", color: .secondaryLabelColor, to: attributed, in: fullRange)
            applyRegex("/\\*[\\s\\S]*?\\*/", color: .secondaryLabelColor, to: attributed, in: fullRange)
        }

        return attributed
    }

    // MARK: - Markdown renderer

    /// 将 Markdown 文本渲染为结构清晰的原生 NSAttributedString（支持标题、列表、引用、代码块、行内格式）。
    static func renderMarkdown(_ source: String) -> NSAttributedString {
        let result = NSMutableAttributedString()
        let lines = source.components(separatedBy: .newlines)
        var inCodeBlock = false
        var codeBlockLang: Language = .plain
        var codeLines: [String] = []

        func appendNewlineIfNeeded() {
            if result.length > 0 {
                result.append(NSAttributedString(string: "\n"))
            }
        }

        func flushCodeBlock() {
            guard !codeLines.isEmpty else { return }
            appendNewlineIfNeeded()
            let code = codeLines.joined(separator: "\n")
            let highlighted = NSMutableAttributedString(attributedString: highlight(code, language: codeBlockLang))
            let style = NSMutableParagraphStyle()
            style.headIndent = 12
            style.firstLineHeadIndent = 12
            style.paragraphSpacingBefore = 6
            style.paragraphSpacing = 8
            style.lineSpacing = 3
            let range = NSRange(location: 0, length: highlighted.length)
            highlighted.addAttributes([
                .backgroundColor: NSColor.quaternaryLabelColor.withAlphaComponent(0.18),
                .paragraphStyle: style
            ], range: range)
            result.append(highlighted)
            codeLines.removeAll()
        }

        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") {
                if inCodeBlock {
                    flushCodeBlock()
                    inCodeBlock = false
                    codeBlockLang = .plain
                } else {
                    inCodeBlock = true
                    let langHint = String(trimmed.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                    codeBlockLang = Language.detect(fileExtension: langHint)
                }
                continue
            }

            if inCodeBlock {
                codeLines.append(line)
                continue
            }

            if trimmed.isEmpty {
                appendNewlineIfNeeded()
                continue
            }

            // 分割线
            if trimmed == "---" || trimmed == "***" || trimmed == "___" {
                appendNewlineIfNeeded()
                let style = NSMutableParagraphStyle()
                style.paragraphSpacingBefore = 6
                style.paragraphSpacing = 6
                result.append(NSAttributedString(
                    string: "────────────────────────────────────────",
                    attributes: [
                        .font: NSFont.systemFont(ofSize: 11),
                        .foregroundColor: NSColor.separatorColor,
                        .paragraphStyle: style
                    ]
                ))
                continue
            }

            // 标题 (# ~ ######)
            if let heading = parseHeading(trimmed) {
                appendNewlineIfNeeded()
                let sizes: [CGFloat] = [22, 18.5, 16, 14.5, 13.5, 13]
                let fontSize = sizes[min(max(heading.level - 1, 0), sizes.count - 1)]
                let style = NSMutableParagraphStyle()
                style.paragraphSpacingBefore = heading.level <= 2 ? 12 : 8
                style.paragraphSpacing = 5
                let attributed = renderInlineMarkdown(
                    heading.text,
                    baseFont: .systemFont(ofSize: fontSize, weight: .semibold),
                    baseColor: .labelColor,
                    paragraphStyle: style
                )
                result.append(attributed)
                continue
            }

            // 引用块
            if trimmed.hasPrefix(">") {
                appendNewlineIfNeeded()
                let body = trimmed.dropFirst().trimmingCharacters(in: .whitespaces)
                let style = NSMutableParagraphStyle()
                style.headIndent = 14
                style.firstLineHeadIndent = 14
                style.paragraphSpacing = 4
                let attributed = renderInlineMarkdown(
                    "▎ " + body,
                    baseFont: .systemFont(ofSize: 13.5),
                    baseColor: .secondaryLabelColor,
                    paragraphStyle: style
                )
                result.append(attributed)
                continue
            }

            // 无序列表
            if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") || trimmed.hasPrefix("+ ") {
                appendNewlineIfNeeded()
                let body = String(trimmed.dropFirst(2))
                let style = NSMutableParagraphStyle()
                style.headIndent = 18
                style.firstLineHeadIndent = 8
                style.paragraphSpacing = 3
                style.lineSpacing = 3
                let attributed = renderInlineMarkdown(
                    "•  " + body,
                    baseFont: .systemFont(ofSize: 13.5),
                    baseColor: .labelColor,
                    paragraphStyle: style
                )
                result.append(attributed)
                continue
            }

            // 普通段落
            appendNewlineIfNeeded()
            let style = NSMutableParagraphStyle()
            style.paragraphSpacing = 4
            style.lineSpacing = 4
            result.append(renderInlineMarkdown(
                line,
                baseFont: .systemFont(ofSize: 13.5),
                baseColor: .labelColor,
                paragraphStyle: style
            ))
        }

        if inCodeBlock {
            flushCodeBlock()
        }
        return result
    }

    private static func parseHeading(_ line: String) -> (level: Int, text: String)? {
        var hashes = 0
        for ch in line {
            if ch == "#" { hashes += 1 } else { break }
        }
        guard (1...6).contains(hashes) else { return nil }
        let rest = line.dropFirst(hashes)
        guard rest.first == " " else { return nil }
        return (hashes, rest.trimmingCharacters(in: .whitespaces))
    }

    private static func renderInlineMarkdown(
        _ text: String,
        baseFont: NSFont,
        baseColor: NSColor,
        paragraphStyle: NSParagraphStyle
    ) -> NSAttributedString {
        if let parsed = try? AttributedString(
            markdown: text,
            options: AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        ) {
            let nsAttr = NSMutableAttributedString(parsed)
            let range = NSRange(location: 0, length: nsAttr.length)
            nsAttr.addAttribute(.paragraphStyle, value: paragraphStyle, range: range)
            nsAttr.addAttribute(.foregroundColor, value: baseColor, range: range)
            nsAttr.enumerateAttribute(.font, in: range) { value, subrange, _ in
                if let existing = value as? NSFont {
                    let traits = existing.fontDescriptor.symbolicTraits
                    if traits.contains(.monoSpace) {
                        nsAttr.addAttributes([
                            .font: NSFont.monospacedSystemFont(ofSize: max(12, baseFont.pointSize - 1), weight: .regular),
                            .backgroundColor: NSColor.quaternaryLabelColor.withAlphaComponent(0.22)
                        ], range: subrange)
                    } else if traits.contains(.bold) {
                        nsAttr.addAttribute(.font, value: NSFont.systemFont(ofSize: baseFont.pointSize, weight: .semibold), range: subrange)
                    } else if traits.contains(.italic) {
                        let desc = baseFont.fontDescriptor.withSymbolicTraits(.italic)
                        if let italicFont = NSFont(descriptor: desc, size: baseFont.pointSize) {
                            nsAttr.addAttribute(.font, value: italicFont, range: subrange)
                        }
                    } else {
                        nsAttr.addAttribute(.font, value: baseFont, range: subrange)
                    }
                } else {
                    nsAttr.addAttribute(.font, value: baseFont, range: subrange)
                }
            }
            return nsAttr
        }

        return NSAttributedString(
            string: text,
            attributes: [
                .font: baseFont,
                .foregroundColor: baseColor,
                .paragraphStyle: paragraphStyle
            ]
        )
    }

    // MARK: - Regex helpers

    private static func keywordPattern(for language: Language) -> String? {
        let words: [String]
        switch language {
        case .swift:
            words = ["import", "struct", "class", "enum", "protocol", "extension", "actor",
                     "func", "var", "let", "init", "deinit", "return", "if", "else", "guard",
                     "switch", "case", "default", "for", "while", "repeat", "in", "where",
                     "break", "continue", "throw", "throws", "try", "catch", "async", "await",
                     "public", "private", "fileprivate", "internal", "open", "static", "final",
                     "mutating", "nonisolated", "weak", "unowned", "self", "Self", "nil", "true", "false"]
        case .python:
            words = ["import", "from", "as", "def", "class", "return", "if", "elif", "else",
                     "for", "while", "in", "not", "and", "or", "is", "None", "True", "False",
                     "try", "except", "finally", "with", "yield", "lambda", "async", "await", "pass", "raise"]
        case .javascript, .typescript:
            words = ["import", "export", "from", "default", "const", "let", "var", "function",
                     "class", "interface", "type", "enum", "extends", "implements", "return",
                     "if", "else", "switch", "case", "for", "while", "of", "in", "try", "catch",
                     "finally", "throw", "new", "async", "await", "null", "undefined", "true", "false", "this"]
        case .go:
            words = ["package", "import", "func", "type", "struct", "interface", "var", "const",
                     "return", "if", "else", "switch", "case", "default", "for", "range",
                     "go", "defer", "select", "chan", "map", "nil", "true", "false"]
        case .rust:
            words = ["use", "mod", "pub", "fn", "struct", "enum", "trait", "impl", "let", "mut",
                     "const", "static", "if", "else", "match", "for", "while", "loop", "in",
                     "return", "async", "await", "where", "self", "Self", "true", "false"]
        case .cLike:
            words = ["include", "define", "struct", "class", "enum", "namespace", "public",
                     "private", "protected", "static", "const", "void", "int", "long", "double",
                     "float", "bool", "char", "auto", "return", "if", "else", "switch", "case",
                     "for", "while", "break", "continue", "new", "nullptr", "NULL", "true", "false"]
        case .shell:
            words = ["if", "then", "else", "elif", "fi", "for", "in", "do", "done", "while",
                     "case", "esac", "function", "export", "local", "return", "exit", "echo", "cd"]
        case .json:
            words = ["true", "false", "null"]
        case .yaml:
            words = ["true", "false", "null", "yes", "no"]
        case .sql:
            words = ["SELECT", "FROM", "WHERE", "INSERT", "INTO", "UPDATE", "SET", "DELETE",
                     "CREATE", "TABLE", "ALTER", "DROP", "JOIN", "LEFT", "RIGHT", "INNER",
                     "ON", "GROUP", "BY", "ORDER", "LIMIT", "AS", "AND", "OR", "NOT", "NULL", "IN"]
        case .markup, .css, .plain:
            return nil
        }
        return "\\b(?:" + words.joined(separator: "|") + ")\\b"
    }

    private static func applyRegex(
        _ pattern: String,
        color: NSColor,
        options: NSRegularExpression.Options = [],
        to attributed: NSMutableAttributedString,
        in range: NSRange
    ) {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: options) else { return }
        regex.enumerateMatches(in: attributed.string, options: [], range: range) { match, _, _ in
            guard let matchRange = match?.range, matchRange.length > 0 else { return }
            attributed.addAttribute(.foregroundColor, value: color, range: matchRange)
        }
    }
}
