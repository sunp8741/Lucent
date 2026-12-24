#!/usr/bin/env python3
"""Deterministic, realistic fixture generator for FileManage performance benchmarks.

All fixtures live outside the repository (default: /tmp/filemanage-perf-fixtures) and are
created once, then reused across benchmark repetitions so disk state is identical.
"""
from __future__ import annotations

import argparse
import pathlib
import sys
import zipfile

FIXTURE_VERSION = "filemanage-perf-fixtures-v1"

EXTS = [
    ".txt", ".md", ".swift", ".py", ".json", ".png", ".jpg", ".pdf",
    ".zip", ".csv", ".ts", ".mp4", ".log", ".yaml", ".html",
]


def write_if_changed(path: pathlib.Path, data: str) -> None:
    if path.exists() and path.stat().st_size == len(data.encode("utf-8")):
        return
    path.write_text(data, encoding="utf-8")


def make_flat_dir(target: pathlib.Path, file_count: int, dir_count: int) -> None:
    target.mkdir(parents=True, exist_ok=True)
    for i in range(dir_count):
        name = f"子文件夹_{i:03d}" if i % 2 == 0 else f"folder_{i:03d}"
        (target / name).mkdir(exist_ok=True)
    for i in range(file_count):
        ext = EXTS[i % len(EXTS)]
        prefix = "报告" if i % 3 == 0 else ("设计文档" if i % 3 == 1 else "asset")
        name = f"{prefix}_{i:05d}_v{i % 23}{ext}"
        p = target / name
        if not p.exists():
            p.write_bytes(b"hello world content " * (1 + i % 50))


def make_tree120k(target: pathlib.Path) -> None:
    """30 leaf directories x 4,000 files = 120,000 files, plus dev-dependency dirs.

    ~30% of files contain 'report' so a search for 'report' finds >20,000 hits
    and exercises the default 20,000-hit truncation limit.
    """
    for g in range(5):
        group = target / f"group_{g}"
        for d in range(6):
            leaf = group / f"dir_{d}"
            leaf.mkdir(parents=True, exist_ok=True)
            for f in range(4000):
                idx = d * 4000 + f
                if idx % 10 < 3:
                    name = f"report_季度总结_{idx:06d}.{'md' if idx % 2 == 0 else 'txt'}"
                else:
                    ext = EXTS[idx % len(EXTS)]
                    name = f"素材_asset_{idx:06d}{ext}"
                p = leaf / name
                if not p.exists():
                    p.write_bytes(b"body text line 1\nsample body content for search\n" * (1 + idx % 4))
        # Dev dependency folders that SearchEngine.ignoreDevFolders should skip
        for dep in (".git", "node_modules"):
            dep_dir = group / dep
            dep_dir.mkdir(exist_ok=True)
            for k in range(1000):
                p = dep_dir / f"report_dep_{dep_dir.name}_{k}.js"
                if not p.exists():
                    p.write_text("console.log('dependency noise')\n", encoding="utf-8")


def make_code_sample(path: pathlib.Path) -> None:
    templates = [
        """
import Foundation
import SwiftUI

/// Model number {i} representing a document record in the browser store.
public struct DocumentModel{i}: Identifiable, Hashable, Sendable {{
    public let id: UUID
    public var title{i}: String
    public var fileSize: Int64
    public var modifiedAt: Date
    public let tags: [String]
    @Published private var isExpanded: Bool = false

    // Compute a display title with extension handling for row {i}
    public func displayTitle(includeExtension: Bool = true) -> String {{
        guard !includeExtension else {{ return title{i} }}
        return (title{i} as NSString).deletingPathExtension
    }}

    public func loadItems(from url: URL, limit: Int = {n}) async throws -> [String] {{
        let options: [URLResourceKey] = [.isDirectoryKey, .fileSizeKey]
        let urls = try FileManager.default.contentsOfDirectory(
            at: url, includingPropertiesForKeys: options, options: [.skipsHiddenFiles]
        )
        let filtered = urls.prefix(limit).map {{ $0.lastPathComponent }}
        return filtered.sorted {{ $0.localizedStandardCompare($1) == .orderedAscending }}
    }}
}}
""",
        """
final class StoreController{i}: ObservableObject {{
    @Published var items: [String] = ["alpha_{i}", "beta_{i}", "gamma_{i}"]
    private let queue = DispatchQueue(label: "com.example.store.{i}")
    private let cacheLimit = {n}

    func refresh(count: Int) -> Double {{
        var total = 0.0
        for index in 0..<count {{
            let value = Double(index) * 0.25 + Double({i})
            if value > 100.0 {{
                total += value * 2.0
            }} else if value < 0 {{
                total -= 1
            }} else {{
                continue
            }}
        }}
        return total / Double(max(cacheLimit, 1))
    }}
}}
""",
    ]
    parts: list[str] = []
    total = 0
    i = 0
    target_bytes = 250 * 1024
    while total < target_bytes - 4096:
        chunk = templates[i % 2].format(i=i, n=(i * 37) % 1000 + 10)
        parts.append(chunk)
        total += len(chunk.encode("utf-8"))
        i += 1
    text = "".join(parts)
    # Ensure strictly <= 256KB highlight limit and >= 245KB
    encoded = text.encode("utf-8")
    if len(encoded) > 250 * 1024:
        text = encoded[: 250 * 1024].decode("utf-8", errors="ignore")
    write_if_changed(path, text)


def make_markdown_sample(path: pathlib.Path) -> None:
    blocks = [
        """
## 第 {i} 节：性能优化与测量方法 ({en})

在文件管理器的 **大型目录** 场景中，`main thread` 的 *响应时间* 决定了滚动是否流畅。
更多背景参考 [Apple Performance Guidelines](https://developer.apple.com/documentation/xcode) 与内部笔记 `notes_{i}.md`。

### 核心原则 {i}
1. 先测量 **baseline**，再定位 *hot path*，最后验证回归 (`regression`)。
2. 减少 `O(N * M)` 字符串比较，使用 `Set<String>` 做 **O(1)** 查找。
3. 缓存 `UTType.localizedDescription` 与 *预编译正则*，避免重复计算。

> 提示：如果一帧耗时超过 **16.7 ms**，60 Hz 屏幕就会出现 *掉帧*。

| 指标 | 当前值 ({i}) | 目标值 |
| --- | --- | --- |
| 排序耗时 | {v1} ms | < 100 ms |
| 内存占用 | {v2} MB | < 200 MB |

```python
def compute_score(items, weight={w}):
    # filter active items and accumulate weighted score
    return sum(item.size * weight for item in items if item.active)
```

```swift
func sortedEntries(_ entries: [FileEntry]) -> [FileEntry] {{
    entries.sorted {{ lhs, rhs in
        lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
    }}
}}
```

---
""",
    ]
    parts: list[str] = ["# FileManage 性能基准测试参考文档\n\n"]
    i = 0
    total = 64
    while total < 1024 * 1024:
        chunk = blocks[0].format(i=i, en=f"Performance Chapter {i}", v1=(i * 13) % 900 + 50, v2=(i * 7) % 400 + 40, w=(i % 9) + 1)
        parts.append(chunk)
        total += len(chunk.encode("utf-8"))
        i += 1
    write_if_changed(path, "".join(parts))


def make_xlsx(path: pathlib.Path, rows: int = 2000, cols: int = 8) -> None:
    """Minimal valid OOXML workbook with sharedStrings (compatible with XLSXLoader)."""
    shared: list[str] = []
    shared_index: dict[str, int] = {}

    def s_idx(value: str) -> int:
        if value not in shared_index:
            shared_index[value] = len(shared)
            shared.append(value)
        return shared_index[value]

    header = [f"列标题 {c}" for c in range(cols)]
    header_ids = [s_idx(h) for h in header]

    sheet_rows: list[str] = []
    h_cells = "".join(
        f'<c r="{chr(65 + c)}1" t="s"><v>{header_ids[c]}</v></c>' for c in range(cols)
    )
    sheet_rows.append(f'<row r="1">{h_cells}</row>')
    for r in range(1, rows):
        rnum = r + 1
        cells = []
        for c in range(cols):
            col_letter = chr(65 + c)
            if c == 0:
                cells.append(f'<c r="{col_letter}{rnum}" t="s"><v>{s_idx(f"项目_{r}")}</v></c>')
            elif c in (1, 2):
                cells.append(f'<c r="{col_letter}{rnum}"><v>{(r * (c + 3)) % 1000}.{r % 10}</v></c>')
            else:
                cells.append(f'<c r="{col_letter}{rnum}" t="s"><v>{s_idx(f"分类_{(r + c) % 25}")}</v></c>')
        sheet_rows.append(f'<row r="{rnum}">{"".join(cells)}</row>')

    content_types = """<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">
  <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>
  <Default Extension="xml" ContentType="application/xml"/>
  <Override PartName="/xl/workbook.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/>
  <Override PartName="/xl/worksheets/sheet1.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"/>
  <Override PartName="/xl/sharedStrings.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sharedStrings+xml"/>
</Types>"""
    root_rels = """<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
  <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="xl/workbook.xml"/>
</Relationships>"""
    workbook = """<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">
  <sheets><sheet name="销售明细" sheetId="1" r:id="rId1"/></sheets>
</workbook>"""
    wb_rels = """<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
  <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" Target="worksheets/sheet1.xml"/>
  <Relationship Id="rId2" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/sharedStrings" Target="sharedStrings.xml"/>
</Relationships>"""
    sst = (
        f'<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
        f'<sst xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" count="{len(shared)}" uniqueCount="{len(shared)}">'
        + "".join(f"<si><t>{s}</t></si>" for s in shared)
        + "</sst>"
    )
    sheet_xml = (
        '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
        '<worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><sheetData>'
        + "".join(sheet_rows)
        + "</sheetData></worksheet>"
    )

    with zipfile.ZipFile(path, "w", compression=zipfile.ZIP_DEFLATED) as zf:
        zf.writestr("[Content_Types].xml", content_types)
        zf.writestr("_rels/.rels", root_rels)
        zf.writestr("xl/workbook.xml", workbook)
        zf.writestr("xl/_rels/workbook.xml.rels", wb_rels)
        zf.writestr("xl/sharedStrings.xml", sst)
        zf.writestr("xl/worksheets/sheet1.xml", sheet_xml)


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--root", default="/tmp/filemanage-perf-fixtures")
    parser.add_argument("--media-helper", default=None, help="Path to compiled ComponentBenchmarks for media generation")
    parser.add_argument("--force", action="store_true")
    args = parser.parse_args()

    root = pathlib.Path(args.root)
    marker = root / ".fixture-version"
    if args.force and root.exists():
        import shutil
        shutil.rmtree(root)
    root.mkdir(parents=True, exist_ok=True)

    already = marker.exists() and marker.read_text().strip() == FIXTURE_VERSION
    if not already:
        print(f"[fixtures] Creating directory/text fixtures under {root} ...", flush=True)
        make_flat_dir(root / "flat20k", 20000, 200)
        make_flat_dir(root / "typical1k", 1000, 40)
        make_tree120k(root / "tree120k")
        make_code_sample(root / "code_sample.swift")
        make_markdown_sample(root / "markdown_sample.md")
        (root / "docs").mkdir(exist_ok=True)
        make_xlsx(root / "docs" / "sample_2k_rows.xlsx")

    if args.media_helper:
        import subprocess
        subprocess.run([args.media_helper, "--prepare-media", str(root)], check=True)

    marker.write_text(FIXTURE_VERSION + "\n", encoding="utf-8")
    print(f"[fixtures] Ready at {root} (reused={already})", flush=True)


if __name__ == "__main__":
    main()
