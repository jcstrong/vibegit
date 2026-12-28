import Foundation
import Observation
import AppKit
import SwiftUI

/// App-level multi-window coordinator.
/// Owns shared resources (ShortcutManager, RunConfigurationStore, single IPCServer)
/// and coordinates per-window AppState instances so each window can operate on a
/// different repository independently while staying in sync on saved repos and global settings.
@MainActor
@Observable
final class AppCoordinator {
    static let workspaceWindowID = "vibegit.workspace"

    let shortcutManager: ShortcutManager
    let runConfigStore: RunConfigurationStore
    let repoDefaults: UserDefaults

    private(set) var windows: [AppState] = []
    private(set) var activeWindowID: UUID?

    private var pendingInitialRepoIDs: [String] = []
    private var openNewWindowAction: (() -> Void)?
    private var ipcServer: IPCServer?
    private var isSyncingSharedState = false

    private final class LockedSocketPathBox: @unchecked Sendable {
        private let lock = NSLock()
        private var path: String?
        func set(_ newValue: String?) { lock.lock(); path = newValue; lock.unlock() }
        func get() -> String? { lock.lock(); defer { lock.unlock() }; return path }
    }
    private let ipcSocketPathBox = LockedSocketPathBox()

    var activeAppState: AppState? {
        if let activeWindowID,
           let match = windows.first(where: { $0.windowID == activeWindowID }) {
            return match
        }
        return windows.last
    }

    var ipcSocketPath: String? {
        ipcSocketPathBox.get()
    }

    init(
        runConfigStore: RunConfigurationStore = RunConfigurationStore(),
        shortcutManager: ShortcutManager = ShortcutManager(),
        repoDefaults: UserDefaults = .standard,
        enableIPCServer: Bool? = nil
    ) {
        self.runConfigStore = runConfigStore
        self.shortcutManager = shortcutManager
        self.repoDefaults = repoDefaults

        let isRunningTests = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
            || NSClassFromString("XCTestCase") != nil
        if enableIPCServer ?? !isRunningTests {
            startIPCServer()
        }
    }

    // MARK: - Window Creation & Routing

    func registerOpenWindowAction(_ action: @escaping () -> Void) {
        openNewWindowAction = action
    }

    func enqueueNextWindowRepoID(_ repoID: String?) {
        guard let repoID, !repoID.isEmpty else { return }
        pendingInitialRepoIDs.append(repoID)
    }

    func requestNewWindow(initialRepoID: String? = nil) {
        enqueueNextWindowRepoID(initialRepoID)
        openNewWindowAction?()
    }

    func openNewWindow(initialRepoID: String? = nil, using openWindow: OpenWindowAction) {
        enqueueNextWindowRepoID(initialRepoID)
        openWindow(id: Self.workspaceWindowID)
    }

    /// Creates and registers a new isolated AppState for a workspace window.
    /// - When an explicit repo was requested (e.g. "在新窗口中打开"), opens that repo.
    /// - Otherwise, when other windows are already open, prefers the first saved repo
    ///   not currently active in another window so `⌘N` immediately lets the user work
    ///   on another project.
    func createWindowState(
        initialRepoID: String? = nil,
        autoLoadSavedRepos: Bool = true
    ) -> AppState {
        let explicitRepoID: String?
        if let initialRepoID, !initialRepoID.isEmpty {
            explicitRepoID = initialRepoID
        } else if !pendingInitialRepoIDs.isEmpty {
            explicitRepoID = pendingInitialRepoIDs.removeFirst()
        } else {
            explicitRepoID = nil
        }

        let seedSourceWindow = activeAppState ?? windows.first
        let seedRepos = seedSourceWindow?.repos ?? []
        let otherActiveRepoIDs = Set(windows.compactMap(\.activeRepoID))

        let resolvedInitialRepoID: String?
        if let explicitRepoID {
            resolvedInitialRepoID = explicitRepoID
        } else if !seedRepos.isEmpty {
            if let unusedRepo = seedRepos.first(where: { !otherActiveRepoIDs.contains($0.id) }) {
                resolvedInitialRepoID = unusedRepo.id
            } else {
                resolvedInitialRepoID = seedSourceWindow?.activeRepoID ?? seedRepos.first?.id
            }
        } else {
            resolvedInitialRepoID = nil
        }

        let socketBox = self.ipcSocketPathBox
        let state = AppState(
            runConfigStore: runConfigStore,
            shortcutManager: shortcutManager,
            repoDefaults: repoDefaults,
            autoLoadSavedRepos: autoLoadSavedRepos,
            enableIPCServer: false,
            seedRepos: seedRepos.isEmpty ? nil : seedRepos,
            preferredInitialRepoID: resolvedInitialRepoID,
            ipcSocketPathProvider: { socketBox.get() }
        )

        if let seedSourceWindow {
            state.syncSharedPreferences(from: seedSourceWindow)
        }

        wireWindowCallbacks(for: state)
        windows.append(state)
        activeWindowID = state.windowID
        return state
    }

    func markWindowActive(_ state: AppState) {
        guard windows.contains(where: { $0.windowID == state.windowID }) else { return }
        activeWindowID = state.windowID
    }

    func handleWindowDidClose(_ state: AppState) {
        guard let idx = windows.firstIndex(where: { $0.windowID == state.windowID }) else { return }
        windows.remove(at: idx)
        state.cleanupForWindowClose()
        if activeWindowID == state.windowID {
            activeWindowID = windows.last?.windowID
        }
    }

    func handleApplicationWillTerminate() {
        stopIPCServer()
        let remaining = windows
        windows.removeAll()
        activeWindowID = nil
        for state in remaining {
            state.cleanupForWindowClose()
        }
    }

    func otherWindowActiveRepoIDs(excluding windowID: UUID) -> Set<String> {
        Set(windows.filter { $0.windowID != windowID }.compactMap(\.activeRepoID))
    }

    @discardableResult
    func focusWindow(showingRepoID repoID: String, excluding windowID: UUID) -> Bool {
        guard let target = windows.first(where: { $0.windowID != windowID && $0.activeRepoID == repoID }) else {
            return false
        }
        activeWindowID = target.windowID
        target.hostWindow?.makeKeyAndOrderFront(nil)
        (NSApp as NSApplication?)?.activate(ignoringOtherApps: true)
        return true
    }

    // MARK: - Cross-Window Synchronization

    private func wireWindowCallbacks(for state: AppState) {
        state.onNewWindowRequested = { [weak self] in
            self?.requestNewWindow()
        }
        state.onOpenRepoInNewWindowRequested = { [weak self] repoID in
            self?.requestNewWindow(initialRepoID: repoID)
        }
        state.onRepoListDidChange = { [weak self] source in
            self?.broadcastRepoListChange(from: source)
        }
        state.onSharedPreferencesDidChange = { [weak self] source in
            self?.broadcastSharedPreferences(from: source)
        }
        state.onRunConfigurationsDidChange = { [weak self] source, repoPath in
            self?.broadcastRunConfigurations(from: source, repoPath: repoPath)
        }
    }

    private func broadcastRepoListChange(from source: AppState) {
        guard !isSyncingSharedState else { return }
        isSyncingSharedState = true
        defer { isSyncingSharedState = false }

        let snapshot = source.repos
        let siblings = windows.filter { $0.windowID != source.windowID }
        for sibling in siblings {
            Task { @MainActor in
                await sibling.syncRepoList(from: snapshot)
            }
        }
    }

    private func broadcastSharedPreferences(from source: AppState) {
        guard !isSyncingSharedState else { return }
        isSyncingSharedState = true
        defer { isSyncingSharedState = false }

        for sibling in windows where sibling.windowID != source.windowID {
            sibling.syncSharedPreferences(from: source)
        }
    }

    private func broadcastRunConfigurations(from source: AppState, repoPath: String) {
        guard !isSyncingSharedState else { return }
        isSyncingSharedState = true
        defer { isSyncingSharedState = false }

        let configs = source.runConfigurationsByRepo[repoPath] ?? []
        let selectedID = source.selectedRunConfigIDByRepo[repoPath]
        for sibling in windows where sibling.windowID != source.windowID {
            sibling.syncRunConfigurations(configs: configs, selectedID: selectedID, for: repoPath)
        }
    }

    // MARK: - Shared IPC Server (Routes to Matching or Focused Window)

    func startIPCServer(at socketURL: URL = IPCProtocol.defaultSocketURL()) {
        stopIPCServer()
        let server = IPCServer(socketURL: socketURL)
        do {
            try server.start { [weak self] request in
                guard let self else {
                    return .failure(id: request.id, error: "VibeGit GUI 已关闭")
                }
                return await self.handleIPCRequest(request)
            }
            self.ipcServer = server
            self.ipcSocketPathBox.set(socketURL.path)
        } catch {
            self.ipcServer = nil
            self.ipcSocketPathBox.set(nil)
        }
    }

    func stopIPCServer() {
        ipcServer?.stop()
        ipcServer = nil
        ipcSocketPathBox.set(nil)
    }

    func handleIPCRequest(_ request: IPCRequest) async -> IPCResponse {
        if case .ping = request.command {
            return .success(id: request.id, payload: .message(IPCMessageResult(message: "pong")))
        }
        guard let target = resolveTargetWindow(for: request.command) else {
            return .failure(id: request.id, error: "VibeGit 当前没有打开的窗口")
        }
        return await target.handleIPCRequest(request)
    }

    private func resolveTargetWindow(for command: IPCCommand) -> AppState? {
        guard !windows.isEmpty else { return nil }

        if let rawRepoPath = command.requestedRepoPath?.trimmingCharacters(in: .whitespacesAndNewlines),
           !rawRepoPath.isEmpty {
            let normalized = normalizedPath(rawRepoPath)
            let resolvedRoot = (try? StandaloneGitHelper.resolveRepoRoot(from: normalized)) ?? normalized

            // 1. Prefer the active window if it already shows this repo
            if let active = activeAppState,
               active.matchesActiveLocalRepoPath(normalized) || active.matchesActiveLocalRepoPath(resolvedRoot) {
                return active
            }
            // 2. Otherwise find any open window currently showing this repo
            if let matched = windows.first(where: {
                $0.matchesActiveLocalRepoPath(normalized) || $0.matchesActiveLocalRepoPath(resolvedRoot)
            }) {
                return matched
            }
        }

        return activeAppState ?? windows.first
    }

    private func normalizedPath(_ path: String) -> String {
        URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
    }
}

private extension IPCCommand {
    var requestedRepoPath: String? {
        switch self {
        case .ping:
            return nil
        case let .status(repoPath),
             let .commitContext(repoPath, _, _),
             let .setCommitMessage(repoPath, _),
             let .conflictsList(repoPath),
             let .conflictsShow(repoPath, _),
             let .conflictsMarkResolved(repoPath, _),
             let .errorLast(repoPath),
             let .setErrorExplanation(repoPath, _),
             let .runConfigList(repoPath),
             let .runConfigPropose(repoPath, _),
             let .runConfigAdd(repoPath, _, _):
            return repoPath
        }
    }
}
