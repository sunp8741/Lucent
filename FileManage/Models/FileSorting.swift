import Foundation

/// 文件夹始终排在文件之前，排序方向只作用于同一分组内部。
/// 主键相等时按名称升序兜底，保证顺序稳定。
func sortFileEntries(_ entries: [FileEntry], by descriptor: FileSortDescriptor) -> [FileEntry] {
    entries.sorted { lhs, rhs in
        if lhs.isBrowsableDirectory != rhs.isBrowsableDirectory {
            return lhs.isBrowsableDirectory
        }
        let ordered = compare(lhs, rhs, by: descriptor.key)
        if ordered != .orderedSame {
            return descriptor.ascending ? ordered == .orderedAscending : ordered == .orderedDescending
        }
        return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
    }
}

private func compare(_ lhs: FileEntry, _ rhs: FileEntry, by key: FileSortKey) -> ComparisonResult {
    switch key {
    case .name:
        return lhs.name.localizedStandardCompare(rhs.name)
    case .modificationDate:
        return compareValues(lhs.modificationDate ?? .distantPast, rhs.modificationDate ?? .distantPast)
    case .size:
        return compareValues(lhs.fileSize ?? 0, rhs.fileSize ?? 0)
    case .kind:
        return kindText(lhs).localizedStandardCompare(kindText(rhs))
    }
}

private func kindText(_ entry: FileEntry) -> String {
    entry.contentType?.localizedDescription ?? entry.url.pathExtension.uppercased()
}

private func compareValues<T: Comparable>(_ lhs: T, _ rhs: T) -> ComparisonResult {
    if lhs == rhs { return .orderedSame }
    return lhs < rhs ? .orderedAscending : .orderedDescending
}
