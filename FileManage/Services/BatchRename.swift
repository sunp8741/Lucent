import Foundation

enum BatchRenameMode: String, CaseIterable, Identifiable, Sendable {
    case replace
    case affix
    case numbering

    var id: String { rawValue }

    var title: String {
        switch self {
        case .replace: String(localized: "查找替换")
        case .affix: String(localized: "添加前后缀")
        case .numbering: String(localized: "按序号编号")
        }
    }
}

/// 批量重命名规则。仅修改主文件名，扩展名保持不变（文件夹不拆分扩展名）。
struct BatchRenameRule: Equatable, Sendable {
    var mode: BatchRenameMode = .replace
    var find: String = ""
    var replaceWith: String = ""
    var prefix: String = ""
    var suffix: String = ""
    var numberBaseName: String = String(localized: "文件")
    var startNumber: Int = 1
    var numberPadding: Int = 2

    func newName(for entry: FileEntry, index: Int) -> String {
        let (base, ext) = Self.splitName(entry)
        switch mode {
        case .replace:
            guard !find.isEmpty else { return entry.name }
            return base.replacingOccurrences(of: find, with: replaceWith) + ext
        case .affix:
            return prefix + base + suffix + ext
        case .numbering:
            let padding = max(1, min(numberPadding, 8))
            let number = String(format: "%0\(padding)d", startNumber + index)
            return prefix + numberBaseName + number + suffix + ext
        }
    }

    /// 主文件名与扩展名（含点号）。文件夹与无扩展名文件按整体处理。
    static func splitName(_ entry: FileEntry) -> (base: String, ext: String) {
        guard !entry.isDirectory else { return (entry.name, "") }
        let ext = (entry.name as NSString).pathExtension
        guard !ext.isEmpty, entry.name.count > ext.count + 1 else { return (entry.name, "") }
        return ((entry.name as NSString).deletingPathExtension, "." + ext)
    }
}

enum BatchRenameError: LocalizedError {
    case emptyName(String)
    case invalidName(String)
    case duplicateName(String)
    case nameExists(String)

    var errorDescription: String? {
        switch self {
        case .emptyName(let name): String(localized: "“\(name)”的新名称为空。")
        case .invalidName(let name): String(localized: "新名称“\(name)”不能包含“/”。")
        case .duplicateName(let name): String(localized: "多个项目会被重命名为“\(name)”，请调整规则。")
        case .nameExists(let name): String(localized: "名称“\(name)”已存在。")
        }
    }
}

/// 批量重命名：先生成计划并校验冲突，再用「先改成临时名、再改成目标名」两阶段执行，
/// 从而支持两个文件互换名称这类原地改名。
enum BatchRename {

    struct Item: Equatable {
        let source: URL
        let destination: URL

        var sourceName: String { source.lastPathComponent }
        var destinationName: String { destination.lastPathComponent }
    }

    static func plan(entries: [FileEntry], rule: BatchRenameRule) -> Result<[Item], BatchRenameError> {
        let fileManager = FileManager.default
        let sourcePaths = Set(entries.map(\.url.canonicalFilePath))

        var seenNames = Set<String>()
        var items: [Item] = []

        for (index, entry) in entries.enumerated() {
            let rawName = rule.newName(for: entry, index: index)
            let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { return .failure(.emptyName(entry.name)) }
            guard !name.contains("/") else { return .failure(.invalidName(name)) }

            let destination = entry.url
                .deletingLastPathComponent()
                .appendingPathComponent(name)

            // 名称未变化：不参与本次改名，也就不占用目标名。
            guard destination.canonicalFilePath != entry.url.canonicalFilePath else { continue }

            let key = destination.canonicalFilePath.lowercased()
            guard seenNames.insert(key).inserted else {
                return .failure(.duplicateName(name))
            }
            if fileManager.fileExists(atPath: destination.path),
               !sourcePaths.contains(destination.canonicalFilePath) {
                return .failure(.nameExists(name))
            }

            items.append(Item(source: entry.url, destination: destination))
        }

        return .success(items)
    }

    static func apply(_ items: [Item]) throws {
        guard !items.isEmpty else { return }
        let fileManager = FileManager.default
        var staged: [(temporary: URL, destination: URL)] = []
        var performed: [(from: URL, to: URL)] = []

        do {
            for item in items {
                let temporary = item.source
                    .deletingLastPathComponent()
                    .appendingPathComponent(".batch-rename-\(UUID().uuidString)")
                try fileManager.moveItem(at: item.source, to: temporary)
                performed.append((item.source, temporary))
                staged.append((temporary, item.destination))
            }
            for step in staged {
                try fileManager.moveItem(at: step.temporary, to: step.destination)
                performed.append((step.temporary, step.destination))
            }
        } catch {
            for step in performed.reversed() {
                try? fileManager.moveItem(at: step.to, to: step.from)
            }
            throw error
        }
    }
}
