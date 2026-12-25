import AppKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// 从系统剪贴板读取并标准化后的可落盘内容。
enum ClipboardPastePayload: Equatable, Sendable {
    case image(Data)
    case text(String, isJSON: Bool)

    var fileExtension: String {
        switch self {
        case .image: "png"
        case .text(_, let isJSON): isJSON ? "json" : "txt"
        }
    }

    var shouldBeginInlineRename: Bool {
        switch self {
        case .image: false
        case .text: true
        }
    }

    var byteCount: Int {
        switch self {
        case .image(let data): data.count
        case .text(let text, _): text.utf8.count
        }
    }

    var fileData: Data {
        switch self {
        case .image(let data): data
        case .text(let text, _): Data(text.utf8)
        }
    }

    func baseName(for date: Date = .now, timeZone: TimeZone = .current) -> String {
        let formattedDate = ClipboardFileContent.formatDate(date, timeZone: timeZone)
        switch self {
        case .image: return String(localized: "剪贴板图片 \(formattedDate)")
        case .text: return String(localized: "剪贴板文本 \(formattedDate)")
        }
    }
}

/// 在主线程同步抓取的原始剪贴板内容快照，供后台线程安全完成图像转码、JSON 识别与落盘。
struct ClipboardPasteSnapshot: Sendable {
    struct ImageCandidate: Sendable {
        let data: Data
        let isPNG: Bool
    }

    let imageCandidates: [ImageCandidate]
    let text: String?

    func resolvePayload() -> ClipboardPastePayload? {
        for candidate in imageCandidates {
            if let pngData = ClipboardFileContent.pngData(from: candidate.data, isPNG: candidate.isPNG) {
                return .image(pngData)
            }
        }
        if let text, text.contains(where: { !$0.isWhitespace }) {
            return .text(text, isJSON: ClipboardFileContent.isJSONObjectOrArray(text))
        }
        return nil
    }
}

/// 剪贴板图片/文本识别、PNG 编码、命名与原子写入辅助工具。
enum ClipboardFileContent {

    private static let pngSignature = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])

    /// 仅匹配常见位图格式，显式排除 PDF/RTF/HTML，防止富文本附带的矢量预览误判为图片。
    static let rasterImageTypes: [NSPasteboard.PasteboardType] = [
        .png,
        .tiff,
        NSPasteboard.PasteboardType(UTType.jpeg.identifier),
        NSPasteboard.PasteboardType(UTType.heic.identifier),
        NSPasteboard.PasteboardType(UTType.gif.identifier),
        NSPasteboard.PasteboardType(UTType.webP.identifier),
        NSPasteboard.PasteboardType(UTType.bmp.identifier)
    ]

    static func hasPNGSignature(_ data: Data) -> Bool {
        data.prefix(pngSignature.count) == pngSignature
    }

    static func formatDate(_ date: Date, timeZone: TimeZone = .current) -> String {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }

    static func isJSONObjectOrArray(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = trimmed.first, let last = trimmed.last else { return false }
        guard (first == "{" && last == "}") || (first == "[" && last == "]") else { return false }
        guard let data = trimmed.data(using: .utf8) else { return false }
        guard let parsed = try? JSONSerialization.jsonObject(with: data, options: []) else { return false }
        return parsed is [String: Any] || parsed is [Any]
    }

    static func pngData(from imageData: Data, isPNG: Bool) -> Data? {
        guard let source = CGImageSourceCreateWithData(imageData as CFData, nil) else {
            return nil
        }
        let count = CGImageSourceGetCount(source)
        guard count > 0 else { return nil }

        if isPNG, hasPNGSignature(imageData) {
            guard CGImageSourceCreateImageAtIndex(source, 0, nil) != nil else {
                return nil
            }
            return imageData
        }

        // 仅读取帧头属性选出像素面积最大的一帧，避免对多帧图像全帧解码产生内存峰值。
        var bestIndex = 0
        var bestArea: Int64 = -1
        for index in 0..<count {
            guard let props = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any] else {
                continue
            }
            let width = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.int64Value ?? 0
            let height = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.int64Value ?? 0
            let area = width * height
            if area > bestArea {
                bestArea = area
                bestIndex = index
            }
        }

        guard let cgImage = CGImageSourceCreateImageAtIndex(source, bestIndex, nil) else {
            return nil
        }

        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            output as CFMutableData,
            UTType.png.identifier as CFString,
            1,
            nil
        ) else {
            return nil
        }

        var destinationProperties: [CFString: Any] = [:]
        if let props = CGImageSourceCopyPropertiesAtIndex(source, bestIndex, nil) as? [CFString: Any] {
            for key in [kCGImagePropertyOrientation, kCGImagePropertyDPIWidth, kCGImagePropertyDPIHeight] {
                if let value = props[key] {
                    destinationProperties[key] = value
                }
            }
        }

        CGImageDestinationAddImage(
            destination,
            cgImage,
            destinationProperties.isEmpty ? nil : (destinationProperties as CFDictionary)
        )
        guard CGImageDestinationFinalize(destination) else {
            return nil
        }
        return output as Data
    }

    static func write(
        _ payload: ClipboardPastePayload,
        into directory: URL,
        date: Date = .now,
        timeZone: TimeZone = .current,
        maxCollisionRetries: Int = 16,
        uniqueURL: (String, String, URL) -> URL
    ) throws -> URL {
        let baseName = payload.baseName(for: date, timeZone: timeZone)
        let retries = max(0, maxCollisionRetries)
        let data = payload.fileData
        var attempt = 0

        while true {
            let destination = uniqueURL(baseName, payload.fileExtension, directory)
            do {
                try data.write(to: destination, options: .withoutOverwriting)
                return destination
            } catch {
                if let cocoaError = error as? CocoaError,
                   cocoaError.code == .fileWriteFileExists,
                   attempt < retries {
                    attempt += 1
                    continue
                }
                throw error
            }
        }
    }
}
