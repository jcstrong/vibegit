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
    static let workspaceWindowID = "gitwish.workspace"
    static let detachedEditorWindowID = "gitwish.detachedEditor"

    let shortcutManager: ShortcutManager
    let runConfigStore: RunConfigurationStore
    let cliActivityStore: CLIActivityStore
    let repoDefaults: UserDefaults

    private(set) var windows: [AppState] = []
    private(set) var activeWindowID: UUID?
    var tabDropTargetWindowID: UUID?

    private var pendingInitialRepoIDs: [String] = []
    private var pendingDetachedEditorSeeds: [DetachedEditorSeed] = []
    private var openNewWindowAction: (() -> Void)?
    private var openDetachedEditorWindowAction: (() -> Void)?
    private var ipcServer: IPCServer?
    private var isSyncingSharedState = false

    var mainWorkspaceWindows: [AppState] {
        windows.filter { !$0.isDetachedEditorWindow }
    }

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
        cliActivityStore: CLIActivityStore? = nil,
        repoDefaults: UserDefaults = .standard,
        enableIPCServer: Bool? = nil
    ) {
        self.runConfigStore = runConfigStore
        self.shortcutManager = shortcutManager
        self.repoDefaults = repoDefaults

        let isRunningTests = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
            || NSClassFromString("XCTestCase") != nil
        self.cliActivityStore = cliActivityStore ?? CLIActivityStore(
            storageURL: isRunningTests ? nil : CLIActivityStore.defaultStorageURL()
        )
        if enableIPCServer ?? !isRunningTests {
            startIPCServer()
        }
    }

    // MARK: - Window Creation & Routing

    func registerOpenWindowAction(_ action: @escaping () -> Void) {
        openNewWindowAction = action
    }

    func registerOpenDetachedEditorWindowAction(_ action: @escaping () -> Void) {
        openDetachedEditorWindowAction = action
    }

    @discardableResult
    func detachTab(_ tabID: UUID, from source: AppState, at screenPoint: NSPoint? = nil) -> Bool {
        guard let repo = source.activeRepo else { return false }
        if source.isDetachedEditorWindow && source.workspaceTabs.count <= 1 {
            if let screenPoint, let window = source.hostWindow {
                WorkspaceTabDragController.positionWindow(window, near: screenPoint)
            }
            return false
        }
        guard let extracted = source.extractWorkspaceTab(id: tabID) else { return false }
        pendingDetachedEditorSeeds.append(
            DetachedEditorSeed(
                repo: repo,
                tab: extracted,
                excludedVersionPathsByRepoID: source.excludedVersionPathsByRepoID,
                sourceWindowID: source.windowID,
                initialScreenPoint: screenPoint
            )
        )
        openDetachedEditorWindowAction?()
        return true
    }

    func createDetachedEditorWindowState() -> (state: AppState, initialScreenPoint: NSPoint?) {
        let seed = pendingDetachedEditorSeeds.isEmpty ? nil : pendingDetachedEditorSeeds.removeFirst()
        let socketBox = self.ipcSocketPathBox
        let state = AppState(
            runConfigStore: runConfigStore,
            shortcutManager: shortcutManager,
            cliActivityStore: cliActivityStore,
            repoDefaults: repoDefaults,
            autoLoadSavedRepos: false,
            enableIPCServer: false,
            ipcSocketPathProvider: { socketBox.get() },
            isDetachedEditorWindow: true,
            initialDetachedSeed: seed
        )
        if let prefSource = activeAppState ?? windows.first {
            state.syncSharedPreferences(from: prefSource)
        }
        wireWindowCallbacks(for: state)
        windows.append(state)
        activeWindowID = state.windowID
        return (state, seed?.initialScreenPoint)
    }

    @discardableResult
    func transferTab(_ tabID: UUID, from source: AppState, to destination: AppState) -> Bool {
        guard source.windowID != destination.windowID,
              let srcRepoID = source.activeRepoID,
              destination.activeRepoID == srcRepoID,
              let extracted = source.extractWorkspaceTab(id: tabID) else {
            return false
        }
        destination.adoptWorkspaceTab(extracted)
        markWindowActive(destination)
        destination.hostWindow?.makeKeyAndOrderFront(nil)
        if source.isDetachedEditorWindow && source.workspaceTabs.isEmpty {
            source.onCloseWindowRequested?()
        }
        return true
    }

    func canDockToMainWindow(for state: AppState) -> Bool {
        guard state.isDetachedEditorWindow, let repoID = state.activeRepoID else { return false }
        return mainWorkspaceWindows.contains(where: { $0.activeRepoID == repoID })
    }

    @discardableResult
    func dockTabToMainWindow(_ tabID: UUID, from source: AppState) -> Bool {
        guard let repoID = source.activeRepoID,
              let target = mainWorkspaceWindows.first(where: { $0.activeRepoID == repoID }) else {
            return false
        }
        return transferTab(tabID, from: source, to: target)
    }

    func findTabDropTarget(at screenPoint: NSPoint, excluding source: AppState) -> AppState? {
        guard let sourceRepoID = source.activeRepoID else { return nil }
        var candidatesByWindow: [ObjectIdentifier: AppState] = [:]
        for windowState in windows where windowState.windowID != source.windowID && windowState.activeRepoID == sourceRepoID {
            if let hostWindow = windowState.hostWindow {
                candidatesByWindow[ObjectIdentifier(hostWindow)] = windowState
            }
        }
        guard !candidatesByWindow.isEmpty, let orderedWindows = NSApp?.orderedWindows else { return nil }
        for window in orderedWindows where window.isVisible {
            guard let candidate = candidatesByWindow[ObjectIdentifier(window)] else { continue }
            if let tabBarRect = WorkspaceTabDragController.tabBarScreenRect(for: candidate) {
                let hitRect = tabBarRect.insetBy(dx: -8, dy: -18)
                if hitRect.contains(screenPoint) {
                    return candidate
                }
            }
            if window.frame.contains(screenPoint) {
                return nil
            }
        }
        return nil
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

        let seedSourceWindow = activeAppState.flatMap { $0.isDetachedEditorWindow ? nil : $0 } ?? mainWorkspaceWindows.first
        let seedRepos = seedSourceWindow?.repos ?? []
        let otherActiveRepoIDs = Set(mainWorkspaceWindows.compactMap(\.activeRepoID))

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
            cliActivityStore: cliActivityStore,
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
        Set(mainWorkspaceWindows.filter { $0.windowID != windowID }.compactMap(\.activeRepoID))
    }

    @discardableResult
    func focusWindow(showingRepoID repoID: String, excluding windowID: UUID) -> Bool {
        guard let target = mainWorkspaceWindows.first(where: { $0.windowID != windowID && $0.activeRepoID == repoID }) else {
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
        state.onDetachedFileSaved = { [weak self] _, repoID in
            guard let self else { return }
            for sibling in self.mainWorkspaceWindows where sibling.activeRepoID == repoID {
                Task { @MainActor in
                    await sibling.refreshWorkingStatusOnly()
                }
            }
        }
        state.onRepoListDidChange = { [weak self] source in
            self?.broadcastRepoListChange(from: source)
        }
        state.onSharedPreferencesDidChange = { [weak self] source in
            self?.broadcastSharedPreferences(from: source)
        }
        state.onRunConfigurationsDidChange = { [weak self] source, projectKey, updatedWorktreeID in
            self?.broadcastRunConfigurations(from: source, projectKey: projectKey, updatedWorktreeID: updatedWorktreeID)
        }
    }

    private func broadcastRepoListChange(from source: AppState) {
        guard !isSyncingSharedState, !source.isDetachedEditorWindow else { return }
        isSyncingSharedState = true
        defer { isSyncingSharedState = false }

        let snapshot = source.repos
        let siblings = mainWorkspaceWindows.filter { $0.windowID != source.windowID }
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

    private func broadcastRunConfigurations(
        from source: AppState,
        projectKey: String,
        updatedWorktreeID: String?
    ) {
        guard !isSyncingSharedState else { return }
        isSyncingSharedState = true
        defer { isSyncingSharedState = false }

        for sibling in windows where sibling.windowID != source.windowID {
            sibling.reloadRunConfigurations(
                forProjectKey: projectKey,
                updatedWorktreeID: updatedWorktreeID
            )
        }
    }

    // MARK: - Shared IPC Server (Routes to Matching or Focused Window)

    func startIPCServer(at socketURL: URL = IPCProtocol.defaultSocketURL()) {
        stopIPCServer()
        let server = IPCServer(socketURL: socketURL)
        do {
            try server.start { [weak self] request in
                guard let self else {
                    return .failure(id: request.id, error: "GitWish GUI 已关闭")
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
            return .failure(id: request.id, error: "GitWish 当前没有打开的窗口")
        }
        return await target.handleIPCRequest(request)
    }

    private func resolveTargetWindow(for command: IPCCommand) -> AppState? {
        guard !windows.isEmpty else { return nil }
        let mainWindows = mainWorkspaceWindows
        let activeMain = activeAppState.flatMap { $0.isDetachedEditorWindow ? nil : $0 }

        if let rawRepoPath = command.requestedRepoPath?.trimmingCharacters(in: .whitespacesAndNewlines),
           !rawRepoPath.isEmpty {
            let normalized = normalizedPath(rawRepoPath)
            let resolvedRoot = (try? StandaloneGitHelper.resolveRepoRoot(from: normalized)) ?? normalized

            // 1. Prefer the active main window if it already shows this repo
            if let active = activeMain,
               active.matchesActiveLocalRepoPath(normalized) || active.matchesActiveLocalRepoPath(resolvedRoot) {
                return active
            }
            // 2. Otherwise find any main window currently showing this repo
            if let matched = mainWindows.first(where: {
                $0.matchesActiveLocalRepoPath(normalized) || $0.matchesActiveLocalRepoPath(resolvedRoot)
            }) {
                return matched
            }
        }

        return activeMain ?? mainWindows.first ?? activeAppState ?? windows.first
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
