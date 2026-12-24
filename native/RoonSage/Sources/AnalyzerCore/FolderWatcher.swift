import Foundation

#if os(macOS)
import CoreServices

/// Watches a music directory for added, modified, or moved audio files using
/// macOS FSEvents so new albums are picked up within seconds instead of waiting
/// for the daily walk or an app restart.
public final class FolderWatcher: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.roonsage.analyzer.fsevents", qos: .utility)
    private let debounceSeconds: TimeInterval
    private let onChange: @Sendable () -> Void
    private var stream: FSEventStreamRef?
    private var pendingWork: DispatchWorkItem?
    private var watchedPath: String?

    public init(debounceSeconds: TimeInterval = 10, onChange: @escaping @Sendable () -> Void) {
        self.debounceSeconds = max(1, debounceSeconds)
        self.onChange = onChange
    }

    deinit {
        stop()
    }

    public var isRunning: Bool {
        queue.sync { stream != nil }
    }

    public func start(path: String) {
        queue.sync {
            stopLocked()
            guard !path.isEmpty, !MusicVolume.isMissing(for: path),
                  FileManager.default.fileExists(atPath: path) else { return }

            watchedPath = path
            var context = FSEventStreamContext(
                version: 0,
                info: Unmanaged.passUnretained(self).toOpaque(),
                retain: nil,
                release: nil,
                copyDescription: nil
            )
            let callback: FSEventStreamCallback = { _, info, numEvents, eventPaths, eventFlags, _ in
                guard let info else { return }
                let watcher = Unmanaged<FolderWatcher>.fromOpaque(info).takeUnretainedValue()
                let paths = unsafeBitCast(eventPaths, to: NSArray.self)
                watcher.handleEvents(paths: paths, flags: eventFlags, count: numEvents)
            }
            let flags = FSEventStreamCreateFlags(
                kFSEventStreamCreateFlagFileEvents |
                kFSEventStreamCreateFlagUseCFTypes |
                kFSEventStreamCreateFlagNoDefer
            )
            guard let ref = FSEventStreamCreate(
                kCFAllocatorDefault,
                callback,
                &context,
                [path] as CFArray,
                FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
                1.0,
                flags
            ) else { return }

            FSEventStreamSetDispatchQueue(ref, queue)
            if FSEventStreamStart(ref) {
                stream = ref
            } else {
                FSEventStreamInvalidate(ref)
                FSEventStreamRelease(ref)
            }
        }
    }

    public func stop() {
        queue.sync {
            stopLocked()
        }
    }

    private func stopLocked() {
        pendingWork?.cancel()
        pendingWork = nil
        if let ref = stream {
            FSEventStreamStop(ref)
            FSEventStreamInvalidate(ref)
            FSEventStreamRelease(ref)
            stream = nil
        }
        watchedPath = nil
    }

    private func handleEvents(paths: NSArray, flags: UnsafePointer<FSEventStreamEventFlags>, count: Int) {
        if let watchedPath, MusicVolume.isMissing(for: watchedPath) { return }
        var relevant = false
        for i in 0..<count {
            guard let raw = paths[i] as? String else { continue }
            let url = URL(fileURLWithPath: raw)
            if url.pathComponents.contains(where: { $0.hasPrefix(".") && $0 != "." && $0 != ".." }) { continue }
            let flag = flags[i]
            let isDir = (flag & FSEventStreamEventFlags(kFSEventStreamEventFlagItemIsDir)) != 0
            let isAudio = LibraryWalker.audioExtensions.contains(url.pathExtension.lowercased())
            if isDir || isAudio {
                relevant = true
                break
            }
        }
        guard relevant else { return }

        pendingWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            if let watchedPath = self.watchedPath, MusicVolume.isMissing(for: watchedPath) { return }
            self.onChange()
        }
        pendingWork = work
        queue.asyncAfter(deadline: .now() + debounceSeconds, execute: work)
    }
}
#else
public final class FolderWatcher: @unchecked Sendable {
    public init(debounceSeconds: TimeInterval = 10, onChange: @escaping @Sendable () -> Void) {}
    public var isRunning: Bool { false }
    public func start(path: String) {}
    public func stop() {}
}
#endif
