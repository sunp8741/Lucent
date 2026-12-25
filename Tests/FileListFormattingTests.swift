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

        // 紧凑日期格式
        let compactOld = listDateText(old, compact: true, now: now)
        assert(compactOld.contains("2025") && !compactOld.contains("年"), "紧凑日期应使用短数字格式，实际：\(compactOld)")
        assert(listDateText(now, compact: true, now: now).hasPrefix("今天"), "紧凑日期当天应显示今天")

        // 双栏宽度分配：永不溢出容器
        let normalSplit = DualPaneSplitLayout.compute(totalWidth: 697, splitRatio: 0.5, dividerWidth: 1, preferredMinPaneWidth: 220)
        assert(abs((normalSplit.leftWidth + normalSplit.dividerWidth + normalSplit.rightWidth) - 697) < 0.001, "常规双栏总宽必须等于容器宽")
        assert(normalSplit.leftWidth == 348 && normalSplit.rightWidth == 348, "均分宽度应各为 348")

        let narrowSplit = DualPaneSplitLayout.compute(totalWidth: 366, splitRatio: 0.5, dividerWidth: 1, preferredMinPaneWidth: 220)
        assert(abs((narrowSplit.leftWidth + narrowSplit.dividerWidth + narrowSplit.rightWidth) - 366) < 0.001, "极窄容器双栏总宽仍必须等于容器宽")
        assert(narrowSplit.leftWidth <= 183 && narrowSplit.rightWidth <= 183, "极窄容器应等比缩减，不得溢出")

        let extremeRatio = DualPaneSplitLayout.compute(totalWidth: 697, splitRatio: 0.95, dividerWidth: 1, preferredMinPaneWidth: 220)
        assert(extremeRatio.rightWidth >= 220, "极端比例下右栏仍应满足最小宽")
        assert(abs((extremeRatio.leftWidth + extremeRatio.dividerWidth + extremeRatio.rightWidth) - 697) < 0.001)

        // 列表响应式列布局：4档显隐 + 永不溢出容器
        let wideCols = FileListColumnLayout.compute(availableWidth: 640, preferredDateWidth: 140, preferredSizeWidth: 84, preferredKindWidth: 110)
        assert(wideCols.showsDate && wideCols.showsSize && wideCols.showsKind, "宽屏应显示全部4列")
        assert(!wideCols.usesCompactDate, "宽屏无需紧凑日期")

        let mediumCols = FileListColumnLayout.compute(availableWidth: 440, preferredDateWidth: 140, preferredSizeWidth: 84, preferredKindWidth: 110)
        assert(mediumCols.showsDate && mediumCols.showsSize && !mediumCols.showsKind, "中等栏宽应自动隐藏种类列")
        assert(mediumCols.usesCompactDate, "440pt 应启用紧凑日期")
        let mediumFixed = 20 + CGFloat(mediumCols.visibleHandleCount) * 7 + mediumCols.dateWidth + mediumCols.sizeWidth
        assert(440 - mediumFixed >= 189, "中等栏宽应为名称列保留足够空间，实际剩余：\(440 - mediumFixed)")

        let dualWithInspectorCols = FileListColumnLayout.compute(availableWidth: 348, preferredDateWidth: 140, preferredSizeWidth: 84, preferredKindWidth: 110)
        assert(!dualWithInspectorCols.showsDate && dualWithInspectorCols.showsSize && !dualWithInspectorCols.showsKind, "双栏+简介典型宽度应仅保留名称+大小")
        let dualFixed = 20 + CGFloat(dualWithInspectorCols.visibleHandleCount) * 7 + dualWithInspectorCols.sizeWidth
        assert(348 - dualFixed >= 230, "双栏+简介时名称列应宽敞可读，实际剩余：\(348 - dualFixed)")

        let tinyCols = FileListColumnLayout.compute(availableWidth: 220, preferredDateWidth: 140, preferredSizeWidth: 84, preferredKindWidth: 110)
        assert(!tinyCols.showsDate && !tinyCols.showsSize && !tinyCols.showsKind, "极窄栏宽应仅保留名称列")

        print("FileListFormattingTests passed")
    }
}
