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

        print("BrowserRevealTests passed")
    }
}
