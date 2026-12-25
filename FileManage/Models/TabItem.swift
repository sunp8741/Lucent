import Foundation
import Observation

@MainActor
@Observable
final class TabItem: Identifiable {
    enum Pane: String, CaseIterable, Codable, Sendable {
        case left
        case right
    }

    let id: UUID
    let leftBrowser: BrowserModel
    let rightBrowser: BrowserModel

    var isDualPane: Bool = false {
        didSet {
            if isDualPane {
                leftBrowser.allowsColumnExpansion = false
                rightBrowser.allowsColumnExpansion = false
                // 双栏不提供分栏视图：半屏宽下它已退化成单列。
                if leftBrowser.viewMode == .columns {
                    leftBrowser.setViewMode(.list)
                }
                leftBrowser.collapseToActiveColumn()
                if rightBrowser.rootURL == nil {
                    let initialURL = leftBrowser.activeDirectory ?? leftBrowser.rootURL ?? FileManager.default.homeDirectoryForCurrentUser
                    rightBrowser.navigate(to: initialURL, recordVisit: false)
                }
                if rightBrowser.viewMode == .columns {
                    rightBrowser.setViewMode(.list)
                }
                rightBrowser.collapseToActiveColumn()
            } else {
                leftBrowser.allowsColumnExpansion = true
                activePane = .left
            }
        }
    }

    var activePane: Pane = .left
    var splitRatio: CGFloat = 0.5

    var browser: BrowserModel {
        if isDualPane, activePane == .right {
            return rightBrowser
        }
        return leftBrowser
    }

    init(
        url: URL,
        loader: DirectoryLoader = .shared,
        settings: AppSettings? = nil,
        recordVisit: Bool = false
    ) {
        let resolvedSettings = settings ?? .shared
        self.id = UUID()
        let left = BrowserModel(loader: loader, settings: resolvedSettings)
        left.navigate(to: url, recordVisit: recordVisit)
        self.leftBrowser = left
        self.rightBrowser = BrowserModel(loader: loader, settings: resolvedSettings)
    }

    func toggleDualPane() {
        isDualPane.toggle()
    }

    var title: String {
        if let root = browser.rootURL {
            let name = FileManager.default.displayName(atPath: root.path)
            return name.isEmpty ? (root.lastPathComponent.isEmpty ? String(localized: "根目录") : root.lastPathComponent) : name
        }
        return String(localized: "新标签页")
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
