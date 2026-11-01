import Foundation
import UniformTypeIdentifiers

@main
enum ViewModeTests {
    static func main() {
        testSortByName()
        testSortByNameDescending()
        testSortByDate()
        testSortBySize()
        testSortByKind()
        testFoldersAlwaysFirst()
        testTieBreakIsStable()
        testAvailableViewModes()
        print("ViewModeTests passed")
    }

    static func testAvailableViewModes() {
        assert(availableViewModes(isDualPane: false) == [.icons, .list, .columns, .gallery],
               "非双栏应提供四种视图")
        assert(availableViewModes(isDualPane: true) == [.icons, .list, .gallery],
               "双栏应隐藏分栏视图")
        assert(modeShortcutIndex(.icons) == 1, "图标视图快捷键编号 1")
        assert(modeShortcutIndex(.list) == 2, "列表视图快捷键编号 2")
        assert(modeShortcutIndex(.columns) == 3, "分栏视图快捷键编号 3")
        assert(modeShortcutIndex(.gallery) == 4, "画廊视图快捷键编号 4")
    }

    static func entry(
        _ name: String,
        dir: Bool = false,
        size: Int64? = nil,
        date: Date? = nil,
        type: UTType? = nil
    ) -> FileEntry {
        FileEntry(
            url: URL(fileURLWithPath: "/tmp/\(name)"),
            name: name,
            isDirectory: dir,
            isPackage: false,
            isHidden: false,
            fileSize: dir ? nil : size,
            modificationDate: date,
            contentType: dir ? .folder : type
        )
    }

    static func testSortByName() {
        let items = [entry("b.txt"), entry("A.txt"), entry("c.txt")]
        let sorted = sortFileEntries(items, by: FileSortDescriptor(key: .name, ascending: true))
        assert(sorted.map(\.name) == ["A.txt", "b.txt", "c.txt"], "名称升序错误：\(sorted.map(\.name))")

        // 中文与数字混排必须走本地化比较，而不是码位比较
        let mixed = [entry("文件10.txt"), entry("文件2.txt"), entry("文件1.txt")]
        let sortedMixed = sortFileEntries(mixed, by: FileSortDescriptor(key: .name, ascending: true))
        assert(sortedMixed.map(\.name) == ["文件1.txt", "文件2.txt", "文件10.txt"],
               "本地化名称排序错误：\(sortedMixed.map(\.name))")
    }

    static func testSortByNameDescending() {
        let items = [entry("b.txt"), entry("A.txt"), entry("c.txt")]
        let sorted = sortFileEntries(items, by: FileSortDescriptor(key: .name, ascending: false))
        assert(sorted.map(\.name) == ["c.txt", "b.txt", "A.txt"], "名称降序错误：\(sorted.map(\.name))")
    }

    static func testSortByDate() {
        let old = Date(timeIntervalSince1970: 1000)
        let new = Date(timeIntervalSince1970: 2000)
        let items = [entry("new", date: new), entry("old", date: old)]
        let asc = sortFileEntries(items, by: FileSortDescriptor(key: .modificationDate, ascending: true))
        assert(asc.map(\.name) == ["old", "new"], "日期升序应为旧在前")
        let desc = sortFileEntries(items, by: FileSortDescriptor(key: .modificationDate, ascending: false))
        assert(desc.map(\.name) == ["new", "old"], "日期降序应为新在前")
    }

    static func testSortBySize() {
        let items = [entry("big", size: 900), entry("small", size: 10), entry("mid", size: 100)]
        let asc = sortFileEntries(items, by: FileSortDescriptor(key: .size, ascending: true))
        assert(asc.map(\.name) == ["small", "mid", "big"], "大小升序错误：\(asc.map(\.name))")
    }

    static func testSortByKind() {
        // 不依赖系统本地化的 UTType 描述：显式传 nil，走扩展名回退
        let items = [
            entry("a.txt", type: nil),
            entry("b.md", type: nil)
        ]
        let sorted = sortFileEntries(items, by: FileSortDescriptor(key: .kind, ascending: true))
        assert(sorted.map(\.name) == ["b.md", "a.txt"], "种类升序应按种类文本 MD < TXT，实际 \(sorted.map(\.name))")
    }

    static func testFoldersAlwaysFirst() {
        let items = [
            entry("a-file.txt", size: 1),
            entry("z-folder", dir: true),
            entry("b-file.txt", size: 2)
        ]
        for ascending in [true, false] {
            let sorted = sortFileEntries(items, by: FileSortDescriptor(key: .name, ascending: ascending))
            assert(sorted.first?.isDirectory == true, "文件夹必须始终在前（ascending=\(ascending)）")
        }
    }

    static func testTieBreakIsStable() {
        let date = Date(timeIntervalSince1970: 1000)
        let items = [
            entry("b.txt", date: date),
            entry("a.txt", date: date)
        ]
        let sorted = sortFileEntries(items, by: FileSortDescriptor(key: .modificationDate, ascending: true))
        assert(sorted.map(\.name) == ["a.txt", "b.txt"], "主键相等时应按名称升序兜底")
    }
}
