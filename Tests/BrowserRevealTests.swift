import Foundation

@main
struct BrowserRevealTests {
    @MainActor
    static func main() {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("BrowserRevealTests-\(UUID().uuidString)", isDirectory: true)
        let child = root.appendingPathComponent("Child", isDirectory: true)
        let file = root.appendingPathComponent("note.txt")
        try! fm.createDirectory(at: child, withIntermediateDirectories: true)
        fm.createFile(atPath: file.path, contents: Data())

        defer { try? fm.removeItem(at: root) }

        let fileTarget = BrowserModel.revealTarget(for: file)
        assert(fileTarget.directory.standardizedFileURL == root.standardizedFileURL,
               "Revealing a file should open its parent directory")
        assert(fileTarget.selecting?.standardizedFileURL == file.standardizedFileURL,
               "Revealing a file should select it")

        let dirTarget = BrowserModel.revealTarget(for: child)
        assert(dirTarget.directory.standardizedFileURL == child.standardizedFileURL,
               "Revealing a directory should enter it")
        assert(dirTarget.selecting == nil, "Revealing a directory should not select an entry")

        let missing = root.appendingPathComponent("missing.txt")
        let missingTarget = BrowserModel.revealTarget(for: missing)
        assert(missingTarget.directory.standardizedFileURL == root.standardizedFileURL,
               "Missing paths should fall back to the parent directory")

        let appPackage = root.appendingPathComponent("Fake.app", isDirectory: true)
        try! fm.createDirectory(at: appPackage.appendingPathComponent("Contents"), withIntermediateDirectories: true)
        let packageTarget = BrowserModel.revealTarget(for: appPackage)
        assert(packageTarget.directory.standardizedFileURL == root.standardizedFileURL,
               "Revealing an app package should open its parent directory")
        assert(packageTarget.selecting?.standardizedFileURL == appPackage.standardizedFileURL,
               "Revealing an app package should select the package")

        // 已在目标目录时 reveal 仍须选中条目，不能因导航去重而丢弃 selecting。
        let browser = BrowserModel()
        browser.navigate(to: root)
        waitUntil { browser.columns.first?.isLoading == false }
        browser.reveal(file)
        waitUntil { browser.activeSelection?.url.standardizedFileURL == file.standardizedFileURL }
        assert(browser.activeSelection?.url.standardizedFileURL == file.standardizedFileURL,
               "Revealing a file already in the current directory should select it")

        print("BrowserRevealTests passed")
    }

    @MainActor
    private static func waitUntil(timeout: TimeInterval = 3, _ condition: () -> Bool) {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() && Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.02))
        }
    }
}
