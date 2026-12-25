import Foundation

private final class FileListFormatterCache: @unchecked Sendable {
    static let shared = FileListFormatterCache()

    private let lock = NSLock()
    private let byteFormatter: ByteCountFormatter
    private let timeFormatter: DateFormatter
    private let compactTimeFormatter: DateFormatter
    private let shortDateFormatter: DateFormatter
    private let compactDateFormatter: DateFormatter
    private let absoluteDateFormatter: DateFormatter

    // 缓存当前「今天/昨天」起止时间戳，避免 20k 行循环内每行调 Calendar.isDate / date(byAdding:)。
    private var cachedTodayStart: TimeInterval = .nan
    private var cachedTomorrowStart: TimeInterval = .nan
    private var cachedYesterdayStart: TimeInterval = .nan
    private var cachedTimeZone: TimeZone = .autoupdatingCurrent
    private var shortDateByLocalDay: [Int64: String] = [:]
    private var compactDateByLocalDay: [Int64: String] = [:]
    private var minuteTextByEpochMinute: [Int64: String] = [:]
    private var compactMinuteTextByEpochMinute: [Int64: String] = [:]
    private var byteCountCache: [Int64: String] = [:]
    private var observers: [NSObjectProtocol] = []

    private init() {
        let bf = ByteCountFormatter()
        bf.countStyle = .file
        self.byteFormatter = bf

        let tf = DateFormatter()
        tf.locale = .autoupdatingCurrent
        tf.calendar = .autoupdatingCurrent
        tf.setLocalizedDateFormatFromTemplate("jm")
        self.timeFormatter = tf

        let ctf = DateFormatter()
        ctf.locale = .autoupdatingCurrent
        ctf.calendar = .autoupdatingCurrent
        ctf.dateFormat = "HH:mm"
        self.compactTimeFormatter = ctf

        let sdf = DateFormatter()
        sdf.locale = .autoupdatingCurrent
        sdf.calendar = .autoupdatingCurrent
        sdf.setLocalizedDateFormatFromTemplate("yMd")
        self.shortDateFormatter = sdf

        let cdf = DateFormatter()
        cdf.locale = .autoupdatingCurrent
        cdf.calendar = .autoupdatingCurrent
        cdf.dateFormat = "yyyy/MM/dd"
        self.compactDateFormatter = cdf

        let adf = DateFormatter()
        adf.locale = .autoupdatingCurrent
        adf.calendar = .autoupdatingCurrent
        adf.dateFormat = "yyyy/MM/dd HH:mm"
        self.absoluteDateFormatter = adf

        let nc = NotificationCenter.default
        let invalidate: @Sendable (Notification) -> Void = { [weak self] _ in
            self?.resetForEnvironmentChange()
        }
        observers.append(nc.addObserver(forName: NSLocale.currentLocaleDidChangeNotification, object: nil, queue: nil, using: invalidate))
        observers.append(nc.addObserver(forName: .NSSystemTimeZoneDidChange, object: nil, queue: nil, using: invalidate))
    }

    private func resetForEnvironmentChange() {
        lock.lock()
        let tz = TimeZone.autoupdatingCurrent
        cachedTimeZone = tz
        timeFormatter.timeZone = tz
        timeFormatter.setLocalizedDateFormatFromTemplate("jm")
        compactTimeFormatter.timeZone = tz
        shortDateFormatter.timeZone = tz
        shortDateFormatter.setLocalizedDateFormatFromTemplate("yMd")
        compactDateFormatter.timeZone = tz
        absoluteDateFormatter.timeZone = tz
        cachedTodayStart = .nan
        cachedTomorrowStart = .nan
        cachedYesterdayStart = .nan
        shortDateByLocalDay.removeAll()
        compactDateByLocalDay.removeAll()
        minuteTextByEpochMinute.removeAll()
        compactMinuteTextByEpochMinute.removeAll()
        byteCountCache.removeAll()
        lock.unlock()
    }

    func formatByteCount(_ bytes: Int64) -> String {
        lock.lock()
        defer { lock.unlock() }
        if let cached = byteCountCache[bytes] {
            return cached
        }
        let text = byteFormatter.string(fromByteCount: bytes)
        if byteCountCache.count >= 4096 {
            byteCountCache.removeAll(keepingCapacity: true)
        }
        byteCountCache[bytes] = text
        return text
    }

    func formatDate(_ date: Date, style: DateFormatStyle, compact: Bool, now: Date) -> String {
        lock.lock()
        defer { lock.unlock() }
        let dateTS = date.timeIntervalSinceReferenceDate
        if compact || style == .relative {
            let nowTS = now.timeIntervalSinceReferenceDate
            if !(nowTS >= cachedTodayStart && nowTS < cachedTomorrowStart) {
                let cal = Calendar.autoupdatingCurrent
                let todayStart = cal.startOfDay(for: now)
                cachedTodayStart = todayStart.timeIntervalSinceReferenceDate
                cachedTomorrowStart = (cal.date(byAdding: .day, value: 1, to: todayStart) ?? todayStart.addingTimeInterval(86_400)).timeIntervalSinceReferenceDate
                cachedYesterdayStart = (cal.date(byAdding: .day, value: -1, to: todayStart) ?? todayStart.addingTimeInterval(-86_400)).timeIntervalSinceReferenceDate
            }
            if dateTS >= cachedTodayStart && dateTS < cachedTomorrowStart {
                let timeText = cachedTimeText(for: date, ts: dateTS, compact: compact)
                return String(localized: "今天 \(timeText)")
            }
            if dateTS >= cachedYesterdayStart && dateTS < cachedTodayStart {
                let timeText = cachedTimeText(for: date, ts: dateTS, compact: compact)
                return String(localized: "昨天 \(timeText)")
            }
            let localSeconds = dateTS + Double(cachedTimeZone.secondsFromGMT(for: date))
            let dayKey = Int64(floor(localSeconds / 86_400.0))
            if compact {
                if let cached = compactDateByLocalDay[dayKey] {
                    return cached
                }
                let formatted = compactDateFormatter.string(from: date)
                if compactDateByLocalDay.count >= 2048 {
                    compactDateByLocalDay.removeAll(keepingCapacity: true)
                }
                compactDateByLocalDay[dayKey] = formatted
                return formatted
            }
            if let cached = shortDateByLocalDay[dayKey] {
                return cached
            }
            let formatted = shortDateFormatter.string(from: date)
            if shortDateByLocalDay.count >= 2048 {
                shortDateByLocalDay.removeAll(keepingCapacity: true)
            }
            shortDateByLocalDay[dayKey] = formatted
            return formatted
        }
        return absoluteDateFormatter.string(from: date)
    }

    private func cachedTimeText(for date: Date, ts: TimeInterval, compact: Bool) -> String {
        let localSeconds = ts + Double(cachedTimeZone.secondsFromGMT(for: date))
        let minuteKey = Int64(floor(localSeconds / 60.0))
        if compact {
            if let cached = compactMinuteTextByEpochMinute[minuteKey] {
                return cached
            }
            let formatted = compactTimeFormatter.string(from: date)
            if compactMinuteTextByEpochMinute.count >= 2048 {
                compactMinuteTextByEpochMinute.removeAll(keepingCapacity: true)
            }
            compactMinuteTextByEpochMinute[minuteKey] = formatted
            return formatted
        }
        if let cached = minuteTextByEpochMinute[minuteKey] {
            return cached
        }
        let formatted = timeFormatter.string(from: date)
        if minuteTextByEpochMinute.count >= 2048 {
            minuteTextByEpochMinute.removeAll(keepingCapacity: true)
        }
        minuteTextByEpochMinute[minuteKey] = formatted
        return formatted
    }
}

func listSizeText(for entry: FileEntry) -> String {
    guard !entry.isDirectory, let size = entry.fileSize else { return "--" }
    return FileListFormatterCache.shared.formatByteCount(size)
}

func listKindText(for entry: FileEntry) -> String {
    if entry.isBrowsableDirectory { return String(localized: "文件夹") }
    if let contentType = entry.contentType,
       let description = UTTypeCache.localizedDescription(for: contentType) {
        return description
    }
    let ext = (entry.name as NSString).pathExtension
    return ext.isEmpty ? String(localized: "文件") : ext.uppercased()
}

func listDateText(
    _ date: Date?,
    style: DateFormatStyle = .relative,
    compact: Bool = false,
    now: Date = .now
) -> String {
    guard let date else { return "--" }
    return FileListFormatterCache.shared.formatDate(date, style: style, compact: compact, now: now)
}

func formatByteCount(_ bytes: Int64) -> String {
    FileListFormatterCache.shared.formatByteCount(bytes)
}

func iconCellSize(for size: IconSize) -> CGFloat {
    switch size {
    case .small: 88
    case .medium: 112
    case .large: 144
    }
}

// MARK: - Responsive Layout Metrics

/// 双栏宽度分配结果：始终满足 `leftWidth + dividerWidth + rightWidth == totalWidth`，绝不溢出容器。
struct DualPaneSplitLayout: Equatable, Sendable {
    let leftWidth: CGFloat
    let dividerWidth: CGFloat
    let rightWidth: CGFloat
    let effectiveMinPaneWidth: CGFloat

    static func compute(
        totalWidth: CGFloat,
        splitRatio: CGFloat,
        dividerWidth: CGFloat = 1,
        preferredMinPaneWidth: CGFloat = 220
    ) -> DualPaneSplitLayout {
        let safeTotal = max(0, totalWidth)
        let safeDivider = min(safeTotal, max(0, dividerWidth))
        let usableWidth = max(0, safeTotal - safeDivider)
        let effectiveMin = min(max(0, preferredMinPaneWidth), usableWidth / 2)
        let clampedRatio = min(max(0, splitRatio), 1)
        let rawLeft = usableWidth * clampedRatio
        let maxLeft = max(effectiveMin, usableWidth - effectiveMin)
        let leftWidth = min(max(effectiveMin, rawLeft), maxLeft)
        let rightWidth = max(0, usableWidth - leftWidth)

        return DualPaneSplitLayout(
            leftWidth: leftWidth,
            dividerWidth: safeDivider,
            rightWidth: rightWidth,
            effectiveMinPaneWidth: effectiveMin
        )
    }
}

/// 列表视图响应式列宽与显隐计算：
/// 始终优先保证「名称」列可读宽度，随可用宽度收窄依次自动隐藏「种类」→「修改日期」→「大小」，
/// 并在每档宽度下严格限制固定列总宽，确保表头与行内容绝不溢出容器。
struct FileListColumnLayout: Equatable, Sendable {
    let showsDate: Bool
    let showsSize: Bool
    let showsKind: Bool
    let dateWidth: CGFloat
    let sizeWidth: CGFloat
    let kindWidth: CGFloat
    let usesCompactDate: Bool
    let availableFixedBudget: CGFloat

    var visibleHandleCount: Int {
        (showsDate ? 1 : 0) + (showsSize ? 1 : 0) + (showsKind ? 1 : 0)
    }

    static let kindThreshold: CGFloat = 520
    static let dateThreshold: CGFloat = 390
    static let sizeThreshold: CGFloat = 250
    static let compactDateThreshold: CGFloat = 460

    static let comfortableNameWidth: CGFloat = 190
    static let minColumnWidth: CGFloat = 60
    static let minDateWidth: CGFloat = 84

    static func compute(
        availableWidth: CGFloat,
        preferredDateWidth: CGFloat,
        preferredSizeWidth: CGFloat,
        preferredKindWidth: CGFloat,
        horizontalInset: CGFloat = 10,
        handleWidth: CGFloat = 7
    ) -> FileListColumnLayout {
        let width = max(0, availableWidth)
        let showsKind = width >= kindThreshold
        let showsDate = width >= dateThreshold
        let showsSize = width >= sizeThreshold
        let usesCompactDate = width < compactDateThreshold

        let handleCount = (showsDate ? 1 : 0) + (showsSize ? 1 : 0) + (showsKind ? 1 : 0)
        let chrome = horizontalInset * 2 + handleWidth * CGFloat(handleCount)
        let budget = max(0, width - chrome - comfortableNameWidth)

        if showsDate && showsSize && showsKind {
            let clamped = fitThreeColumns(
                date: max(minDateWidth, preferredDateWidth),
                size: max(minColumnWidth, preferredSizeWidth),
                kind: max(minColumnWidth, preferredKindWidth),
                budget: budget
            )
            return FileListColumnLayout(
                showsDate: true,
                showsSize: true,
                showsKind: true,
                dateWidth: clamped.date,
                sizeWidth: clamped.size,
                kindWidth: clamped.kind,
                usesCompactDate: usesCompactDate,
                availableFixedBudget: budget
            )
        } else if showsDate && showsSize {
            let clamped = fitTwoColumns(
                first: max(minDateWidth, preferredDateWidth),
                second: max(minColumnWidth, preferredSizeWidth),
                firstMin: minDateWidth,
                secondMin: minColumnWidth,
                budget: budget
            )
            return FileListColumnLayout(
                showsDate: true,
                showsSize: true,
                showsKind: false,
                dateWidth: clamped.first,
                sizeWidth: clamped.second,
                kindWidth: 0,
                usesCompactDate: usesCompactDate,
                availableFixedBudget: budget
            )
        } else if showsSize {
            let targetSize = max(minColumnWidth, preferredSizeWidth)
            let maxAllowed = max(minColumnWidth, budget)
            let finalSize = min(targetSize, maxAllowed)
            return FileListColumnLayout(
                showsDate: false,
                showsSize: true,
                showsKind: false,
                dateWidth: 0,
                sizeWidth: min(finalSize, max(0, width - chrome)),
                kindWidth: 0,
                usesCompactDate: true,
                availableFixedBudget: maxAllowed
            )
        } else {
            return FileListColumnLayout(
                showsDate: false,
                showsSize: false,
                showsKind: false,
                dateWidth: 0,
                sizeWidth: 0,
                kindWidth: 0,
                usesCompactDate: true,
                availableFixedBudget: 0
            )
        }
    }

    private static func fitThreeColumns(
        date: CGFloat,
        size: CGFloat,
        kind: CGFloat,
        budget: CGFloat
    ) -> (date: CGFloat, size: CGFloat, kind: CGFloat) {
        let total = date + size + kind
        guard total > budget, budget > 0 else {
            return (date, size, kind)
        }
        let minTotal = minDateWidth + minColumnWidth * 2
        if budget <= minTotal {
            let scale = budget / max(1, minTotal)
            return (minDateWidth * scale, minColumnWidth * scale, minColumnWidth * scale)
        }
        let excess = total - budget
        let shrinkableDate = max(0, date - minDateWidth)
        let shrinkableSize = max(0, size - minColumnWidth)
        let shrinkableKind = max(0, kind - minColumnWidth)
        let totalShrinkable = shrinkableDate + shrinkableSize + shrinkableKind
        guard totalShrinkable > 0 else {
            let scale = budget / total
            return (date * scale, size * scale, kind * scale)
        }
        let ratio = min(1, excess / totalShrinkable)
        return (
            date - shrinkableDate * ratio,
            size - shrinkableSize * ratio,
            kind - shrinkableKind * ratio
        )
    }

    private static func fitTwoColumns(
        first: CGFloat,
        second: CGFloat,
        firstMin: CGFloat,
        secondMin: CGFloat,
        budget: CGFloat
    ) -> (first: CGFloat, second: CGFloat) {
        let total = first + second
        guard total > budget, budget > 0 else {
            return (first, second)
        }
        let minTotal = firstMin + secondMin
        if budget <= minTotal {
            let scale = budget / max(1, minTotal)
            return (firstMin * scale, secondMin * scale)
        }
        let excess = total - budget
        let shrinkFirst = max(0, first - firstMin)
        let shrinkSecond = max(0, second - secondMin)
        let totalShrink = shrinkFirst + shrinkSecond
        guard totalShrink > 0 else {
            let scale = budget / total
            return (first * scale, second * scale)
        }
        let ratio = min(1, excess / totalShrink)
        return (
            first - shrinkFirst * ratio,
            second - shrinkSecond * ratio
        )
    }
}
