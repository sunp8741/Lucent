import Foundation

@main
struct FinderRevealTests {
    static func main() {
        let url = URL(fileURLWithPath: "/tmp/a b/文件.txt")
        let arguments = FinderReveal.arguments(for: url)
        assert(arguments.first == "-e", "Reveal must run an AppleScript, got \(arguments.first ?? "nil")")

        let script = FinderReveal.script(for: url)
        assert(script.contains("tell application \"Finder\""), "Script must target Finder")
        assert(script.contains("reveal (POSIX file \"/tmp/a b/文件.txt\")"),
               "Script must reveal the original path, got \(script)")

        let quoted = FinderReveal.script(for: URL(fileURLWithPath: "/tmp/say \"hi\"/a\\b.txt"))
        assert(quoted.contains("reveal (POSIX file \"/tmp/say \\\"hi\\\"/a\\\\b.txt\")"),
               "Quotes and backslashes must be escaped, got \(quoted)")

        print("FinderRevealTests passed")
    }
}
