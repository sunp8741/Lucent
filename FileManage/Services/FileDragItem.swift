import AppKit
import Foundation
import UniformTypeIdentifiers

/// 构造拖拽用的 NSItemProvider。
/// 单个文件使用系统标准的 file URL provider；多个文件时改用访达的文件名列表类型，
/// 并附带首个文件的 file URL 以获得最佳兼容性。
enum FileDragItem {
    static let multiFileType = "NSFilenamesPboardType"

    static func provider(for urls: [URL]) -> NSItemProvider {
        guard let first = urls.first else { return NSItemProvider() }

        if urls.count == 1 {
            return NSItemProvider(contentsOf: first) ?? NSItemProvider()
        }

        let provider = NSItemProvider()
        let paths = urls.map(\.path) as NSArray
        if let data = try? PropertyListSerialization.data(
            fromPropertyList: paths,
            format: .binary,
            options: 0
        ) {
            provider.registerDataRepresentation(
                forTypeIdentifier: multiFileType,
                visibility: .all
            ) { completion in
                completion(data, nil)
                return nil
            }
        }

        let firstData = (first as NSURL).dataRepresentation
        provider.registerDataRepresentation(
            forTypeIdentifier: UTType.fileURL.identifier,
            visibility: .all
        ) { completion in
            completion(firstData, nil)
            return nil
        }

        return provider
    }
}
