import AppKit
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

enum QuickActionCategory: Equatable, Hashable, Sendable {
    case image
}

enum ImageExportFormat: String, CaseIterable, Identifiable, Sendable {
    case png
    case jpeg
    case heic
    case webp

    var id: String { rawValue }

    var utType: UTType {
        switch self {
        case .png: .png
        case .jpeg: .jpeg
        case .heic: .heic
        case .webp: .webP
        }
    }

    var fileExtension: String {
        switch self {
        case .png: "png"
        case .jpeg: "jpg"
        case .heic: "heic"
        case .webp: "webp"
        }
    }

    var displayName: String {
        switch self {
        case .png: "PNG"
        case .jpeg: "JPEG"
        case .heic: "HEIC"
        case .webp: "WebP"
        }
    }

    /// 通过 ImageIO 动态探测当前系统实际支持编码的格式，避免暴露点击必败的选项。
    static let supportedFormats: [ImageExportFormat] = {
        let supported = QuickActionService.supportedDestinationTypeIdentifiers()
        return allCases.filter { supported.contains($0.utType.identifier) }
    }()
}

enum QuickActionError: LocalizedError {
    case fileNotFound(String)
    case symbolicLinkUnsupported(String)
    case unreadableImage(String)
    case animatedImageUnsupported(String)
    case unsupportedOutputFormat(String)
    case renderFailed(String)
    case writeFailed(String)
    case noScreenAvailable

    var errorDescription: String? {
        switch self {
        case .fileNotFound(let name):
            String(localized: "找不到文件“\(name)”。")
        case .symbolicLinkUnsupported:
            String(localized: "暂不支持对符号链接图片执行原地修改。")
        case .unreadableImage(let name):
            String(localized: "无法读取图片“\(name)”。")
        case .animatedImageUnsupported:
            String(localized: "暂不支持对动图执行此操作。")
        case .unsupportedOutputFormat(let detail):
            String(localized: "当前系统不支持导出为该图片格式：\(detail)。")
        case .renderFailed(let name):
            String(localized: "无法处理图片“\(name)”。")
        case .writeFailed(let name):
            String(localized: "无法写入图片“\(name)”。")
        case .noScreenAvailable:
            String(localized: "未找到可用的显示器。")
        }
    }
}

/// 按文件类型提供可扩展的快捷操作与后台图像处理能力。
enum QuickActionService {

    private static let excludedImageTypes: [UTType] = {
        var types: [UTType] = [.svg, .icns, .pdf, .rawImage]
        if let ai = UTType("com.adobe.illustrator.ai-image") {
            types.append(ai)
        }
        if let psd = UTType("com.adobe.photoshop-image") {
            types.append(psd)
        }
        return types
    }()

    static func supportedDestinationTypeIdentifiers() -> Set<String> {
        let identifiers = (CGImageDestinationCopyTypeIdentifiers() as? [String]) ?? []
        return Set(identifiers)
    }

    /// 判断条目是否为支持位图编辑的本地图片文件（纯函数，不访问磁盘）。
    static func isSupportedRasterImage(_ entry: FileEntry) -> Bool {
        guard !entry.isDirectory, !entry.isPackage, entry.url.isFileURL else {
            return false
        }
        let resolvedType: UTType? = {
            if let contentType = entry.contentType { return contentType }
            let ext = entry.url.pathExtension
            guard !ext.isEmpty else { return nil }
            return UTType(filenameExtension: ext)
        }()
        guard let type = resolvedType, type.conforms(to: .image) else {
            return false
        }
        return !excludedImageTypes.contains { type.conforms(to: $0) }
    }

    /// 仅当选区非空且全部条目属于同一受支持类别时返回该类别；混合选区返回空数组。
    static func availableCategories(for entries: [FileEntry]) -> [QuickActionCategory] {
        guard !entries.isEmpty else { return [] }
        if entries.allSatisfy(isSupportedRasterImage) {
            return [.image]
        }
        return []
    }

    // MARK: - Image operations

    /// 原地旋转单帧图片 90°，先烘焙 EXIF 朝向再写入同目录临时文件并原子替换。
    static func rotateImage(at url: URL, clockwise: Bool) throws {
        let target = url.standardizedFileURL
        guard target.isFileURL else {
            throw QuickActionError.fileNotFound(target.lastPathComponent)
        }
        if isSymbolicLink(target) {
            throw QuickActionError.symbolicLinkUnsupported(target.lastPathComponent)
        }
        guard FileManager.default.fileExists(atPath: target.path) else {
            throw QuickActionError.fileNotFound(target.lastPathComponent)
        }

        let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(target as CFURL, sourceOptions) else {
            throw QuickActionError.unreadableImage(target.lastPathComponent)
        }
        let frameCount = CGImageSourceGetCount(source)
        guard frameCount > 0 else {
            throw QuickActionError.unreadableImage(target.lastPathComponent)
        }
        guard frameCount == 1 else {
            throw QuickActionError.animatedImageUnsupported(target.lastPathComponent)
        }

        guard let sourceType = CGImageSourceGetType(source) as String?,
              supportedDestinationTypeIdentifiers().contains(sourceType)
        else {
            throw QuickActionError.unsupportedOutputFormat(target.lastPathComponent)
        }

        let rawProps = (CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]) ?? [:]
        let orientation = (rawProps[kCGImagePropertyOrientation] as? NSNumber)?.int32Value ?? 1

        guard let rawImage = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw QuickActionError.unreadableImage(target.lastPathComponent)
        }

        let upright = try bakeOrientation(of: rawImage, exifOrientation: orientation, name: target.lastPathComponent)
        let rotated = try rotate90(upright, clockwise: clockwise, name: target.lastPathComponent)

        var outputProps = rawProps
        outputProps[kCGImagePropertyOrientation] = 1
        outputProps.removeValue(forKey: kCGImagePropertyPixelWidth)
        outputProps.removeValue(forKey: kCGImagePropertyPixelHeight)
        if var tiff = outputProps[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
            tiff[kCGImagePropertyTIFFOrientation] = 1
            outputProps[kCGImagePropertyTIFFDictionary] = tiff
        }
        if var exif = outputProps[kCGImagePropertyExifDictionary] as? [CFString: Any] {
            exif.removeValue(forKey: kCGImagePropertyExifPixelXDimension)
            exif.removeValue(forKey: kCGImagePropertyExifPixelYDimension)
            outputProps[kCGImagePropertyExifDictionary] = exif
        }
        if isLossyFormat(sourceType) {
            outputProps[kCGImageDestinationLossyCompressionQuality] = 0.92
        }

        try writeAtomically(
            image: rotated,
            typeIdentifier: sourceType,
            properties: outputProps,
            replacing: target
        )
    }

    /// 非破坏性转换图片格式到同目录新文件；透明图转 JPEG 时自动铺白底。
    static func convertImage(at url: URL, to format: ImageExportFormat) throws -> URL {
        let target = url.standardizedFileURL
        guard target.isFileURL, FileManager.default.fileExists(atPath: target.path) else {
            throw QuickActionError.fileNotFound(target.lastPathComponent)
        }
        guard supportedDestinationTypeIdentifiers().contains(format.utType.identifier) else {
            throw QuickActionError.unsupportedOutputFormat(format.displayName)
        }

        let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(target as CFURL, sourceOptions),
              CGImageSourceGetCount(source) > 0,
              let rawImage = CGImageSourceCreateImageAtIndex(source, 0, nil)
        else {
            throw QuickActionError.unreadableImage(target.lastPathComponent)
        }

        let rawProps = (CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]) ?? [:]
        let orientation = (rawProps[kCGImagePropertyOrientation] as? NSNumber)?.int32Value ?? 1
        let upright = try bakeOrientation(of: rawImage, exifOrientation: orientation, name: target.lastPathComponent)

        let prepared: CGImage
        if format == .jpeg && imageHasAlpha(upright) {
            prepared = try renderImage(
                upright,
                size: CGSize(width: upright.width, height: upright.height),
                transform: .identity,
                fillWhiteBackground: true,
                name: target.lastPathComponent
            )
        } else {
            prepared = upright
        }

        let destinationURL = FileActions.uniqueFileURL(
            baseName: target.deletingPathExtension().lastPathComponent,
            fileExtension: format.fileExtension,
            in: target.deletingLastPathComponent()
        )

        var options: [CFString: Any] = [
            kCGImagePropertyOrientation: 1
        ]
        switch format {
        case .jpeg:
            options[kCGImageDestinationLossyCompressionQuality] = 0.9
        case .heic:
            options[kCGImageDestinationLossyCompressionQuality] = 0.88
        case .png, .webp:
            break
        }

        guard let destination = CGImageDestinationCreateWithURL(
            destinationURL as CFURL,
            format.utType.identifier as CFString,
            1,
            nil
        ) else {
            throw QuickActionError.writeFailed(destinationURL.lastPathComponent)
        }

        CGImageDestinationAddImage(destination, prepared, options as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            try? FileManager.default.removeItem(at: destinationURL)
            throw QuickActionError.writeFailed(destinationURL.lastPathComponent)
        }

        return destinationURL
    }

    /// 彻底剥离 EXIF / GPS / TIFF / IPTC / MakerNote 等元数据，仅保留烘焙后的像素、色彩空间与正常朝向。
    static func stripMetadata(at url: URL) throws {
        let target = url.standardizedFileURL
        guard target.isFileURL else {
            throw QuickActionError.fileNotFound(target.lastPathComponent)
        }
        if isSymbolicLink(target) {
            throw QuickActionError.symbolicLinkUnsupported(target.lastPathComponent)
        }
        guard FileManager.default.fileExists(atPath: target.path) else {
            throw QuickActionError.fileNotFound(target.lastPathComponent)
        }

        let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(target as CFURL, sourceOptions) else {
            throw QuickActionError.unreadableImage(target.lastPathComponent)
        }
        let frameCount = CGImageSourceGetCount(source)
        guard frameCount > 0 else {
            throw QuickActionError.unreadableImage(target.lastPathComponent)
        }
        guard frameCount == 1 else {
            throw QuickActionError.animatedImageUnsupported(target.lastPathComponent)
        }

        guard let sourceType = CGImageSourceGetType(source) as String?,
              supportedDestinationTypeIdentifiers().contains(sourceType)
        else {
            throw QuickActionError.unsupportedOutputFormat(target.lastPathComponent)
        }

        let rawProps = (CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]) ?? [:]
        let orientation = (rawProps[kCGImagePropertyOrientation] as? NSNumber)?.int32Value ?? 1

        guard let rawImage = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw QuickActionError.unreadableImage(target.lastPathComponent)
        }

        let upright = try bakeOrientation(of: rawImage, exifOrientation: orientation, name: target.lastPathComponent)

        // CGImageDestinationAddImage 不会从 CGImage 复制源元数据；
        // 传入 kCFNull 会导致 PNG/HEIC/TIFF 编码器在 Finalize 时失败，因此仅写入必要属性。
        var cleanProps: [CFString: Any] = [
            kCGImagePropertyOrientation: 1
        ]
        if isLossyFormat(sourceType) {
            cleanProps[kCGImageDestinationLossyCompressionQuality] = 0.92
        }

        try writeAtomically(
            image: upright,
            typeIdentifier: sourceType,
            properties: cleanProps,
            replacing: target
        )
    }

    static func setDesktopWallpaper(url: URL, screen: NSScreen?) throws {
        let target = url.standardizedFileURL
        guard target.isFileURL, FileManager.default.fileExists(atPath: target.path) else {
            throw QuickActionError.fileNotFound(target.lastPathComponent)
        }
        guard let targetScreen = screen ?? NSScreen.main ?? NSScreen.screens.first else {
            throw QuickActionError.noScreenAvailable
        }
        try NSWorkspace.shared.setDesktopImageURL(target, for: targetScreen, options: [:])
    }

    // MARK: - CoreGraphics helpers

    private static func isSymbolicLink(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) ?? false
    }

    private static func isLossyFormat(_ typeIdentifier: String) -> Bool {
        typeIdentifier == UTType.jpeg.identifier || typeIdentifier == UTType.heic.identifier
    }

    private static func imageHasAlpha(_ image: CGImage) -> Bool {
        switch image.alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast:
            return false
        default:
            return true
        }
    }

    private static func writeAtomically(
        image: CGImage,
        typeIdentifier: String,
        properties: [CFString: Any],
        replacing target: URL
    ) throws {
        let fm = FileManager.default
        let ext = target.pathExtension
        let tempName = ext.isEmpty
            ? ".filemanage-tmp-\(UUID().uuidString)"
            : ".filemanage-tmp-\(UUID().uuidString).\(ext)"
        let tempURL = target.deletingLastPathComponent().appendingPathComponent(tempName)
        defer {
            if fm.fileExists(atPath: tempURL.path) {
                try? fm.removeItem(at: tempURL)
            }
        }

        guard let destination = CGImageDestinationCreateWithURL(
            tempURL as CFURL,
            typeIdentifier as CFString,
            1,
            nil
        ) else {
            throw QuickActionError.writeFailed(target.lastPathComponent)
        }

        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            throw QuickActionError.writeFailed(target.lastPathComponent)
        }

        _ = try fm.replaceItemAt(target, withItemAt: tempURL)
    }

    private static func bakeOrientation(of image: CGImage, exifOrientation: Int32, name: String) throws -> CGImage {
        let w = CGFloat(image.width)
        let h = CGFloat(image.height)
        switch exifOrientation {
        case 1:
            return image
        case 2: // upMirrored
            let transform = CGAffineTransform(a: -1, b: 0, c: 0, d: 1, tx: w, ty: 0)
            return try renderImage(image, size: CGSize(width: w, height: h), transform: transform, fillWhiteBackground: false, name: name)
        case 3: // down
            let transform = CGAffineTransform(a: -1, b: 0, c: 0, d: -1, tx: w, ty: h)
            return try renderImage(image, size: CGSize(width: w, height: h), transform: transform, fillWhiteBackground: false, name: name)
        case 4: // downMirrored
            let transform = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: h)
            return try renderImage(image, size: CGSize(width: w, height: h), transform: transform, fillWhiteBackground: false, name: name)
        case 5: // leftMirrored (transpose)
            let transform = CGAffineTransform(a: 0, b: -1, c: -1, d: 0, tx: h, ty: w)
            return try renderImage(image, size: CGSize(width: h, height: w), transform: transform, fillWhiteBackground: false, name: name)
        case 6: // right (90° CW)
            let transform = CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: w)
            return try renderImage(image, size: CGSize(width: h, height: w), transform: transform, fillWhiteBackground: false, name: name)
        case 7: // rightMirrored (transverse)
            let transform = CGAffineTransform(a: 0, b: 1, c: 1, d: 0, tx: 0, ty: 0)
            return try renderImage(image, size: CGSize(width: h, height: w), transform: transform, fillWhiteBackground: false, name: name)
        case 8: // left (90° CCW)
            let transform = CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: h, ty: 0)
            return try renderImage(image, size: CGSize(width: h, height: w), transform: transform, fillWhiteBackground: false, name: name)
        default:
            return image
        }
    }

    private static func rotate90(_ image: CGImage, clockwise: Bool, name: String) throws -> CGImage {
        let w = CGFloat(image.width)
        let h = CGFloat(image.height)
        let transform = clockwise
            ? CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: w)
            : CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: h, ty: 0)
        return try renderImage(
            image,
            size: CGSize(width: h, height: w),
            transform: transform,
            fillWhiteBackground: false,
            name: name
        )
    }

    private static func renderImage(
        _ image: CGImage,
        size: CGSize,
        transform: CGAffineTransform,
        fillWhiteBackground: Bool,
        name: String
    ) throws -> CGImage {
        let width = max(1, Int(size.width.rounded()))
        let height = max(1, Int(size.height.rounded()))
        let hasAlpha = !fillWhiteBackground && imageHasAlpha(image)

        let preferredColorSpace: CGColorSpace = {
            if let cs = image.colorSpace, cs.supportsOutput {
                if cs.model == .rgb {
                    return cs
                }
                if cs.model == .monochrome && !hasAlpha && !fillWhiteBackground {
                    return cs
                }
            }
            return CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        }()

        let context = makeBitmapContext(
            width: width,
            height: height,
            colorSpace: preferredColorSpace,
            hasAlpha: hasAlpha
        ) ?? makeBitmapContext(
            width: width,
            height: height,
            colorSpace: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
            hasAlpha: hasAlpha
        )

        guard let context else {
            throw QuickActionError.renderFailed(name)
        }

        if fillWhiteBackground {
            context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        }

        context.concatenate(transform)
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))

        guard let rendered = context.makeImage() else {
            throw QuickActionError.renderFailed(name)
        }
        return rendered
    }

    private static func makeBitmapContext(
        width: Int,
        height: Int,
        colorSpace: CGColorSpace,
        hasAlpha: Bool
    ) -> CGContext? {
        let bitmapInfo: UInt32
        if colorSpace.model == .monochrome && !hasAlpha {
            bitmapInfo = CGImageAlphaInfo.none.rawValue
        } else if hasAlpha {
            bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue
        } else {
            bitmapInfo = CGImageAlphaInfo.noneSkipLast.rawValue
        }
        return CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        )
    }
}
