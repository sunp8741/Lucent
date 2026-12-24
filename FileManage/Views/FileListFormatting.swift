import Foundation

private final class FileListFormatterCache: @unchecked Sendable {
    static let shared = FileListFormatterCache()

    private let lock = NSLock()
    private let byteFormatter: ByteCountFormatter
    private let timeFormatter: DateFormatter
    private let shortDateFormatter: DateFormatter
    private let absoluteDateFormatter: DateFormatter

    // 缓存当前「今天/昨天」起止时间戳，避免 20k 行循环内每行调 Calendar.isDate / date(byAdding:)。
    private var cachedTodayStart: TimeInterval = .nan
    private var cachedTomorrowStart: TimeInterval = .nan
    private var cachedYesterdayStart: TimeInterval = .nan
    private var cachedTimeZone: TimeZone = .autoupdatingCurrent
    private var shortDateByLocalDay: [Int64: String] = [:]
    private var minuteTextByEpochMinute: [Int64: String] = [:]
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

        let sdf = DateFormatter()
        sdf.locale = .autoupdatingCurrent
        sdf.calendar = .autoupdatingCurrent
        sdf.setLocalizedDateFormatFromTemplate("yMd")
        self.shortDateFormatter = sdf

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
        shortDateFormatter.timeZone = tz
        shortDateFormatter.setLocalizedDateFormatFromTemplate("yMd")
        absoluteDateFormatter.timeZone = tz
        cachedTodayStart = .nan
        cachedTomorrowStart = .nan
        cachedYesterdayStart = .nan
        shortDateByLocalDay.removeAll()
        minuteTextByEpochMinute.removeAll()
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

    func formatDate(_ date: Date, style: DateFormatStyle, now: Date) -> String {
        lock.lock()
        defer { lock.unlock() }
        let dateTS = date.timeIntervalSinceReferenceDate
        switch style {
        case .relative:
            let nowTS = now.timeIntervalSinceReferenceDate
            if !(nowTS >= cachedTodayStart && nowTS < cachedTomorrowStart) {
                let cal = Calendar.autoupdatingCurrent
                let todayStart = cal.startOfDay(for: now)
                cachedTodayStart = todayStart.timeIntervalSinceReferenceDate
                cachedTomorrowStart = (cal.date(byAdding: .day, value: 1, to: todayStart) ?? todayStart.addingTimeInterval(86_400)).timeIntervalSinceReferenceDate
                cachedYesterdayStart = (cal.date(byAdding: .day, value: -1, to: todayStart) ?? todayStart.addingTimeInterval(-86_400)).timeIntervalSinceReferenceDate
            }
            if dateTS >= cachedTodayStart && dateTS < cachedTomorrowStart {
                return "今天 \(cachedTimeText(for: date, ts: dateTS))"
            }
            if dateTS >= cachedYesterdayStart && dateTS < cachedTodayStart {
                return "昨天 \(cachedTimeText(for: date, ts: dateTS))"
            }
            let localSeconds = dateTS + Double(cachedTimeZone.secondsFromGMT(for: date))
            let dayKey = Int64(floor(localSeconds / 86_400.0))
            if let cached = shortDateByLocalDay[dayKey] {
                return cached
            }
            let formatted = shortDateFormatter.string(from: date)
            if shortDateByLocalDay.count >= 2048 {
                shortDateByLocalDay.removeAll(keepingCapacity: true)
            }
            shortDateByLocalDay[dayKey] = formatted
            return formatted
        case .absolute:
            return absoluteDateFormatter.string(from: date)
        }
    }

    private func cachedTimeText(for date: Date, ts: TimeInterval) -> String {
        let localSeconds = ts + Double(cachedTimeZone.secondsFromGMT(for: date))
        let minuteKey = Int64(floor(localSeconds / 60.0))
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
    if entry.isBrowsableDirectory { return "文件夹" }
    if let contentType = entry.contentType,
       let description = UTTypeCache.localizedDescription(for: contentType) {
        return description
    }
    let ext = (entry.name as NSString).pathExtension
    return ext.isEmpty ? "文件" : ext.uppercased()
}

func listDateText(
    _ date: Date?,
    style: DateFormatStyle = .relative,
    now: Date = .now
) -> String {
    guard let date else { return "--" }
    return FileListFormatterCache.shared.formatDate(date, style: style, now: now)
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
