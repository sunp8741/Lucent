import Foundation
import Observation

@MainActor
@Observable
final class StatusBarRecentFilesStore {
    static let shared = StatusBarRecentFilesStore()

    private(set) var items: [StatusBarRecentFile] = []
    private(set) var isScanning = false
    private(set) var lastUpdated = Date()

    @ObservationIgnored private let settings: AppSettings
    @ObservationIgnored private let watcher: DirectoryWatcher
    @ObservationIgnored nonisolated(unsafe) private var watcherToken: UUID?
    @ObservationIgnored nonisolated(unsafe) private var settingsObserver: NSObjectProtocol?
    @ObservationIgnored nonisolated(unsafe) private var debounceTask: Task<Void, Never>?
    @ObservationIgnored private var scanGeneration = 0
    @ObservationIgnored private var hasCompletedInitialScan = false
    @ObservationIgnored private var isRunning = false
    @ObservationIgnored private var lastWatchedPaths: Set<String> = []
    @ObservationIgnored private let debounceNanoseconds: UInt64 = 150_000_000

    init(
        settings: AppSettings? = nil,
        watcher: DirectoryWatcher = .shared
    ) {
        self.settings = settings ?? .shared
        self.watcher = watcher
    }

    deinit {
        debounceTask?.cancel()
        if let settingsObserver {
            NotificationCenter.default.removeObserver(settingsObserver)
        }
        if let token = watcherToken {
            if Thread.isMainThread {
                MainActor.assumeIsolated {
                    DirectoryWatcher.shared.unregister(token)
                }
            } else {
                DispatchQueue.main.async {
                    DirectoryWatcher.shared.unregister(token)
                }
            }
        }
    }

    func start() {
        guard !isRunning else {
            syncMonitoringState(forceRefresh: false)
            return
        }
        isRunning = true

        settingsObserver = NotificationCenter.default.addObserver(
            forName: AppSettings.statusBarSettingsDidChangeNotification,
            object: settings,
            queue: nil
        ) { [weak self] _ in
            if Thread.isMainThread {
                MainActor.assumeIsolated {
                    self?.handleSettingsChanged()
                }
            } else {
                Task { @MainActor [weak self] in
                    self?.handleSettingsChanged()
                }
            }
        }

        syncMonitoringState(forceRefresh: true)
    }

    func stop() {
        isRunning = false
        if let settingsObserver {
            NotificationCenter.default.removeObserver(settingsObserver)
            self.settingsObserver = nil
        }
        pauseWatching()
    }

    func refresh() {
        debounceTask?.cancel()
        debounceTask = nil
        lastUpdated = Date()
        let folders = settings.statusBarMonitoredPaths

        guard !folders.isEmpty else {
            scanGeneration &+= 1
            let urlsToInvalidate = StatusBarRecentFilesLogic.thumbnailURLsToInvalidate(
                previous: items,
                current: [],
                includeNewImages: false
            )
            if !urlsToInvalidate.isEmpty {
                ThumbnailProvider.invalidate(urls: urlsToInvalidate)
            }
            hasCompletedInitialScan = true
            isScanning = false
            items = []
            return
        }

        scanGeneration &+= 1
        let generation = scanGeneration
        isScanning = true

        Task { [weak self] in
            let scanned = await Task.detached(priority: .userInitiated) {
                StatusBarRecentFilesLogic.scanRecentFiles(
                    in: folders,
                    maxCount: StatusBarRecentFilesLogic.defaultMaxCount
                )
            }.value

            guard let self, generation == self.scanGeneration else { return }

            let urlsToInvalidate = StatusBarRecentFilesLogic.thumbnailURLsToInvalidate(
                previous: self.items,
                current: scanned,
                includeNewImages: self.hasCompletedInitialScan
            )
            if !urlsToInvalidate.isEmpty {
                ThumbnailProvider.invalidate(urls: urlsToInvalidate)
            }

            self.hasCompletedInitialScan = true
            self.items = scanned
            self.lastUpdated = Date()
            self.isScanning = false
        }
    }

    // MARK: - Internal Monitoring

    private func handleSettingsChanged() {
        guard isRunning else { return }
        syncMonitoringState(forceRefresh: false)
    }

    private func syncMonitoringState(forceRefresh: Bool) {
        guard settings.showStatusBarIcon else {
            pauseWatching()
            return
        }

        let wasWatching = watcherToken != nil
        if watcherToken == nil {
            watcherToken = watcher.register { [weak self] _ in
                self?.scheduleDebouncedRefresh()
            }
        }

        let targetPaths = Set(settings.statusBarMonitoredPaths)
        let pathsChanged = !wasWatching || targetPaths != lastWatchedPaths
        lastWatchedPaths = targetPaths

        if let watcherToken {
            watcher.update(targetPaths, for: watcherToken)
        }

        if forceRefresh || pathsChanged {
            refresh()
        }
    }

    private func pauseWatching() {
        debounceTask?.cancel()
        debounceTask = nil
        if let watcherToken {
            watcher.unregister(watcherToken)
            self.watcherToken = nil
        }
        lastWatchedPaths = []
        scanGeneration &+= 1
        isScanning = false
    }

    private func scheduleDebouncedRefresh() {
        debounceTask?.cancel()
        let delay = debounceNanoseconds
        debounceTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: delay)
            guard !Task.isCancelled, let self else { return }
            self.refresh()
        }
    }
}
