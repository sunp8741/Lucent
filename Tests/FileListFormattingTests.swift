import Foundation
import UniformTypeIdentifiers

@main
enum FileListFormattingTests {
    static func main() {
        let cal = Calendar(identifier: .gregorian)
        let now = cal.date(from: DateComponents(year: 2026, month: 11, day: 1, hour: 12, minute: 0))!

        assert(listDateText(nil, now: now) == "--", "无日期显示 --")
        assert(listDateText(now, now: now).hasPrefix("今天"), "当天应显示今天")
        assert(listDateText(cal.date(byAdding: .day, value: -1, to: now)!, now: now).hasPrefix("昨天"),
               "前一天应显示昨天")
        let old = cal.date(from: DateComponents(year: 2025, month: 3, day: 4))!
        assert(listDateText(old, now: now).contains("2025"), "更早应显示年份")

        let folder = FileEntry(
            url: URL(fileURLWithPath: "/tmp/dir"),
            name: "dir", isDirectory: true, isPackage: false, isHidden: false,
            fileSize: nil, modificationDate: nil, contentType: .folder
        )
        assert(listSizeText(for: folder) == "--", "文件夹大小显示 --")

        let file = FileEntry(
            url: URL(fileURLWithPath: "/tmp/a.txt"),
            name: "a.txt", isDirectory: false, isPackage: false, isHidden: false,
            fileSize: 2048, modificationDate: nil, contentType: .plainText
        )
        assert(!listSizeText(for: file).isEmpty, "文件应有大小文本")
        assert(listSizeText(for: file) != "--", "文件不显示 --")
        assert(!listKindText(for: file).isEmpty, "文件应有种类文本")

        assert(iconCellSize(for: .small) == 88, "小图标单元格 88")
        assert(iconCellSize(for: .medium) == 112, "中图标单元格 112")
        assert(iconCellSize(for: .large) == 144, "大图标单元格 144")

        print("FileListFormattingTests passed")
    }
}
