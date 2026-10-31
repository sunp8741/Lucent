import AppKit
import Foundation

/// 构造拖拽用的 NSItemProvider。
/// 单个文件使用系统标准的 file URL provider；多个文件时改用访达的文件名列表类型，
/// 因为 SwiftUI 的 onDrag 只能提交一个 provider，而 file URL 只能携带一个文件。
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
        return provider
    }
}
