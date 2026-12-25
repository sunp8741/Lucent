import AppKit
import SwiftUI

@MainActor
final class StatusBarController: NSObject, NSPopoverDelegate {
    static let shared = StatusBarController()

    private let settings: AppSettings
    private let store: StatusBarRecentFilesStore

    private var statusItem: NSStatusItem?
    private var popover: NSPopover?
    private var settingsObserver: NSObjectProtocol?
    private var globalEventMonitor: Any?
    private var localEventMonitor: Any?
    private var isStarted = false

    init(
        settings: AppSettings? = nil,
        store: StatusBarRecentFilesStore? = nil
    ) {
        self.settings = settings ?? .shared
        self.store = store ?? .shared
        super.init()
    }

    func start() {
        guard !isStarted else { return }
        isStarted = true

        settingsObserver = NotificationCenter.default.addObserver(
            forName: AppSettings.statusBarSettingsDidChangeNotification,
            object: settings,
            queue: nil
        ) { [weak self] _ in
            if Thread.isMainThread {
                MainActor.assumeIsolated {
                    self?.applyVisibility()
                }
            } else {
                Task { @MainActor [weak self] in
                    self?.applyVisibility()
                }
            }
        }

        applyVisibility()
    }

    func stop() {
        isStarted = false
        if let settingsObserver {
            NotificationCenter.default.removeObserver(settingsObserver)
            self.settingsObserver = nil
        }
        closePopover()
        removeStatusItem()
        store.stop()
    }

    // MARK: - Visibility

    private func applyVisibility() {
        guard isStarted else { return }
        if settings.showStatusBarIcon {
            if statusItem == nil {
                installStatusItem()
                store.start()
            }
        } else {
            closePopover()
            removeStatusItem()
            store.stop()
        }
    }

    private func installStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = item.button {
            button.image = Self.makeStatusBarIcon()
            button.imagePosition = .imageOnly
            button.imageScaling = .scaleProportionallyDown
            button.toolTip = String(localized: "最近文件")
            button.target = self
            button.action = #selector(togglePopover(_:))
            button.sendAction(on: [.leftMouseDown])
        }
        statusItem = item
    }

    private func removeStatusItem() {
        guard let statusItem else { return }
        NSStatusBar.system.removeStatusItem(statusItem)
        self.statusItem = nil
    }

    private static func makeStatusBarIcon() -> NSImage {
        let targetSize = NSSize(width: 18, height: 18)
        let image = NSImage(size: targetSize, flipped: true) { _ in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            ctx.setAllowsAntialiasing(true)
            ctx.setShouldAntialias(true)
            ctx.beginTransparencyLayer(auxiliaryInfo: nil)
            defer { ctx.endTransparencyLayer() }

            // 1. 文件夹背板（带左上标签）
            let backPath = CGMutablePath()
            backPath.move(to: CGPoint(x: 1.0, y: 3.9))
            backPath.addQuadCurve(to: CGPoint(x: 2.9, y: 2.0), control: CGPoint(x: 1.0, y: 2.0))
            backPath.addLine(to: CGPoint(x: 5.9, y: 2.0))
            backPath.addCurve(
                to: CGPoint(x: 8.6, y: 3.7),
                control1: CGPoint(x: 7.0, y: 2.0),
                control2: CGPoint(x: 7.5, y: 3.7)
            )
            backPath.addLine(to: CGPoint(x: 15.0, y: 3.7))
            backPath.addQuadCurve(to: CGPoint(x: 17.0, y: 5.7), control: CGPoint(x: 17.0, y: 3.7))
            backPath.addLine(to: CGPoint(x: 17.0, y: 9.4))
            backPath.addLine(to: CGPoint(x: 1.0, y: 9.4))
            backPath.closeSubpath()

            ctx.saveGState()
            ctx.setFillColor(NSColor.black.withAlphaComponent(0.45).cgColor)
            ctx.addPath(backPath)
            ctx.fillPath()
            ctx.restoreGState()

            // 2. 文件夹内微微露出的倾斜文档页（限制在背板轮廓内）
            ctx.saveGState()
            ctx.addPath(backPath)
            ctx.clip()

            ctx.translateBy(x: 5.4, y: 4.55)
            ctx.rotate(by: 0.15)
            let sheetRect = CGRect(x: 0, y: 0, width: 11.2, height: 5.4)
            let sheetPath = CGPath(roundedRect: sheetRect, cornerWidth: 0.6, cornerHeight: 0.6, transform: nil)
            ctx.setFillColor(NSColor.black.withAlphaComponent(0.72).cgColor)
            ctx.addPath(sheetPath)
            ctx.fillPath()
            ctx.restoreGState()

            // 3. 镂空出前盖与背板/文档页之间的细圆弧缝隙
            ctx.saveGState()
            ctx.setBlendMode(.clear)
            let cutoutRect = CGRect(x: 0.4, y: 6.25, width: 17.2, height: 10.4)
            let cutoutPath = CGPath(roundedRect: cutoutRect, cornerWidth: 2.7, cornerHeight: 2.7, transform: nil)
            ctx.addPath(cutoutPath)
            ctx.fillPath()
            ctx.restoreGState()

            // 4. 文件夹前盖（全不透明模板层）
            ctx.saveGState()
            let frontRect = CGRect(x: 1.0, y: 7.0, width: 16.0, height: 9.0)
            let frontPath = CGPath(roundedRect: frontRect, cornerWidth: 2.1, cornerHeight: 2.1, transform: nil)
            ctx.setFillColor(NSColor.black.cgColor)
            ctx.addPath(frontPath)
            ctx.fillPath()
            ctx.restoreGState()

            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = String(localized: "最近文件")
        return image
    }

    // MARK: - Popover

    @objc private func togglePopover(_ sender: Any?) {
        guard let button = statusItem?.button else { return }
        if let popover, popover.isShown {
            closePopover(sender: sender)
            return
        }

        let popover = ensurePopover()
        store.refresh()
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
        installEventMonitors()
    }

    private func closePopover(sender: Any? = nil) {
        removeEventMonitors()
        if let popover, popover.isShown {
            popover.performClose(sender)
        }
    }

    func popoverDidClose(_ notification: Notification) {
        removeEventMonitors()
    }

    private func installEventMonitors() {
        removeEventMonitors()

        globalEventMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown]
        ) { [weak self] _ in
            if Thread.isMainThread {
                MainActor.assumeIsolated {
                    self?.closePopover()
                }
            } else {
                Task { @MainActor [weak self] in
                    self?.closePopover()
                }
            }
        }

        localEventMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown, .keyDown]
        ) { [weak self] event in
            var shouldConsume = false
            MainActor.assumeIsolated {
                guard let self, let popover = self.popover, popover.isShown else {
                    return
                }

                if event.type == .keyDown && event.keyCode == 53 {
                    self.closePopover()
                    shouldConsume = true
                    return
                }

                if event.type == .leftMouseDown || event.type == .rightMouseDown {
                    let eventWindow = event.window
                    let popoverWindow = popover.contentViewController?.view.window
                    let buttonWindow = self.statusItem?.button?.window
                    let isMenuWindow = (eventWindow?.level.rawValue ?? 0) >= NSWindow.Level.popUpMenu.rawValue
                    if eventWindow !== popoverWindow && eventWindow !== buttonWindow && !isMenuWindow {
                        self.closePopover()
                    }
                }
            }
            return shouldConsume ? nil : event
        }
    }

    private func removeEventMonitors() {
        if let globalEventMonitor {
            NSEvent.removeMonitor(globalEventMonitor)
            self.globalEventMonitor = nil
        }
        if let localEventMonitor {
            NSEvent.removeMonitor(localEventMonitor)
            self.localEventMonitor = nil
        }
    }

    private func ensurePopover() -> NSPopover {
        if let popover {
            return popover
        }

        let popover = NSPopover()
        popover.behavior = .applicationDefined
        popover.animates = true
        popover.delegate = self

        let rootView = StatusBarPopoverView(
            store: store,
            settings: settings,
            onOpenFile: { [weak self] url in self?.openFile(url) },
            onRevealInApp: { [weak self] url in self?.openInMainWindow(url) },
            onRevealInFinder: { [weak self] url in self?.revealInFinder(url) },
            onOpenInFinder: { [weak self] url in self?.openFolderInFinder(url) },
            onCopyPath: { [weak self] url in self?.copyPath(url) },
            onOpenFolder: { [weak self] url in self?.openInMainWindow(url) },
            onRemoveFolder: { [weak self] path in self?.settings.removeStatusBarMonitoredPath(path) },
            onAddFolder: { [weak self] in self?.promptAddMonitoredFolder() },
            onOpenMainWindow: { [weak self] in self?.openMainWindow() },
            onOpenSettings: { [weak self] in self?.openStatusBarSettings() }
        )

        let hostingController = NSHostingController(rootView: rootView)
        hostingController.sizingOptions = .intrinsicContentSize
        popover.contentViewController = hostingController
        self.popover = popover
        return popover
    }

    // MARK: - Actions

    private func openFile(_ url: URL) {
        closePopover()
        guard FileManager.default.fileExists(atPath: url.path) else {
            NSSound.beep()
            store.refresh()
            return
        }
        NSWorkspace.shared.open(url, configuration: NSWorkspace.OpenConfiguration()) { [weak self] _, error in
            guard error != nil else { return }
            Task { @MainActor [weak self] in
                NSSound.beep()
                self?.store.refresh()
            }
        }
    }

    private func openInMainWindow(_ url: URL) {
        closePopover()
        AppWindows.shared.openInMainWindow(url)
    }

    private func revealInFinder(_ url: URL) {
        closePopover()
        FinderReveal.reveal(url)
    }

    private func openFolderInFinder(_ url: URL) {
        closePopover()
        let finderURL = URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app", isDirectory: true)
        NSWorkspace.shared.open([url], withApplicationAt: finderURL, configuration: NSWorkspace.OpenConfiguration())
    }

    private func copyPath(_ url: URL) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(url.path, forType: .string)
    }

    private func promptAddMonitoredFolder() {
        closePopover()
        NSApp.activate(ignoringOtherApps: true)

        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.canCreateDirectories = false
        panel.prompt = String(localized: "添加")
        panel.message = String(localized: "选择要添加到状态栏监控与快速访问的文件夹")
        guard panel.runModal() == .OK else { return }

        settings.addStatusBarMonitoredPaths(panel.urls)
    }

    private func openMainWindow() {
        closePopover()
        AppWindows.shared.openMainWindow()
    }

    private func openStatusBarSettings() {
        closePopover()
        AppWindows.shared.openSettings(section: .statusBar)
    }
}
