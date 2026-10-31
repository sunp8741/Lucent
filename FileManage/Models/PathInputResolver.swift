import Foundation

enum PathInputResolver {
    /// 展开 `~` 并标准化；路径不存在时返回 nil。
    static func resolve(_ input: String) -> (url: URL, isDirectory: Bool, isPackage: Bool)? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let expanded = (trimmed as NSString).expandingTildeInPath
        let url = URL(fileURLWithPath: expanded).standardizedFileURL

        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else {
            return nil
        }
        let isPackage = (try? url.resourceValues(forKeys: [.isPackageKey]).isPackage) ?? false
        return (url, isDirectory.boolValue, isPackage)
    }
}
