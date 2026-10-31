import Foundation

@main
struct FinderRevealTests {
    static func main() {
        let url = URL(fileURLWithPath: "/tmp/a b/文件.txt")
        let arguments = FinderReveal.arguments(for: url)
        assert(arguments == ["-a", "Finder", "-R", "/tmp/a b/文件.txt"],
               "Reveal must explicitly target Finder with the original path, got \(arguments)")
        print("FinderRevealTests passed")
    }
}
