import Foundation

/// 外部拖入文件的落盘逻辑，与界面无关。
enum FileImport {
    /// 把 `urls` 复制到 `directory`，返回复制失败的文件名。
    /// `allowSameDirectory` 为 false 时，源文件已在目标目录则跳过；为 true 时自动生成“副本”。
    static func copy(_ urls: [URL], into directory: URL, allowSameDirectory: Bool = false) -> [String] {
        let destinationDirectory = directory.standardizedFileURL
        let fileManager = FileManager.default
        var failures: [String] = []

        for source in urls.map(\.standardizedFileURL) {
            let isSameDirectory = (source.deletingLastPathComponent().path == destinationDirectory.path)
            if isSameDirectory && !allowSameDirectory {
                continue
            }

            var destination = destinationDirectory.appendingPathComponent(source.lastPathComponent)
            if fileManager.fileExists(atPath: destination.path) {
                destination = uniqueCopyURL(for: destination)
            }

            do {
                try fileManager.copyItem(at: source, to: destination)
            } catch {
                failures.append(source.lastPathComponent)
            }
        }
        return failures
    }

    /// 为路径生成不冲突的“副本”名称。
    static func uniqueCopyURL(for url: URL) -> URL {
        let directory = url.deletingLastPathComponent()
        let ext = url.pathExtension
        let base = ext.isEmpty ? url.lastPathComponent : (url.lastPathComponent as NSString).deletingPathExtension

        func candidate(_ index: Int) -> URL {
            let suffix = index <= 1 ? " 副本" : " 副本 \(index)"
            let name = ext.isEmpty ? "\(base)\(suffix)" : "\(base)\(suffix).\(ext)"
            return directory.appendingPathComponent(name)
        }

        var index = 1
        var result = candidate(index)
        while FileManager.default.fileExists(atPath: result.path) {
            index += 1
            result = candidate(index)
        }
        return result
    }
}
