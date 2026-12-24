import Foundation
import UniformTypeIdentifiers

/// 文件浏览器中的一项。只保存列表渲染需要的轻量信息，
/// 详细元数据（尺寸、日期等）按需再取，避免大目录下的额外系统调用。
struct FileEntry: Identifiable, Hashable, Sendable {
    let url: URL
    let canonicalPath: String
    let name: String
    let isDirectory: Bool
    let isPackage: Bool
    let isHidden: Bool
    let fileSize: Int64?
    let modificationDate: Date?
    let contentType: UTType?
    let tagNames: [String]

    init(
        url: URL,
        name: String,
        isDirectory: Bool,
        isPackage: Bool,
        isHidden: Bool,
        fileSize: Int64? = nil,
        modificationDate: Date? = nil,
        contentType: UTType? = nil,
        tagNames: [String] = [],
        canonicalPath: String? = nil
    ) {
        self.url = url
        var resolvedPath = canonicalPath ?? url.canonicalFilePath
        resolvedPath.makeContiguousUTF8()
        self.canonicalPath = resolvedPath
        self.name = name
        self.isDirectory = isDirectory
        self.isPackage = isPackage
        self.isHidden = isHidden
        self.fileSize = fileSize
        self.modificationDate = modificationDate
        self.contentType = contentType
        self.tagNames = tagNames
    }

    var id: URL { url }

    /// 可以在列视图中继续展开的普通文件夹（.app 等包按文件处理）。
    var isBrowsableDirectory: Bool { isDirectory && !isPackage }

    func displayName(includingExtension: Bool) -> String {
        guard !includingExtension, !isDirectory else { return name }
        let ext = (name as NSString).pathExtension
        guard !ext.isEmpty else { return name }
        return (name as NSString).deletingPathExtension
    }
}


extension URL {
    /// 文件系统 URL 的规范路径。`contentsOfDirectory` 返回的 URL 可能带目录尾斜杠，
    /// 直接比较 URL 会失败，因此统一按标准化后的路径比较。
    var canonicalFilePath: String {
        standardizedFileURL.path
    }

    func hasSameFileLocation(as other: URL) -> Bool {
        canonicalFilePath == other.canonicalFilePath
    }
}

/// 进程级有界 UTType 元数据缓存：
/// 1) `localizedDescription` 缓存避免排序与行格式化在热循环里反复进入 LaunchServices + ICU 语言回退链；
/// 2) 扩展名到 `UTType` 的共享实例缓存避免大目录加载/搜索为每个文件创建独立 LaunchServices `UTTypeRecord`；
/// 3) 跳过缓存临时动态类型（`isDynamic == true`）并施加容量上限，防止流水号/时间戳后缀造成无界内存增长。
enum UTTypeCache {
    private final class Storage: @unchecked Sendable {
        private static let maxEntries = 512

        private let lock = NSLock()
        private var descriptions: [String: String?] = [:]
        private var byExtension: [String: UTType?] = [:]
        private var localeObserver: NSObjectProtocol?

        init() {
            localeObserver = NotificationCenter.default.addObserver(
                forName: NSLocale.currentLocaleDidChangeNotification,
                object: nil,
                queue: nil
            ) { [weak self] _ in
                self?.clearDescriptions()
            }
        }

        func localizedDescription(for type: UTType) -> String? {
            let id = type.identifier
            lock.lock()
            if let cached = descriptions[id] {
                lock.unlock()
                return cached
            }
            lock.unlock()

            let value = type.localizedDescription
            guard !type.isDynamic else {
                return value
            }
            lock.lock()
            if descriptions.count >= Self.maxEntries {
                descriptions.removeAll(keepingCapacity: true)
            }
            descriptions[id] = value
            lock.unlock()
            return value
        }

        func type(forFilenameExtension ext: String) -> UTType? {
            guard !ext.isEmpty else { return nil }
            let key = ext.lowercased()
            lock.lock()
            if let cached = byExtension[key] {
                lock.unlock()
                return cached
            }
            lock.unlock()

            let resolved = UTType(filenameExtension: key)
            // 未知后缀会生成唯一动态 UTI（dyn.*），不写入长期缓存以防字典无界增长。
            if let resolved, resolved.isDynamic {
                return resolved
            }
            lock.lock()
            if byExtension.count >= Self.maxEntries {
                byExtension.removeAll(keepingCapacity: true)
            }
            byExtension[key] = resolved
            lock.unlock()
            return resolved
        }

        func clearDescriptions() {
            lock.lock()
            descriptions.removeAll()
            lock.unlock()
        }
    }

    private static let storage = Storage()

    static func localizedDescription(for type: UTType) -> String? {
        storage.localizedDescription(for: type)
    }

    static func type(forFilenameExtension ext: String) -> UTType? {
        storage.type(forFilenameExtension: ext)
    }
}
