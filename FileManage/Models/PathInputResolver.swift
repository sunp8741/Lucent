import Foundation

enum PathInputResolver {
    /// 展开 `~`、解析相对路径（如提供 `relativeTo`）并标准化；路径不存在时返回 nil。
    static func resolve(
        _ input: String,
        relativeTo baseDirectory: URL? = nil
    ) -> (url: URL, isDirectory: Bool, isPackage: Bool)? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let expanded = (trimmed as NSString).expandingTildeInPath
        let url: URL
        if expanded.hasPrefix("/") {
            url = URL(fileURLWithPath: expanded).standardizedFileURL
        } else if let baseDirectory {
            url = URL(fileURLWithPath: expanded, relativeTo: baseDirectory.standardizedFileURL).standardizedFileURL
        } else {
            url = URL(fileURLWithPath: expanded).standardizedFileURL
        }

        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else {
            return nil
        }
        let isPackage = (try? url.resourceValues(forKeys: [.isPackageKey]).isPackage) ?? false
        return (url, isDirectory.boolValue, isPackage)
    }

    /// 为「前往文件夹」输入提供简单的目录子项路径补全建议。
    static func directoryCompletions(
        for input: String,
        relativeTo baseDirectory: URL? = nil,
        limit: Int = 8
    ) -> [String] {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        let usesTilde = trimmed.hasPrefix("~")
        let expanded = (trimmed as NSString).expandingTildeInPath
        let isAbsolute = expanded.hasPrefix("/")
        let homePath = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path

        let fullPath: String
        if isAbsolute {
            fullPath = expanded
        } else if let baseDirectory {
            fullPath = baseDirectory.standardizedFileURL.appendingPathComponent(expanded).path
        } else {
            fullPath = expanded
        }

        let parentURL: URL
        let prefix: String
        if fullPath.hasSuffix("/") {
            parentURL = URL(fileURLWithPath: fullPath, isDirectory: true).standardizedFileURL
            prefix = ""
        } else {
            let candidate = URL(fileURLWithPath: fullPath)
            parentURL = candidate.deletingLastPathComponent().standardizedFileURL
            prefix = candidate.lastPathComponent
        }

        guard let children = try? FileManager.default.contentsOfDirectory(
            at: parentURL,
            includingPropertiesForKeys: [.isDirectoryKey, .isPackageKey],
            options: []
        ) else { return [] }

        let loweredPrefix = prefix.lowercased()
        let showHidden = prefix.hasPrefix(".")

        var matches: [String] = []
        for child in children {
            let name = child.lastPathComponent
            if !showHidden && name.hasPrefix(".") { continue }
            if !prefix.isEmpty && !name.lowercased().hasPrefix(loweredPrefix) { continue }

            let values = try? child.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
            guard values?.isDirectory == true, values?.isPackage != true else { continue }

            let path = child.standardizedFileURL.path
            if usesTilde && path.hasPrefix(homePath) {
                let suffix = path.dropFirst(homePath.count)
                matches.append("~" + (suffix.isEmpty ? "/" : String(suffix)))
            } else {
                matches.append(path)
            }
        }

        matches.sort { $0.localizedStandardCompare($1) == .orderedAscending }
        return Array(matches.prefix(limit))
    }
}
