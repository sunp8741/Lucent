import Foundation

@main
enum Phase2UISettingsTests {
    @MainActor
    static func main() async {
        print("Running Phase2UISettingsTests...")
        testPhase2AppSettingsPersistence()
        testDateFormatStyles()
        testEditorPresetDetection()
        await testFileInspectorService()
        print("Phase2UISettingsTests passed!")
    }

    @MainActor
    private static func testPhase2AppSettingsPersistence() {
        let suite = "dev.sunpeng.FileManage.Phase2Tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let settings = AppSettings(defaults: defaults)
        assert(settings.alwaysShowTabBar == false)
        assert(settings.showAlternatingRows == false)
        assert(settings.dateFormatStyle == .relative)
        assert(settings.showPathBar == true)
        assert(settings.showStatusBar == true)
        assert(settings.showInspector == false)

        settings.alwaysShowTabBar = true
        settings.showAlternatingRows = true
        settings.dateFormatStyle = .absolute
        settings.showPathBar = false
        settings.showStatusBar = false
        settings.showInspector = true

        let reloaded = AppSettings(defaults: defaults)
        assert(reloaded.alwaysShowTabBar == true)
        assert(reloaded.showAlternatingRows == true)
        assert(reloaded.dateFormatStyle == .absolute)
        assert(reloaded.showPathBar == false)
        assert(reloaded.showStatusBar == false)
        assert(reloaded.showInspector == true)
    }

    private static func testDateFormatStyles() {
        var comps = DateComponents()
        comps.year = 2026
        comps.month = 12
        comps.day = 15
        comps.hour = 14
        comps.minute = 30
        let now = Calendar.current.date(from: comps)!

        let relToday = listDateText(now, style: .relative, now: now)
        assert(relToday.hasPrefix("今天"), "Relative date for today should start with 今天, got \(relToday)")

        let absToday = listDateText(now, style: .absolute, now: now)
        assert(!absToday.hasPrefix("今天"), "Absolute date should not use relative prefix, got \(absToday)")
        assert(absToday.contains("2026"), "Absolute date should contain year, got \(absToday)")
        assert(listDateText(nil, style: .absolute, now: now) == "--")
    }

    private static func testEditorPresetDetection() {
        let fakeApps: [String: URL] = [
            "com.microsoft.VSCode": URL(fileURLWithPath: "/Applications/Visual Studio Code.app"),
            "dev.zed.Zed": URL(fileURLWithPath: "/Applications/Zed.app"),
            "com.jetbrains.intellij.ce": URL(fileURLWithPath: "/Applications/IntelliJ IDEA CE.app")
        ]
        let presets = EditorPreset.installedPresets { fakeApps[$0] }
        assert(presets.count == 3, "Expected 3 editor presets, got \(presets.count)")
        assert(presets[0].name == "VS Code")
        assert(presets[1].name == "Zed")
        assert(presets[2].name == "IntelliJ IDEA")
        assert(presets[2].command == "open -b com.jetbrains.intellij.ce .")

        let cmd = presets[0].makeOpenCommand()
        assert(cmd.name == "VS Code" && cmd.isRunnable)
    }

    @MainActor
    private static func testFileInspectorService() async {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("phase2-inspector-\(UUID().uuidString)", isDirectory: true)
        try! fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        let sub = root.appendingPathComponent("sub", isDirectory: true)
        try! fm.createDirectory(at: sub, withIntermediateDirectories: true)

        let fileA = root.appendingPathComponent("hello.txt")
        let fileB = sub.appendingPathComponent("nested.bin")
        try! Data("abc".utf8).write(to: fileA)
        try! Data(repeating: 42, count: 2048).write(to: fileB)
        try! fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: fileA.path)

        let meta = await FileInspectorService.loadMetadata(for: fileA)
        assert(meta.fileSize == 3, "Expected size 3, got \(String(describing: meta.fileSize))")
        assert(meta.formattedPermissions == "rw-r--r-- (644)", "Unexpected perms: \(meta.formattedPermissions)")
        assert(!meta.isDirectory)

        // Finder tags read/write round-trip
        try! FileInspectorService.writeTags(["蓝色", "工作"], for: fileA)
        let readBack = FileInspectorService.readTags(for: fileA)
        assert(Set(readBack) == Set(["蓝色", "工作"]), "Expected tags round-trip, got \(readBack)")

        // SHA-256 of "abc" = ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad
        let hash = try! await FileInspectorService.computeSHA256(for: fileA)
        assert(hash == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad",
               "Unexpected SHA-256: \(hash)")

        // Recursive folder size
        let summary = await FileInspectorService.calculateFolderSize(for: root)
        assert(summary?.itemCount == 3, "Expected 3 items (sub, hello.txt, nested.bin), got \(String(describing: summary))")
        assert(summary?.totalBytes == 2051, "Expected 2051 bytes, got \(String(describing: summary))")

        // Volume capacity
        let capacity = FileInspectorService.availableVolumeCapacity(for: root)
        assert((capacity ?? 0) > 0, "Expected positive available volume capacity")
    }
}
