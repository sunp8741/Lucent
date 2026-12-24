import CoreFoundation
import Foundation

/// 与 `NSString.localizedStandardCompare` 完全一致的 CoreFoundation 比较标志（必须包含 `.compareNonliteral`
/// 以与 Foundation 默认非字面匹配对齐，确保重音字符、长数字串、CJK 及全半角在所有区域设置下 100% 一致）。
private let standardCompareFlags: CFStringCompareFlags = [
    .compareCaseInsensitive,
    .compareLocalized,
    .compareNumerically,
    .compareWidthInsensitive,
    .compareForcedOrdering,
    .compareNonliteral
]

@inline(__always)
private func cfStandardCompare(
    _ lhs: CFString,
    _ lhsLen: CFIndex,
    _ rhs: CFString,
    _ locale: CFLocale?
) -> CFComparisonResult {
    CFStringCompareWithOptionsAndLocale(
        lhs,
        rhs,
        CFRange(location: 0, length: lhsLen),
        standardCompareFlags,
        locale
    )
}

/// 文件夹始终排在文件之前，排序方向只作用于同一分组内部。
/// 主键相等时按名称升序兜底，保证顺序稳定。
func sortFileEntries(_ entries: [FileEntry], by descriptor: FileSortDescriptor) -> [FileEntry] {
    let count = entries.count
    guard count > 1 else { return entries }
    let ascending = descriptor.ascending
    let locale = CFLocaleCopyCurrent()

    var isDirs = [Bool](repeating: false, count: count)
    var cfNames: [CFString] = []
    cfNames.reserveCapacity(count)
    var nameLens = [CFIndex](repeating: 0, count: count)

    for i in 0..<count {
        let entry = entries[i]
        isDirs[i] = entry.isBrowsableDirectory
        let cf = entry.name as CFString
        cfNames.append(cf)
        nameLens[i] = CFStringGetLength(cf)
    }

    var indices = Array(0..<count)

    // 使用 withExtendedLifetime(cfNames) + Unmanaged.passUnretained 避免在 O(N log N) 比较器内
    // 对 CFString 做 60 万次 ARC retain/release，完全零语义差异。
    let rawNames = cfNames.map { Unmanaged.passUnretained($0) }

    withExtendedLifetime(cfNames) {
        switch descriptor.key {
        case .name:
            indices.sort { l, r in
                let ld = isDirs[l]
                let rd = isDirs[r]
                if ld != rd { return ld }
                let ordered = cfStandardCompare(
                    rawNames[l].takeUnretainedValue(),
                    nameLens[l],
                    rawNames[r].takeUnretainedValue(),
                    locale
                )
                return ascending ? ordered == .compareLessThan : ordered == .compareGreaterThan
            }

        case .modificationDate:
            var dates = [TimeInterval](repeating: 0, count: count)
            for i in 0..<count {
                dates[i] = (entries[i].modificationDate ?? .distantPast).timeIntervalSinceReferenceDate
            }
            indices.sort { l, r in
                let ld = isDirs[l]
                let rd = isDirs[r]
                if ld != rd { return ld }
                let lt = dates[l]
                let rt = dates[r]
                if lt != rt {
                    return ascending ? lt < rt : lt > rt
                }
                return cfStandardCompare(
                    rawNames[l].takeUnretainedValue(),
                    nameLens[l],
                    rawNames[r].takeUnretainedValue(),
                    locale
                ) == .compareLessThan
            }

        case .size:
            var sizes = [Int64](repeating: 0, count: count)
            for i in 0..<count {
                sizes[i] = entries[i].fileSize ?? 0
            }
            indices.sort { l, r in
                let ld = isDirs[l]
                let rd = isDirs[r]
                if ld != rd { return ld }
                let ls = sizes[l]
                let rs = sizes[r]
                if ls != rs {
                    return ascending ? ls < rs : ls > rs
                }
                return cfStandardCompare(
                    rawNames[l].takeUnretainedValue(),
                    nameLens[l],
                    rawNames[r].takeUnretainedValue(),
                    locale
                ) == .compareLessThan
            }

        case .kind:
            // Schwartzian 预提取本地化种类键 + 进程级 UTType 描述缓存，
            // 并把唯一种类名预先排序映射为紧凑整型秩（通常仅 ~15-50 种），把 O(N log N) 的字符串比较降为 O(1) 整型比较。
            var uniqueMap: [String: Int] = [:]
            var uniqueList: [String] = []
            var rawKindIDs = [Int](repeating: 0, count: count)

            for i in 0..<count {
                let kt = kindText(entries[i])
                if let existing = uniqueMap[kt] {
                    rawKindIDs[i] = existing
                } else {
                    let id = uniqueList.count
                    uniqueMap[kt] = id
                    uniqueList.append(kt)
                    rawKindIDs[i] = id
                }
            }

            let uniqueCount = uniqueList.count
            var uniqueCF: [CFString] = []
            uniqueCF.reserveCapacity(uniqueCount)
            var uniqueLens = [CFIndex](repeating: 0, count: uniqueCount)
            for i in 0..<uniqueCount {
                let cf = uniqueList[i] as CFString
                uniqueCF.append(cf)
                uniqueLens[i] = CFStringGetLength(cf)
            }
            var sortedUniqueOrder = Array(0..<uniqueCount)
            sortedUniqueOrder.sort { a, b in
                cfStandardCompare(uniqueCF[a], uniqueLens[a], uniqueCF[b], locale) == .compareLessThan
            }
            var rankByRawID = [Int](repeating: 0, count: uniqueCount)
            var currentRank = 0
            for pos in 0..<uniqueCount {
                let id = sortedUniqueOrder[pos]
                if pos > 0 {
                    let prevID = sortedUniqueOrder[pos - 1]
                    if cfStandardCompare(uniqueCF[prevID], uniqueLens[prevID], uniqueCF[id], locale) != .compareEqualTo {
                        currentRank += 1
                    }
                }
                rankByRawID[id] = currentRank
            }
            var kindRanks = [Int](repeating: 0, count: count)
            for i in 0..<count {
                kindRanks[i] = rankByRawID[rawKindIDs[i]]
            }

            indices.sort { l, r in
                let ld = isDirs[l]
                let rd = isDirs[r]
                if ld != rd { return ld }
                let lr = kindRanks[l]
                let rr = kindRanks[r]
                if lr != rr {
                    return ascending ? lr < rr : lr > rr
                }
                return cfStandardCompare(
                    rawNames[l].takeUnretainedValue(),
                    nameLens[l],
                    rawNames[r].takeUnretainedValue(),
                    locale
                ) == .compareLessThan
            }
        }
    }

    var sorted: [FileEntry] = []
    sorted.reserveCapacity(count)
    for idx in indices {
        sorted.append(entries[idx])
    }
    return sorted
}

private func kindText(_ entry: FileEntry) -> String {
    if let contentType = entry.contentType,
       let description = UTTypeCache.localizedDescription(for: contentType) {
        return description
    }
    return (entry.name as NSString).pathExtension.uppercased()
}
