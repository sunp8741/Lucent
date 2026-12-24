import AppKit
import Darwin
import Foundation
import ImageIO
import PDFKit
import UniformTypeIdentifiers

// MARK: - Helpers

private func ms(_ duration: Duration) -> Double {
    Double(duration.components.seconds) * 1000 + Double(duration.components.attoseconds) / 1e15
}

private func fail(_ message: String) -> Never {
    FileHandle.standardError.write(("BENCHMARK CHECK FAILED: " + message + "\n").data(using: .utf8)!)
    exit(2)
}

private func check(_ condition: Bool, _ message: String) {
    if !condition { fail(message) }
}

private func median(_ values: [Double]) -> Double {
    guard !values.isEmpty else { return 0 }
    let s = values.sorted()
    let mid = s.count / 2
    return s.count % 2 == 1 ? s[mid] : (s[mid - 1] + s[mid]) / 2
}

private func footprintBytes(pid: pid_t = getpid()) -> UInt64 {
    fm_phys_footprint_bytes(pid)
}

private func residentBytes(pid: pid_t = getpid()) -> UInt64 {
    fm_resident_size_bytes(pid)
}

private func mbDelta(_ a: UInt64, _ b: UInt64) -> Double {
    Double(Int64(a) - Int64(b)) / 1_048_576.0
}

private func mb(_ bytes: UInt64) -> Double { Double(bytes) / 1_048_576.0 }

private final class LockedBox<T>: @unchecked Sendable {
    private var value: T
    private let lock = NSLock()
    init(_ value: T) { self.value = value }
    func withLock<R>(_ body: (inout T) -> R) -> R {
        lock.lock()
        defer { lock.unlock() }
        return body(&value)
    }
}

private struct SeededRNG: RandomNumberGenerator {
    var state: UInt64
    init(seed: UInt64) { self.state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
}

private func logStderr(_ s: String) {
    FileHandle.standardError.write(("[ComponentBench] " + s + "\n").data(using: .utf8)!)
}

struct BenchOutput: Encodable {
    let scenario: String
    let metrics: [String: Double]
}

private func emit(_ scenario: String, _ metrics: [String: Double]) {
    let enc = JSONEncoder()
    enc.outputFormatting = [.sortedKeys]
    let data = try! enc.encode(BenchOutput(scenario: scenario, metrics: metrics))
    FileHandle.standardOutput.write(data)
    FileHandle.standardOutput.write(Data([0x0A]))
}

private func loadEntriesFromLoader(_ url: URL) async -> [FileEntry] {
    DirectoryLoader.shared.invalidate(url)
    let result = await DirectoryLoader.shared.entries(for: url)
    switch result {
    case .success(let entries):
        return entries
    case .failure(let message):
        fail("DirectoryLoader failed for \(url.path): \(message)")
    }
}

private func rasterizeForPreview(_ image: NSImage, size: CGSize) -> Int {
    guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return 0 }
    guard let ctx = CGContext(
        data: nil,
        width: Int(size.width),
        height: Int(size.height),
        bitsPerComponent: 8,
        bytesPerRow: Int(size.width) * 4,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else { return 0 }
    ctx.draw(cg, in: CGRect(origin: .zero, size: size))
    return Int(ctx.data!.load(as: UInt8.self))
}

// MARK: - Media fixture generator

private func generatePhotos(root: URL, count: Int = 24) {
    let fm = FileManager.default
    let photosDir = root.appendingPathComponent("photos", isDirectory: true)
    try! fm.createDirectory(at: photosDir, withIntermediateDirectories: true)
    let w = 4032, h = 3024 // 12 MP camera resolution
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    for i in 0..<count {
        let url = photosDir.appendingPathComponent(String(format: "photo_%02d.jpg", i))
        if fm.fileExists(atPath: url.path) { continue }
        guard let ctx = CGContext(
            data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
            space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { continue }
        let data = ctx.data!.assumingMemoryBound(to: UInt8.self)
        var seed: UInt64 = UInt64(i) &* 1_103_515_245 &+ 12_345
        for y in 0..<h {
            let dy = Double(y - h / 2) / Double(h)
            for x in 0..<w {
                seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
                let noise = UInt8((seed >> 33) & 0x1F)
                let dx = Double(x - w / 2) / Double(w)
                let wave = 40.0 * sin(dx * 8.0 + Double(i)) + 30.0 * cos(dy * 6.0 + Double(i % 5))
                let idx = (y * w + x) * 4
                data[idx] = UInt8(clamping: Int(110 + wave) + Int(noise))
                data[idx + 1] = UInt8(clamping: Int(120 - wave * 0.6) + Int(noise))
                data[idx + 2] = UInt8(clamping: Int(130 + dx * 60) + Int(noise))
                data[idx + 3] = 255
            }
        }
        let cg = ctx.makeImage()!
        let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, cg, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        CGImageDestinationFinalize(dest)
    }

    let docsDir = root.appendingPathComponent("docs", isDirectory: true)
    try? fm.createDirectory(at: docsDir, withIntermediateDirectories: true)
    let pdfURL = docsDir.appendingPathComponent("sample_30p.pdf")
    if !fm.fileExists(atPath: pdfURL.path) {
        var mediaBox = CGRect(x: 0, y: 0, width: 595, height: 842)
        guard let ctx = CGContext(pdfURL as CFURL, mediaBox: &mediaBox, nil) else { fail("cannot create PDF context") }
        let nsCtx = NSGraphicsContext(cgContext: ctx, flipped: false)
        for page in 1...30 {
            ctx.beginPDFPage(nil)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = nsCtx
            let title = NSAttributedString(
                string: "第 \(page) 页 — FileManage 季度报告预览测试",
                attributes: [.font: NSFont.boldSystemFont(ofSize: 20), .foregroundColor: NSColor.black]
            )
            title.draw(at: NSPoint(x: 48, y: 760))
            var bodyLines = ""
            for line in 1...32 {
                bodyLines += "\(line). 性能与内存基准测试正文段落，第 \(page) 页第 \(line) 行：测量优先于猜测 (measure first)。\n"
            }
            let body = NSAttributedString(
                string: bodyLines,
                attributes: [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.darkGray]
            )
            body.draw(in: NSRect(x: 48, y: 120, width: 500, height: 620))
            NSGraphicsContext.restoreGraphicsState()
            ctx.endPDFPage()
        }
        ctx.closePDF()
    }
}

// MARK: - 1. Directory cold load, sorting and row text formatting

@MainActor
private func runDirSortLoad(fixtures: URL) async -> [String: Double] {
    let dir = fixtures.appendingPathComponent("flat20k", isDirectory: true)
    let tLoad = ContinuousClock.now
    let entries = await loadEntriesFromLoader(dir)
    let coldLoadMs = ms(ContinuousClock.now - tLoad)
    check(entries.count == 20_200, "flat20k should have 20,200 entries, got \(entries.count)")

    func timedSorts(_ key: FileSortKey, iterations: Int) -> [Double] {
        var results: [Double] = []
        for i in 0..<iterations {
            var rng = SeededRNG(seed: UInt64(1000 + i * 97 + key.rawValue.count))
            let shuffled = entries.shuffled(using: &rng)
            let desc = FileSortDescriptor(key: key, ascending: true)
            let t0 = ContinuousClock.now
            let sorted = sortFileEntries(shuffled, by: desc)
            let elapsed = ms(ContinuousClock.now - t0)
            check(sorted.count == entries.count, "sort count mismatch")
            // Untimed semantic verification so optimized sorts cannot skip real sorting.
            func kindLabel(_ e: FileEntry) -> String {
                e.contentType?.localizedDescription ?? e.url.pathExtension.uppercased()
            }
            for j in 0..<(sorted.count - 1) {
                let a = sorted[j], b = sorted[j + 1]
                if a.isBrowsableDirectory != b.isBrowsableDirectory {
                    check(a.isBrowsableDirectory, "folder must precede files at \(j)")
                    continue
                }
                let ok: Bool
                switch key {
                case .name:
                    ok = a.name.localizedStandardCompare(b.name) != .orderedDescending
                case .modificationDate:
                    let da = a.modificationDate ?? .distantPast, db = b.modificationDate ?? .distantPast
                    ok = da == db ? a.name.localizedStandardCompare(b.name) != .orderedDescending : da < db
                case .size:
                    let sa = a.fileSize ?? 0, sb = b.fileSize ?? 0
                    ok = sa == sb ? a.name.localizedStandardCompare(b.name) != .orderedDescending : sa < sb
                case .kind:
                    let ka = kindLabel(a), kb = kindLabel(b)
                    ok = ka.localizedStandardCompare(kb) != .orderedDescending
                }
                check(ok, "sort order broken for \(key) at index \(j)")
            }
            results.append(elapsed)
        }
        return results
    }

    let nameMs = timedSorts(.name, iterations: 5)
    let dateMs = timedSorts(.modificationDate, iterations: 5)
    let sizeMs = timedSorts(.size, iterations: 5)
    let kindMs = timedSorts(.kind, iterations: 1)[0]

    var formatPasses: [Double] = []
    var sink = 0
    for _ in 0..<5 {
        let t0 = ContinuousClock.now
        for entry in entries {
            let a = entry.displayName(includingExtension: true)
            let b = listDateText(entry.modificationDate, style: .relative)
            let c = listSizeText(for: entry)
            let d = listKindText(for: entry)
            sink &+= a.count &+ b.count &+ c.count &+ d.count
        }
        formatPasses.append(ms(ContinuousClock.now - t0))
    }
    check(sink > 0, "formatting sink must be non-zero")

    return [
        "dir_cold_load_ms": coldLoadMs,
        "dir_cold_load_entries_per_sec": Double(entries.count) / (coldLoadMs / 1000.0),
        "sort_name_median_ms": median(nameMs),
        "sort_date_median_ms": median(dateMs),
        "sort_size_median_ms": median(sizeMs),
        "sort_kind_ms": kindMs,
        "row_text_format_20k_median_ms": median(formatPasses)
    ]
}

// MARK: - 2. BrowserModel navigation (main-thread cost + runloop responsiveness)

@MainActor
private func runBrowserNav(fixtures: URL) async -> [String: Double] {
    let dir = fixtures.appendingPathComponent("flat20k", isDirectory: true)
    _ = await loadEntriesFromLoader(dir) // pre-warm loader cache

    final class GapBox: @unchecked Sendable { var last = ContinuousClock.now; var maxGap: Double = 0 }
    let idleBox = GapBox()
    let idleT = Timer(timeInterval: 0.005, repeats: true) { _ in
        let now = ContinuousClock.now
        idleBox.maxGap = max(idleBox.maxGap, ms(now - idleBox.last))
        idleBox.last = now
    }
    RunLoop.main.add(idleT, forMode: .common)
    try? await Task.sleep(for: .milliseconds(400))
    idleBox.maxGap = max(idleBox.maxGap, ms(ContinuousClock.now - idleBox.last))
    idleT.invalidate()

    var syncTimes: [Double] = []
    var untilLoadedTimes: [Double] = []
    var maxGaps: [Double] = []
    for _ in 0..<5 {
        let suite = "bench.nav.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suite) else { fail("defaults suite") }
        let settings = AppSettings(defaults: defaults)
        let browser = BrowserModel(loader: .shared, settings: settings)

        let box = GapBox()
        let timer = Timer(timeInterval: 0.005, repeats: true) { _ in
            let now = ContinuousClock.now
            box.maxGap = max(box.maxGap, ms(now - box.last))
            box.last = now
        }
        RunLoop.main.add(timer, forMode: .common)

        let t0 = ContinuousClock.now
        browser.navigate(to: dir)
        let syncMs = ms(ContinuousClock.now - t0)
        var guardCount = 0
        while browser.activeColumn?.isLoading != false && guardCount < 20_000 {
            try? await Task.sleep(for: .milliseconds(1))
            guardCount += 1
        }
        let totalMs = ms(ContinuousClock.now - t0)
        box.maxGap = max(box.maxGap, ms(ContinuousClock.now - box.last))
        timer.invalidate()

        check(browser.activeColumn?.entries.count == 20_200, "browser entries must be 20,200")
        syncTimes.append(syncMs)
        untilLoadedTimes.append(totalMs)
        maxGaps.append(box.maxGap)
        defaults.removePersistentDomain(forName: suite)
    }

    return [
        "idle_max_runloop_gap_ms": idleBox.maxGap,
        "nav_sync_main_median_ms": median(syncTimes),
        "nav_until_loaded_median_ms": median(untilLoadedTimes),
        "nav_max_runloop_gap_median_ms": median(maxGaps)
    ]
}

// MARK: - 3. Main-thread selection & derived properties

@MainActor
private func runSelection(fixtures: URL) async -> [String: Double] {
    let dir = fixtures.appendingPathComponent("flat20k", isDirectory: true)
    let suite = "bench.sel.\(UUID().uuidString)"
    guard let defaults = UserDefaults(suiteName: suite) else { fail("defaults") }
    defer { defaults.removePersistentDomain(forName: suite) }
    let settings = AppSettings(defaults: defaults)
    let browser = BrowserModel(loader: .shared, settings: settings)
    browser.navigate(to: dir, recordVisit: false)
    var guardCount = 0
    while browser.activeColumn?.isLoading != false && guardCount < 20_000 {
        try? await Task.sleep(for: .milliseconds(1))
        guardCount += 1
    }
    guard let colID = browser.activeColumn?.id else { fail("no active column") }
    let colEntries = browser.columns[0].entries
    check(colEntries.count == 20_200, "expected 20,200 entries, got \(colEntries.count)")
    check(colEntries[300].isBrowsableDirectory == false, "index 300 must be a file (200 folders first)")

    var rebuildTimes: [Double] = []
    var sink = 0
    for _ in 0..<5 {
        let t0 = ContinuousClock.now
        let all = browser.visibleRows
        let rows = all.filter { row in
            if case .entry(let entry) = row.content { return !entry.isHidden }
            return true
        }
        let arr = Array(rows.enumerated())
        sink &+= arr.count
        rebuildTimes.append(ms(ContinuousClock.now - t0))
    }

    var idTimes: [Double] = []
    for _ in 0..<5 {
        let t0 = ContinuousClock.now
        let all = browser.visibleRows
        let ids = all.map(\.id)
        sink &+= ids.count
        idTimes.append(ms(ContinuousClock.now - t0))
    }

    browser.updateSelection([colEntries[19500].url], in: colID)
    var singleTimes: [Double] = []
    for _ in 0..<3 {
        let t0 = ContinuousClock.now
        let sel = browser.activeSelection
        singleTimes.append(ms(ContinuousClock.now - t0))
        check(sel != nil, "activeSelection must return selected file")
    }

    let tCP = ContinuousClock.now
    _ = browser.activeSelection?.url
    _ = browser.activeSelection
    _ = browser.activeSelectionEntries
    _ = browser.activeSelection
    let contentViewReadsSingleMs = ms(ContinuousClock.now - tCP)

    let sel10end = Set(colEntries[20_180..<20_190].map(\.url))
    browser.updateSelection(sel10end, in: colID)
    let tA10 = ContinuousClock.now
    let a10 = browser.activeSelection
    let activeSelMulti10Ms = ms(ContinuousClock.now - tA10)
    check(a10 != nil, "activeSelection multi10 non-nil")

    let sel10start = Set(colEntries[300..<310].map(\.url))
    browser.updateSelection(sel10start, in: colID)
    let tAE = ContinuousClock.now
    let ase = browser.activeSelectionEntries
    let activeSelEntriesMulti10Ms = ms(ContinuousClock.now - tAE)
    check(ase.count == 10, "activeSelectionEntries must return 10 items, got \(ase.count)")

    let tTE = ContinuousClock.now
    let te = browser.targetEntries(for: colEntries[305])
    let targetEntriesMulti10Ms = ms(ContinuousClock.now - tTE)
    check(te.count == 10, "targetEntries must return 10 items when target is selected, got \(te.count)")

    check(sink > 0, "sink non-zero")

    return [
        "visible_rows_rebuild_avg_ms": rebuildTimes.reduce(0, +) / Double(rebuildTimes.count),
        "visible_rows_ids_avg_ms": idTimes.reduce(0, +) / Double(idTimes.count),
        "active_selection_single_avg_ms": singleTimes.reduce(0, +) / Double(singleTimes.count),
        "contentview_selection_reads_single_ms": contentViewReadsSingleMs,
        "active_selection_multi10_ms": activeSelMulti10Ms,
        "active_selection_entries_multi10_ms": activeSelEntriesMulti10Ms,
        "target_entries_multi10_ms": targetEntriesMulti10Ms
    ]
}

// MARK: - 4. DirectoryLoader cache memory footprint vs declared cost model

@MainActor
private func runCacheFootprint(fixtures: URL) async -> [String: Double] {
    let tree = fixtures.appendingPathComponent("tree120k", isDirectory: true)
    var dirs: [URL] = []
    for g in 0..<5 {
        for d in 0..<6 {
            dirs.append(tree.appendingPathComponent("group_\(g)/dir_\(d)", isDirectory: true))
        }
    }
    check(dirs.count == 30, "need 30 leaf dirs")

    let warmDir = fixtures.appendingPathComponent("typical1k", isDirectory: true)
    _ = await loadEntriesFromLoader(warmDir)
    DirectoryLoader.shared.invalidateAll()
    try? await Task.sleep(for: .milliseconds(200))

    let fpBase = footprintBytes()
    let rssBase = residentBytes()
    let tAll0 = ContinuousClock.now

    for i in 0..<15 {
        let r = await DirectoryLoader.shared.entries(for: dirs[i])
        if case .failure(let msg) = r { fail("load failed: \(msg)") }
    }
    try? await Task.sleep(for: .milliseconds(200))

    let fp15 = footprintBytes()
    var cachedCount15 = 0
    var cachedDirs15 = 0
    for i in 0..<15 {
        if let entries = DirectoryLoader.shared.cachedEntries(for: dirs[i]) {
            cachedDirs15 += 1
            cachedCount15 += entries.count
        }
    }

    for i in 15..<30 {
        let r = await DirectoryLoader.shared.entries(for: dirs[i])
        if case .failure(let msg) = r { fail("load failed: \(msg)") }
    }
    let loadAllMs = ms(ContinuousClock.now - tAll0)
    try? await Task.sleep(for: .milliseconds(200))

    let fp30 = footprintBytes()
    let rss30 = residentBytes()
    var cachedCount30 = 0
    var cachedDirs30 = 0
    for i in 0..<30 {
        if let entries = DirectoryLoader.shared.cachedEntries(for: dirs[i]) {
            cachedDirs30 += 1
            cachedCount30 += entries.count
        }
    }

    // Invariant for any working cache: at least some entries remain cached, and the most
    // recently loaded directory is immediately available from cache (an optimized cache may
    // legitimately evict older entries to respect its memory budget).
    check(cachedCount30 > 0, "cache should retain recently loaded entries")
    check(DirectoryLoader.shared.cachedEntries(for: dirs[29]) != nil, "most recently loaded dir must be cached")

    return [
        "load_30dirs_total_ms": loadAllMs,
        "cached_entries_15dirs": Double(cachedCount15),
        "cached_dirs_15": Double(cachedDirs15),
        "claimed_cost_15dirs_mb": Double(cachedCount15 * 96) / 1_048_576.0,
        "footprint_delta_15dirs_mb": mbDelta(fp15, fpBase),
        "cached_entries_30dirs": Double(cachedCount30),
        "cached_dirs_30": Double(cachedDirs30),
        "claimed_cost_30dirs_mb": Double(cachedCount30 * 96) / 1_048_576.0,
        "footprint_delta_30dirs_mb": mbDelta(fp30, fpBase),
        "rss_delta_30dirs_mb": mbDelta(rss30, rssBase)
    ]
}

// MARK: - 5 & 6. Search engine scan & SearchSession-equivalent incremental ingest

private func makeSearchRequest(root: URL) -> SearchRequest {
    SearchRequest(
        query: "report",
        roots: [root],
        matchesName: true,
        matchesContent: false,
        kind: .all,
        includeHidden: false,
        limit: 20_000,
        engineMode: .filesystem,
        useRegex: false,
        ignoreDevFolders: true,
        sizeFilter: .any,
        dateFilter: .any,
        tagFilter: nil,
        isGlobalScope: false
    )
}

@MainActor
private func runSearchScan(fixtures: URL) async -> [String: Double] {
    let root = fixtures.appendingPathComponent("tree120k", isDirectory: true)
    let request = makeSearchRequest(root: root)
    check(!SearchEngine.shouldUseSpotlight(for: request), "filesystem engine requested")

    let t0 = ContinuousClock.now
    var firstBatchMs: Double = -1
    var hits = 0
    var scanned = 0
    for await event in SearchEngine.search(request) {
        switch event {
        case .batch(let batch):
            if firstBatchMs < 0 { firstBatchMs = ms(ContinuousClock.now - t0) }
            hits += batch.count
        case .finished(let s, let truncated):
            scanned = s
            check(truncated, "expected result set to hit 20,000 limit (truncated=true)")
        }
    }
    let wallMs = ms(ContinuousClock.now - t0)
    check(hits == 20_000, "expected 20,000 hits, got \(hits)")
    check(firstBatchMs >= 0, "should receive at least one batch")

    return [
        "scan_wall_ms": wallMs,
        "time_to_first_batch_ms": firstBatchMs,
        "scanned_count": Double(scanned),
        "hit_count": Double(hits),
        "scan_files_per_sec": Double(scanned) / (wallMs / 1000.0)
    ]
}

@MainActor
private func runSearchIngest(fixtures: URL) async -> [String: Double] {
    let root = fixtures.appendingPathComponent("tree120k", isDirectory: true)
    let smallDir = fixtures.appendingPathComponent("typical1k", isDirectory: true)
    let suite = "bench.search.\(UUID().uuidString)"
    guard let defaults = UserDefaults(suiteName: suite) else { fail("defaults suite") }
    defer { defaults.removePersistentDomain(forName: suite) }
    let settings = AppSettings(defaults: defaults)
    settings.showHiddenFiles = false
    let shim = AppState(settings: settings, initialURL: smallDir)
    let session = SearchSession(appState: shim)

    // Configure production SearchSession state for a custom-folder filesystem name search.
    session.engineMode = .filesystem
    session.ignoreDevFolders = true
    session.kind = .all
    session.sizeFilter = .any
    session.dateFilter = .any
    session.useRegex = false
    session.matchesContent = false
    session.matchesName = true
    session.sortKey = .name
    session.sortAscending = true
    session.setCustomScope(root)
    session.query = "report"

    // Runloop stall meter: ticks every 2 ms on MainActor; any gap > 5 ms is main-thread blocking.
    final class StallMeter: @unchecked Sendable {
        var last = ContinuousClock.now
        var stalledMs = 0.0
        var maxGapMs = 0.0
        var maxStallMs = 0.0
    }
    let meter = StallMeter()
    let timer = Timer(timeInterval: 0.002, repeats: true) { _ in
        let now = ContinuousClock.now
        let gap = ms(now - meter.last)
        meter.last = now
        meter.maxGapMs = max(meter.maxGapMs, gap)
        if gap > 5.0 {
            meter.stalledMs += (gap - 2.0)
            meter.maxStallMs = max(meter.maxStallMs, gap)
        }
    }

    // Warm runloop baseline (0.2s idle before search starts)
    RunLoop.main.add(timer, forMode: .common)
    try? await Task.sleep(for: .milliseconds(200))
    meter.stalledMs = 0
    meter.maxStallMs = 0
    meter.last = ContinuousClock.now

    let t0 = ContinuousClock.now
    session.searchNow()
    check(session.isSearching, "searchNow must start searching for non-empty custom scope + query")

    var guardCount = 0
    while session.isSearching && guardCount < 120_000 {
        try? await Task.sleep(for: .milliseconds(5))
        guardCount += 1
    }
    // Yield once to let searchTask's loop exit cleanly after processing .finished
    try? await Task.sleep(for: .milliseconds(20))
    let totalWallMs = ms(ContinuousClock.now - t0)
    timer.invalidate()

    check(!session.isSearching && session.hasSearched, "search must finish within timeout")
    check(session.results.count == 20_000, "results count should be 20,000, got \(session.results.count)")
    check(session.displayed.count == session.results.count, "displayed count must match results count")
    check(session.scannedCount > 0, "scannedCount must be > 0")

    // Verify displayed is sorted by active sort comparator and is a permutation of results.
    let nameOrderAscending: (SearchHit, SearchHit) -> Bool = { lhs, rhs in
        let order = lhs.name.localizedStandardCompare(rhs.name)
        if order == .orderedSame { return lhs.url.path < rhs.url.path }
        return order == .orderedAscending
    }
    for i in 1..<session.displayed.count {
        check(!nameOrderAscending(session.displayed[i], session.displayed[i - 1]), "displayed order broken at \(i)")
    }
    check(Set(session.displayed.map(\.url)) == Set(session.results.map(\.url)), "displayed must contain same items as results")

    return [
        "session_total_wall_ms": totalWallMs,
        "session_main_thread_stall_ms": meter.stalledMs,
        "session_max_main_stall_ms": meter.maxStallMs,
        "session_max_runloop_tick_gap_ms": meter.maxGapMs,
        "session_scanned_count": Double(session.scannedCount),
        "final_displayed_count": Double(session.displayed.count)
    ]
}

// MARK: - 7. Syntax highlight & Markdown render

@MainActor
private func runSyntaxMarkdown(fixtures: URL) async -> [String: Double] {
    let codeText = try! String(contentsOf: fixtures.appendingPathComponent("code_sample.swift"), encoding: .utf8)
    check(codeText.utf8.count <= CodeSyntaxHighlighter.maxHighlightBytes, "code sample must be <= maxHighlightBytes")
    let mdText = try! String(contentsOf: fixtures.appendingPathComponent("markdown_sample.md"), encoding: .utf8)
    check(mdText.utf8.count >= 1_000_000, "markdown sample should be >= 1MB")

    _ = CodeSyntaxHighlighter.highlight(String(codeText.prefix(2048)), language: .swift)
    _ = CodeSyntaxHighlighter.renderMarkdown(String(mdText.prefix(2048)))

    let fp0 = footprintBytes()
    var hlTimes: [Double] = []
    for _ in 0..<5 {
        let t0 = ContinuousClock.now
        let out = CodeSyntaxHighlighter.highlight(codeText, language: .swift)
        hlTimes.append(ms(ContinuousClock.now - t0))
        check(out.length > 100_000, "highlight output too short")
        check(out.attribute(.foregroundColor, at: 50, effectiveRange: nil) != nil, "highlight must set colors")
    }

    var mdTimes: [Double] = []
    for _ in 0..<3 {
        let t0 = ContinuousClock.now
        let out = CodeSyntaxHighlighter.renderMarkdown(mdText)
        mdTimes.append(ms(ContinuousClock.now - t0))
        check(out.length > 50_000, "markdown render output too short")
    }
    let fpDelta = mbDelta(footprintBytes(), fp0)

    return [
        "highlight_swift_250kb_median_ms": median(hlTimes),
        "highlight_swift_250kb_bytes": Double(codeText.utf8.count),
        "render_markdown_1mb_median_ms": median(mdTimes),
        "render_markdown_bytes": Double(mdText.utf8.count),
        "syntax_after_work_retained_footprint_mb": fpDelta
    ]
}

// MARK: - 8. Preview large image sequential & rapid-switch storm

@MainActor
private func runPreviewImage(fixtures: URL) async -> [String: Double] {
    let photosDir = fixtures.appendingPathComponent("photos", isDirectory: true)
    func entry(_ i: Int) -> FileEntry {
        let url = photosDir.appendingPathComponent(String(format: "photo_%02d.jpg", i))
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
        return FileEntry(
            url: url, name: url.lastPathComponent, isDirectory: false, isPackage: false,
            isHidden: false, fileSize: Int64(size)
        )
    }

    let panelRenderSize = CGSize(width: 860, height: 630)

    // Part A: sequential preview of 8 cold unique photos
    var seqTimes: [Double] = []
    var keptImages: [NSImage] = []
    let fpSeq0 = footprintBytes()
    var seqPeakFP = fpSeq0
    for i in 0..<8 {
        let t0 = ContinuousClock.now
        let st = await PreviewLoader.load(entry: entry(i))
        guard case .image(let ic) = st else { fail("expected .image preview state for photo \(i)") }
        _ = rasterizeForPreview(ic.image, size: panelRenderSize)
        seqTimes.append(ms(ContinuousClock.now - t0))
        keptImages.append(ic.image)
        seqPeakFP = max(seqPeakFP, footprintBytes())
    }
    let fpSeqAfter = footprintBytes()
    keptImages.removeAll()

    // Part B: rapid arrow-key storm across 16 fresh cold photos (indices 8..23)
    let stormBaselineFP = footprintBytes()
    let peakBox = LockedBox<UInt64>(stormBaselineFP)
    let monitorTask = Task.detached {
        while !Task.isCancelled {
            let fp = footprintBytes()
            peakBox.withLock { $0 = max($0, fp) }
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    let allDoneBox = LockedBox<Int>(0)
    let cancelledCompletedBox = LockedBox<Int>(0)
    let finishTimesBox = LockedBox<[Int: Double]>([:])
    let stormT0 = ContinuousClock.now
    var lastSpawnOffsetMs = 0.0

    var tasks: [Task<Void, Never>] = []
    for k in 0..<16 {
        let photoIndex = 8 + k
        let spawnOffset = ms(ContinuousClock.now - stormT0)
        if k == 15 { lastSpawnOffsetMs = spawnOffset }
        let task = Task.detached { [allDoneBox, cancelledCompletedBox, finishTimesBox] in
            let st = await PreviewLoader.load(entry: entry(photoIndex))
            var rendered = false
            if case .image(let ic) = st {
                _ = rasterizeForPreview(ic.image, size: CGSize(width: 860, height: 630))
                rendered = true
            }
            if rendered {
                let completionOffset = ms(ContinuousClock.now - stormT0)
                finishTimesBox.withLock { $0[photoIndex] = completionOffset }
                allDoneBox.withLock { $0 += 1 }
                if Task.isCancelled {
                    cancelledCompletedBox.withLock { $0 += 1 }
                }
            }
        }
        tasks.append(task)
        if k < 15 {
            try? await Task.sleep(for: .milliseconds(40))
            task.cancel() // selection moved on -> previous SwiftUI .task is cancelled
        }
    }
    for t in tasks { await t.value }
    let allDoneMs = ms(ContinuousClock.now - stormT0)
    monitorTask.cancel()

    let finishTimes = finishTimesBox.withLock { $0 }
    check(finishTimes.count == 16, "all 16 preview tasks should produce images, got \(finishTimes.count)")
    guard let lastFinish = finishTimes[23] else { fail("last task finish time missing") }

    return [
        "preview_seq_8_load_render_median_ms": median(seqTimes),
        "preview_seq_8_max_ms": seqTimes.max() ?? 0,
        "preview_seq_8_retained_footprint_mb": mbDelta(fpSeqAfter, fpSeq0),
        "preview_seq_8_peak_footprint_mb": mbDelta(seqPeakFP, fpSeq0),
        "preview_storm_last_ready_after_last_switch_ms": lastFinish - lastSpawnOffsetMs,
        "preview_storm_all_work_done_ms": allDoneMs,
        "preview_storm_cancelled_completed_count": Double(cancelledCompletedBox.withLock { $0 }),
        "preview_storm_peak_footprint_delta_mb": mbDelta(peakBox.withLock { $0 }, stormBaselineFP),
        "preview_storm_end_footprint_delta_mb": mbDelta(footprintBytes(), stormBaselineFP)
    ]
}

// MARK: - 9. Preview XLSX & PDF document loading

@MainActor
private func runPreviewDocs(fixtures: URL) async -> [String: Double] {
    let docsDir = fixtures.appendingPathComponent("docs", isDirectory: true)
    let xlsxURL = docsDir.appendingPathComponent("sample_2k_rows.xlsx")
    let pdfURL = docsDir.appendingPathComponent("sample_30p.pdf")

    var xlsxTimes: [Double] = []
    for _ in 0..<3 {
        let e = FileEntry(url: xlsxURL, name: xlsxURL.lastPathComponent, isDirectory: false, isPackage: false, isHidden: false)
        let t0 = ContinuousClock.now
        let st = await PreviewLoader.load(entry: e)
        xlsxTimes.append(ms(ContinuousClock.now - t0))
        guard case .spreadsheet(let sp) = st else { fail("expected spreadsheet preview for xlsx") }
        let rowCount = sp.sheets.first?.rows.count ?? 0
        check(rowCount >= 1_900, "xlsx preview rows should be ~2000, got \(rowCount)")
    }

    var pdfLoadTimes: [Double] = []
    var pdfTotalTimes: [Double] = []
    for _ in 0..<3 {
        let e = FileEntry(url: pdfURL, name: pdfURL.lastPathComponent, isDirectory: false, isPackage: false, isHidden: false)
        let t0 = ContinuousClock.now
        let st = await PreviewLoader.load(entry: e)
        let loadMs = ms(ContinuousClock.now - t0)
        guard case .pdf(let doc) = st else { fail("expected pdf preview state") }
        check(doc.pageCount == 30, "pdf page count should be 30, got \(doc.pageCount)")
        // Render first page to simulate PDFView displaying page 1
        if let page = doc.page(at: 0) {
            let ctx = CGContext(
                data: nil, width: 860, height: 630, bitsPerComponent: 8, bytesPerRow: 860 * 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )!
            ctx.saveGState()
            ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: 860, height: 630))
            ctx.restoreGState()
            page.draw(with: .mediaBox, to: ctx)
            _ = ctx.data!.load(as: UInt8.self)
        }
        pdfLoadTimes.append(loadMs)
        pdfTotalTimes.append(ms(ContinuousClock.now - t0))
    }

    return [
        "xlsx_2k_load_median_ms": median(xlsxTimes),
        "pdf_30p_load_only_median_ms": median(pdfLoadTimes),
        "pdf_30p_load_and_first_render_median_ms": median(pdfTotalTimes)
    ]
}

// MARK: - Entry point

@main
enum ComponentBenchmarks {
    @MainActor
    static func main() async {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)

        let args = CommandLine.arguments
        if let idx = args.firstIndex(of: "--prepare-media"), idx + 1 < args.count {
            let root = URL(fileURLWithPath: args[idx + 1], isDirectory: true)
            generatePhotos(root: root, count: 24)
            logStderr("Media fixtures ready at \(root.path)")
            return
        }

        guard let sIdx = args.firstIndex(of: "--scenario"), sIdx + 1 < args.count else {
            fail("usage: ComponentBenchmarks --scenario <name> --fixtures <dir>")
        }
        let scenario = args[sIdx + 1]
        let fIdx = args.firstIndex(of: "--fixtures")
        let fixturesPath = (fIdx != nil && fIdx! + 1 < args.count) ? args[fIdx! + 1] : "/tmp/filemanage-perf-fixtures"
        let fixtures = URL(fileURLWithPath: fixturesPath, isDirectory: true)

        switch scenario {
        case "dir-sort-load":
            emit(scenario, await runDirSortLoad(fixtures: fixtures))
        case "browser-nav":
            emit(scenario, await runBrowserNav(fixtures: fixtures))
        case "selection-main-thread":
            emit(scenario, await runSelection(fixtures: fixtures))
        case "dir-cache-footprint":
            emit(scenario, await runCacheFootprint(fixtures: fixtures))
        case "search-scan":
            emit(scenario, await runSearchScan(fixtures: fixtures))
        case "search-ingest":
            emit(scenario, await runSearchIngest(fixtures: fixtures))
        case "syntax-markdown":
            emit(scenario, await runSyntaxMarkdown(fixtures: fixtures))
        case "preview-image":
            emit(scenario, await runPreviewImage(fixtures: fixtures))
        case "preview-docs":
            emit(scenario, await runPreviewDocs(fixtures: fixtures))
        default:
            fail("unknown scenario: \(scenario)")
        }
    }
}
