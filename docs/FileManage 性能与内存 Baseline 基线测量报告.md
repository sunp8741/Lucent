# FileManage 性能与内存基线（Baseline）测量报告

- **任务**：查看当前软件（FileManage，macOS 原生 SwiftUI 文件管理器）存在的性能、内存问题并解决。
- **当前阶段**：工作流「Performance optimization」第 1 步 Baseline（只建立可重复测量与基线数值，**不修改业务性能逻辑**）。
- **分支与提交**：分支 `kettu/fix-performance-memory-issues`；基线测量执行于提交 `5f7835d`（基准代码），结果 JSON 提交于 `e9e202a`（文件 `Benchmarks/baseline-results.json`，已入库）。
- **数值目标说明**：用户原需求未给出具体数值 SLA。下文「目标」一列中的数值目标，均为本阶段依据 **60 Hz 单帧预算 16.7 ms**、访达式文件管理器的交互直觉、以及本次实测对照组（如纯引擎扫描时间、缓存自身配置的 96 MB 预算）提出的工程验收目标，已在基准脚本中结构化记录，供后续 Profile / 优化 / 验证阶段直接使用。

---

## 1. 结论速览（核心问题与基线指标）

本次在 13 个场景上各做了 **5 次（重场景）或 7 次（普通场景）全新子进程独立测量**（每个场景测量前另有 1 次不计时的预热运行），全部语义正确性校验通过。核心发现如下：

| 优先级 | 慢/泄漏的操作 | 核心指标 | 基线中位数（min–max） | 相对极差 (max−min)/中位数 | 提出目标 | 达标 |
|---|---|---|---:|---:|---:|---|
| **P0** | 单文件选中时，ContentView 一次 body 级选中派生读取（20,200 项目录） | `contentview_selection_reads_single_ms` | **1,684.85 ms**（1,669.92–1,932.33） | 15.6% | < 20 ms | ❌ |
| **P0** | 选中 10 个文件时读取 `activeSelection` | `active_selection_multi10_ms` | **2,825.28 ms**（2,806.98–3,411.42） | 21.4% | < 15 ms | ❌ |
| **P0** | 选中 10 个文件时读取 `activeSelectionEntries` / `targetEntries` | `active_selection_entries_multi10_ms` / `target_entries_multi10_ms` | **3,238.30 ms / 3,263.17 ms** | 14.8% / 10.2% | < 15 ms | ❌ |
| **P0** | 实时搜索 20,000 命中入库并增量展示（真实 `SearchSession`） | `session_total_wall_ms`（墙钟） | **15,433.24 ms**（15,213.32–16,065.00） | 5.5% | < 3,000 ms | ❌ |
| **P0** | 同上：搜索期间主线程累计停滞时间 | `session_main_thread_stall_ms` | **14,674.86 ms**（14,459.12–15,337.23，占墙钟 ~95%） | 6.0% | < 1,000 ms | ❌ |
| **P0** | 按「种类」列排序 20,200 个条目（`sortFileEntries`） | `sort_kind_ms` | **8,285.98 ms**（8,269.84–8,419.67） | 1.8% | < 200 ms | ❌ |
| **P0** | 真实 App 冷启动加载 20,200 项目录至 `isLoading=false` | `process_start_to_dir_loaded_ms` | **4,797.38 ms**（4,595.15–5,123.75） | 11.0% | < 1,500 ms | ❌ |
| **P0** | 连续打开再关闭 8 个窗口后仍存活的 `AppState` / `BrowserModel` 数 | `retained_app_states_after_close` / `retained_browsers_after_close` | **8 / 8** 与 **16 / 16**（100% 泄漏，5 次极差均为 0） | 0.0% | == 0 | ❌ |
| **P1** | 上述 8 窗开关后净驻留物理内存（`phys_footprint`）增量 | `footprint_retained_delta_mb`（关窗） | **161.03 MB**（116.03–164.77） | 30.3%（IQR 27.44 MB） | < 40 MB | ❌ |
| **P1** | 真实 App 打开 20,200 项目录稳定后的驻留物理内存 | `settled_phys_footprint_mb` | **634.13 MB**（633.69–638.32） | 0.7% | < 200 MB | ❌ |
| **P1** | `DirectoryLoader` 缓存驻留 120,000 项（30 目录）净内存增量 | `footprint_delta_30dirs_mb` | **151.92 MB**（151.84–152.14），而缓存上报成本仅 **10.99 MB** | 0.2% | ≤ 96 MB（缓存自身 `totalCostLimit`） | ❌ |
| **P1** | 列表可见行数组重建（`visibleRows`+过滤+`enumerated`）每次渲染成本 | `visible_rows_rebuild_avg_ms` | **154.01 ms**（146.10–157.96） | 7.7% | < 10 ms | ❌ |
| **P1** | `DirectoryLoader` 20,200 项冷加载（绕过 NSCache） | `dir_cold_load_ms` | **489.11 ms**（441.73–491.52） | 10.2% | < 300 ms | ❌ |
| **P1** | 文件系统纯搜索吞吐（不排序，默认 20,000 命中上限） | `scan_files_per_sec` | **39,094.53 files/s**（26,247.43–41,190.02） | 38.2%（一次离群拉低） | ≥ 50,000 files/s | ❌ |
| — | 缓存命中下 `navigate` 至加载完成（每次 `navigate` 强制 invalidate 重读盘） | `nav_until_loaded_median_ms` | **459.93 ms**（453.22–474.60） | 4.7% | < 200 ms | ❌ |

**同样重要：实测确认当前「不是瓶颈」的区域**（详见第 5 节）——12 MP 图片单张预览加载+光栅化仅 **18.90 ms**，PDF 30 页加载+首页渲染 **2.75 ms**，xlsx 2,000 行解析 **30.20 ms**。优化精力应集中在 **主线程选择/列表派生计算、搜索入库排序、「种类」排序、窗口/AppState 生命周期与大目录内存驻留**，不要在这些已经很快的预览路径上做负优化。包体积基线（arm64 Release）为 **11.96 MB（12,537,867 B）**，主二进制 **9.78 MB（10,254,608 B）**，极差为 0。

---

## 2. 机器、系统与构建设置（测量条件记录）

- **硬件**：Apple M5（`machdep.cpu.brand_string`），10 逻辑核，`arm64`；物理内存 **16.0 GB**（`hw.memsize` = 17,179,869,184 B）。
- **操作系统**：macOS **27.3**（Build **26C62**）。
- **工具链**：Xcode **27.3**（Build **27C47**），Apple Swift **6.4.4**（swiftlang-6.4.4.3.6，clang-2100.5.3.3），MacOSX27.3 SDK。
- **电源与热状态**：测量时接 **AC 电源**（`Now drawing from 'AC Power'`），**低电量模式关闭**（`lowpowermode = 0`），`pmset -g therm` 显示无热告警/性能告警记录。
- **系统负载**：整机 1 分钟 load average 测量期初 **4.88**、期末 **3.35**，各场景每次测量在 **2.88–5.26** 之间波动（10 核机器上存在其他应用后台负载，见第 6 节噪声分析）。
- **用户现有进程保护**：测量时机器上原本运行着 `/Applications/FileManage.app`（PID 36098）。所有 App 级测试均使用独立编译产物并强制指定隔离的 `PRODUCT_BUNDLE_IDENTIFIER=dev.sunpeng.FileManage.Bench`，**绝不启动、激活或终止** `/Applications/FileManage.app`；所有子进程终止逻辑只针对 `LaunchProbe` 自己 `posix_spawn` 出来的 PID。

**构建设置**：
- **组件级基准（`ComponentBenchmarks`）**：直接用 `swiftc -O -wmo -swift-version 5 -parse-as-library` 把 `FileManage/` 下的真实生产源码编译进测试可执行文件（与应用 Release 的 `-O`、`SWIFT_COMPILATION_MODE=wholemodule`、Swift 5 语言模式一致）。不用 `assert` 而用显式 `exit(2)` 校验，确保 `-O` 下语义检查不会被优化掉。
- **应用级基准**：`xcodebuild -configuration Release -derivedDataPath build/benchmarks-derived PRODUCT_BUNDLE_IDENTIFIER=dev.sunpeng.FileManage.Bench ONLY_ACTIVE_ARCH=YES build`（ad-hoc 签名 `CODE_SIGN_IDENTITY = -`，deployment target macOS 15.0）。因此包体积指标口径为 **arm64 单架构 Release**。
- **App 内探针（`FileManage/App/PerfBenchRunner.swift`）**：仅在启动参数带 `--perf-bench=<scenario>` 时运行；正常启动时 `AppDelegate.applicationDidFinishLaunching` 中的检查立即返回，对用户正常使用零影响。

---

## 3. 如何运行测量（完全可复现）

所有脚本位于仓库 `Benchmarks/` 目录（在 `FileManage/` 同步文件组之外，不会被打进 App Target）。

### 3.1 一键完整复现（与本报告同口径）

```bash
cd /Users/sunpeng/Code/fileManage-worktrees/kettu-session-b24ee0-935f71a5
python3 Benchmarks/run_benchmarks.py \
  --save build/benchmarks/my-run.json \
  --compare Benchmarks/baseline-results.json \
  --label rerun
```

该命令自动完成：
1. 用 `xcrun clang` 编译 `Benchmarks/proc_metrics.c`（读取 `phys_footprint`、RSS，并用 `mach_timebase_info` 将 Mach tick 转成纳秒的 CPU 时间），用 `swiftc -O -wmo -swift-version 5` 编译组件基准与 `LaunchProbe`。
2. 构建隔离 bundle ID 的 Release `FileManage.app`。
3. 调用 `Benchmarks/prepare_fixtures.py` 生成确定性测试数据（已存在且版本匹配则直接复用；加 `--force` 可重建）。
4. 每个场景先跑 1 次不计时 warmup，再在**每次全新的子进程**中跑 5 次（heavy）或 7 次（normal）。任何一次语义校验失败或超时都会立即报错退出（非零 exit code），不会把失败样本混进统计。
5. 输出完整 JSON（含原始逐次数据与全部统计量）、Markdown 汇总表，并打印与基线对比的变化百分比与护栏/目标达成情况。

默认普通场景 7 次、重场景 5 次（都满足「至少 5 次」要求）。如需统一指定次数（不可低于 5，脚本会拒绝 `< 5`）：

```bash
python3 Benchmarks/run_benchmarks.py --runs 7 --heavy-runs 7 \
  --save build/benchmarks/rerun-7.json --label rerun7
```

只重跑某几个场景（快速验证局部修复）：

```bash
python3 Benchmarks/run_benchmarks.py --only selection-main-thread,search-ingest,app-window-churn \
  --save build/benchmarks/partial.json --label partial \
  --compare Benchmarks/baseline-results.json
```

### 3.2 单个场景手动直跑（调试用）

```bash
# 组件场景（stdout 仅输出一行 JSON，诊断日志在 stderr）
build/benchmarks/ComponentBenchmarks \
  --scenario selection-main-thread --fixtures /tmp/filemanage-perf-fixtures

# 支持的全部组件 scenario 名：
# dir-sort-load | browser-nav | selection-main-thread | dir-cache-footprint |
# search-scan | search-ingest | syntax-markdown | preview-image | preview-docs
```

### 3.3 测试数据（Fixtures）规模与构成

统一放在 `/tmp/filemanage-perf-fixtures`（仓库外，默认参数可改）：

- `flat20k/`：**20,000 个文件 + 200 个子目录 = 20,200 项**。文件名混合中文（「报告」「设计文档」）与英文（`asset`），覆盖 `.txt/.md/.swift/.py/.json/.png/.jpg/.pdf/.zip/.csv/.ts/.mp4/.log/.yaml/.html` 15 种扩展名，文件内容大小不同。
- `typical1k/`：**1,000 个文件 + 40 个子目录 = 1,040 项**，模拟日常高频目录（下载/文稿量级）。
- `tree120k/`：5 个一级目录 × 6 个叶目录 = **30 个叶目录，每目录 4,000 文件 = 120,000 文件**；另有 `.git`、`node_modules` 依赖目录噪声文件。约 30% 文件名含 `report`，使 `query = "report"` 命中数超过默认上限 20,000（触发 `truncated = true`），单目录页均文件大小带正文文本。
- `code_sample.swift`：**252,220 B（约 246 KiB）** 的真实风格 Swift 代码（结构体、Actor/ObservableObject、异步函数、泛型、注释、字符串），低于 `CodeSyntaxHighlighter.maxHighlightBytes`（256 KiB）上限，确保真正走词法高亮分支。
- `markdown_sample.md`：**1,049,460 B（约 1.0 MiB）** Markdown（标题、行内代码/粗斜体/链接、列表、引用、表格、Swift/Python 代码块），低于 `maxTextBytes`（2 MiB）。
- `photos/photo_00.jpg` ~ `photo_23.jpg`：**24 张互不相同的 4032×3024（12 MP）JPEG 图片**，单张约 **4.8 MB**（用 ImageIO 确定性生成渐变+轻纹理）。
- `docs/sample_2k_rows.xlsx`：**2,000 行 × 8 列** 标准 OOXML（含 `sharedStrings.xml`）；`docs/sample_30p.pdf`：**30 页 A4** 带文字排版 PDF。

### 3.4 统计与正确性口径

- 每个指标在 `baseline-results.json` 中记录：`n`、`median`、`mean`、`min`、`max`、`p25`、`p75`、`iqr`（P75−P25）、`stdev`（n−1 样本标准差）、`spread_abs`（max−min）、`spread_pct_of_median`（(max−min)/median）。本报告表格同时给出中位数、min–max、极差占比与 IQR/stdev。
- **防作弊语义校验（内嵌在基准里，优化后仍必须通过）**：排序结果必须保持文件夹在前且严格满足对应排序比较器；`activeSelection` 非空、多选返回数必须为 10；搜索 `results` 与 `displayed` 必须各为 20,000 条且 `displayed` 是排好序的同一集合；`dir-cache-footprint` 只断言「最近加载的目录仍在缓存中」（允许优化后按内存预算淘汰旧目录，不要求旧目录永不淘汰）；开关窗场景要求关窗前 16/16 浏览器加载完毕且 8/8 窗口可见。
- **直接测生产实现**：组件基准直接链接并调用生产 `DirectoryLoader`、`sortFileEntries`、`BrowserModel`、真实的 `SearchSession`（`SearchSession.swift` 原文件编译，配一个仅提供 `settings`/`browser`/`tabManager` 三个属性的 `ShimAppState` 测试替身，见 `Benchmarks/ShimAppState.swift`）、`SearchEngine`、`PreviewLoader`、`CodeSyntaxHighlighter`、`listDateText/listKindText/listSizeText`。因此后续修改这些文件，重跑基准会直接反映改动效果，不存在「改了产品代码但基准还在跑旧拷贝」的问题。

---

## 4. 各场景完整基线数值

以下每张表均为独立子进程重复测量结果。`极差%` 定义为 `(max − min) / median`。

### 4.1 `dir-sort-load` — 大目录冷加载、排序与行文本格式化（n = 5）

场景：20,200 项目录（`flat20k`）；冷缓存 `DirectoryLoader.entries`；每次排序前用固定种子打乱输入（避免误测「已排序数组」）；格式化模拟 `FileListView` 一行的名称/日期/大小/种类四列。

| 指标 | 单位 | 中位数 | min | max | 极差 (max−min) | 极差% | IQR | stdev | 目标 |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---|
| `dir_cold_load_ms` | ms | 489.11 | 441.73 | 491.52 | 49.79 | 10.2% | 2.89 | 21.45 | < 300 ms |
| `sort_kind_ms` | ms | **8,285.98** | 8,269.84 | 8,419.67 | 149.84 | 1.8% | 121.58 | 72.48 | < 200 ms |
| `sort_name_median_ms` | ms | 68.86 | 68.09 | 69.69 | 1.60 | 2.3% | 0.80 | 0.63 | < 40 ms |
| `sort_size_median_ms` | ms | 47.59 | 45.98 | 50.37 | 4.39 | 9.2% | 1.42 | 1.65 | < 30 ms |
| `sort_date_median_ms` | ms | 35.09 | 32.45 | 35.62 | 3.17 | 9.0% | 0.51 | 1.27 | < 25 ms |
| `row_text_format_20k_median_ms` | ms | 358.85 | 356.23 | 360.29 | 4.05 | 1.1% | 1.49 | 1.65 | < 100 ms |

补充：`dir_cold_load_entries_per_sec` 中位数 41,299 entries/s。`sort_kind_ms` 仅做 1 次/进程（单次已耗时 8 秒以上），跨 5 进程聚合中位数，极差仅 1.8%，说明 8.3 秒卡死高度稳定可复现。

### 4.2 `browser-nav` — 缓存命中下 `navigate` 与 RunLoop 卡顿（n = 7）

| 指标 | 单位 | 中位数 | min | max | 极差% | IQR | 说明 |
|---|---:|---:|---:|---:|---:|---:|---|
| `nav_until_loaded_median_ms` | ms | 459.93 | 453.22 | 474.60 | 4.7% | 2.23 | 目标 < 200 ms |
| `nav_sync_main_median_ms` | ms | 4.55 | 4.44 | 4.71 | 5.8% | 0.14 | `navigate()` 同步返回耗时 |
| `nav_max_runloop_gap_median_ms` | ms | 17.82 | 16.69 | 18.58 | 10.6% | 0.42 | 导航期间 5ms Timer 最大间隔 |
| `idle_max_runloop_gap_ms` | ms | 6.31 | 6.19 | 17.96 | 186.6% | 2.97 | 空闲 0.4s 对照（最大间隔本身有单点抖动） |

### 4.3 `selection-main-thread` — 主线程选中派生与可见行计算（n = 5）

| 指标 | 单位 | 中位数 | min | max | 极差% | IQR | 目标 |
|---|---:|---:|---:|---:|---:|---:|---|
| `active_selection_single_avg_ms`（选中第 19,500 个文件后单次读取 `activeSelection`） | ms | **418.16** | 414.10 | 455.83 | 10.0% | 19.93 | < 3 ms |
| `contentview_selection_reads_single_ms`（ContentView 单次 body 相关 4 次选中读取之和） | ms | **1,684.85** | 1,669.92 | 1,932.33 | 15.6% | 69.38 | < 20 ms |
| `active_selection_multi10_ms`（选中 10 个文件） | ms | **2,825.28** | 2,806.98 | 3,411.42 | 21.4% | 387.54 | < 15 ms |
| `active_selection_entries_multi10_ms`（选中 10 个文件） | ms | **3,238.30** | 3,171.16 | 3,651.50 | 14.8% | 108.18 | < 15 ms |
| `target_entries_multi10_ms`（右键目标解析，10 项选中） | ms | **3,263.17** | 3,230.82 | 3,563.41 | 10.2% | 132.13 | < 15 ms |
| `visible_rows_rebuild_avg_ms`（5 次平均） | ms | **154.01** | 146.10 | 157.96 | 7.7% | 11.14 | < 10 ms |
| `visible_rows_ids_avg_ms`（构建 `visibleRows` 并求全部 `id` 字符串，5 次平均） | ms | 150.44 | 149.14 | 200.37 | 34.0% | 7.49 | （参考指标） |

### 4.4 `dir-cache-footprint` — `DirectoryLoader` 缓存内存与计费偏差（n = 7）

| 指标 | 单位 | 中位数 | min | max | 极差% | 说明 |
|---|---:|---:|---:|---:|---:|---|
| `footprint_delta_15dirs_mb`（15 目录 = 60,000 项） | MB | 76.16 | 76.06 | 76.34 | 0.4% | 目标参考预算 96MB |
| `claimed_cost_15dirs_mb`（当前公式上报的 cost） | MB | 5.49 | 5.49 | 5.49 | 0.0% | 实际/申报 ≈ **13.9×** |
| `footprint_delta_30dirs_mb`（30 目录 = 120,000 项） | MB | **151.92** | 151.84 | 152.14 | 0.2% | 目标 ≤ 96 MB |
| `claimed_cost_30dirs_mb`（当前公式上报的 cost） | MB | 10.99 | 10.99 | 10.99 | 0.0% | 实际/申报 ≈ **13.8×** |
| `cached_entries_30dirs` / `cached_dirs_30` | count | 120,000 / 30 | — | — | 0.0% | 30 个目录 100% 驻留，0 淘汰 |
| `rss_delta_30dirs_mb` | MB | 151.88 | 151.80 | 152.09 | 0.2% | 与 phys_footprint 增量几乎一致 |

推算（明确标注为推算，非直接实测）：实测每 1,000 个缓存 `FileEntry` 约对应 **1.27 MB** 驻留内存（约 1,330 B/项），而缓存计费假设每项链只 96 B。`DirectoryLoader` 的 `countLimit = 128` 且 `totalCostLimit = 96 MB`（按申报 96 B/项即 1,000,000 项才触顶）下，缓存填满到申报上限时实际物理内存约可达 **1.2 GB 量级**。

### 4.5 `search-scan` 与 `search-ingest` — 搜索扫描 vs 真实 `SearchSession` 入库

查询条件两者完全一致：`query = "report"`，`engineMode = .filesystem`，`matchesName = true`、`matchesContent = false`，`ignoreDevFolders = true`，`limit = 20,000`（生产默认值），根目录 `tree120k`。

`search-scan`（只消费事件流、不排序，n = 7）：

| 指标 | 单位 | 中位数 | min | max | 极差% | IQR |
|---|---:|---:|---:|---:|---:|---:|
| `scan_wall_ms` | ms | 1,705.92 | 1,619.13 | 2,540.90 | 54.0% | 141.27 |
| `scan_files_per_sec` | files/s | 39,094.53 | 26,247.43 | 41,190.02 | 38.2% | 3,094.20 |
| `time_to_first_batch_ms` | ms | 7.33 | 6.72 | 10.88 | 56.7% | 0.72 |

`search-ingest`（真实生产 `SearchSession.searchNow()`，MainActor 观测，n = 5）：

| 指标 | 单位 | 中位数 | min | max | 极差% | IQR | 目标 |
|---|---:|---:|---:|---:|---:|---:|---|
| `session_total_wall_ms` | ms | **15,433.24** | 15,213.32 | 16,065.00 | 5.5% | 167.52 | < 3,000 ms |
| `session_main_thread_stall_ms` | ms | **14,674.86** | 14,459.12 | 15,337.23 | 6.0% | 174.29 | < 1,000 ms |
| `session_max_main_stall_ms` | ms | **127.25** | 109.43 | 286.61 | 139.2% | 58.16 | < 16.7 ms |

关键对照：同样扫描到 20,000 命中，纯引擎流只需约 **1.71 s**；经过真实 `SearchSession` 消费后墙钟变成 **15.43 s**，主线程几乎全程（95%）停滞。这证明搜索慢的主因不在遍历磁盘，而在 `SearchSession` 的主线程入库与反复排序展示。

### 4.6 `dir-sort-load` 之外的其他主线程/缓存补充指标（`app-launch-20k` 对照）

见下方 4.9 与 4.10 的真实 App 测量：仅把目录从 1,040 项扩大到 20,200 项，进程稳定后 `phys_footprint` 从 **102.55 MB** 涨到 **634.13 MB**（多出 **+531.58 MB**），但目录加载本身在组件基准里只需 ~0.49 s。结合 4.3 的每次列表渲染数组重建 154 ms，说明大目录在真实 UI 中的代价主要来自主线程列表/派生计算与 UI 层内存物化，而非单纯的磁盘读取。

### 4.7 `app-window-churn` — 窗口打开/关闭生命周期泄漏（n = 5）

方法：应用内探针先关闭启动默认窗口并静置 1.5 s 取基线，随后以与 `WindowRootView` 完全相同的视图/注册结构（`ContentView` + 独立 `AppState` + `WindowReader` + `AppWindows.register`）创建 8 个窗口，每个窗口左右两个 `BrowserModel` 各加载 `typical1k`（1,040 项，已核实 16/16 浏览器全部加载完成、8/8 窗口 `isVisible == true`）。随后 `contentView = nil`、`close()`、`orderOut` 并清空所有局部强引用（只保留弱引用盒子 `WeakBox`），等待 3 s 并驱动 RunLoop/autoreleasepool 排空。

| 指标 | 单位 | 中位数 | min | max | 极差% | IQR | 目标 |
|---|---:|---:|---:|---:|---:|---:|---|
| `retained_app_states_after_close` | count | **8.00**（8/8 全存活） | 8.00 | 8.00 | 0.0% | 0.00 | == 0 |
| `retained_browsers_after_close` | count | **16.00**（16/16 全存活） | 16.00 | 16.00 | 0.0% | 0.00 | == 0 |
| `footprint_retained_delta_mb` | MB | **161.03** | 116.03 | 164.77 | 30.3% | 27.44 | < 40 MB |
| `peak_phys_footprint_mb`（开 8 窗加载期间外部采样峰值） | MB | 564.99 | 491.89 | 570.41 | 13.9% | 34.22 | （参考） |
| `post_churn_phys_footprint_mb`（关窗后总驻留，含先前基准残留） | MB | 264.78 | 216.13 | 268.97 | 20.0% | 28.48 | （参考） |

结论：**100% 确定性复现的对象泄漏**（5/5 次运行全部 8 个 `AppState` 与 16 个 `BrowserModel` 在关窗 3 秒后仍活着，极差为 0）。净驻留 `phys_footprint` 中位数 +161 MB（相对极差 30.3% 来自内存分配器页保留波动，但最小值 116 MB 也远高于 40 MB 目标）。

### 4.8 `app-launch-1k` — 真实 Release App 冷启动（1,040 项，n = 7）

| 指标 | 单位 | 中位数 | min | max | 极差% | IQR | 目标 |
|---|---:|---:|---:|---:|---:|---:|---|
| `process_start_to_window_visible_ms` | ms | 409.11 | 375.57 | 481.54 | 25.9% | 11.86 | < 800 ms（已达） |
| `process_start_to_dir_loaded_ms` | ms | 680.68 | 656.64 | 791.04 | 19.7% | 48.19 | < 800 ms（已达） |
| `did_finish_launching_to_dir_loaded_ms` | ms | 475.28 | 442.73 | 534.30 | 19.3% | 34.41 | （参考） |
| `settled_phys_footprint_mb` | MB | 102.55 | 100.15 | 107.00 | 6.7% | 3.89 | 护栏（回退 ≤ 20%） |
| `peak_phys_footprint_mb` | MB | 102.83 | 102.31 | 107.11 | 4.7% | 2.34 | （参考） |
| `child_cpu_ms_total` | ms | 689.19 | 637.91 | 746.47 | 15.8% | 47.94 | （参考） |

### 4.9 `app-launch-20k` — 真实 Release App 冷启动（20,200 项，n = 7）

| 指标 | 单位 | 中位数 | min | max | 极差% | IQR | 目标 |
|---|---:|---:|---:|---:|---:|---:|---|
| `process_start_to_window_visible_ms` | ms | 387.52 | 367.29 | 414.73 | 12.2% | 18.34 | （参考：窗口壳先出现） |
| `process_start_to_dir_loaded_ms` | ms | **4,797.38** | 4,595.15 | 5,123.75 | 11.0% | 175.64 | < 1,500 ms |
| `did_finish_launching_to_dir_loaded_ms` | ms | 4,618.92 | 4,372.34 | 4,932.51 | 12.1% | 187.45 | （参考） |
| `settled_phys_footprint_mb` | MB | **634.13** | 633.69 | 638.32 | **0.7%** | 0.71 | < 200 MB |
| `peak_phys_footprint_mb` | MB | **634.28** | 633.80 | 638.38 | **0.7%** | 0.72 | < 250 MB |
| `child_cpu_ms_total` | ms | 4,805.10 | 4,595.55 | 5,162.15 | 11.8% | 141.64 | （参考） |

窗口壳在 **~0.39 s** 就可见，但用户要等 **~4.8 s** 目录才真正加载完成，且随后稳定占用 **~634 MB** 物理内存（内存指标离散度极低，spread 仅 0.7%）。`child_cpu_ms_total` 是从进程启动到目录加载完成后 3 s 静置结束这一整个观测窗口内的子进程累计 CPU 时间（user+system），不是纯 CPU 负载型基准（进程内存在多线程并行 IO/解析）。

### 4.10 `app-bundle-size` — 包体积基线（n = 7，极差均为 0）

| 指标 | 单位 | 中位数 | min = max |
|---|---:|---:|---|
| `app_bundle_bytes`（Release `.app` 内所有常规文件大小精确总和，arm64） | bytes | 12,537,867 | 12,537,867 |
| `app_bundle_mb` | MB | 11.96 | 11.96 |
| `binary_bytes`（`Contents/MacOS/FileManage`） | bytes | 10,254,608 | 10,254,608 |
| `binary_mb` | MB | 9.78 | 9.78 |

---

## 5. 已实测确认非瓶颈的护栏区域（保留基线防回退）

以下指标在基线上已经很好，设为「护栏指标」（后续优化不得让其相对基线回退超过 30%，除 `app-launch-1k` 驻留内存护栏为 20%），不作为本轮重点优化对象：

| 场景 | 指标 | 基线中位数 | min–max（极差%） | 解读 |
|---|---|---:|---:|---|
| `preview-image` | `preview_seq_8_load_render_median_ms` | 18.90 ms | 18.73–19.51 ms（4.1%） | 12 MP 图片加载 + 光栅化到 860×630 极快，图片预览本身不是瓶颈 |
| `preview-image` | `preview_storm_last_ready_after_last_switch_ms` | 28.94 ms | 27.57–31.93 ms（15.1%） | 以 40 ms 间隔连切 16 张全新图片，最后一张在最后一次切换后 ~29 ms 就绪 |
| `preview-image` | `preview_storm_peak_footprint_delta_mb` | 11.45 MB | 10.88–11.48 MB（5.3%） | 连切风暴峰值内存增量仅 ~11 MB，无内存暴涨 |
| `preview-image` | `preview_storm_cancelled_completed_count` | 0 个（全部 7 次均为 0） | 0 | 单张解码够快，绝大多数在 40 ms 取消窗口内已结束，未形成取消后重活积压 |
| `preview-docs` | `xlsx_2k_load_median_ms` | 30.20 ms | 29.50–33.41 ms（13.0%） | 2,000 行 xlsx 解析 ~30 ms，可接受 |
| `preview-docs` | `pdf_30p_load_and_first_render_median_ms` | 2.75 ms | 2.67–4.94 ms（绝对极差仅 2.27 ms） | PDFKit 加载+首页绘制极快 |
| `syntax-markdown` | `highlight_swift_250kb_median_ms` | 40.58 ms | 40.30–43.53 ms（8.0%） | 250 KB Swift 高亮 ~41 ms（生产中后台执行），护栏保留 |
| `syntax-markdown` | `render_markdown_1mb_median_ms` | 340.50 ms | 335.26–341.95 ms（2.0%） | 1 MB Markdown 渲染 ~340 ms（生产中后台执行），护栏保留 |

附带观察点（非本轮主矛盾，供 Profile 顺带核实）：`syntax_after_work_retained_footprint_mb` 中位数 **17.98 MB**（17.92–18.52 MB，spread 3.3%），即多轮高亮/Markdown 渲染并释放返回对象后，进程 `phys_footprint` 仍有 ~18 MB 净增（可能是系统字体/正则/布局缓存常驻，也可能是对象驻留，需 Memory Graph 确认）。

另外，在真实 App 启动运行日志中观察到一条 AppKit 警告：
`WARNING: Application performed a reentrant operation in its NSTableView delegate. This warning will become an assert in the future.`
虽然不影响当前运行，但 AppKit 明确提示未来版本会升级为断言崩溃，建议后续排查列表选择/滚动回写是否在 `NSTableView` delegate 回调内重入（如 `FileListView` / `BrowserColumnView` 的 `selection` binding 或 `ListScrollHelper`）。

---

## 6. 噪声来源与测量口径局限（阅读与对比数据前必读）

1. **页缓存是热的，但应用/进程缓存是冷的**：我们**没有**用 `sudo purge` 清空 macOS 内核页缓存（避免影响整机与用户操作）。因此 `dir_cold_load_ms`（489 ms）指的是「绕过 `DirectoryLoader` NSCache 冷启动读取」，底层文件数据已在 APFS 页缓存中。真实用户首次访问冷盘/网络盘会更慢。所有基线与后续优化在同一热页缓存口径下对比，结论有效，但绝对值不要外推到冷盘。
2. **整机后台负载**：测量期间有 Kettu、系统服务、用户常驻软件（含 `/Applications/FileManage.app`）同时运行，1 分钟 load average 在 **2.88–5.26** 之间波动。最明显受背景干扰的是 `search-scan`：7 次中第 5 次出现 `scan_wall_ms = 2,540.90 ms` 尖峰（其余多在 1.62–1.79 s），使 `scan_files_per_sec` 极差% 达到 38.2%（但 IQR 只有 3,094 files/s，中位数 39,095 稳健）。`search-ingest` 的主线程停滞也有 6.0% 极差（14.46–15.34 s），远小于其相对目标差距（目标 < 1 s），信号远强于噪声。
3. **内存分配器与压缩内存导致的驻留波动**：窗口开关后的净驻留增量 `footprint_retained_delta_mb`（min 116 MB，median 161 MB，spread 30.3%）受 `malloc` 页回收时机、堆碎片化与系统自动释放内存影响，比「存活对象个数」（`retained_app_states` 极差恒为 0）噪声更大。因此判断泄漏修复应**优先看弱引用存活计数归零（硬指标），辅以驻留内存增量（区间指标）**。而 `phys_footprint` 与 RSS 不同：本报告主内存指标一律采用 Apple Activity Monitor「内存」同口径的 **`phys_footprint`**（`proc_pid_rusage` 的 `ri_phys_footprint`），不把共享页/压缩页差异混进去。
4. **亚毫秒级指标的相对极差% 虚高**：例如 `pdf_30p_load_only_median_ms` 中位数 0.19 ms、min 0.14 ms、max 2.41 ms，相对极差% 高达 1198%，但绝对极差只有 **2.27 ms**（一次系统调度抢占即可造成）。同理 `idle_max_runloop_gap_ms`（最大间隔类指标）取的是区间最大值，天然易受单次离群尖峰影响（极差 186.6%），这类指标**应看 IQR 和绝对毫秒差，不要只看相对极差%**。`nav_max_runloop_gap`（17.82 ms）与空闲最大间隔（6.31 ms）差距不大，不能单独作为大卡顿证据（`BrowserModel` 在已按名称排好序的缓存上再按名称排一次只需 ~4 ms，而按「种类」重排才是 8.3 s 大头）。
5. **RunLoop 停滞计量的粒度**：`search-ingest` 的主线程停滞用主线程 RunLoop 上每 2 ms 触发的 `Timer` 测量（相邻 tick 间隔 > 5 ms 视为停滞，累加 `gap − 2 ms` 得到 `session_main_thread_stall_ms`）。由于 GCD/MainActor 执行器会在回到 CFRunLoop 定时器源之前连续执行一批任务，单次大排序的阻塞会被拆在多个任务间隙中，`session_max_main_stall_ms`（127 ms）**不等于单次排序函数耗时上限**（真实的单次 `results.sorted` 最大约 270 ms 量级，分散在连续 MainActor 任务块中）。后续精确函数级耗时请以 Profile 阶段的 Time Profiler 采样为准。该指标在相同代码下重复性很好（5 次 14.46–15.34 s），适合做横向 A/B 对比。
6. **「窗口可见」与「目录加载完成」的定义**：
   - 受本机沙盒限制，外部进程用 `CGWindowListCopyWindowInfo` 看不到子进程窗口，因此窗口可见时间由应用内探针直接读取 `NSWindow.isVisible == true` 且宽 ≥ 800、高 ≥ 500 的时刻计算（相对内核记录的进程创建时间 `kinfo_proc.p_starttime`），轮询间隔 2 ms（受当时主线程繁忙程度影响，主线程忙时观测时刻会后移，略偏保守）。它是 AppKit 标记窗口已 order-in 的时刻，**不等于 GPU 首帧像素上屏的精确时刻**。
   - 目录加载完成定义为 `BrowserModel.activeColumn.isLoading == false` 且 `entries` 非空；`app-launch-20k` 的 `loaded_entry_count` 每次都严格校验为 20,200。
7. **最坏位置/多选参数的敏感性**：`selection-main-thread` 特意选择了大数组中**靠后/靠前边界位置**的选择集（单选在第 19,500 项；`activeSelection` 多选在末尾 10 项；`activeSelectionEntries`/`targetEntries` 多选在前 300–309 项），因为线性查找 + 逐项 `hasSameFileLocation` 在选区靠近扫描末尾或大量非命中元素时成本最高。点选列表第一行时 `activeSelection` 会便宜很多，但只要用户点中底部文件或框选文件，就会踩到秒级卡顿。
8. **系统级外部服务未纳入主指标的原因**：`ThumbnailProvider`（`QLThumbnailGenerator`）走系统 `QuickLookSatellite` XPC 服务与系统缩略图缓存，首次生成和缓存命中性能差可达一个数量级，且耗时主要发生在外部守护进程而非本进程内，噪声远大于本进程代码差异，因此未把它列为核心基线指标（若后续 Profile 发现图标/缩略图线程或缓存问题，再单独补充带冷暖缓存区分的场景）。Spotlight（`NSMetadataQuery`）因结果数与索引状态依赖系统 Spotlight 索引进度，同样未作为确定性基线，本基准显式用 `.filesystem` 引擎保证确定性。测试夹具在正式计时前一次性生成并静置 2 秒以上，避开创建 14 万文件触发的 `fseventsd` 风暴直接干扰计时。
9. **多进程/多实例共享缓存影响**：`DirectoryLoader.shared` 是进程内单例，组件场景每次都在全新进程中跑，保证无跨场景缓存残留；而真实 App 场景每次都是新进程冷启动（窗口状态恢复保持开启，但因固定写入 `settings.lastFolderPath` 与 `restoreLastLocation=true`，起始目录确定）。App 包体积按 `ONLY_ACTIVE_ARCH=YES`（arm64 单架构）统计，与仓库早期 README 提到的通用二进制（universal）数字口径不同，对比时只用本基线同一口径。

---

## 7. 已入库的交付物与工具清单

- `Benchmarks/run_benchmarks.py`：主驱动（构建、隔离 bundle ID、fixture、逐场景 fresh-process 重跑、统计、目标/护栏判定、`--compare` 对比、Markdown/JSON 输出）。
- `Benchmarks/ComponentBenchmarks.swift`：9 个组件场景（含正确性防作弊校验）与媒体夹具生成器。
- `Benchmarks/ShimAppState.swift`：仅链接进基准可执行文件的最小 `AppState` 替身，使生产 `SearchSession.swift` 能独立编译并被直接测量。
- `Benchmarks/LaunchProbe.swift`：外部进程启动/采样/回收器（`posix_spawn` 隔离 stdout/stderr 到日志文件，只 `SIGTERM`/`SIGKILL` 自己 spawn 的子 PID 并用 `waitpid` 回收）。
- `Benchmarks/proc_metrics.c` / `.h`：C 语言封装的 `proc_pid_rusage` 读取与 `mach_timebase_info` CPU 单位换算（已交叉验证 `getrusage` 误差 < 0.2%）。
- `Benchmarks/prepare_fixtures.py`：确定性测试数据生成。
- `Benchmarks/baseline-results.json`：本次全部原始逐次数据、中位数、IQR、标准差、极差、机器/负载/构建元数据（已提交，供后续步骤 `--compare` 直接读取）。
- 应用侧基准挂接（正常启动零影响）：`FileManage/App/PerfBenchRunner.swift`（新增），`AppDelegate.swift`（增加 `applicationDidFinishLaunching` 转调 `startIfNeeded`），`AppWindows.swift`（将 `appState(for:)` 从 `private` 放宽为模块内可见，供探针获取窗口对应的 `AppState`）。
- 验证：`xcodebuild` Debug 普通构建（不覆盖 bundle ID）与 Release 构建均通过，`Tests/BrowserModelViewTests.swift` 独立测试运行通过。

---

## 8. 交给下一步（Profile）的线索与代码嫌疑点

以下是基于**代码阅读 + 上述实测数据**定位出的高嫌疑代码位置。注意：具体因果占比（尤其是大目录 634 MB 内存构成与窗口泄漏的所有持有链）仍需在 Profile 阶段用 Instruments / `leaks` / Memory Graph / `vmmap` 做证据闭环确认，不在 Baseline 阶段提前下最终结论。

1. **选择/派生属性 O(N·S) 且内嵌 `standardizedFileURL.path`**
   - `FileManage/Models/BrowserModel.swift:58-101`（`activeSelection`、`activeSelectionEntries`、`targetEntries` 中 `selected.contains { $0.hasSameFileLocation(as: ...) }` 嵌套循环）；`FileEntry.swift:53-62`（`hasSameFileLocation` 每次调用两次 `standardizedFileURL.path`，实测单对比较约微秒级开销，20,200 × 10 ≈ 20 万次/次调用即解释秒级卡顿）。
   - 选后修剪的嵌套扫描：`BrowserModel.swift:352-361`（`pruneSelectionToVisibleEntries`）、`547-557`（`load` 中 `candidates.contains`）。
   - `visibleRows`/`visibleEntries` 每次访问全量重建数组：`BrowserModel.swift:276-292`；`FileListView.swift:29-43`（`rows`）与 `231`（`ForEach(Array(rows.enumerated()), id: \.element.id)`）每次 body 重建枚举元组数组与字符串 id。
   - 高频读取源：`ContentView.swift:187-189`（`.onChange(of: app.browser.activeSelection?.url)` 每次 body 求值）、`271-272`（`commandActions` 每次读 `activeSelection` + `activeSelectionEntries`）、`418`（`syncPreviewSelection`）；`FileListView.swift` 各 `onKeyPress`、`FileContextMenu`（`Views/FileItemActions.swift:17-19, 63` 每次菜单项求值 `targets`）。
2. **搜索结果每 64 条批次在主线程全量重排**
   - `SearchSession.swift:270-272`（每个 `.batch` `results.append` 后立刻 `resort()`），`284-312`（`results.sorted` + `lhs.name.localizedStandardCompare` + `lhs.url.path` tiebreak，`displayed = ...` 全量复制并触发 Observation 重绘）。313 个批次 × 平均 ~10,000 项排序，解释了 14.7 s 主线程停滞。
   - `SearchEngine.swift:12`（`batchSize = 64`）、`220-223`（按 64 条 yield）；`SearchModels.swift:200`（默认 `limit = 20_000`）。引擎侧也有次级热点：`SearchEngine.swift:153` 每项 `url.standardizedFileURL.path`（冷扫描统计 `scanned_count` 时跳过系统路径用），以及 `159` 对已预取 key 的目录枚举器再次调用 `url.resourceValues`。
3. **「种类」排序在比较器中反复求 `UTType.localizedDescription`**
   - `FileSorting.swift:26-33`（`.kind` 每次比较调用两次 `kindText`，含 `contentType?.localizedDescription`），20,200 项 N log N 比较 ≈ 50 万次 UTI 描述查询，解释稳定的 **8.29 s**。另 `DirectoryLoader.swift:91-96` 加载时先按名称 `localizedStandardCompare` 排一遍，`BrowserModel.load` 第 531 行又排一遍（双重排序）。
   - 行文本格式化：`FileListFormatting.swift:3-36`（每行重复 `ByteCountFormatter.string`、`.dateTime` FormatStyle 格式化、`UTType.localizedDescription`），20,200 行一遍 **358.85 ms**。
4. **目录加载与缓存**（`DirectoryLoader.swift:21-22, 41, 58-96`，`BrowserModel.swift:166-177`）
   - `cost: entries.count * 96` 严重低估真实驻留（实测约 1,330 B/项，13.8 倍偏差），导致 96 MB 名义预算实际可驻留 GB 级内存。
   - `BrowserModel.navigate` 第 166–167 行先读缓存展示、紧接着立刻 `loader.invalidate(target)` 使后台再全量读盘一次并再次 `sortFileEntries`；`DirectoryLoader.load` 请求 6 个 `URLResourceKey`（含 `tagNamesKey` 读扩展属性、`contentTypeKey`）后还逐项二次 `resourceValues`。
   - 真实 App 打开 20,200 项后稳定驻留 **634 MB**（比 1,040 项多 ~532 MB，但数据模型本身只需几十 MB）：需要在 Profile 阶段用 Memory Graph / `vmmap` 查清是 `List`/`ForEach(Array(rows.enumerated()))` 行对象/标识符物化、`NSTableView` 行视图缓存、还是其他大数组/字符串分配所致。
5. **窗口关闭后对象不释放**
   - 已确认的代码级强持有：`FileManage/App/AppWindows.swift:11-16`（`Entry.appState` 为强引用 `let`，`entries: [Entry]` 强持有数组），`AppWindows.swift:27-29` 只在**下一次 `register` 新窗口时**才清理 `$0.window == nil` 的死亡窗口条目。关闭全部窗口后若没有新窗口注册，旧 `Entry`（连同 `AppState` → `TabManager` → `TabItem` → 各 `BrowserModel` → 大量 `FileEntry` 数组、各种订阅/闭包）一直驻留。
   - Profile 建议：用 Memory Graph 或 `leaks --groupByType` 确认从 `AppWindows.shared` 到 `AppState` 的引用路径，并检查是否还存在 SwiftUI `WindowGroup` 场景未销毁、闭包循环引用（如 `UndoHistory` 闭包、`AppState` 回调属性）或 `NSWindow` delegate 持有链，确保关闭窗口时不仅删 `AppWindows` 条目、所有关联资源都能释放。
6. **建议的 Profile 工具动作**：用 `xctrace record --template 'Time Profiler'`（或 Instruments CLI）对 `app-launch-20k` 与 `search-ingest` 采样主线程热点权重；对 `app-window-churn` 运行后进程使用 `leaks <pid>` / Memory Graph 验证根引用链；用 `vmmap -summary <pid>` 对比 1k 与 20k 目录下的 `MALLOC`、`Swift` 堆、`CG Image`/位图区占比。同时顺手定位 `NSTableView delegate` 重入警告来源。
