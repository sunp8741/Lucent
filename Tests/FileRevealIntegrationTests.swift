import Foundation

@main
struct FileRevealIntegrationTests {
    static func main() {
        let domain = "dev.sunpeng.FileManage.Tests.\(UUID().uuidString)" as CFString
        defer { FileRevealIntegration.setViewerBundleID(nil, applicationID: domain) }

        assert(FileRevealIntegration.currentViewerBundleID(applicationID: domain) == nil,
               "Test domain should start empty")

        FileRevealIntegration.setViewerBundleID("com.example.alpha", applicationID: domain)
        assert(FileRevealIntegration.currentViewerBundleID(applicationID: domain) == "com.example.alpha",
               "Viewer bundle id should round-trip")

        FileRevealIntegration.setViewerBundleID(nil, applicationID: domain)
        assert(FileRevealIntegration.currentViewerBundleID(applicationID: domain) == nil,
               "Deleting the key should clear the viewer")

        print("FileRevealIntegrationTests passed")
    }
}
