import Foundation
import UniformTypeIdentifiers

/// 文件浏览器中的一项。只保存列表渲染需要的轻量信息，
/// 详细元数据（尺寸、日期等）按需再取，避免大目录下的额外系统调用。
struct FileEntry: Identifiable, Hashable, Sendable {
    let url: URL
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
        tagNames: [String] = []
    ) {
        self.url = url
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
        let ext = url.pathExtension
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
