import AppKit
import Foundation

@main
@MainActor
struct PasteAsFileTests {
    static func main() throws {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("PasteAsFileTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }

        try testJSONDetection()
        try testDateFormattingAndPayloadNames()
        try testPasteboardExtraction()
        try testClipboardWatcherCanPasteAsFile()
        try testWriteClipboardPayload(in: base)

        print("PasteAsFileTests passed")
    }

    // MARK: - JSON Detection

    static func testJSONDetection() throws {
        assert(ClipboardFileContent.isJSONObjectOrArray(#"{"a":1}"#), "合法 JSON 对象应识别为 true")
        assert(ClipboardFileContent.isJSONObjectOrArray("  [1, 2]\n"), "带空白的合法 JSON 数组应识别为 true")
        assert(ClipboardFileContent.isJSONObjectOrArray("{}"), "空 JSON 对象应识别为 true")
        assert(ClipboardFileContent.isJSONObjectOrArray("[]"), "空 JSON 数组应识别为 true")

        assert(!ClipboardFileContent.isJSONObjectOrArray("123"), "数字原始值不应识别为 JSON 文件")
        assert(!ClipboardFileContent.isJSONObjectOrArray("true"), "布尔 true 不应识别为 JSON 文件")
        assert(!ClipboardFileContent.isJSONObjectOrArray("false"), "布尔 false 不应识别为 JSON 文件")
        assert(!ClipboardFileContent.isJSONObjectOrArray("null"), "null 不应识别为 JSON 文件")
        assert(!ClipboardFileContent.isJSONObjectOrArray(#""str""#), "字符串原始值不应识别为 JSON 文件")
        assert(!ClipboardFileContent.isJSONObjectOrArray("{bad"), "损坏的 JSON 对象不应识别为 JSON 文件")
        assert(!ClipboardFileContent.isJSONObjectOrArray(""), "空字符串不应识别为 JSON 文件")
        assert(!ClipboardFileContent.isJSONObjectOrArray("   \n"), "纯空白不应识别为 JSON 文件")
    }

    // MARK: - Date Formatting & Payload Naming

    static func testDateFormattingAndPayloadNames() throws {
        var utcCalendar = Calendar(identifier: .gregorian)
        utcCalendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let yearEndDate = utcCalendar.date(from: DateComponents(year: 2026, month: 12, day: 31, hour: 12))!
        let formattedYearEnd = ClipboardFileContent.formatDate(yearEndDate, timeZone: TimeZone(secondsFromGMT: 0)!)
        assert(formattedYearEnd == "2026-12-31", "年末日期应格式化为公历 2026-12-31，实际：\(formattedYearEnd)")

        let dec16 = utcCalendar.date(from: DateComponents(year: 2026, month: 12, day: 16, hour: 10))!
        let tz = TimeZone(secondsFromGMT: 0)!

        let imagePayload = ClipboardPastePayload.image(Data([0x89, 0x50, 0x4E, 0x47]))
        assert(imagePayload.baseName(for: dec16, timeZone: tz) == "剪贴板图片 2026-12-16")
        assert(imagePayload.fileExtension == "png")
        assert(!imagePayload.shouldBeginInlineRename)

        let jsonPayload = ClipboardPastePayload.text(#"{"ok":true}"#, isJSON: true)
        assert(jsonPayload.baseName(for: dec16, timeZone: tz) == "剪贴板文本 2026-12-16")
        assert(jsonPayload.fileExtension == "json")
        assert(jsonPayload.shouldBeginInlineRename)

        let textPayload = ClipboardPastePayload.text("hello", isJSON: false)
        assert(textPayload.baseName(for: dec16, timeZone: tz) == "剪贴板文本 2026-12-16")
        assert(textPayload.fileExtension == "txt")
        assert(textPayload.shouldBeginInlineRename)
    }

    // MARK: - Pasteboard Extraction

    static func testPasteboardExtraction() throws {
        let pb = NSPasteboard.withUniqueName()
        defer { pb.releaseGlobally() }

        let tiffData = make1x1TIFFData()
        let pngData = make1x1PNGData()

        // 1. File URL + TIFF + string (Finder copy simulation) -> must NOT be pasteable as file
        pb.clearContents()
        let fileURL = URL(fileURLWithPath: "/tmp/example.txt")
        pb.writeObjects([fileURL as NSURL])
        pb.setData(tiffData, forType: .tiff)
        pb.setString("example.txt", forType: .string)
        assert(!FileClipboard.hasPasteableContent(in: pb), "包含文件 URL 时 hasPasteableContent 必须返回 false")
        assert(FileClipboard.readPasteableContent(from: pb) == nil, "包含文件 URL 时 readPasteableContent 必须返回 nil")

        // 2. PDF + string (Word/Pages/Xcode rich copy simulation) -> must read as .text, not .image
        pb.clearContents()
        pb.setData(Data("%PDF-1.4\n".utf8), forType: .pdf)
        pb.setString("let x = 1", forType: .string)
        let pdfResult = FileClipboard.readPasteableContent(from: pb)
        assert(pdfResult == .text("let x = 1", isJSON: false), "PDF + 文本应读为纯文本，实际：\(String(describing: pdfResult))")

        // 3. Valid 1x1 TIFF + URL string -> .image with PNG magic bytes
        pb.clearContents()
        pb.setData(tiffData, forType: .tiff)
        pb.setString("https://example.com/image.tiff", forType: .string)
        let tiffResult = FileClipboard.readPasteableContent(from: pb)
        if case .image(let encodedPNG)? = tiffResult {
            assert(encodedPNG.prefix(4) == Data([0x89, 0x50, 0x4E, 0x47]), "TIFF 应转换为 PNG 魔数开头的数据")
        } else {
            assertionFailure("有效 TIFF 应读取为 .image，实际：\(String(describing: tiffResult))")
        }

        // 3b. Multi-resolution [1x, 2x] TIFF -> preserves highest resolution (20x20, not 10x10)
        let multiTIFF = makeMultiResolutionTIFFData()
        pb.clearContents()
        pb.setData(multiTIFF, forType: .tiff)
        let multiResult = FileClipboard.readPasteableContent(from: pb)
        if case .image(let multiPNG)? = multiResult,
           let rep = NSBitmapImageRep(data: multiPNG) {
            assert(ClipboardFileContent.hasPNGSignature(multiPNG), "多分辨率 TIFF 应转为合法 PNG")
            assert(rep.pixelsWide == 20 && rep.pixelsHigh == 20, "多分辨率 TIFF 应保留 Retina 2x 尺寸 20x20，实际：\(rep.pixelsWide)x\(rep.pixelsHigh)")
        } else {
            assertionFailure("多分辨率 TIFF 应解码为有效 PNG，实际：\(String(describing: multiResult))")
        }

        // 4. Valid PNG bytes preserved cleanly -> .image
        pb.clearContents()
        pb.setData(pngData, forType: .png)
        let pngResult = FileClipboard.readPasteableContent(from: pb)
        assert(pngResult == .image(pngData), "有效 PNG 字节应直接保留")

        // 4c. Valid PNG + TIFF on pasteboard -> snapshot short-circuits on PNG without pulling TIFF
        pb.clearContents()
        pb.setData(pngData, forType: .png)
        pb.setData(tiffData, forType: .tiff)
        let snapshot = FileClipboard.readPasteableSnapshot(from: pb)
        assert(snapshot?.imageCandidates.count == 1, "命中有效 PNG 魔数应立即短路，不再拉取 .tiff")
        assert(snapshot?.imageCandidates.first?.isPNG == true)
        assert(snapshot?.resolvePayload() == .image(pngData))

        // 4b. Mislabeled JPEG bytes under .png -> must re-encode to PNG with 8-byte PNG signature
        let jpegData = make1x1JPEGData()
        pb.clearContents()
        pb.setData(jpegData, forType: .png)
        let mislabeledResult = FileClipboard.readPasteableContent(from: pb)
        if case .image(let reencodedPNG)? = mislabeledResult {
            assert(ClipboardFileContent.hasPNGSignature(reencodedPNG), "伪装为 public.png 的 JPEG 字节必须转码为 8 字节 PNG 魔数开头")
            assert(reencodedPNG != jpegData, "伪装为 public.png 的 JPEG 字节不能原样透传")
        } else {
            assertionFailure("伪装为 public.png 的有效 JPEG 应转码为 .image，实际：\(String(describing: mislabeledResult))")
        }

        // 5. Corrupt PNG bytes + valid JSON text -> falls back to .text(..., isJSON: true)
        pb.clearContents()
        pb.setData(Data([0x00, 0x01, 0x02, 0x03]), forType: .png)
        pb.setString(#"{"fallback": true}"#, forType: .string)
        let fallbackResult = FileClipboard.readPasteableContent(from: pb)
        assert(fallbackResult == .text(#"{"fallback": true}"#, isJSON: true), "损坏图片应回落到有效 JSON 文本")

        // 6. Corrupt PNG bytes alone -> nil
        pb.clearContents()
        pb.setData(Data([0x00, 0x01, 0x02, 0x03]), forType: .png)
        assert(FileClipboard.readPasteableContent(from: pb) == nil, "仅损坏图片应返回 nil")

        // 7. Whitespace-only text -> hasPasteableContent == false, readPasteableContent == nil
        pb.clearContents()
        pb.setString("   \n\t  ", forType: .string)
        assert(!FileClipboard.hasPasteableContent(in: pb), "纯空白文本 hasPasteableContent 应返回 false")
        assert(FileClipboard.readPasteableContent(from: pb) == nil, "纯空白文本 readPasteableContent 应返回 nil")

        // 8. Non-mutating check: changeCount must remain identical before and after probe/read
        pb.clearContents()
        pb.setString("unchanged", forType: .string)
        let beforeCount = pb.changeCount
        _ = FileClipboard.hasPasteableContent(in: pb)
        _ = FileClipboard.readPasteableContent(from: pb)
        assert(pb.changeCount == beforeCount, "探测与读取剪贴板绝不能改变 changeCount")
    }

    // MARK: - ClipboardWatcher

    static func testClipboardWatcherCanPasteAsFile() throws {
        let pb = NSPasteboard.withUniqueName()
        defer { pb.releaseGlobally() }

        pb.clearContents()
        let watcher = ClipboardWatcher(pasteboard: pb, startWatching: false)
        assert(!watcher.hasCopiedFiles, "空剪贴板 hasCopiedFiles 应为 false")
        assert(!watcher.canPasteAsFile, "空剪贴板 canPasteAsFile 应为 false")

        pb.clearContents()
        pb.setString("some text", forType: .string)
        watcher.refresh()
        assert(!watcher.hasCopiedFiles, "纯文本剪贴板 hasCopiedFiles 应为 false")
        assert(watcher.canPasteAsFile, "纯文本剪贴板 canPasteAsFile 应为 true")

        pb.clearContents()
        pb.writeObjects([URL(fileURLWithPath: "/tmp/a.txt") as NSURL])
        watcher.refresh()
        assert(watcher.hasCopiedFiles, "文件 URL 剪贴板 hasCopiedFiles 应为 true")
        assert(!watcher.canPasteAsFile, "文件 URL 剪贴板 canPasteAsFile 应为 false")

        // Cut state -> external overwrite invalidates cut state and restores canPasteAsFile
        let cutURL = URL(fileURLWithPath: "/tmp/cut-item.txt")
        FileClipboard.writeCut([cutURL], pasteboard: pb)
        watcher.refresh()
        assert(watcher.hasCutFiles, "writeCut 后 hasCutFiles 应为 true")
        assert(watcher.hasCopiedFiles, "writeCut 后 hasCopiedFiles 应为 true")
        assert(!watcher.canPasteAsFile, "writeCut 有效期间 canPasteAsFile 应为 false")

        pb.clearContents()
        pb.setString("external clipboard text", forType: .string)
        watcher.refresh()
        assert(FileClipboard.activeCutURLs(pasteboard: pb).isEmpty, "外部覆写剪贴板后剪切态应自动失效")
        assert(!watcher.hasCutFiles, "外部覆写剪贴板后 hasCutFiles 应为 false")
        assert(!watcher.hasCopiedFiles, "外部覆写剪贴板后 hasCopiedFiles 应为 false")
        assert(watcher.canPasteAsFile, "外部覆写为文本后 canPasteAsFile 应恢复为 true")
        FileClipboard.clearCutState()
    }

    // MARK: - Write & Collision Tests

    static func testWriteClipboardPayload(in base: URL) throws {
        let directory = base.appendingPathComponent("write-test", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        var utcCalendar = Calendar(identifier: .gregorian)
        utcCalendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let date = utcCalendar.date(from: DateComponents(year: 2026, month: 12, day: 16, hour: 10))!
        let tz = TimeZone(secondsFromGMT: 0)!

        func uniqueURL(_ baseName: String, _ fileExtension: String, _ dir: URL) -> URL {
            let fm = FileManager.default
            var index = 1
            func candidate(_ idx: Int) -> URL {
                let stem = idx <= 1 ? baseName : "\(baseName) \(idx)"
                let name = fileExtension.isEmpty ? stem : "\(stem).\(fileExtension)"
                return dir.appendingPathComponent(name)
            }
            var result = candidate(index)
            while fm.fileExists(atPath: result.path) {
                index += 1
                result = candidate(index)
            }
            return result
        }

        // 1. Image payload + same-day collision numbering
        let pngBytes = make1x1PNGData()
        let img1 = try ClipboardFileContent.write(.image(pngBytes), into: directory, date: date, timeZone: tz, uniqueURL: uniqueURL)
        let img2 = try ClipboardFileContent.write(.image(pngBytes), into: directory, date: date, timeZone: tz, uniqueURL: uniqueURL)
        let img3 = try ClipboardFileContent.write(.image(pngBytes), into: directory, date: date, timeZone: tz, uniqueURL: uniqueURL)
        assert(img1.lastPathComponent == "剪贴板图片 2026-12-16.png")
        assert(img2.lastPathComponent == "剪贴板图片 2026-12-16 2.png")
        assert(img3.lastPathComponent == "剪贴板图片 2026-12-16 3.png")
        let img1Data = try Data(contentsOf: img1)
        let img2Data = try Data(contentsOf: img2)
        let img3Data = try Data(contentsOf: img3)
        assert(img1Data == pngBytes)
        assert(img2Data == pngBytes)
        assert(img3Data == pngBytes)

        // 2. JSON text preserves verbatim UTF-8 bytes
        let verbatimJSON = "  {\n  \"b\": 2,\n  \"a\": 1\n}\n"
        let jsonURL = try ClipboardFileContent.write(.text(verbatimJSON, isJSON: true), into: directory, date: date, timeZone: tz, uniqueURL: uniqueURL)
        assert(jsonURL.lastPathComponent == "剪贴板文本 2026-12-16.json")
        let readJSON = try String(contentsOf: jsonURL, encoding: .utf8)
        assert(readJSON == verbatimJSON)

        // 3. Plain text preserves UTF-8 bytes
        let plainText = "第一行\n第二行"
        let txtURL = try ClipboardFileContent.write(.text(plainText, isJSON: false), into: directory, date: date, timeZone: tz, uniqueURL: uniqueURL)
        assert(txtURL.lastPathComponent == "剪贴板文本 2026-12-16.txt")
        let readText = try String(contentsOf: txtURL, encoding: .utf8)
        assert(readText == plainText)

        // 4. Writing into a non-existent directory throws without leaving partial files
        let missingDir = base.appendingPathComponent("does-not-exist", isDirectory: true)
        var didThrow = false
        do {
            _ = try ClipboardFileContent.write(.text("fail", isJSON: false), into: missingDir, date: date, timeZone: tz, uniqueURL: uniqueURL)
        } catch {
            didThrow = true
        }
        assert(didThrow, "写入不存在的目录应抛出错误")
        assert(!FileManager.default.fileExists(atPath: missingDir.path))

        // 5. .withoutOverwriting strict check when maxCollisionRetries == 0
        var strictThrown = false
        do {
            _ = try ClipboardFileContent.write(
                .text("collision", isJSON: false),
                into: directory,
                date: date,
                timeZone: tz,
                maxCollisionRetries: 0,
                uniqueURL: { _, _, dir in dir.appendingPathComponent("剪贴板文本 2026-12-16.txt") }
            )
        } catch let error as CocoaError {
            strictThrown = (error.code == .fileWriteFileExists)
        }
        assert(strictThrown, "maxCollisionRetries == 0 遇到同名文件应严格抛出 fileWriteFileExists")

        // 6. Concurrent collision retry picks next unique candidate automatically
        var candidateCallCount = 0
        let retriedURL = try ClipboardFileContent.write(
            .text("retried content", isJSON: false),
            into: directory,
            date: date,
            timeZone: tz
        ) { baseName, ext, dir in
            candidateCallCount += 1
            if candidateCallCount == 1 {
                // 模拟并发瞬间命中已存在路径，触发 .withoutOverwriting 重试。
                return dir.appendingPathComponent("\(baseName).\(ext)")
            }
            return uniqueURL(baseName, ext, dir)
        }
        assert(candidateCallCount == 2, "并发碰撞应重试一次并生成新路径")
        assert(retriedURL.lastPathComponent == "剪贴板文本 2026-12-16 2.txt", "重试后应写入递增文件名，实际：\(retriedURL.lastPathComponent)")
        let retriedText = try String(contentsOf: retriedURL, encoding: .utf8)
        assert(retriedText == "retried content")
    }

    // MARK: - Image Fixtures

    static func makeBitmapRep(width: Int, height: Int, color: NSColor) -> NSBitmapImageRep {
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: width,
            pixelsHigh: height,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: width * 4,
            bitsPerPixel: 32
        )!
        let converted = color.usingColorSpace(.deviceRGB)!
        for y in 0..<height {
            for x in 0..<width {
                rep.setColor(converted, atX: x, y: y)
            }
        }
        return rep
    }

    static func make1x1TIFFData() -> Data {
        makeBitmapRep(width: 1, height: 1, color: .red).tiffRepresentation!
    }

    static func makeMultiResolutionTIFFData() -> Data {
        let rep1x = makeBitmapRep(width: 10, height: 10, color: .red)
        let rep2x = makeBitmapRep(width: 20, height: 20, color: .green)
        return NSBitmapImageRep.tiffRepresentationOfImageReps(in: [rep1x, rep2x])!
    }

    static func make1x1PNGData() -> Data {
        makeBitmapRep(width: 1, height: 1, color: .blue).representation(using: .png, properties: [:])!
    }

    static func make1x1JPEGData() -> Data {
        makeBitmapRep(width: 1, height: 1, color: .orange).representation(using: .jpeg, properties: [:])!
    }
}
