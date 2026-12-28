import Foundation
import CoreServices
import AppKit

/// Lightweight macOS FSEvents watcher for a Git repository working tree.
/// Filters out noisy `.git/objects` / `.git/logs` churn and debounces events (400ms)
/// before invoking the callback on the main actor.
@MainActor
final class FileWatcherService {
    enum ChangeScope: Sendable {
        case workingTreeOnly
        case gitMetadataChanged
    }

    nonisolated(unsafe) private var stream: FSEventStreamRef?
    private var watchedPath: String?
    nonisolated(unsafe) private var debounceTask: Task<Void, Never>?
    nonisolated(unsafe) private var remotePollTask: Task<Void, Never>?
    private var pendingGitMetaChange = false
    private var onChange: ((ChangeScope) -> Void)?
    private let queue = DispatchQueue(label: "com.vibegit.fsevents", qos: .utility)

    func watch(path: String, onChange: @escaping (ChangeScope) -> Void) {
        if watchedPath == path && stream != nil {
            self.onChange = onChange
            return
        }
        stop()
        self.watchedPath = path
        self.onChange = onChange

        let pathsToWatch = [path] as CFArray
        var context = FSEventStreamContext(
            version: 0,
            info: Unmanaged.passUnretained(self).toOpaque(),
            retain: nil,
            release: nil,
            copyDescription: nil
        )

        let flags = FSEventStreamCreateFlags(
            kFSEventStreamCreateFlagUseCFTypes |
            kFSEventStreamCreateFlagFileEvents |
            kFSEventStreamCreateFlagNoDefer
        )

        let callback: FSEventStreamCallback = { _, clientCallBackInfo, numEvents, eventPaths, _, _ in
            guard let info = clientCallBackInfo else { return }
            let watcher = Unmanaged<FileWatcherService>.fromOpaque(info).takeUnretainedValue()
            let cfArray = Unmanaged<CFArray>.fromOpaque(eventPaths).takeUnretainedValue()
            var relevant = false
            var gitMetaChanged = false

            for i in 0..<numEvents {
                guard let rawPtr = CFArrayGetValueAtIndex(cfArray, i) else { continue }
                let pathStr = Unmanaged<CFString>.fromOpaque(rawPtr).takeUnretainedValue() as String

                if let gitRange = pathStr.range(of: "/.git/") {
                    let sub = String(pathStr[gitRange.upperBound...])
                    // Ignore high-frequency internal git noise
                    if sub.hasPrefix("objects/") ||
                        sub.hasPrefix("logs/") ||
                        sub.hasSuffix(".lock") ||
                        sub == "COMMIT_EDITMSG" ||
                        sub == "FETCH_HEAD" {
                        continue
                    }
                    if sub == "HEAD" || sub == "index" || sub.hasPrefix("refs/") || sub == "packed-refs" {
                        relevant = true
                        gitMetaChanged = true
                    }
                } else if pathStr.hasSuffix("/.git") {
                    continue
                } else {
                    // Ignore common build artifacts / caches that churn frequently
                    if pathStr.contains("/.build/") ||
                        pathStr.contains("/node_modules/") ||
                        pathStr.contains("/.DS_Store") {
                        continue
                    }
                    relevant = true
                }
            }

            guard relevant else { return }
            let isMeta = gitMetaChanged
            Task { @MainActor [weak watcher] in
                watcher?.scheduleDebounce(gitMetaChanged: isMeta)
            }
        }

        guard let createdStream = FSEventStreamCreate(
            kCFAllocatorDefault,
            callback,
            &context,
            pathsToWatch,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
            0.25,
            flags
        ) else {
            return
        }

        FSEventStreamSetDispatchQueue(createdStream, queue)
        FSEventStreamStart(createdStream)
        self.stream = createdStream
    }

    /// Lightweight foreground-only polling for SSH remote repositories where FSEvents is unavailable.
    func watchRemotePolling(
        key: String,
        intervalSeconds: TimeInterval = 5.0,
        onChange: @escaping (ChangeScope) -> Void
    ) {
        if watchedPath == key && remotePollTask != nil {
            self.onChange = onChange
            return
        }
        stop()
        self.watchedPath = key
        self.onChange = onChange

        let nanos = UInt64(max(2.0, intervalSeconds) * 1_000_000_000)
        remotePollTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: nanos)
                guard !Task.isCancelled, let self else { break }
                // Only poll while app is active in foreground to avoid idle network/battery churn
                if NSApp?.isActive == true {
                    self.onChange?(.gitMetadataChanged)
                }
            }
        }
    }

    func stop() {
        debounceTask?.cancel()
        debounceTask = nil
        remotePollTask?.cancel()
        remotePollTask = nil
        pendingGitMetaChange = false
        watchedPath = nil
        onChange = nil

        if let stream {
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
            self.stream = nil
        }
    }

    private func scheduleDebounce(gitMetaChanged: Bool) {
        if gitMetaChanged {
            pendingGitMetaChange = true
        }
        debounceTask?.cancel()
        debounceTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled, let self else { return }
            let scope: ChangeScope = self.pendingGitMetaChange ? .gitMetadataChanged : .workingTreeOnly
            self.pendingGitMetaChange = false
            self.onChange?(scope)
        }
    }

    deinit {
        debounceTask?.cancel()
        remotePollTask?.cancel()
        if let stream {
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
        }
    }
}
