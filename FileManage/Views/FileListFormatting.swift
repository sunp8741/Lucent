import Foundation

func listSizeText(for entry: FileEntry) -> String {
    guard !entry.isDirectory, let size = entry.fileSize else { return "--" }
    return ByteCountFormatter.string(fromByteCount: size, countStyle: .file)
}

func listKindText(for entry: FileEntry) -> String {
    if entry.isBrowsableDirectory { return "文件夹" }
    if let description = entry.contentType?.localizedDescription { return description }
    let ext = entry.url.pathExtension
    return ext.isEmpty ? "文件" : ext.uppercased()
}

func listDateText(_ date: Date?, now: Date = .now) -> String {
    guard let date else { return "--" }
    let calendar = Calendar.current
    let time = date.formatted(.dateTime.hour().minute())
    if calendar.isDate(date, inSameDayAs: now) { return "今天 \(time)" }
    if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
       calendar.isDate(date, inSameDayAs: yesterday) {
        return "昨天 \(time)"
    }
    return date.formatted(.dateTime.year().month().day())
}

func iconCellSize(for size: IconSize) -> CGFloat {
    switch size {
    case .small: 88
    case .medium: 112
    case .large: 144
    }
}
