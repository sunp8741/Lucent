#!/usr/bin/env python3
"""Repeatable performance & memory benchmark suite for FileManage.

Compiles real production Swift sources into a standalone benchmark binary, builds the
Release app under an isolated bundle ID (dev.sunpeng.FileManage.Bench) so the user's
installed /Applications/FileManage.app is never touched, then runs every scenario in
fresh child processes N >= 5 times (1 untimed warmup before measured runs) and records
median, spread (min/max, max-min, IQR, stdev) plus machine/settings metadata.

Usage:
    python3 Benchmarks/run_benchmarks.py --save Benchmarks/baseline-results.json
    python3 Benchmarks/run_benchmarks.py --save build/benchmarks/after.json \
        --compare Benchmarks/baseline-results.json
"""
from __future__ import annotations

import argparse
import datetime
import json
import math
import os
import pathlib
import statistics
import subprocess
import sys
import time

REPO = pathlib.Path(__file__).resolve().parent.parent
BENCH_DIR = REPO / "Benchmarks"
BUILD_DIR = REPO / "build" / "benchmarks"
DERIVED_DIR = REPO / "build" / "benchmarks-derived"
BENCH_BUNDLE_ID = "dev.sunpeng.FileManage.Bench"

# Production source files linked into the standalone ComponentBenchmarks executable.
COMPONENT_SOURCES = [
    "FileManage/Models/FileEntry.swift",
    "FileManage/Models/ViewMode.swift",
    "FileManage/Models/FileSorting.swift",
    "FileManage/Models/DirectoryLoader.swift",
    "FileManage/Models/BrowserModel.swift",
    "FileManage/Models/AppSettings.swift",
    "FileManage/Models/ContextMenuItem.swift",
    "FileManage/Models/DirectoryVisitRecord.swift",
    "FileManage/Models/KeyboardShortcutBinding.swift",
    "FileManage/Models/WorkspacePreset.swift",
    "FileManage/Models/ServerAddress.swift",
    "FileManage/Models/TabItem.swift",
    "FileManage/Models/TabManager.swift",
    "FileManage/Models/SearchModels.swift",
    "FileManage/Models/SearchSession.swift",
    "FileManage/Models/PreviewContent.swift",
    "FileManage/Services/SearchEngine.swift",
    "FileManage/Services/SpotlightSearchEngine.swift",
    "FileManage/Services/FileImport.swift",
    "FileManage/Services/ArchiveExtractor.swift",
    "FileManage/Services/ArchiveBrowserService.swift",
    "FileManage/Services/XLSXLoader.swift",
    "FileManage/Services/CodeSyntaxHighlighter.swift",
    "FileManage/Services/PreviewLoader.swift",
    "FileManage/Services/IconProvider.swift",
    "FileManage/Views/FileListFormatting.swift",
]

# scenario -> {runs_kind: normal|heavy, kind: component|app, ...}
SCENARIO_SPECS = {
    "dir-sort-load": {
        "runs_kind": "heavy", "kind": "component",
        "title": "大目录冷加载、四键排序与行文本格式化（20,200 项）",
        "description": "DirectoryLoader 冷缓存读取 flat20k（20,000 文件 + 200 子目录）；对随机打乱后的条目分别按名称/日期/大小/种类排序（sortFileEntries）；模拟一行四列文本格式化。",
    },
    "browser-nav": {
        "runs_kind": "normal", "kind": "component",
        "title": "缓存命中下 BrowserModel.navigate 导航与 RunLoop 卡顿",
        "description": "预填充 DirectoryLoader 缓存后，在 MainActor 上连续执行 5 次 navigate，测量 navigate() 同步主线程耗时、至 isLoading=false 的完整耗时，以及 5ms RunLoop Timer 最大间隔（对照空闲 RunLoop 间隔）。",
    },
    "selection-main-thread": {
        "runs_kind": "heavy", "kind": "component",
        "title": "主线程选中态与可见行派生计算（20,200 项）",
        "description": "BrowserModel 加载 20,200 项后读取 visibleRows/activeSelection/activeSelectionEntries/targetEntries。FileListView 每帧读 visibleRows，ContentView 每次 body 读取 4 次选中派生属性；多选 10 项测试 O(N*S*URL 规范化) 复杂度。",
    },
    "dir-cache-footprint": {
        "runs_kind": "normal", "kind": "component",
        "title": "DirectoryLoader 缓存驻留内存与计费模型偏差",
        "description": "在 30 个叶目录（各 4,000 项）上通过 DirectoryLoader.shared.entries 读取并只让 NSCache 持有，分别在 15 目录（60,000 项）与 30 目录（120,000 项）处测进程 phys_footprint 增量，对照代码按 entries.count * 96 字节上报的 cost 与 96MB totalCostLimit。",
    },
    "search-scan": {
        "runs_kind": "normal", "kind": "component",
        "title": "SearchEngine 文件系统纯扫描吞吐（默认 20,000 命中上限）",
        "description": "在 tree120k（30 叶目录×4,000 文件 + node_modules/.git 噪声目录）中用 filesystem 引擎搜索 'report'（命中超过 20,000 默认上限）。仅消费事件流不重排，测量纯引擎耗时、首批次延迟与 files/s。",
    },
    "search-ingest": {
        "runs_kind": "heavy", "kind": "component",
        "title": "真实 SearchSession 实时搜索端到端与主线程停滞",
        "description": "实例化真实生产 SearchSession（custom scope 指向 tree120k，filesystem 引擎，query='report'，调用 searchNow()），在 MainActor 用 2ms RunLoop Timer 计量总耗时、累计主线程停滞时间（间隔>5ms 的缺口累计）与最大单次主线程停滞。",
    },
    "syntax-markdown": {
        "runs_kind": "normal", "kind": "component",
        "title": "代码语法高亮（250KB Swift）与 Markdown 渲染（1MB）（护栏指标）",
        "description": "直接调用 CodeSyntaxHighlighter.highlight(.swift) 与 renderMarkdown，预热字体后测多次中位数（生产中在后台 Task.detached 执行，此处测纯生成延迟与驻留内存）。",
    },
    "preview-image": {
        "runs_kind": "normal", "kind": "component",
        "title": "12MP 图片预览加载+光栅化与快速连按切换（护栏/取消行为）",
        "description": "顺序预览 8 张全新 4032×3024 JPEG（加载+rasterize 到 860×630），随后以 40ms 间隔连切 16 张全新图片并在切换时取消前一个 Task，测量最终选中图就绪耗时、全部后台工作排空时间、已取消任务仍完成解码数与峰值 phys_footprint 增量。",
    },
    "preview-docs": {
        "runs_kind": "normal", "kind": "component",
        "title": "xlsx（2,000 行）与 PDF（30 页）预览加载（护栏指标）",
        "description": "调用 PreviewLoader.load 测量 xlsx 解析与 PDF 加载+首页渲染延迟。",
    },
    "app-launch-1k": {
        "runs_kind": "normal", "kind": "app", "scenario_flag": "startup-load", "folder": "typical1k", "settle": 3.0,
        "title": "真实 Release App 冷启动（1,040 项目录）",
        "description": "每次全新进程冷启动 Release FileManage.app（隔离 bundle ID dev.sunpeng.FileManage.Bench，restoreLastLocation 指向 typical1k），测量进程创建至窗口可见、至目录加载完成的耗时，及外部采样 phys_footprint 峰值与稳定值。",
    },
    "app-launch-20k": {
        "runs_kind": "normal", "kind": "app", "scenario_flag": "startup-load", "folder": "flat20k", "settle": 3.0,
        "title": "真实 Release App 冷启动并加载大目录（20,200 项）",
        "description": "每次全新进程冷启动 Release FileManage.app 并进入 flat20k（20,200 项），测量窗口可见时间、目录 isLoading=false 时间、启动后 CPU 时间以及 phys_footprint 峰值/稳定驻留内存。",
    },
    "app-window-churn": {
        "runs_kind": "heavy", "kind": "app", "scenario_flag": "window-churn", "folder": "typical1k", "settle": 1.0,
        "title": "真实 App 窗口开关泄漏（连续打开并关闭 8 个窗口）",
        "description": "关闭启动默认窗后，以真实 ContentView+AppState+WindowReader+AppWindows.register 结构打开 8 个窗口（每窗左右两个 BrowserModel 各加载 1,040 项），全部加载完成后关闭并释放引用，等待 3s+RunLoop 排空后统计仍存活的 AppState/BrowserModel 数（弱引用计数）与净驻留 phys_footprint 增量。",
    },
    "app-bundle-size": {
        "runs_kind": "normal", "kind": "bundle",
        "title": "Release App 包体积与二进制体积",
        "description": "Release（arm64，ONLY_ACTIVE_ARCH=YES）FileManage.app 内所有文件大小精确字节总和，以及主可执行文件 Mach-O 大小。",
    },
}

# Proposed targets (user gave no numeric SLA). Targets are per (scenario, metric).
# op: '<' | '<=' | '>' | '>=' | '==' ; guardrail entries use {"guardrail_pct": 30} (allowed regression band).
TARGETS = {
    "dir-sort-load": {
        "dir_cold_load_ms": ("<", 300.0),
        "sort_kind_ms": ("<", 200.0),
        "sort_name_median_ms": ("<", 40.0),
        "sort_size_median_ms": ("<", 30.0),
        "sort_date_median_ms": ("<", 25.0),
        "row_text_format_20k_median_ms": ("<", 100.0),
    },
    "browser-nav": {
        "nav_until_loaded_median_ms": ("<", 200.0),
    },
    "selection-main-thread": {
        "visible_rows_rebuild_avg_ms": ("<", 10.0),
        "active_selection_single_avg_ms": ("<", 3.0),
        "contentview_selection_reads_single_ms": ("<", 20.0),
        "active_selection_multi10_ms": ("<", 15.0),
        "active_selection_entries_multi10_ms": ("<", 15.0),
        "target_entries_multi10_ms": ("<", 15.0),
    },
    "dir-cache-footprint": {
        "footprint_delta_30dirs_mb": ("<=", 96.0),  # NSCache totalCostLimit = 96MB
    },
    "search-scan": {
        "scan_files_per_sec": (">=", 50000.0),
    },
    "search-ingest": {
        "session_total_wall_ms": ("<", 3000.0),
        "session_main_thread_stall_ms": ("<", 1000.0),
        "session_max_main_stall_ms": ("<", 16.7),
    },
    "syntax-markdown": {
        "highlight_swift_250kb_median_ms": {"guardrail_pct": 30.0},
        "render_markdown_1mb_median_ms": {"guardrail_pct": 30.0},
    },
    "preview-image": {
        "preview_seq_8_load_render_median_ms": {"guardrail_pct": 30.0},
    },
    "preview-docs": {
        "xlsx_2k_load_median_ms": {"guardrail_pct": 30.0},
        "pdf_30p_load_and_first_render_median_ms": {"guardrail_pct": 30.0},
    },
    "app-launch-1k": {
        "process_start_to_window_visible_ms": ("<", 800.0),
        "process_start_to_dir_loaded_ms": ("<", 800.0),
        "settled_phys_footprint_mb": {"guardrail_pct": 20.0},
    },
    "app-launch-20k": {
        "process_start_to_dir_loaded_ms": ("<", 1500.0),
        "peak_phys_footprint_mb": ("<", 250.0),
        "settled_phys_footprint_mb": ("<", 200.0),
    },
    "app-window-churn": {
        "retained_app_states_after_close": ("==", 0.0),
        "retained_browsers_after_close": ("==", 0.0),
        "footprint_retained_delta_mb": ("<", 40.0),
    },
    "app-bundle-size": {},
}

METRIC_UNITS = {
    "files_per_sec": "files/s",
    "dir_cold_load_entries_per_sec": "entries/s",
    "scan_files_per_sec": "files/s",
    "app_bundle_bytes": "bytes",
    "binary_bytes": "bytes",
}


def unit_for(metric: str) -> str:
    if metric in METRIC_UNITS:
        return METRIC_UNITS[metric]
    if metric.endswith("_bytes"):
        return "bytes"
    if "_mb" in metric or metric.endswith("mb"):
        return "MB"
    if metric.endswith("_ms"):
        return "ms"
    if "footprint_mb" in metric:
        return "MB"
    return "count"


def check_target(scenario: str, metric: str, median_val: float, baseline_median: float | None = None):
    spec = TARGETS.get(scenario, {}).get(metric)
    if spec is None:
        return None
    if isinstance(spec, dict):
        # guardrail: if baseline given, compare against baseline band; else record informational
        pct = spec["guardrail_pct"]
        if baseline_median is not None and baseline_median > 0:
            change = (median_val - baseline_median) / baseline_median * 100.0
            return {"kind": "guardrail", "allowed_change_pct": pct, "change_pct": change, "met": change <= pct}
        return {"kind": "guardrail", "allowed_change_pct": pct, "met": None}
    op, val = spec
    if op == "<":
        met = median_val < val
    elif op == "<=":
        met = median_val <= val
    elif op == ">":
        met = median_val > val
    elif op == ">=":
        met = median_val >= val
    elif op == "==":
        met = median_val == val
    else:
        met = None
    return {"kind": "target", "op": op, "value": val, "met": met}


def run_cmd(cmd: list[str], **kwargs) -> subprocess.CompletedProcess:
    return subprocess.run(cmd, check=True, **kwargs)


def sh_out(cmd: list[str]) -> str:
    p = subprocess.run(cmd, capture_output=True, text=True, check=True, cwd=str(REPO))
    return p.stdout.strip()


def collect_machine_info() -> dict:
    batt = subprocess.run(["pmset", "-g", "batt"], capture_output=True, text=True).stdout.splitlines()
    pmset_g = subprocess.run(["pmset", "-g"], capture_output=True, text=True).stdout
    low_power = None
    for line in pmset_g.splitlines():
        if "lowpowermode" in line:
            low_power = line.strip().split()[-1]
            break
    therm = subprocess.run(["pmset", "-g", "therm"], capture_output=True, text=True).stdout
    therm_lines = [l.strip() for l in therm.splitlines() if l.strip()]
    return {
        "cpu": sh_out(["sysctl", "-n", "machdep.cpu.brand_string"]),
        "logical_cpus": int(sh_out(["sysctl", "-n", "hw.ncpu"])),
        "memory_gb": round(int(sh_out(["sysctl", "-n", "hw.memsize"])) / (1024 ** 3), 1),
        "macos_version": sh_out(["sw_vers", "-productVersion"]),
        "macos_build": sh_out(["sw_vers", "-buildVersion"]),
        "xcode_version": sh_out(["xcodebuild", "-version"]).replace("\n", " "),
        "swiftc_version": sh_out(["swiftc", "--version"]).splitlines()[0],
        "power_source": batt[0].strip() if batt else "unknown",
        "low_power_mode": low_power,
        "thermal_notes": therm_lines,
        "arch": os.uname().machine,
    }


def build_all(work_dir: pathlib.Path) -> dict:
    BUILD_DIR.mkdir(parents=True, exist_ok=True)
    run_cmd(["xcrun", "clang", "-O2", "-Wall", "-Wextra", "-c", str(BENCH_DIR / "proc_metrics.c"), "-o", str(BUILD_DIR / "proc_metrics.o")])

    comp_out = BUILD_DIR / "ComponentBenchmarks"
    comp_cmd = [
        "swiftc", "-O", "-wmo", "-swift-version", "5", "-parse-as-library",
        "-import-objc-header", str(BENCH_DIR / "proc_metrics.h"),
        *[str(REPO / p) for p in COMPONENT_SOURCES],
        str(BENCH_DIR / "ShimAppState.swift"),
        str(BENCH_DIR / "ComponentBenchmarks.swift"),
        str(BUILD_DIR / "proc_metrics.o"),
        "-o", str(comp_out),
    ]
    p = subprocess.run(comp_cmd, cwd=REPO, capture_output=True, text=True)
    (work_dir / "compile-component.log").write_text(p.stdout + p.stderr, encoding="utf-8")
    if p.returncode != 0:
        raise RuntimeError(f"ComponentBenchmarks compile failed:\n{p.stderr[-3000:]}")

    lp_out = BUILD_DIR / "LaunchProbe"
    lp_cmd = [
        "swiftc", "-O", "-wmo", "-swift-version", "5", "-parse-as-library",
        "-import-objc-header", str(BENCH_DIR / "proc_metrics.h"),
        str(BENCH_DIR / "LaunchProbe.swift"),
        str(BUILD_DIR / "proc_metrics.o"),
        "-o", str(lp_out),
    ]
    p = subprocess.run(lp_cmd, cwd=REPO, capture_output=True, text=True)
    (work_dir / "compile-launchprobe.log").write_text(p.stdout + p.stderr, encoding="utf-8")
    if p.returncode != 0:
        raise RuntimeError(f"LaunchProbe compile failed:\n{p.stderr[-3000:]}")

    xcode_cmd = [
        "xcodebuild", "-project", str(REPO / "FileManage.xcodeproj"), "-scheme", "FileManage",
        "-configuration", "Release", "-derivedDataPath", str(DERIVED_DIR),
        f"PRODUCT_BUNDLE_IDENTIFIER={BENCH_BUNDLE_ID}", "ONLY_ACTIVE_ARCH=YES", "build",
    ]
    p = subprocess.run(xcode_cmd, cwd=REPO, capture_output=True, text=True)
    (work_dir / "xcodebuild.log").write_text(p.stdout + p.stderr, encoding="utf-8")
    if p.returncode != 0:
        raise RuntimeError(f"xcodebuild Release failed:\n{(p.stdout + p.stderr)[-3000:]}")

    app_path = DERIVED_DIR / "Build" / "Products" / "Release" / "FileManage.app"
    binary = app_path / "Contents" / "MacOS" / "FileManage"
    return {
        "component_bin": str(comp_out),
        "launch_probe_bin": str(lp_out),
        "app_path": str(app_path),
        "app_binary": str(binary),
    }


def bundle_metrics(app_path: str, binary_path: str) -> dict:
    total_bytes = 0
    for root, _dirs, files in os.walk(app_path):
        for f in files:
            fp = os.path.join(root, f)
            if os.path.isfile(fp) and not os.path.islink(fp):
                total_bytes += os.lstat(fp).st_size
    bin_bytes = os.lstat(binary_path).st_size
    return {
        "app_bundle_bytes": float(total_bytes),
        "app_bundle_mb": total_bytes / (1024 * 1024),
        "binary_bytes": float(bin_bytes),
        "binary_mb": bin_bytes / (1024 * 1024),
    }


def compute_stats(values: list[float]) -> dict:
    s = sorted(values)
    n = len(s)
    med = statistics.median(s)
    mean = statistics.mean(s)
    stdev = statistics.stdev(s) if n >= 2 else 0.0

    def quantile(q: float) -> float:
        if n == 1:
            return s[0]
        pos = (n - 1) * q
        lo = int(math.floor(pos))
        hi = min(lo + 1, n - 1)
        frac = pos - lo
        return s[lo] * (1 - frac) + s[hi] * frac

    p25 = quantile(0.25)
    p75 = quantile(0.75)
    spread = max(s) - min(s)
    return {
        "n": n,
        "median": med,
        "mean": mean,
        "min": min(s),
        "max": max(s),
        "p25": p25,
        "p75": p75,
        "iqr": p75 - p25,
        "stdev": stdev,
        "spread_abs": spread,
        "spread_pct_of_median": (spread / med * 100.0) if med else None,
    }


def set_bench_defaults(target_dir: str) -> None:
    subprocess.run(["defaults", "write", BENCH_BUNDLE_ID, "settings.restoreLastLocation", "-bool", "true"], check=True)
    subprocess.run(["defaults", "write", BENCH_BUNDLE_ID, "settings.lastFolderPath", "-string", target_dir], check=True)
    subprocess.run(["defaults", "write", BENCH_BUNDLE_ID, "settings.showHiddenFiles", "-bool", "false"], check=True)


def run_app_once(bins: dict, scenario: str, spec: dict, fixtures: str, work_dir: pathlib.Path, tag: str) -> dict:
    folder = spec["folder"]
    target_dir = os.path.join(fixtures, folder)
    set_bench_defaults(target_dir)

    scenario_flag = spec["scenario_flag"]
    perf_json = str(work_dir / f"child-{scenario}-{tag}.json")
    if os.path.exists(perf_json):
        os.remove(perf_json)
    child_log = str(work_dir / f"child-{scenario}-{tag}.log")

    p = subprocess.run([
        bins["launch_probe_bin"], "--exec", bins["app_binary"],
        "--settle-seconds", str(spec["settle"]), "--timeout", "60",
        "--perf-bench", scenario_flag, "--perf-target", target_dir,
        "--child-log", child_log, "--wait-for-file", perf_json,
    ], capture_output=True, text=True, timeout=90)

    if p.returncode != 0 or not os.path.exists(perf_json):
        tail = ""
        if os.path.exists(child_log):
            tail = pathlib.Path(child_log).read_text(errors="ignore")[-1500:]
        raise RuntimeError(f"{scenario} failed (rc={p.returncode}): {p.stderr}\n{tail}")

    ext = json.loads(p.stdout.strip())
    inner_doc = json.loads(pathlib.Path(perf_json).read_text())
    if inner_doc.get("error"):
        raise RuntimeError(f"{scenario} in-app error: {inner_doc['error']}")
    inner = inner_doc["metrics"]

    if scenario == "app-launch-1k" and int(inner.get("loaded_entry_count", 0)) != 1040:
        raise RuntimeError(f"app-launch-1k expected 1040 entries, got {inner.get('loaded_entry_count')}")
    if scenario == "app-launch-20k" and int(inner.get("loaded_entry_count", 0)) != 20200:
        raise RuntimeError(f"app-launch-20k expected 20200 entries, got {inner.get('loaded_entry_count')}")
    if scenario == "app-window-churn" and int(inner.get("loaded_browsers_before_close", 0)) != 16:
        raise RuntimeError("app-window-churn did not load all 16 browsers before close")

    merged = dict(ext)
    merged.update(inner)
    return merged


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--runs", type=int, default=7, help="Measured repetitions for normal scenarios (must be >= 5)")
    parser.add_argument("--heavy-runs", type=int, default=5, help="Measured repetitions for heavy scenarios (must be >= 5)")
    parser.add_argument("--warmup", type=int, default=1, help="Untimed warmup runs before measured runs")
    parser.add_argument("--fixtures", default="/tmp/filemanage-perf-fixtures")
    parser.add_argument("--label", default="baseline")
    parser.add_argument("--save", default=None, help="Write canonical JSON result to this path")
    parser.add_argument("--compare", default=None, help="Baseline JSON path to compare medians against")
    parser.add_argument("--only", default=None, help="Comma-separated subset of scenario names")
    parser.add_argument("--skip-build", action="store_true", help="Skip recompiling (debug only)")
    args = parser.parse_args()

    if args.runs < 5 or args.heavy_runs < 5:
        raise SystemExit("--runs and --heavy-runs must both be >= 5")

    selected = list(SCENARIO_SPECS.keys())
    if args.only:
        only_set = set(args.only.split(","))
        selected = [s for s in selected if s in only_set]
        unknown = only_set - set(SCENARIO_SPECS)
        if unknown:
            raise SystemExit(f"unknown scenarios: {sorted(unknown)}")

    ts = datetime.datetime.now().strftime("%Y%m%d-%H%M%S")
    work_dir = BUILD_DIR / "results" / f"{args.label}-{ts}"
    work_dir.mkdir(parents=True, exist_ok=True)

    print(f"[bench] Work directory: {work_dir}", flush=True)
    bins = build_all(work_dir) if not args.skip_build else {
        "component_bin": str(BUILD_DIR / "ComponentBenchmarks"),
        "launch_probe_bin": str(BUILD_DIR / "LaunchProbe"),
        "app_path": str(DERIVED_DIR / "Build" / "Products" / "Release" / "FileManage.app"),
        "app_binary": str(DERIVED_DIR / "Build" / "Products" / "Release" / "FileManage.app" / "Contents" / "MacOS" / "FileManage"),
    }

    run_cmd([sys.executable, str(BENCH_DIR / "prepare_fixtures.py"), "--root", args.fixtures, "--media-helper", bins["component_bin"]])
    time.sleep(2.0)  # let fseventsd / icon caches settle after fixture check

    machine = collect_machine_info()
    git_commit = sh_out(["git", "rev-parse", "HEAD"]) if not args.skip_build else sh_out(["git", "rev-parse", "HEAD"])
    git_branch = sh_out(["git", "rev-parse", "--abbrev-ref", "HEAD"])

    results = {
        "schema_version": 1,
        "label": args.label,
        "created_at": datetime.datetime.now().astimezone().isoformat(),
        "git": {"commit": git_commit, "branch": git_branch},
        "machine": machine,
        "settings": {
            "component_compile_flags": "swiftc -O -wmo -swift-version 5 -parse-as-library (production FileManage/*.swift linked directly)",
            "app_build": f"xcodebuild Release, SWIFT_COMPILATION_MODE=wholemodule, ONLY_ACTIVE_ARCH=YES (arm64), deployment target macOS 15.0, CODE_SIGN_IDENTITY=-, isolated bundle id {BENCH_BUNDLE_ID}",
            "app_bundle_id": BENCH_BUNDLE_ID,
            "normal_runs": args.runs,
            "heavy_runs": args.heavy_runs,
            "warmup_runs_untimed": args.warmup,
            "process_model": "each repetition runs in a fresh child process; OS page cache is warm (no sudo purge)",
            "loadavg_1m_at_start": os.getloadavg()[0],
        },
        "scenarios": {},
    }

    raw_log_path = work_dir / "results-partial.json"

    for sc in selected:
        spec = SCENARIO_SPECS[sc]
        kind = spec["kind"]
        n_runs = args.runs if spec["runs_kind"] == "normal" else args.heavy_runs
        warmups = 0 if kind == "bundle" else args.warmup

        print(f"\n=== Scenario: {sc} ({spec['title']}) — {n_runs} measured runs + {warmups} warmup ===", flush=True)
        raw_runs: list[dict] = []
        loadavgs: list[float] = []
        t_sc0 = time.time()

        total_iterations = warmups + n_runs
        for i in range(total_iterations):
            is_warmup = i < warmups
            tag = f"warmup-{i}" if is_warmup else f"run-{i - warmups + 1}"
            la = os.getloadavg()[0]
            t0 = time.time()

            if kind == "component":
                p = subprocess.run(
                    [bins["component_bin"], "--scenario", sc, "--fixtures", args.fixtures],
                    capture_output=True, text=True, timeout=240,
                )
                if p.returncode != 0:
                    (work_dir / f"{sc}-{tag}-stderr.log").write_text(p.stderr, encoding="utf-8")
                    raise RuntimeError(f"{sc} {tag} failed (rc={p.returncode}):\n{p.stderr[-1500:]}")
                out_doc = json.loads(p.stdout.strip().splitlines()[-1])
                metrics = out_doc["metrics"]
            elif kind == "app":
                metrics = run_app_once(bins, sc, spec, args.fixtures, work_dir, tag)
            elif kind == "bundle":
                metrics = bundle_metrics(bins["app_path"], bins["app_binary"])
            else:
                raise RuntimeError(f"bad kind {kind}")

            dt = time.time() - t0
            if is_warmup:
                print(f"  [warmup] {dt:.2f}s wall (untimed)", flush=True)
            else:
                raw_runs.append(metrics)
                loadavgs.append(la)
                if sc == "selection-main-thread":
                    key_info = f"selSingle={metrics['active_selection_single_avg_ms']:.0f}ms, multi10={metrics['active_selection_multi10_ms']:.0f}ms"
                elif sc == "search-ingest":
                    key_info = f"total={metrics['session_total_wall_ms']:.0f}ms, stall={metrics['session_main_thread_stall_ms']:.0f}ms"
                elif sc == "dir-sort-load":
                    key_info = f"kind={metrics['sort_kind_ms']:.0f}ms, load={metrics['dir_cold_load_ms']:.0f}ms"
                elif kind == "app":
                    key_info = ", ".join(f"{k}={v:.1f}" for k, v in list(metrics.items())[:3])
                else:
                    k0 = next(iter(metrics))
                    key_info = f"{k0}={metrics[k0]:.3f}"
                print(f"  [run {len(raw_runs)}/{n_runs}] {dt:.2f}s wall | {key_info} | loadavg={la:.2f}", flush=True)

        metric_names = sorted({k for r in raw_runs for k in r})
        summary = {}
        for m in metric_names:
            vals = [r[m] for r in raw_runs if m in r and r[m] is not None and not (isinstance(r[m], float) and math.isnan(r[m]))]
            st = compute_stats(vals)
            st["unit"] = unit_for(m)
            st["target"] = check_target(sc, m, st["median"])
            summary[m] = st

        results["scenarios"][sc] = {
            "title": spec["title"],
            "description": spec["description"],
            "runs": n_runs,
            "warmup_runs": warmups,
            "wall_seconds_total": time.time() - t_sc0,
            "loadavg_1m_per_measured_run": loadavgs,
            "summary": summary,
            "raw_runs": raw_runs,
        }
        results["settings"]["loadavg_1m_latest"] = os.getloadavg()[0]
        raw_log_path.write_text(json.dumps(results, ensure_ascii=False, indent=2), encoding="utf-8")
        print(f"  -> completed in {time.time() - t_sc0:.1f}s, metrics recorded: {len(metric_names)}", flush=True)

    save_path = pathlib.Path(args.save).resolve() if args.save else (work_dir / "results.json")
    save_path.parent.mkdir(parents=True, exist_ok=True)
    save_path.write_text(json.dumps(results, ensure_ascii=False, indent=2), encoding="utf-8")
    print(f"\n[bench] Saved full JSON results to {save_path}", flush=True)

    # Markdown summary (always next to results in build results dir)
    md_lines = render_markdown_summary(results, args.compare)
    md_path = work_dir / "summary.md"
    md_path.write_text("\n".join(md_lines) + "\n", encoding="utf-8")
    print("\n".join(md_lines[:80]), flush=True)
    print(f"[bench] Full markdown summary at {md_path}", flush=True)


def render_markdown_summary(results: dict, compare_path: str | None) -> list[str]:
    base = json.loads(pathlib.Path(compare_path).read_text()) if compare_path else None
    lines = [
        f"# 性能与内存测量报告（{results['label']}）",
        "",
        f"- 生成时间：{results['created_at']}",
        f"- 机器：{results['machine']['cpu']} / {results['machine']['memory_gb']} GB RAM / {results['machine']['logical_cpus']} 逻辑核",
        f"- 系统与工具链：macOS {results['machine']['macos_version']} ({results['machine']['macos_build']})，{results['machine']['xcode_version']}，{results['machine']['swiftc_version']}",
        f"- 电源：{results['machine']['power_source']}，低电量模式={results['machine']['low_power_mode']}",
        f"- Git：{results['git']['branch']} @ {results['git']['commit'][:12]}",
        "",
    ]
    for sc, data in results["scenarios"].items():
        lines.append(f"## {sc} — {data['title']}")
        lines.append("")
        if base and sc in base.get("scenarios", {}):
            lines.append("| 指标 | 单位 | 基线中位数 | 本次中位数 | 变化 | 本次 min–max (极差%) | 目标 | 达标 |")
            lines.append("|---|---:|---:|---:|---:|---:|---:|---|")
            for m, st in sorted(data["summary"].items()):
                bst = base["scenarios"][sc]["summary"].get(m)
                bmed = bst["median"] if bst else None
                chg = f"{(st['median'] - bmed) / bmed * 100:+.1f}%" if bmed and bmed != 0 else "—"
                t = check_target(sc, m, st["median"], bmed)
                tstr, okstr = "—", "—"
                if t:
                    if t["kind"] == "target":
                        tstr = f"{t['op']} {t['value']:g}"
                        okstr = "✅" if t["met"] else "❌"
                    else:
                        tstr = f"护栏(回退≤{t['allowed_change_pct']:g}%)"
                        okstr = "—" if t["met"] is None else ("✅" if t["met"] else "❌")
                sp = f"{st['spread_pct_of_median']:.1f}%" if st["spread_pct_of_median"] is not None else "—"
                bstr = f"{bmed:.2f}" if bmed is not None else "—"
                lines.append(f"| `{m}` | {st['unit']} | {bstr} | {st['median']:.2f} | {chg} | {st['min']:.2f}–{st['max']:.2f} ({sp}) | {tstr} | {okstr} |")
        else:
            lines.append("| 指标 | 单位 | 中位数 | 均值 | min | max | 极差(max−min) | 极差/中位数 | IQR | stdev | 目标 | 达标 |")
            lines.append("|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---|---|")
            for m, st in sorted(data["summary"].items()):
                t = st.get("target")
                tstr, okstr = "—", "—"
                if t:
                    if t["kind"] == "target":
                        tstr = f"{t['op']} {t['value']:g} {st['unit']}"
                        okstr = "✅" if t["met"] else "❌"
                    else:
                        tstr = f"护栏(相对基线回退≤{t['allowed_change_pct']:g}%)"
                        okstr = "护栏"
                sp = f"{st['spread_pct_of_median']:.1f}%" if st["spread_pct_of_median"] is not None else "—"
                lines.append(
                    f"| `{m}` | {st['unit']} | {st['median']:.2f} | {st['mean']:.2f} | {st['min']:.2f} | {st['max']:.2f} | {st['spread_abs']:.2f} | {sp} | {st['iqr']:.2f} | {st['stdev']:.2f} | {tstr} | {okstr} |"
                )
        lines.append("")
    return lines


if __name__ == "__main__":
    main()
