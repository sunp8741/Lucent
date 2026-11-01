import Foundation

/// 基于 FSEvents 的目录监听。
///
/// 使用方注册自己关心的目录；这些目录（含子目录）发生任何变化时，
/// 回调「内容发生变化的目录」集合。文件被创建、删除、改名、写入都会触发。
/// 所有状态只在主线程访问，FSEvents 回调也投递到主队列。
final class DirectoryWatcher {

    static let shared = DirectoryWatcher()

    typealias Handler = @MainActor (Set<String>) -> Void

    private struct Registration {
        var paths: Set<String>
        let handler: Handler
    }

    /// FSEvents 的合并延迟：把短时间内的连续变化合并成一次回调。
    private let latency: CFTimeInterval = 0.3
    /// 重建事件流的防抖时间，避免连续导航时反复重建。
    private let rebuildDelay: TimeInterval = 0.1

    private var registrations: [UUID: Registration] = [:]
    private var stream: FSEventStreamRef?
    private var rebuildWorkItem: DispatchWorkItem?

    private init() {}

    // MARK: - Registration

    @discardableResult
    func register(_ handler: @escaping Handler) -> UUID {
        let id = UUID()
        registrations[id] = Registration(paths: [], handler: handler)
        return id
    }

    func unregister(_ id: UUID) {
        guard registrations.removeValue(forKey: id) != nil else { return }
        scheduleRebuild()
    }

    /// 更新某个使用方关心的目录集合，路径会先解析符号链接再参与匹配。
    func update(_ paths: Set<String>, for id: UUID) {
        guard var registration = registrations[id] else { return }
        let normalized = Set(paths.map(Self.normalized))
        guard registration.paths != normalized else { return }
        registration.paths = normalized
        registrations[id] = registration
        scheduleRebuild()
    }

    // MARK: - Stream

    private func scheduleRebuild() {
        rebuildWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in self?.rebuildStream() }
        rebuildWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + rebuildDelay, execute: item)
    }

    private var watchedPaths: [String] {
        registrations.values
            .reduce(into: Set<String>()) { $0.formUnion($1.paths) }
            .sorted()
    }

    private func rebuildStream() {
        stopStream()

        let paths = watchedPaths
        guard !paths.isEmpty else { return }

        var context = FSEventStreamContext(
            version: 0,
            info: Unmanaged.passUnretained(self).toOpaque(),
            retain: nil,
            release: nil,
            copyDescription: nil
        )

        let callback: FSEventStreamCallback = { _, info, count, eventPaths, _, _ in
            guard let info, count > 0 else { return }
            let watcher = Unmanaged<DirectoryWatcher>.fromOpaque(info).takeUnretainedValue()
            let rawPaths = unsafeBitCast(eventPaths, to: UnsafePointer<UnsafePointer<CChar>>.self)

            var changed = Set<String>()
            for index in 0..<count {
                let path = String(cString: rawPaths[index])
                let url = URL(fileURLWithPath: path)
                // 事件路径可能是目录里的条目，也可能就是目录本身（新建/删除目录时）。
                changed.insert(DirectoryWatcher.normalized(path))
                changed.insert(DirectoryWatcher.normalized(url.deletingLastPathComponent().path))
            }
            watcher.deliver(changed)
        }

        let flags = UInt32(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagNoDefer)
        guard let stream = FSEventStreamCreate(
            kCFAllocatorDefault,
            callback,
            &context,
            paths as CFArray,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
            latency,
            flags
        ) else { return }

        FSEventStreamSetDispatchQueue(stream, .main)
        guard FSEventStreamStart(stream) else {
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
            return
        }
        self.stream = stream
    }

    private func stopStream() {
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
        self.stream = nil
    }

    private func deliver(_ changedDirectories: Set<String>) {
        MainActor.assumeIsolated {
            for registration in registrations.values {
                let relevant = changedDirectories.intersection(registration.paths)
                guard !relevant.isEmpty else { continue }
                registration.handler(relevant)
            }
        }
    }

    // MARK: - Helpers

    private static func normalized(_ path: String) -> String {
        URL(fileURLWithPath: path).resolvingSymlinksInPath().path
    }
}
