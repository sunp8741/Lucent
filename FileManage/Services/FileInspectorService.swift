import AppKit
import CryptoKit
import Foundation
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

/// 原生 Finder 彩色标签定义（与系统标签名一致，双向互通）。
struct FinderTagOption: Identifiable, Hashable, Sendable {
    let name: String
    let colorName: String

    var id: String { name }

    var swiftUIColor: Color {
        Self.swiftUIColor(forColorName: colorName)
    }

    var nsColor: NSColor {
        Self.nsColor(forColorName: colorName)
    }

    private static func swiftUIColor(forColorName colorName: String) -> Color {
        switch colorName {
        case "red": .red
        case "orange": .orange
        case "yellow": .yellow
        case "green": .green
        case "blue": .blue
        case "purple": .purple
        default: .gray
        }
    }

    private static func nsColor(forColorName colorName: String) -> NSColor {
        switch colorName {
        case "red": .systemRed
        case "orange": .systemOrange
        case "yellow": .systemYellow
        case "green": .systemGreen
        case "blue": .systemBlue
        case "purple": .systemPurple
        default: .systemGray
        }
    }

    @MainActor
    private static var dotImageCache: [String: NSImage] = [:]

    /// 用于 macOS 右键子菜单的非模板彩色圆点图标（缓存复用）。
    @MainActor
    var dotImage: NSImage {
        Self.dotImage(for: colorName, color: nsColor)
    }

    @MainActor
    static func dotImage(for colorName: String, color: NSColor, diameter: CGFloat = 10) -> NSImage {
        let key = "\(colorName)|\(diameter)"
        if let cached = dotImageCache[key] {
            return cached
        }
        let size = NSSize(width: diameter, height: diameter)
        let image = NSImage(size: size, flipped: false) { rect in
            let insetRect = rect.insetBy(dx: 0.5, dy: 0.5)
            let path = NSBezierPath(ovalIn: insetRect)
            color.setFill()
            path.fill()
            NSColor.labelColor.withAlphaComponent(0.18).setStroke()
            path.lineWidth = 0.5
            path.stroke()
            return true
        }
        image.isTemplate = false
        dotImageCache[key] = image
        return image
    }

    static let standardTags: [FinderTagOption] = [
        FinderTagOption(name: String(localized: "红色"), colorName: "red"),
        FinderTagOption(name: String(localized: "橙色"), colorName: "orange"),
        FinderTagOption(name: String(localized: "黄色"), colorName: "yellow"),
        FinderTagOption(name: String(localized: "绿色"), colorName: "green"),
        FinderTagOption(name: String(localized: "蓝色"), colorName: "blue"),
        FinderTagOption(name: String(localized: "紫色"), colorName: "purple"),
        FinderTagOption(name: String(localized: "灰色"), colorName: "gray")
    ]

    /// 单一标签名到颜色标识映射，同时兼容中文与英文系统 Finder 标签名（如 "红色"/"Red"）。
    private static func resolvedColorName(forTagName tagName: String) -> String? {
        switch tagName.lowercased() {
        case "红色", "red": "red"
        case "橙色", "orange": "orange"
        case "黄色", "yellow": "yellow"
        case "绿色", "green": "green"
        case "蓝色", "blue": "blue"
        case "紫色", "purple": "purple"
        case "灰色", "gray", "grey": "gray"
        default: nil
        }
    }

    /// 同时兼容中文与英文系统 Finder 标签名（如 "红色"/"Red"）。
    static func color(forTagName tagName: String) -> Color? {
        guard let colorName = resolvedColorName(forTagName: tagName) else { return nil }
        return swiftUIColor(forColorName: colorName)
    }

    /// 返回 AppKit 颜色（与 `color(forTagName:)` 共享同一数据源）。
    static func nsColor(forTagName tagName: String) -> NSColor? {
        guard let colorName = resolvedColorName(forTagName: tagName) else { return nil }
        return nsColor(forColorName: colorName)
    }
}

/// 原生检查器展示的单个文件/文件夹元数据快照。
struct FileInspectorMetadata: Sendable {
    let url: URL
    let name: String
    let kind: String
    let isDirectory: Bool
    let isPackage: Bool
    let fileSize: Int64?
    let creationDate: Date?
    let modificationDate: Date?
    let lastOpenedDate: Date?
    let posixMode: Int?
    let pixelWidth: Int?
    let pixelHeight: Int?
    let colorModel: String?
    let tags: [String]

    var formattedPermissions: String {
        guard let mode = posixMode else { return "--" }
        let perms = mode & 0o777
        let triplets = [
            (perms >> 6) & 7,
            (perms >> 3) & 7,
            perms & 7
        ]
        let symbolic = triplets.map { bits -> String in
            let r = (bits & 4) != 0 ? "r" : "-"
            let w = (bits & 2) != 0 ? "w" : "-"
            let x = (bits & 1) != 0 ? "x" : "-"
            return r + w + x
        }.joined()
        return String(format: "%@ (%03o)", symbolic, perms)
    }

    var formattedDimensions: String? {
        guard let pixelWidth, let pixelHeight, pixelWidth > 0, pixelHeight > 0 else { return nil }
        return "\(pixelWidth) × \(pixelHeight)"
    }
}

struct FolderSizeSummary: Sendable, Equatable {
    let itemCount: Int
    let totalBytes: Int64
}

/// 原生元数据、文件夹递归大小、Finder 标签读写、SHA-256 校验与卷剩余空间查询服务。
enum FileInspectorService {

    static func loadMetadata(for url: URL) async -> FileInspectorMetadata {
        await Task.detached(priority: .userInitiated) {
            inspectSync(url: url.standardizedFileURL)
        }.value
    }

    static func inspectSync(url: URL) -> FileInspectorMetadata {
        let keys: Set<URLResourceKey> = [
            .isDirectoryKey,
            .isPackageKey,
            .fileSizeKey,
            .creationDateKey,
            .contentModificationDateKey,
            .contentAccessDateKey,
            .contentTypeKey,
            .tagNamesKey
        ]
        let values = try? url.resourceValues(forKeys: keys)
        let isDirectory = values?.isDirectory ?? false
        let isPackage = values?.isPackage ?? false
        let isBrowsableDir = isDirectory && !isPackage
        let kind: String = {
            if isBrowsableDir { return String(localized: "文件夹") }
            if let description = values?.contentType?.localizedDescription { return description }
            let ext = url.pathExtension
            return ext.isEmpty ? String(localized: "文件") : ext.uppercased()
        }()

        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        let posixMode = (attrs?[.posixPermissions] as? NSNumber)?.intValue

        var pixelWidth: Int?
        var pixelHeight: Int?
        var colorModel: String?
        if !isBrowsableDir,
           let type = values?.contentType,
           type.conforms(to: .image),
           let source = CGImageSourceCreateWithURL(url as CFURL, nil),
           let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] {
            pixelWidth = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue
            pixelHeight = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue
            colorModel = props[kCGImagePropertyColorModel] as? String
        }

        return FileInspectorMetadata(
            url: url,
            name: FileManager.default.displayName(atPath: url.path),
            kind: kind,
            isDirectory: isDirectory,
            isPackage: isPackage,
            fileSize: isBrowsableDir ? nil : values?.fileSize.map(Int64.init),
            creationDate: values?.creationDate,
            modificationDate: values?.contentModificationDate,
            lastOpenedDate: values?.contentAccessDate,
            posixMode: posixMode,
            pixelWidth: pixelWidth,
            pixelHeight: pixelHeight,
            colorModel: colorModel,
            tags: values?.tagNames ?? []
        )
    }

    /// 异步计算文件夹递归大小与子项数，随时响应 Task 取消。
    static func calculateFolderSize(for url: URL) async -> FolderSizeSummary? {
        let detached = Task.detached(priority: .utility) { () -> FolderSizeSummary? in
            let fm = FileManager.default
            let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey]
            guard let enumerator = fm.enumerator(
                at: url,
                includingPropertiesForKeys: keys,
                options: [],
                errorHandler: { _, _ in true }
            ) else {
                return FolderSizeSummary(itemCount: 0, totalBytes: 0)
            }

            var itemCount = 0
            var totalBytes: Int64 = 0
            while let child = enumerator.nextObject() as? URL {
                if Task.isCancelled { return nil }
                let values = try? child.resourceValues(forKeys: Set(keys))
                itemCount += 1
                let isDir = (values?.isDirectory ?? false) && !(values?.isSymbolicLink ?? false)
                if !isDir {
                    totalBytes += Int64(values?.fileSize ?? 0)
                }
            }
            return FolderSizeSummary(itemCount: itemCount, totalBytes: totalBytes)
        }
        return await withTaskCancellationHandler {
            await detached.value
        } onCancel: {
            detached.cancel()
        }
    }

    /// 计算更新后的标签列表：添加时保持已有顺序且不重复，移除时剔除所有匹配项。
    static func updatingTags(_ existing: [String], tagName: String, enabled: Bool) -> [String] {
        if enabled {
            return existing.contains(tagName) ? existing : existing + [tagName]
        }
        return existing.filter { $0 != tagName }
    }

    /// 读写 macOS 原生 Finder 标签（写入 `NSURLTagNamesKey`）。
    static func readTags(for url: URL) -> [String] {
        (try? readTagsThrowing(for: url)) ?? []
    }

    static func readTagsThrowing(for url: URL) throws -> [String] {
        try url.resourceValues(forKeys: [.tagNamesKey]).tagNames ?? []
    }

    static func writeTags(_ tags: [String], for url: URL) throws {
        let nsURL = url as NSURL
        try nsURL.setResourceValue(tags, forKey: .tagNamesKey)
    }

    /// 分块流式计算普通文件 SHA-256 校验和，支持随时取消。
    static func computeSHA256(for url: URL) async throws -> String {
        let detached = Task.detached(priority: .userInitiated) { () throws -> String in
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            var hasher = SHA256()
            while true {
                try Task.checkCancellation()
                let chunk: Data? = try autoreleasepool {
                    try handle.read(upToCount: 1024 * 1024)
                }
                guard let chunk, !chunk.isEmpty else { break }
                hasher.update(data: chunk)
            }
            let digest = hasher.finalize()
            return digest.map { String(format: "%02x", $0) }.joined()
        }
        return try await withTaskCancellationHandler {
            try await detached.value
        } onCancel: {
            detached.cancel()
        }
    }

    /// 查询指定路径所在磁盘的可用空间（字节）。
    static func availableVolumeCapacity(for url: URL) -> Int64? {
        let values = try? url.resourceValues(forKeys: [
            .volumeAvailableCapacityForImportantUsageKey,
            .volumeAvailableCapacityKey
        ])
        if let important = values?.volumeAvailableCapacityForImportantUsage {
            return important
        }
        if let regular = values?.volumeAvailableCapacity {
            return Int64(regular)
        }
        return nil
    }
}
