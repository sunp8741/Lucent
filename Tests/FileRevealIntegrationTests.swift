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

        let handlersDomain = "dev.sunpeng.FileManage.Tests.LS.\(UUID().uuidString)" as CFString
        defer {
            CFPreferencesSetValue(
                "LSHandlers" as CFString,
                nil,
                handlersDomain,
                kCFPreferencesCurrentUser,
                kCFPreferencesAnyHost
            )
            CFPreferencesAppSynchronize(handlersDomain)
        }

        assert(FileRevealIntegration.folderHandlerBundleID(applicationID: handlersDomain) == nil,
               "Test domain should start without a folder handler")

        FileRevealIntegration.setFolderHandlerBundleID("com.example.alpha", applicationID: handlersDomain)
        assert(FileRevealIntegration.folderHandlerBundleID(applicationID: handlersDomain) == "com.example.alpha",
               "Folder handler should round-trip")

        FileRevealIntegration.setFolderHandlerBundleID("com.example.beta", applicationID: handlersDomain)
        assert(FileRevealIntegration.folderHandlerBundleID(applicationID: handlersDomain) == "com.example.beta",
               "Replacing the folder handler should not accumulate entries")

        FileRevealIntegration.setFolderHandlerBundleID(nil, applicationID: handlersDomain)
        assert(FileRevealIntegration.folderHandlerBundleID(applicationID: handlersDomain) == "com.apple.finder",
               "Clearing the folder handler should restore Finder")

        print("FileRevealIntegrationTests passed")
    }
}
