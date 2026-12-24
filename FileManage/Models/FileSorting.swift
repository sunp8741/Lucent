import CoreFoundation
import Darwin
import Foundation

private let standardCompareFlags: CFStringCompareFlags = [
    .compareCaseInsensitive,
    .compareLocalized,
    .compareNumerically,
    .compareWidthInsensitive,
    .compareForcedOrdering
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

/// 缓存当前语言环境下可打印 ASCII 字符（0x20...0x7E）的大小写无关主排序秩。
/// 仅在无 ASCII 双字符缩合的语言（en/zh/ja/ko）启用快速比较；
/// 任何非 ASCII、大小写差异或前导零差异均回退 `CFStringCompareWithOptionsAndLocale`，保证 100% 语义一致。
private final class ASCIICollationCache: @unchecked Sendable {
    static let shared = ASCIICollationCache()

    struct Snapshot: Sendable {
        let enabled: Bool
        let ciRank: [UInt8]
    }

    private let lock = NSLock()
    private var cached: Snapshot?
    private var observer: NSObjectProtocol?

    private init() {
        observer = NotificationCenter.default.addObserver(
            forName: NSLocale.currentLocaleDidChangeNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            self?.invalidate()
        }
    }

    private func invalidate() {
        lock.lock()
        cached = nil
        lock.unlock()
    }

    func current() -> Snapshot {
        lock.lock()
        if let cached {
            lock.unlock()
            return cached
        }
        lock.unlock()

        let lang = Locale.current.language.languageCode?.identifier ?? ""
        let supported = lang == "en" || lang == "zh" || lang == "ja" || lang == "ko" || lang.isEmpty
        let snapshot: Snapshot
        if supported {
            let locale = CFLocaleCopyCurrent()
            let asciiChars: [UInt8] = Array(32...126)
            let charCFs: [CFString] = asciiChars.map { String(UnicodeScalar($0)) as CFString }
            var order = Array(0..<asciiChars.count)
            order.sort { a, b in
                cfStandardCompare(charCFs[a], 1, charCFs[b], locale) == .compareLessThan
            }
            var rank = [UInt8](repeating: 0, count: 128)
            for (pos, idx) in order.enumerated() {
                rank[Int(asciiChars[idx])] = UInt8(pos + 1)
            }
            for upper in 65...90 {
                rank[upper] = rank[upper + 32]
            }
            snapshot = Snapshot(enabled: true, ciRank: rank)
        } else {
            snapshot = Snapshot(enabled: false, ciRank: [])
        }

        lock.lock()
        cached = snapshot
        lock.unlock()
        return snapshot
    }
}

/// 纯 ASCII 数值感知主秩快速比较：
/// 返回 -1（lhs < rhs）、+1（lhs > rhs）、0（完全相等）或 `Int.min`（遇到大小写/前导零等细微平局，需回退 CoreFoundation）。
@inline(__always)
private func fastASCIINumericCompare(
    _ base: UnsafePointer<UInt8>,
    _ o1: Int, _ n1: Int,
    _ o2: Int, _ n2: Int,
    _ ciRank: UnsafePointer<UInt8>
) -> Int {
    var i = 0
    var j = 0
    var hasSubtleTie = false
    while i < n1 && j < n2 {
        let ca = base[o1 + i]
        let cb = base[o2 + j]
        if ca >= 48 && ca <= 57 && cb >= 48 && cb <= 57 {
            let s1 = i
            let s2 = j
            while i < n1 && base[o1 + i] == 48 { i += 1 }
            while j < n2 && base[o2 + j] == 48 { j += 1 }
            let z1 = i
            let z2 = j
            while i < n1 && base[o1 + i] >= 48 && base[o1 + i] <= 57 { i += 1 }
            while j < n2 && base[o2 + j] >= 48 && base[o2 + j] <= 57 { j += 1 }
            let d1 = i - z1
            let d2 = j - z2
            if d1 != d2 { return d1 < d2 ? -1 : 1 }
            var k = 0
            while k < d1 {
                let b1 = base[o1 + z1 + k]
                let b2 = base[o2 + z2 + k]
                if b1 != b2 { return b1 < b2 ? -1 : 1 }
                k += 1
            }
            if (i - s1) != (j - s2) {
                hasSubtleTie = true
            }
        } else {
            let ra = ciRank[Int(ca)]
            let rb = ciRank[Int(cb)]
            if ra != rb { return ra < rb ? -1 : 1 }
            if ca != cb {
                hasSubtleTie = true
            }
            i += 1
            j += 1
        }
    }
    if i != n1 || j != n2 {
        return i == n1 ? -1 : 1
    }
    return hasSubtleTie ? Int.min : 0
}

/// 文件夹始终排在文件之前，排序方向只作用于同一分组内部。
/// 主键相等时按名称升序兜底，保证顺序稳定。
func sortFileEntries(_ entries: [FileEntry], by descriptor: FileSortDescriptor) -> [FileEntry] {
    let count = entries.count
    guard count > 1 else { return entries }
    let ascending = descriptor.ascending
    let locale = CFLocaleCopyCurrent()
    let asciiSnapshot = ASCIICollationCache.shared.current()

    var isDirs = [Bool](repeating: false, count: count)
    var cfNames: [CFString?] = Array(repeating: nil, count: count)
    var nameLens = [CFIndex](repeating: 0, count: count)

    // 连续扁平 UTF-8 缓冲区：
    // - 纯 ASCII 文件名（asciiTailStart == 0）直接走快速数值感知比较；
    // - 带相同中文/Unicode 前缀后接纯 ASCII 尾段的文件名（如「设计文档_19942_v1.pdf」vs「设计文档_19945_v4.ts」）
    //   在前缀字节完全相等时同样直接走尾段纯 ASCII 比较，避免反复进入 CoreFoundation/ICU。
    var flatBytes: [UInt8] = []
    var offsets = [Int32](repeating: 0, count: count)
    var lengths = [Int32](repeating: 0, count: count)
    var asciiTailStarts = [Int32](repeating: 0, count: count)

    if asciiSnapshot.enabled {
        flatBytes.reserveCapacity(count * 28)
        for i in 0..<count {
            let entry = entries[i]
            isDirs[i] = entry.isBrowsableDirectory
            let start = flatBytes.count
            offsets[i] = Int32(start)
            var lastNonASCIIEnd = 0
            var pos = 0
            for b in entry.name.utf8 {
                if b < 32 || b > 126 {
                    lastNonASCIIEnd = pos + 1
                }
                flatBytes.append(b)
                pos += 1
            }
            lengths[i] = Int32(pos)
            asciiTailStarts[i] = Int32(lastNonASCIIEnd)
            if lastNonASCIIEnd > 0 {
                let cf = entry.name as CFString
                cfNames[i] = cf
                nameLens[i] = CFStringGetLength(cf)
            }
        }
    } else {
        for i in 0..<count {
            let entry = entries[i]
            isDirs[i] = entry.isBrowsableDirectory
            let cf = entry.name as CFString
            cfNames[i] = cf
            nameLens[i] = CFStringGetLength(cf)
        }
    }

    @inline(__always)
    func compareName(
        _ l: Int, _ r: Int,
        flatPtr: UnsafePointer<UInt8>?,
        offBuf: UnsafeBufferPointer<Int32>,
        lenBuf: UnsafeBufferPointer<Int32>,
        tailBuf: UnsafeBufferPointer<Int32>,
        ciPtr: UnsafePointer<UInt8>?
    ) -> Int {
        if let flatPtr, let ciPtr {
            let tL = Int(tailBuf[l])
            let tR = Int(tailBuf[r])
            if tL == tR {
                let oL = Int(offBuf[l])
                let oR = Int(offBuf[r])
                if tL == 0 || memcmp(flatPtr + oL, flatPtr + oR, tL) == 0 {
                    let res = fastASCIINumericCompare(
                        flatPtr,
                        oL + tL, Int(lenBuf[l]) - tL,
                        oR + tR, Int(lenBuf[r]) - tR,
                        ciPtr
                    )
                    if res != Int.min { return res }
                }
            }
        }
        let cfL: CFString
        let cfLLen: CFIndex
        if let existing = cfNames[l] {
            cfL = existing
            cfLLen = nameLens[l]
        } else {
            cfL = entries[l].name as CFString
            cfLLen = CFStringGetLength(cfL)
            cfNames[l] = cfL
            nameLens[l] = cfLLen
        }
        let cfR: CFString
        if let existing = cfNames[r] {
            cfR = existing
        } else {
            cfR = entries[r].name as CFString
            cfNames[r] = cfR
            nameLens[r] = CFStringGetLength(cfR)
        }
        let ordered = cfStandardCompare(cfL, cfLLen, cfR, locale)
        switch ordered {
        case .compareLessThan: return -1
        case .compareGreaterThan: return 1
        default: return 0
        }
    }

    var indices = Array(0..<count)

    let runWithBuffers = { (body: (UnsafeBufferPointer<Bool>, UnsafePointer<UInt8>?, UnsafeBufferPointer<Int32>, UnsafeBufferPointer<Int32>, UnsafeBufferPointer<Int32>, UnsafePointer<UInt8>?) -> Void) in
        isDirs.withUnsafeBufferPointer { dirBuf in
            flatBytes.withUnsafeBufferPointer { fb in
                offsets.withUnsafeBufferPointer { ob in
                    lengths.withUnsafeBufferPointer { lb in
                        asciiTailStarts.withUnsafeBufferPointer { tb in
                            asciiSnapshot.ciRank.withUnsafeBufferPointer { cib in
                                body(dirBuf, fb.baseAddress, ob, lb, tb, cib.baseAddress)
                            }
                        }
                    }
                }
            }
        }
    }

    switch descriptor.key {
    case .name:
        runWithBuffers { dirBuf, flatPtr, ob, lb, tb, ciPtr in
            indices.sort { l, r in
                let ld = dirBuf[l]
                let rd = dirBuf[r]
                if ld != rd { return ld }
                let ord = compareName(l, r, flatPtr: flatPtr, offBuf: ob, lenBuf: lb, tailBuf: tb, ciPtr: ciPtr)
                return ascending ? ord < 0 : ord > 0
            }
        }

    case .modificationDate:
        var dates = [TimeInterval](repeating: 0, count: count)
        for i in 0..<count {
            dates[i] = (entries[i].modificationDate ?? .distantPast).timeIntervalSinceReferenceDate
        }
        dates.withUnsafeBufferPointer { dateBuf in
            runWithBuffers { dirBuf, flatPtr, ob, lb, tb, ciPtr in
                indices.sort { l, r in
                    let ld = dirBuf[l]
                    let rd = dirBuf[r]
                    if ld != rd { return ld }
                    let lt = dateBuf[l]
                    let rt = dateBuf[r]
                    if lt != rt {
                        return ascending ? lt < rt : lt > rt
                    }
                    return compareName(l, r, flatPtr: flatPtr, offBuf: ob, lenBuf: lb, tailBuf: tb, ciPtr: ciPtr) < 0
                }
            }
        }

    case .size:
        var sizes = [Int64](repeating: 0, count: count)
        for i in 0..<count {
            sizes[i] = entries[i].fileSize ?? 0
        }
        sizes.withUnsafeBufferPointer { sizeBuf in
            runWithBuffers { dirBuf, flatPtr, ob, lb, tb, ciPtr in
                indices.sort { l, r in
                    let ld = dirBuf[l]
                    let rd = dirBuf[r]
                    if ld != rd { return ld }
                    let ls = sizeBuf[l]
                    let rs = sizeBuf[r]
                    if ls != rs {
                        return ascending ? ls < rs : ls > rs
                    }
                    return compareName(l, r, flatPtr: flatPtr, offBuf: ob, lenBuf: lb, tailBuf: tb, ciPtr: ciPtr) < 0
                }
            }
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

        kindRanks.withUnsafeBufferPointer { rankBuf in
            runWithBuffers { dirBuf, flatPtr, ob, lb, tb, ciPtr in
                indices.sort { l, r in
                    let ld = dirBuf[l]
                    let rd = dirBuf[r]
                    if ld != rd { return ld }
                    let lr = rankBuf[l]
                    let rr = rankBuf[r]
                    if lr != rr {
                        return ascending ? lr < rr : lr > rr
                    }
                    return compareName(l, r, flatPtr: flatPtr, offBuf: ob, lenBuf: lb, tailBuf: tb, ciPtr: ciPtr) < 0
                }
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
