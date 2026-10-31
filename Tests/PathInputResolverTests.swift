import Foundation

@main
struct PathInputResolverTests {
    static func main() {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("PathInputResolverTests-\(UUID().uuidString)", isDirectory: true)
        let file = root.appendingPathComponent("a.txt")
        try! fm.createDirectory(at: root, withIntermediateDirectories: true)
        fm.createFile(atPath: file.path, contents: Data())
        defer { try? fm.removeItem(at: root) }

        let dir = PathInputResolver.resolve(root.path)
        assert(dir?.isDirectory == true, "Directory path should resolve as directory")
        assert(dir?.isPackage == false, "Plain directory is not a package")

        let fileResult = PathInputResolver.resolve(file.path)
        assert(fileResult?.isDirectory == false, "File path should resolve as file")

        assert(PathInputResolver.resolve("~/")?.url == fm.homeDirectoryForCurrentUser.standardizedFileURL,
               "Tilde should expand to home")

        assert(PathInputResolver.resolve("   ") == nil, "Blank input should not resolve")
        assert(PathInputResolver.resolve("/definitely/not/exists/\(UUID().uuidString)") == nil,
               "Missing path should not resolve")

        print("PathInputResolverTests passed")
    }
}
