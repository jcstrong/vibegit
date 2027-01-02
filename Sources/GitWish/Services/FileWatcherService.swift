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
    nonisolated(unsafe) private var configStream: FSEventStreamRef?
    private var watchedPath: String?
    private var watchedConfigDir: String?
    private var resolvedWatchedPath: String?
    nonisolated(unsafe) private var debounceTask: Task<Void, Never>?
    nonisolated(unsafe) private var configDebounceTask: Task<Void, Never>?
    nonisolated(unsafe) private var remotePollTask: Task<Void, Never>?
    private var pendingGitMetaChange = false
    private var pendingChangedPaths = Set<String>()
    private var pendingDidOverflowPaths = false
    private var onChange: ((ChangeScope) -> Void)?
    private var onPathsChanged: (([String]) -> Void)?
    private var onPathsBatchChanged: (([String], Bool) -> Void)?
    private var onRunConfigFileChanged: (() -> Void)?
    private let queue = DispatchQueue(label: "dev.wishworks.gitwish.fsevents", qos: .utility)

    func watch(
        path: String,
        extraRunConfigWatchDir: String? = nil,
        onChange: @escaping (ChangeScope) -> Void,
        onPathsChanged: (([String]) -> Void)? = nil,
        onPathsBatchChanged: (([String], Bool) -> Void)? = nil,
        onRunConfigFileChanged: (() -> Void)? = nil
    ) {
        if watchedPath == path && stream != nil && watchedConfigDir == extraRunConfigWatchDir {
            self.onChange = onChange
            self.onPathsChanged = onPathsChanged
            self.onPathsBatchChanged = onPathsBatchChanged
            self.onRunConfigFileChanged = onRunConfigFileChanged
            return
        }
        stop()
        self.watchedPath = path
        self.watchedConfigDir = extraRunConfigWatchDir
        self.resolvedWatchedPath = URL(fileURLWithPath: path)
            .resolvingSymlinksInPath()
            .standardizedFileURL
            .path
        self.onChange = onChange
        self.onPathsChanged = onPathsChanged
        self.onPathsBatchChanged = onPathsBatchChanged
        self.onRunConfigFileChanged = onRunConfigFileChanged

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

        let callback: FSEventStreamCallback = { _, clientCallBackInfo, numEvents, eventPaths, eventFlags, _ in
            guard let info = clientCallBackInfo else { return }
            let watcher = Unmanaged<FileWatcherService>.fromOpaque(info).takeUnretainedValue()
            let cfArray = Unmanaged<CFArray>.fromOpaque(eventPaths).takeUnretainedValue()
            var relevant = false
            var gitMetaChanged = false
            var didOverflow = false
            var runConfigChanged = false
            var changedAbsPaths: [String] = []

            let overflowMask = FSEventStreamEventFlags(
                kFSEventStreamEventFlagMustScanSubDirs |
                kFSEventStreamEventFlagUserDropped |
                kFSEventStreamEventFlagKernelDropped
            )

            for i in 0..<numEvents {
                if (eventFlags[i] & overflowMask) != 0 {
                    didOverflow = true
                    relevant = true
                }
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
                    if pathStr.hasSuffix("/.gitwish/run-configs.json") ||
                        pathStr.hasSuffix("/.gitwish/run-configs.local.json") {
                        runConfigChanged = true
                        continue
                    }
                    // Ignore common build artifacts / caches that churn frequently
                    if pathStr.contains("/.build/") ||
                        pathStr.contains("/node_modules/") ||
                        pathStr.contains("/.DS_Store") ||
                        pathStr.contains("/.gitwish/") {
                        continue
                    }
                    relevant = true
                    if changedAbsPaths.count < 128 {
                        changedAbsPaths.append(pathStr)
                    } else {
                        didOverflow = true
                    }
                }
            }

            if runConfigChanged {
                Task { @MainActor [weak watcher] in
                    watcher?.scheduleRunConfigDebounce()
                }
            }
            guard relevant else { return }
            let isMeta = gitMetaChanged
            let overflowed = didOverflow
            let capturedPaths = changedAbsPaths
            Task { @MainActor [weak watcher] in
                watcher?.scheduleDebounce(
                    gitMetaChanged: isMeta,
                    absolutePaths: capturedPaths,
                    didOverflow: overflowed
                )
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

        // Optional lightweight watcher for a linked worktree's primary repo `.gitwish/` directory.
        if let extraDir = extraRunConfigWatchDir,
           FileManager.default.fileExists(atPath: extraDir) {
            let configPaths = [extraDir] as CFArray
            var configContext = FSEventStreamContext(
                version: 0,
                info: Unmanaged.passUnretained(self).toOpaque(),
                retain: nil,
                release: nil,
                copyDescription: nil
            )
            let configCallback: FSEventStreamCallback = { _, clientCallBackInfo, numEvents, eventPaths, _, _ in
                guard let info = clientCallBackInfo else { return }
                let watcher = Unmanaged<FileWatcherService>.fromOpaque(info).takeUnretainedValue()
                let cfArray = Unmanaged<CFArray>.fromOpaque(eventPaths).takeUnretainedValue()
                var matched = false
                for i in 0..<numEvents {
                    guard let rawPtr = CFArrayGetValueAtIndex(cfArray, i) else { continue }
                    let pathStr = Unmanaged<CFString>.fromOpaque(rawPtr).takeUnretainedValue() as String
                    if pathStr.hasSuffix("/run-configs.json") || pathStr.hasSuffix("/run-configs.local.json") {
                        matched = true
                        break
                    }
                }
                guard matched else { return }
                Task { @MainActor [weak watcher] in
                    watcher?.scheduleRunConfigDebounce()
                }
            }
            if let createdConfigStream = FSEventStreamCreate(
                kCFAllocatorDefault,
                configCallback,
                &configContext,
                configPaths,
                FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
                0.25,
                flags
            ) {
                FSEventStreamSetDispatchQueue(createdConfigStream, queue)
                FSEventStreamStart(createdConfigStream)
                self.configStream = createdConfigStream
            }
        }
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
        configDebounceTask?.cancel()
        configDebounceTask = nil
        remotePollTask?.cancel()
        remotePollTask = nil
        pendingGitMetaChange = false
        pendingChangedPaths.removeAll()
        pendingDidOverflowPaths = false
        watchedPath = nil
        watchedConfigDir = nil
        resolvedWatchedPath = nil
        onChange = nil
        onPathsChanged = nil
        onPathsBatchChanged = nil
        onRunConfigFileChanged = nil

        if let stream {
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
            self.stream = nil
        }
        if let configStream {
            FSEventStreamStop(configStream)
            FSEventStreamInvalidate(configStream)
            FSEventStreamRelease(configStream)
            self.configStream = nil
        }
    }

    private func scheduleRunConfigDebounce() {
        configDebounceTask?.cancel()
        configDebounceTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled, let self else { return }
            self.onRunConfigFileChanged?()
        }
    }

    private func scheduleDebounce(
        gitMetaChanged: Bool,
        absolutePaths: [String] = [],
        didOverflow: Bool = false
    ) {
        if gitMetaChanged {
            pendingGitMetaChange = true
        }
        if didOverflow {
            pendingDidOverflowPaths = true
        }
        if !absolutePaths.isEmpty {
            let prefixes: [String] = [watchedPath, resolvedWatchedPath]
                .compactMap { $0 }
                .map { $0.hasSuffix("/") ? $0 : $0 + "/" }
            for abs in absolutePaths {
                let candidates = [
                    abs,
                    URL(fileURLWithPath: abs).standardizedFileURL.path
                ]
                var matchedRel: String?
                outer: for candidate in candidates {
                    for prefix in prefixes where candidate.hasPrefix(prefix) {
                        let rel = String(candidate.dropFirst(prefix.count))
                        if !rel.isEmpty {
                            matchedRel = rel
                            break outer
                        }
                    }
                }
                if let matchedRel {
                    pendingChangedPaths.insert(matchedRel)
                }
            }
        }
        debounceTask?.cancel()
        debounceTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled, let self else { return }
            let scope: ChangeScope = self.pendingGitMetaChange ? .gitMetadataChanged : .workingTreeOnly
            let paths = Array(self.pendingChangedPaths)
            let overflow = self.pendingDidOverflowPaths
            self.pendingGitMetaChange = false
            self.pendingChangedPaths.removeAll()
            self.pendingDidOverflowPaths = false
            self.onChange?(scope)
            if !paths.isEmpty {
                self.onPathsChanged?(paths)
            }
            if !paths.isEmpty || overflow {
                self.onPathsBatchChanged?(paths, overflow)
            }
        }
    }

    deinit {
        debounceTask?.cancel()
        configDebounceTask?.cancel()
        remotePollTask?.cancel()
        if let stream {
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
        }
        if let configStream {
            FSEventStreamStop(configStream)
            FSEventStreamInvalidate(configStream)
            FSEventStreamRelease(configStream)
        }
    }
}
