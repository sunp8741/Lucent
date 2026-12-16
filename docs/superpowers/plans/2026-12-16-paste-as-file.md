# Paste as File Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Enable pasting clipboard images (`剪贴板图片 yyyy-MM-DD.png`) and text (auto-detecting JSON `.json` vs `.txt`, immediately entering inline rename) directly as files via `⌘V` or right-click menu in any directory.

**Architecture:** Extract pure payload, JSON detection, date-based naming, and raster-to-PNG conversion into `FileManage/Services/ClipboardFileContent.swift`; extend `FileClipboard` and `ClipboardWatcher` to detect/read pasteable clipboard content strictly below file-URL priority; wire `FileActions.paste` / `pasteClipboardAsFile`, `AppState` shared inline-rename helper, and `DirectoryBackgroundMenu` / `MoreActionsMenu` / `ContentView` overlay guard.

**Tech Stack:** Swift (macOS 26, SwiftUI, AppKit `NSPasteboard`/`NSBitmapImageRep`, UniformTypeIdentifiers), standalone `swiftc -parse-as-library` tests, `xcodebuild`.

**Spec:** `docs/superpowers/specs/2026-12-16-paste-as-file-design.md`

## Global Constraints

- Single-process macOS SwiftUI + AppKit app; zero third-party dependencies.
- All UI strings hardcoded in Simplified Chinese (no i18n framework); menu title must be exact: `"将剪贴板内容粘贴为文件"`.
- Date format must use calendar year `yyyy-MM-dd` with `Locale(identifier: "en_US_POSIX")` and `Calendar(identifier: .gregorian)` in `TimeZone.current` (never ICU week-year `YYYY`).
- Never mutate `NSPasteboard.general` during paste or detection (preserving cut-state `changeCount`).
- Existing `⌥⌘V`（「将项目移动到此处」）must remain gated strictly on `app.clipboard.hasCopiedFiles`.
- Focus in `NSTextView` continues to forward native `⌘V`; active overlays (`hasActiveOverlay`) block directory `⌘V`.

## Review Focus

1. **Finder file copy icon/filename leakage:** A pasteboard containing `.fileURL` alongside `.tiff` and `.string` must return `hasPasteableContent == false` and `readPasteableContent == nil`, and `FileActions.paste` must copy the file rather than creating a PNG/TXT. (Pinned in Task 1 & Task 2 tests.)
2. **Styled text with PDF vector representation misclassified as image:** A pasteboard containing `.pdf` + `.string` (typical of Pages/Word/Xcode copy) must be read as `.text`, never `.image`. (Pinned in Task 1 tests.)
3. **JSON primitive false-positives:** Plain text `"123"`, `"true"`, `"false"`, `"null"`, `"\"quoted\""` must resolve to `.txt`; only valid JSON objects `{...}` and arrays `[...]` resolve to `.json`. (Pinned in Task 1 tests.)
4. **Whitespace-only text & corrupt image fallback:** Whitespace-only strings return `nil`; corrupt PNG/TIFF bytes with valid text fall back to `.text`, and corrupt image bytes alone return `nil` without writing a 0-byte file. (Pinned in Task 1 tests.)
5. **Year-boundary date formatting & same-day collision numbering:** Date `2026-12-31` formats as `2026-12-31` (not `2027-12-31`), and repeated pastes produce `剪贴板图片 2026-12-16.png`, `剪贴板图片 2026-12-16 2.png`, `剪贴板图片 2026-12-16 3.png`. (Pinned in Task 1 & Task 2 tests.)

---

### Task 1: Clipboard Payload Model, JSON/Image Detection, and `FileClipboard` / `ClipboardWatcher`

**Files:**
- Create: `FileManage/Services/ClipboardFileContent.swift`
- Modify: `FileManage/Services/FileClipboard.swift:62-80`
- Modify: `FileManage/Services/ClipboardWatcher.swift:10-57`
- Create: `Tests/PasteAsFileTests.swift`

**Interfaces:**
- Produces in `FileManage/Services/ClipboardFileContent.swift`:
  - `enum ClipboardPastePayload: Equatable`:
    - `case image(Data)` (PNG data)
    - `case text(String, isJSON: Bool)`
    - `var fileExtension: String` (`"png"`, `"json"`, `"txt"`)
    - `var shouldBeginInlineRename: Bool` (`false` for `.image`, `true` for `.text`)
    - `var fileData: Data`
    - `func baseName(for date: Date = .now, timeZone: TimeZone = .current) -> String`
  - `enum ClipboardFileContent`:
    - `static let rasterImageTypes: [NSPasteboard.PasteboardType]` (PNG, TIFF, JPEG, HEIC, GIF, WebP, BMP — explicitly excluding PDF/RTF/HTML)
    - `static func formatDate(_ date: Date, timeZone: TimeZone = .current) -> String`
    - `static func isJSONObjectOrArray(_ text: String) -> Bool`
    - `static func pngData(from imageData: Data, isPNG: Bool) -> Data?`
- Produces in `FileManage/Services/FileClipboard.swift`:
  - `static func hasPasteableContent(in pasteboard: NSPasteboard = .general) -> Bool`
  - `static func readPasteableContent(from pasteboard: NSPasteboard = .general) -> ClipboardPastePayload?`
- Produces in `FileManage/Services/ClipboardWatcher.swift`:
  - `private(set) var hasPasteableContent = false`
  - `var canPasteAsFile: Bool` (`!hasCopiedFiles && hasPasteableContent`)

- [ ] **Step 1: Write failing tests in `Tests/PasteAsFileTests.swift`**

Cover:
- `testJSONDetection()`: `{"a":1}`, `  [1, 2]\n`, `{}`, `[]` → `true`; `123`, `true`, `false`, `null`, `"str"`, `{bad`, `""`, `"   \n"` → `false`.
- `testDateFormattingAndPayloadNames()`: `2026-12-31 12:00 UTC` → `"2026-12-31"` (guards against `YYYY` bug); image → `baseName == "剪贴板图片 2026-12-16"`, `fileExtension == "png"`, `shouldBeginInlineRename == false`; JSON text → `baseName == "剪贴板文本 2026-12-16"`, `fileExtension == "json"`, `shouldBeginInlineRename == true`; plain text → `fileExtension == "txt"`, `shouldBeginInlineRename == true`.
- `testPasteboardExtraction()` using isolated `NSPasteboard.withUniqueName()`:
  - File URL + TIFF + string → `hasPasteableContent == false`, `readPasteableContent == nil`.
  - PDF + string → `.text` (not `.image`).
  - Valid 1x1 TIFF + URL string → `.image(pngData)` where `pngData` begins with PNG magic bytes `[0x89, 0x50, 0x4E, 0x47]`.
  - Valid PNG bytes preserved cleanly → `.image`.
  - Corrupt PNG bytes + valid JSON text → falls back to `.text(..., isJSON: true)`.
  - Corrupt PNG bytes alone → `nil`.
  - Whitespace-only text → `hasPasteableContent == false`, `readPasteableContent == nil`.
- `testClipboardWatcherCanPasteAsFile()` using `ClipboardWatcher(pasteboard: pb, startWatching: false)`:
  - Empty → `hasCopiedFiles == false`, `canPasteAsFile == false`.
  - Text written → `refresh()` → `canPasteAsFile == true`.
  - File URL written → `refresh()` → `hasCopiedFiles == true`, `canPasteAsFile == false`.

- [ ] **Step 2: Run test script to verify it fails**

Run: `swiftc -parse-as-library FileManage/Services/ClipboardFileContent.swift FileManage/Services/FileClipboard.swift FileManage/Services/ClipboardWatcher.swift Tests/PasteAsFileTests.swift -o /tmp/PasteAsFileTests`
Expected: FAIL (missing symbols/files).

- [ ] **Step 3: Implement `FileManage/Services/ClipboardFileContent.swift`**

Implement `ClipboardPastePayload` and `ClipboardFileContent`:
- `formatDate`: `DateFormatter` with `calendar = Calendar(identifier: .gregorian)`, `locale = Locale(identifier: "en_US_POSIX")`, `timeZone = timeZone`, `dateFormat = "yyyy-MM-dd"`.
- `isJSONObjectOrArray`: trim `.whitespacesAndNewlines`; verify `(first == "{" && last == "}") || (first == "[" && last == "]")`; parse via `JSONSerialization.jsonObject(with: data, options: [])` and verify result is `[String: Any]` or `[Any]`.
- `rasterImageTypes`: `[.png, .tiff, PasteboardType(UTType.jpeg.identifier), PasteboardType(UTType.heic.identifier), PasteboardType(UTType.gif.identifier), PasteboardType(UTType.webP.identifier), PasteboardType(UTType.bmp.identifier)]`.
- `pngData(from:isPNG:)`: validate image decodability via `NSBitmapImageRep(data:)`; if `isPNG` and valid, return original bytes; otherwise convert via `NSBitmapImageRep(data:)?.representation(using: .png, properties: [:])` or fallback `NSImage(data:) -> cgImage -> NSBitmapImageRep(cgImage:) -> representation(using: .png, properties: [:])`.

- [ ] **Step 4: Extend `FileManage/Services/FileClipboard.swift` and `FileManage/Services/ClipboardWatcher.swift`**

- In `FileClipboard`:
  - `hasPasteableContent(in:)`: return `false` immediately if `hasFileURLs(in: pasteboard)` is true; otherwise return `true` if `pasteboard.availableType(from: ClipboardFileContent.rasterImageTypes) != nil` OR `pasteboard.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false`.
  - `readPasteableContent(from:)`: return `nil` immediately if `hasFileURLs(in: pasteboard)` is true; try each type in `ClipboardFileContent.rasterImageTypes` (checking `.png` first with `isPNG: true`, then others with `isPNG: false`) via `pasteboard.data(forType:)` → `ClipboardFileContent.pngData(...)` → return `.image(png)`; otherwise read `pasteboard.string(forType: .string)`, reject whitespace-only, return `.text(str, isJSON: ClipboardFileContent.isJSONObjectOrArray(str))`.
- In `ClipboardWatcher`:
  - Add `private(set) var hasPasteableContent = false` and `var canPasteAsFile: Bool { !hasCopiedFiles && hasPasteableContent }`.
  - In `refresh()`: set `hasPasteableContent = !hasCopiedFiles && FileClipboard.hasPasteableContent(in: pasteboard)`.

- [ ] **Step 5: Run `PasteAsFileTests` to verify Task 1 passes**

Run: `swiftc -parse-as-library FileManage/Models/FileEntry.swift FileManage/Services/ClipboardFileContent.swift FileManage/Services/FileClipboard.swift FileManage/Services/ClipboardWatcher.swift Tests/PasteAsFileTests.swift -o /tmp/PasteAsFileTests && /tmp/PasteAsFileTests`
Expected: `PasteAsFileTests passed` (exit code 0).

---

### Task 2: File Writing, Undo Integration, `AppState` Inline Rename, and UI Wiring

**Files:**
- Modify: `FileManage/Services/FileActions.swift:643-656`
- Modify: `FileManage/App/AppState.swift:298-357`
- Modify: `FileManage/Views/FileItemActions.swift:177-187`
- Modify: `FileManage/Views/MoreActionsMenu.swift:40-50`
- Modify: `FileManage/Views/ContentView.swift:276-281`
- Modify: `Tests/PasteAsFileTests.swift` (add file-write, collision-numbering, and undo/fallback verification)

**Interfaces:**
- Consumes from Task 1:
  - `ClipboardPastePayload` (`.fileExtension`, `.shouldBeginInlineRename`, `.fileData`, `.baseName(for:)`)
  - `FileClipboard.readPasteableContent(from:)`
  - `ClipboardWatcher.canPasteAsFile`
- Produces:
  - In `ClipboardFileContent` (`FileManage/Services/ClipboardFileContent.swift`):
    - `static func write(_ payload: ClipboardPastePayload, into directory: URL, date: Date = .now, timeZone: TimeZone = .current, uniqueURL: (String, String, URL) -> URL) throws -> URL` (pure filesystem write helper usable by both `FileActions.pasteClipboardAsFile` and standalone `swiftc` tests without pulling in `BrowserModel` / `FileTransferManager`)
  - In `FileActions`:
    - `func paste(into directory: URL, in targetBrowser: BrowserModel? = nil, onClipboardFileCreated: ((FileEntry, Bool) -> Void)? = nil)`
    - `@discardableResult func pasteClipboardAsFile(into directory: URL, in targetBrowser: BrowserModel? = nil, pasteboard: NSPasteboard = .general, date: Date = .now, onCreated: ((FileEntry, Bool) -> Void)? = nil) -> Bool`
  - In `AppState`:
    - `func pasteClipboardAsFile(in directory: URL? = nil, targetBrowser: BrowserModel? = nil)`
    - Updated `func pasteIntoCurrentDirectory()` passing `onClipboardFileCreated` to trigger inline rename when `shouldRename == true`.

- [ ] **Step 1: Extend `Tests/PasteAsFileTests.swift` with filesystem write & collision tests**

Add `testWriteClipboardPayload(in:)` calling `ClipboardFileContent.write(_:into:date:timeZone:uniqueURL:)` testing:
- Image payload creates `剪贴板图片 2026-12-16.png` with exact PNG bytes; second paste creates `剪贴板图片 2026-12-16 2.png`; third creates `剪贴板图片 2026-12-16 3.png`.
- JSON text payload creates `剪贴板文本 2026-12-16.json` preserving original verbatim UTF-8 string (including whitespace/formatting).
- Plain text payload creates `剪贴板文本 2026-12-16.txt` preserving original UTF-8 string.
- Writing into a non-existent/read-only directory throws an error without leaving partial files.

- [ ] **Step 2: Implement `ClipboardFileContent.write`, `FileActions.pasteClipboardAsFile`, and `FileActions.paste` fallback**

- In `FileManage/Services/ClipboardFileContent.swift`, add `static func write(_ payload: ClipboardPastePayload, into directory: URL, date: Date = .now, timeZone: TimeZone = .current, uniqueURL: (String, String, URL) -> URL) throws -> URL`:
  - Compute destination via `uniqueURL(payload.baseName(for: date, timeZone: timeZone), payload.fileExtension, directory)`.
  - Write via `try payload.fileData.write(to: destination, options: .withoutOverwriting)`.
  - Return `destination`.
- In `FileManage/Services/FileActions.swift`, add `pasteClipboardAsFile`:
  - Read `guard let payload = FileClipboard.readPasteableContent(from: pasteboard) else { return false }`.
  - Call `ClipboardFileContent.write(payload, into: directory, date: date, uniqueURL: Self.uniqueFileURL(baseName:fileExtension:in:))`; on failure call `presentError("无法粘贴为文件：\(error.localizedDescription)")` and return `false`.
  - Build `FileEntry`, call `browserToRefresh.refreshDirectory(directory, selecting: destination)`, push `"粘贴为文件"` onto `undoHistory` calling `self?.discard([destination], in: [directory], browser: browserToRefresh)`, invoke `onCreated?(entry, payload.shouldBeginInlineRename)`, return `true`.
- Update `paste(into:in:onClipboardFileCreated:)`:
  - Keep cut-URLs → move and file-URLs → copy intact at top priority; when both are empty, call `pasteClipboardAsFile(into: directory, in: targetBrowser, onCreated: onClipboardFileCreated)`.

- [ ] **Step 3: Wire `AppState`, `DirectoryBackgroundMenu`, `MoreActionsMenu`, and `ContentView`**

- `FileManage/App/AppState.swift`:
  - Extract `private func beginInlineRenameWhenVisible(entry: FileEntry, target: BrowserModel)` polling up to 30×15ms checking both `target.visibleEntries` and `target.activeColumn?.entries`; before setting `renamingContext`, verify `target.activeDirectory?.hasSameFileLocation(as: entry.url.deletingLastPathComponent()) ?? false` so navigating away doesn't open a stale rename box.
  - Reuse `beginInlineRenameWhenVisible` in `createFile`, `pasteIntoCurrentDirectory`, and new `pasteClipboardAsFile(in:targetBrowser:)`.
- `FileManage/Views/FileItemActions.swift` (`DirectoryBackgroundMenu`):
  - Keep existing `if app.clipboard.hasCopiedFiles { ... }`; add `else if app.clipboard.canPasteAsFile { Divider(); Button("将剪贴板内容粘贴为文件") { app.pasteClipboardAsFile(in: directory, targetBrowser: browser) } }`.
- `FileManage/Views/MoreActionsMenu.swift`:
  - Add `Button("将剪贴板内容粘贴为文件") { app.pasteClipboardAsFile(in: directory, targetBrowser: browser) }.disabled(!app.clipboard.canPasteAsFile)` below `将项目移动到此处`.
- `FileManage/Views/ContentView.swift`:
  - Guard `result.pasteSelection` with `guard !hasActiveOverlay else { return }`.
  - Leave `result.canPaste = app.clipboard.hasCopiedFiles` unchanged so `⌥⌘V` stays strictly for files.

- [ ] **Step 4: Run `PasteAsFileTests` and full `xcodebuild`**

Run:
1. `PasteAsFileTests` compilation & execution
2. `xcodebuild -project FileManage.xcodeproj -scheme FileManage -configuration Debug -derivedDataPath build build`
Expected: Both PASS with zero errors.
