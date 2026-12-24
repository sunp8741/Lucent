import AppKit
import Darwin
import UniformTypeIdentifiers

/// 文件图标缓存：
/// - 普通文件与常规文件夹按 `UTType` 共享单一 `NSImage`（大目录下仅 ~20 个图标，避免击穿缓存与反复调用 `NSWorkspace.icon(forFile:)`）；
/// - 应用包、`.icns`、系统特殊文件夹及含自定义 `Icon\r` 的目录回退按 URL 缓存。
@MainActor
enum IconProvider {
    private static let urlCache: NSCache<NSURL, NSImage> = {
        let cache = NSCache<NSURL, NSImage>()
        cache.countLimit = 1000
        return cache
    }()

    private static var typeCache: [String: NSImage] = [:]
    private static let homePath = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path

    static func icon(for contentType: UTType) -> NSImage {
        let id = contentType.identifier
        if let cached = typeCache[id] {
            return cached
        }
        let image = NSWorkspace.shared.icon(for: contentType)
        typeCache[id] = image
        return image
    }

    static func icon(for entry: FileEntry) -> NSImage {
        if entry.isPackage {
            return icon(for: entry.url)
        }
        if entry.isDirectory {
            // 根目录、主目录直属文件夹、挂载卷或含自定义 Icon\r 的文件夹保留系统专属图标。
            let path = entry.canonicalPath
            if path == "/"
                || path == homePath
                || isDirectChild(of: homePath, path: path)
                || isDirectChild(of: "/", path: path)
                || path.hasPrefix("/Volumes/")
                || hasCustomFolderIcon(atPath: path) {
                return icon(for: entry.url)
            }
            return icon(for: .folder)
        }
        if let contentType = entry.contentType, contentType != .icns {
            return icon(for: contentType)
        }
        let ext = (entry.name as NSString).pathExtension
        if !ext.isEmpty, ext.caseInsensitiveCompare("icns") != .orderedSame,
           let type = UTTypeCache.type(forFilenameExtension: ext) {
            return icon(for: type)
        }
        return icon(for: entry.url)
    }

    static func icon(for url: URL) -> NSImage {
        if let cached = urlCache.object(forKey: url as NSURL) {
            return cached
        }
        let image = NSWorkspace.shared.icon(forFile: url.path)
        urlCache.setObject(image, forKey: url as NSURL)
        return image
    }

    private static func isDirectChild(of parent: String, path: String) -> Bool {
        let prefix = parent == "/" ? "/" : parent + "/"
        guard path.hasPrefix(prefix) else { return false }
        let tail = path.dropFirst(prefix.count)
        return !tail.isEmpty && !tail.contains("/")
    }

    private static func hasCustomFolderIcon(atPath path: String) -> Bool {
        let customIconPath = path + "/Icon\r"
        return customIconPath.withCString { access($0, F_OK) == 0 }
    }
}
