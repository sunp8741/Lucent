import AppKit
import Foundation

/// 负责系统「共享…」选择器与「隔空投送」服务的生命周期及错误转发。
@MainActor
final class FileSharingService: NSObject, NSSharingServicePickerDelegate, NSSharingServiceDelegate {

    nonisolated static let defaultMaxActiveServices = 4
    nonisolated static let defaultServiceRetentionTimeout: TimeInterval = 120

    private struct RetainedService {
        let service: NSSharingService
        let expirationTask: Task<Void, Never>?
    }

    private struct UncheckedSendable<T>: @unchecked Sendable {
        let value: T
    }

    var presentError: (String) -> Void = { _ in }

    private let maxActiveServices: Int
    private let serviceRetentionTimeout: TimeInterval
    private var activePicker: NSSharingServicePicker?
    private var pickerPresentationToken: UInt64 = 0
    private weak var activeSourceWindow: NSWindow?
    private var activeServices: [RetainedService] = []

    /// 当前仍被保活的共享服务数量（用于单测验证有界清理与回调释放）。
    var activeServiceCount: Int { activeServices.count }

    init(
        maxActiveServices: Int = defaultMaxActiveServices,
        serviceRetentionTimeout: TimeInterval = defaultServiceRetentionTimeout
    ) {
        self.maxActiveServices = max(1, maxActiveServices)
        self.serviceRetentionTimeout = max(0, serviceRetentionTimeout)
        super.init()
    }

    // MARK: - Pure helpers

    /// 仅保留本地文件 URL 且目标存在，并按 standardizedFileURL.path 去重保持原序。
    static func shareableFileURLs(
        from urls: [URL],
        fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }
    ) -> [URL] {
        var seen = Set<String>()
        var result: [URL] = []
        for url in urls where url.isFileURL && fileExists(url.path) {
            let key = url.standardizedFileURL.path
            guard seen.insert(key).inserted else { continue }
            result.append(url)
        }
        return result
    }

    /// 将局部坐标钳制在视图 bounds 内，生成 1×1 的锚点矩形。
    static func clampedAnchorRect(for localPoint: NSPoint, in bounds: NSRect) -> NSRect {
        let maxX = max(bounds.minX, bounds.maxX - 1)
        let maxY = max(bounds.minY, bounds.maxY - 1)
        let clampedX = min(max(localPoint.x, bounds.minX), maxX)
        let clampedY = min(max(localPoint.y, bounds.minY), maxY)
        return NSRect(x: clampedX, y: clampedY, width: 1, height: 1)
    }

    /// 仅探测首个本地文件 URL，避免大选区右键菜单渲染时在主线程触发批量磁盘 stat。
    static func canAirDrop(_ urls: [URL]) -> Bool {
        guard let firstFileURL = urls.first(where: \.isFileURL) else { return false }
        return NSSharingService(named: .sendViaAirDrop)?.canPerform(withItems: [firstFileURL]) ?? false
    }

    // MARK: - Actions

    func showSharePicker(
        for urls: [URL],
        preferredWindow: NSWindow? = nil,
        screenLocation: NSPoint = NSEvent.mouseLocation
    ) {
        let validURLs = Self.shareableFileURLs(from: urls)
        guard !validURLs.isEmpty else {
            presentError(String(localized: "所选项目不存在或无法共享。"))
            return
        }

        let capturedLocation = screenLocation
        guard let window = resolveAnchorWindow(preferredWindow: preferredWindow, at: capturedLocation) else {
            presentError(String(localized: "无法找到用于显示共享菜单的窗口。"))
            return
        }

        pickerPresentationToken &+= 1
        let token = pickerPresentationToken

        // 在下一轮 runloop（右键菜单完全收起后）再弹出系统共享选择器。
        DispatchQueue.main.async { [weak self, weak window] in
            guard let self,
                  token == self.pickerPresentationToken,
                  let window,
                  window.isVisible,
                  let contentView = window.contentView
            else {
                return
            }

            self.dismissActivePicker()

            let picker = NSSharingServicePicker(items: validURLs)
            picker.delegate = self
            self.activePicker = picker
            self.activeSourceWindow = window

            let windowPoint = window.convertPoint(fromScreen: capturedLocation)
            let localPoint = contentView.convert(windowPoint, from: nil)
            let anchorRect = Self.clampedAnchorRect(for: localPoint, in: contentView.bounds)
            picker.show(relativeTo: anchorRect, of: contentView, preferredEdge: .minY)
        }
    }

    func sendViaAirDrop(_ urls: [URL], preferredWindow: NSWindow? = nil) {
        let validURLs = Self.shareableFileURLs(from: urls)
        guard !validURLs.isEmpty else {
            presentError(String(localized: "所选项目不存在或无法通过隔空投送发送。"))
            return
        }

        guard let service = NSSharingService(named: .sendViaAirDrop),
              service.canPerform(withItems: validURLs)
        else {
            presentError(String(localized: "当前无法使用隔空投送发送所选项目。"))
            return
        }

        service.delegate = self
        activeSourceWindow = resolveAnchorWindow(preferredWindow: preferredWindow, at: NSEvent.mouseLocation)
        retainService(service)
        service.perform(withItems: validURLs)
    }

    // MARK: - Window & lifetime helpers

    private func isValidAnchorWindow(_ window: NSWindow) -> Bool {
        guard window.isVisible,
              window.contentView != nil,
              window.level == .normal,
              !window.isMiniaturized
        else {
            return false
        }
        let className = window.className
        if className.contains("Menu") || className.contains("ToolTip") || className.contains("StatusBar") {
            return false
        }
        return true
    }

    private func resolveAnchorWindow(preferredWindow: NSWindow?, at screenLocation: NSPoint) -> NSWindow? {
        if let preferredWindow, isValidAnchorWindow(preferredWindow) {
            return preferredWindow
        }

        if let keyWindow = NSApp.keyWindow, isValidAnchorWindow(keyWindow) {
            return keyWindow
        }

        let ordered = NSApp.orderedWindows.isEmpty ? NSApp.windows : NSApp.orderedWindows
        if let matched = ordered.first(where: { isValidAnchorWindow($0) && $0.frame.contains(screenLocation) }) {
            return matched
        }

        if let mainWindow = NSApp.mainWindow, isValidAnchorWindow(mainWindow) {
            return mainWindow
        }

        return ordered.first(where: isValidAnchorWindow)
            ?? NSApp.windows.first(where: isValidAnchorWindow)
    }

    private func dismissActivePicker() {
        guard let previous = activePicker else { return }
        activePicker = nil
        previous.delegate = nil
        previous.close()
    }

    private func retainService(_ service: NSSharingService) {
        guard !activeServices.contains(where: { $0.service === service }) else { return }

        while activeServices.count >= maxActiveServices {
            let evicted = activeServices.removeFirst()
            evicted.expirationTask?.cancel()
        }

        let timeout = serviceRetentionTimeout
        let expirationTask: Task<Void, Never>? = timeout > 0
            ? Task { [weak self, weak service] in
                try? await Task.sleep(for: .seconds(timeout))
                guard !Task.isCancelled, let self, let service else { return }
                self.releaseService(service)
            }
            : nil

        activeServices.append(RetainedService(service: service, expirationTask: expirationTask))
    }

    private func releaseService(_ service: NSSharingService) {
        guard let index = activeServices.firstIndex(where: { $0.service === service }) else { return }
        let removed = activeServices.remove(at: index)
        removed.expirationTask?.cancel()
    }

    private nonisolated static func performOnMainActor(_ work: @escaping @MainActor @Sendable () -> Void) {
        if Thread.isMainThread {
            MainActor.assumeIsolated(work)
        } else {
            DispatchQueue.main.async {
                MainActor.assumeIsolated(work)
            }
        }
    }

    // MARK: - NSSharingServicePickerDelegate

    nonisolated func sharingServicePicker(
        _ sharingServicePicker: NSSharingServicePicker,
        delegateFor sharingService: NSSharingService
    ) -> (any NSSharingServiceDelegate)? {
        self
    }

    nonisolated func sharingServicePicker(
        _ sharingServicePicker: NSSharingServicePicker,
        didChoose service: NSSharingService?
    ) {
        let pickerBox = UncheckedSendable(value: sharingServicePicker)
        let serviceBox = UncheckedSendable(value: service)
        Self.performOnMainActor { [weak self] in
            guard let self else { return }
            if self.activePicker === pickerBox.value {
                self.activePicker = nil
            }
            if let chosen = serviceBox.value {
                self.retainService(chosen)
            }
        }
    }

    // MARK: - NSSharingServiceDelegate

    nonisolated func sharingService(
        _ sharingService: NSSharingService,
        sourceWindowForShareItems items: [Any],
        sharingContentScope: UnsafeMutablePointer<NSSharingService.SharingContentScope>
    ) -> NSWindow? {
        guard Thread.isMainThread else { return nil }
        return MainActor.assumeIsolated {
            activeSourceWindow ?? NSApp.keyWindow ?? NSApp.mainWindow
        }
    }

    nonisolated func sharingService(_ sharingService: NSSharingService, didShareItems items: [Any]) {
        let serviceBox = UncheckedSendable(value: sharingService)
        Self.performOnMainActor { [weak self] in
            self?.releaseService(serviceBox.value)
        }
    }

    nonisolated func sharingService(_ sharingService: NSSharingService, didFailToShareItems items: [Any], error: any Error) {
        let serviceBox = UncheckedSendable(value: sharingService)
        let errorBox = UncheckedSendable(value: error)
        Self.performOnMainActor { [weak self] in
            guard let self else { return }
            self.releaseService(serviceBox.value)
            let nsError = errorBox.value as NSError
            if nsError.domain == NSCocoaErrorDomain && nsError.code == NSUserCancelledError {
                return
            }
            self.presentError(String(localized: "共享失败：\(errorBox.value.localizedDescription)"))
        }
    }
}
