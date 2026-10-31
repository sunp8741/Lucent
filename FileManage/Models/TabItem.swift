import Foundation
import Observation

@MainActor
@Observable
final class TabItem: Identifiable {
    let id: UUID
    let browser: BrowserModel

    init(url: URL, loader: DirectoryLoader = .shared) {
        self.id = UUID()
        let browser = BrowserModel(loader: loader)
        browser.navigate(to: url)
        self.browser = browser
    }

    var title: String {
        if let root = browser.rootURL {
            let name = FileManager.default.displayName(atPath: root.path)
            return name.isEmpty ? (root.lastPathComponent.isEmpty ? "根目录" : root.lastPathComponent) : name
        }
        return "新标签页"
    }

    var iconName: String {
        guard let root = browser.rootURL?.standardizedFileURL else { return "folder.fill" }
        let fm = FileManager.default
        if root == fm.homeDirectoryForCurrentUser.standardizedFileURL {
            return "house.fill"
        }
        if let docs = fm.urls(for: .documentDirectory, in: .userDomainMask).first?.standardizedFileURL, root == docs {
            return "doc.text.fill"
        }
        if let downloads = fm.urls(for: .downloadsDirectory, in: .userDomainMask).first?.standardizedFileURL, root == downloads {
            return "arrow.down.circle.fill"
        }
        if let desktop = fm.urls(for: .desktopDirectory, in: .userDomainMask).first?.standardizedFileURL, root == desktop {
            return "desktopcomputer"
        }
        if root.path == "/" {
            return "internaldrive.fill"
        }
        return "folder.fill"
    }
}
