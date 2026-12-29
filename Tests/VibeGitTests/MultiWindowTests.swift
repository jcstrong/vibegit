import Foundation
import Testing
@testable import VibeGit
@testable import VibeGitCore

@Suite("Multi-Window Support Tests", .serialized)
struct MultiWindowTests {
    private func runGit(_ args: [String], in dir: String) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["git"] + args
        process.currentDirectoryURL = URL(fileURLWithPath: dir)
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        process.waitUntilExit()
        if process.terminationStatus != 0 {
            let out = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            throw NSError(
                domain: "git",
                code: Int(process.terminationStatus),
                userInfo: [NSLocalizedDescriptionKey: "git \(args.joined(separator: " ")) failed: \(out)"]
            )
        }
    }

    private func makeTempRepo(prefix: String, initialFile: String, modifiedLine: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try runGit(["init"], in: dir.path)
        try runGit(["config", "user.name", "Test User"], in: dir.path)
        try runGit(["config", "user.email", "test@example.com"], in: dir.path)

        let fileURL = dir.appendingPathComponent(initialFile)
        try "base\n".write(to: fileURL, atomically: true, encoding: .utf8)
        try runGit(["add", "."], in: dir.path)
        try runGit(["commit", "-m", "initial"], in: dir.path)

        try "base\n\(modifiedLine)\n".write(to: fileURL, atomically: true, encoding: .utf8)
        return dir
    }

    private func waitUntil(
        timeoutSeconds: TimeInterval = 5.0,
        condition: @MainActor () -> Bool
    ) async -> Bool {
        let deadline = Date().addingTimeInterval(timeoutSeconds)
        while Date() < deadline {
            if await condition() {
                return true
            }
            try? await Task.sleep(for: .milliseconds(25))
        }
        return await condition()
    }

    @Test("Cmd+N newWindow and Cmd+Shift+W closeWindow shortcuts are registered and searchable")
    @MainActor
    func multiWindowShortcutsRegistered() {
        #expect(ShortcutAction.newWindow.defaultShortcut == KeyShortcut(key: .n, modifiers: [.command]))
        #expect(ShortcutAction.closeWindow.defaultShortcut == KeyShortcut(key: .w, modifiers: [.command, .shift]))

        let suiteName = "vibegit.test.mw.shortcuts.\(UUID().uuidString.prefix(8))"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let manager = ShortcutManager(defaults: defaults, keyPrefix: "test.mw")
        #expect(manager.matchingActions(query: "新建窗口").contains(.newWindow))
        #expect(manager.matchingActions(query: "多窗口").contains(.newWindow))
        #expect(manager.matchingActions(query: "关闭当前窗口").contains(.closeWindow))
    }

    @Test("AppCoordinator isolates per-window project state and auto-selects unused repo on Cmd+N")
    @MainActor
    func coordinatorIsolatesWindowsAndAutoSelectsUnusedRepo() async throws {
        let repoA = try makeTempRepo(prefix: "vg-mw-a", initialFile: "a.txt", modifiedLine: "change-a")
        let repoB = try makeTempRepo(prefix: "vg-mw-b", initialFile: "b.txt", modifiedLine: "change-b")
        defer {
            try? FileManager.default.removeItem(at: repoA)
            try? FileManager.default.removeItem(at: repoB)
        }

        let shortID = String(UUID().uuidString.prefix(8))
        let suiteName = "vibegit.test.mw.iso.\(shortID)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = RunConfigurationStore(fileURL: repoA.appendingPathComponent(".mw-run-configs.json"))
        let coordinator = AppCoordinator(
            runConfigStore: store,
            shortcutManager: ShortcutManager(defaults: defaults, keyPrefix: "mw.iso"),
            repoDefaults: defaults,
            enableIPCServer: false
        )
        defer { coordinator.handleApplicationWillTerminate() }

        let window1 = coordinator.createWindowState(autoLoadSavedRepos: false)
        let repoAID = try #require(await window1.addRepo(at: repoA.path, selectAfterAdd: true, persist: true))
        let repoBID = try #require(await window1.addRepo(at: repoB.path, selectAfterAdd: false, persist: true))
        #expect(window1.activeRepoID == repoAID)

        // Simulate Cmd+N: second window should seed repos and pick unused repoB automatically
        let window2 = coordinator.createWindowState(autoLoadSavedRepos: false)
        let window2Loaded = await waitUntil {
            window2.activeRepoID == repoBID && !window2.workingChanges.isEmpty
        }
        #expect(window2Loaded)
        #expect(window1.activeRepoID == repoAID)
        #expect(window2.activeRepoID == repoBID)
        #expect(window1.workingChanges.map(\.path) == ["a.txt"])
        #expect(window2.workingChanges.map(\.path) == ["b.txt"])

        // Per-window UI & commit draft isolation
        window1.commitMessage = "feat: edit in window 1"
        window2.commitMessage = "fix: edit in window 2"
        window1.activeSidebarTab = .files
        window2.activeSidebarTab = .git
        #expect(window1.commitMessage == "feat: edit in window 1")
        #expect(window2.commitMessage == "fix: edit in window 2")
        #expect(window1.activeSidebarTab == .files)
        #expect(window2.activeSidebarTab == .git)

        // Cross-window open indicator
        #expect(coordinator.otherWindowActiveRepoIDs(excluding: window1.windowID) == [repoBID])
        #expect(coordinator.otherWindowActiveRepoIDs(excluding: window2.windowID) == [repoAID])

        // Explicit "Open in New Window" for repoA
        coordinator.enqueueNextWindowRepoID(repoAID)
        let window3 = coordinator.createWindowState(autoLoadSavedRepos: false)
        let window3Loaded = await waitUntil {
            window3.activeRepoID == repoAID
        }
        #expect(window3Loaded)
        #expect(coordinator.windows.count == 3)
    }

    @Test("AppCoordinator syncs repo additions/removals, preferences, and run configs across windows")
    @MainActor
    func coordinatorSyncsRepoListAndSharedSettings() async throws {
        let repoA = try makeTempRepo(prefix: "vg-sync-a", initialFile: "a.txt", modifiedLine: "a1")
        let repoB = try makeTempRepo(prefix: "vg-sync-b", initialFile: "b.txt", modifiedLine: "b1")
        let repoC = try makeTempRepo(prefix: "vg-sync-c", initialFile: "c.txt", modifiedLine: "c1")
        defer {
            try? FileManager.default.removeItem(at: repoA)
            try? FileManager.default.removeItem(at: repoB)
            try? FileManager.default.removeItem(at: repoC)
        }

        let shortID = String(UUID().uuidString.prefix(8))
        let suiteName = "vibegit.test.mw.sync.\(shortID)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = RunConfigurationStore(fileURL: repoA.appendingPathComponent(".mw-sync-configs.json"))
        let coordinator = AppCoordinator(
            runConfigStore: store,
            shortcutManager: ShortcutManager(defaults: defaults, keyPrefix: "mw.sync"),
            repoDefaults: defaults,
            enableIPCServer: false
        )
        defer { coordinator.handleApplicationWillTerminate() }

        let window1 = coordinator.createWindowState(autoLoadSavedRepos: false)
        let repoAID = try #require(await window1.addRepo(at: repoA.path, selectAfterAdd: true, persist: true))
        let repoBID = try #require(await window1.addRepo(at: repoB.path, selectAfterAdd: false, persist: true))

        let window2 = coordinator.createWindowState(autoLoadSavedRepos: false)
        _ = await waitUntil { window2.activeRepoID == repoBID }
        window2.commitMessage = "keep-my-draft"

        // Add repoC in Window 1 -> Window 2 receives repoC while staying on repoB with its draft intact
        let repoCID = try #require(await window1.addRepo(at: repoC.path, selectAfterAdd: false, persist: true))
        let syncedAdd = await waitUntil { window2.repos.contains(where: { $0.id == repoCID }) }
        #expect(syncedAdd)
        #expect(window2.activeRepoID == repoBID)
        #expect(window2.commitMessage == "keep-my-draft")

        // Remove repoB (Window 2's active repo) in Window 1 -> Window 2 switches safely to remaining repo
        await window1.removeRepo(id: repoBID)
        let syncedRemove = await waitUntil {
            !window2.repos.contains(where: { $0.id == repoBID }) && window2.activeRepoID == repoAID
        }
        #expect(syncedRemove)

        // Shared preference sync (editorFontSize, showPerfMetrics)
        window1.setEditorFontSize(15)
        #expect(window2.editorFontSize == 15)

        // Shared run configuration sync
        let sampleConfig = RunConfiguration(
            name: "Dev Server",
            mode: .service,
            steps: [RunStep(name: "Start", command: "echo hi")]
        )
        window1.saveRunConfigurations([sampleConfig], selectedID: sampleConfig.id, for: repoAID)
        #expect(window2.runConfigurationsByRepo[repoAID]?.map(\.name) == ["Dev Server"])
    }

    @Test("AppCoordinator routes IPC requests by repoPath or focused window and survives closing a secondary window")
    @MainActor
    func coordinatorRoutesIPCAndHandlesWindowClose() async throws {
        let repoA = try makeTempRepo(prefix: "vg-ipc-a", initialFile: "a.txt", modifiedLine: "delta-a")
        let repoB = try makeTempRepo(prefix: "vg-ipc-b", initialFile: "b.txt", modifiedLine: "delta-b")
        defer {
            try? FileManager.default.removeItem(at: repoA)
            try? FileManager.default.removeItem(at: repoB)
        }

        let shortID = String(UUID().uuidString.prefix(8))
        let socketURL = URL(fileURLWithPath: "/tmp/vg-mw-\(shortID).sock")
        let suiteName = "vibegit.test.mw.ipc.\(shortID)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = RunConfigurationStore(fileURL: repoA.appendingPathComponent(".mw-ipc-configs.json"))
        let coordinator = AppCoordinator(
            runConfigStore: store,
            shortcutManager: ShortcutManager(defaults: defaults, keyPrefix: "mw.ipc"),
            repoDefaults: defaults,
            enableIPCServer: false
        )
        coordinator.startIPCServer(at: socketURL)
        defer { coordinator.handleApplicationWillTerminate() }

        let window1 = coordinator.createWindowState(autoLoadSavedRepos: false)
        let repoAID = try #require(await window1.addRepo(at: repoA.path, selectAfterAdd: true, persist: true))
        let repoBID = try #require(await window1.addRepo(at: repoB.path, selectAfterAdd: false, persist: true))

        let window2 = coordinator.createWindowState(autoLoadSavedRepos: false)
        _ = await waitUntil { window2.activeRepoID == repoBID && !window2.workingChanges.isEmpty }

        // Each window exposes the shared IPC socket path in its agent env
        #expect(window1.makeAgentBridgeEnv(for: repoAID)[IPCProtocol.envSocketKey] == socketURL.path)
        #expect(window2.makeAgentBridgeEnv(for: repoBID)[IPCProtocol.envSocketKey] == socketURL.path)

        let client = IPCClient(socketURL: socketURL, timeoutSeconds: 5)

        // 1. Targeted repoPath routes to Window 2 even when Window 1 is active
        coordinator.markWindowActive(window1)
        _ = try await Task.detached {
            try client.send(.setCommitMessage(repoPath: repoBID, message: "feat: routed to window 2"))
        }.value
        #expect(window2.commitMessage == "feat: routed to window 2")
        #expect(window1.commitMessage.isEmpty)

        // 2. Unspecified repoPath routes to currently active window
        if case let .status(status1) = try await Task.detached(operation: {
            try client.send(.status(repoPath: nil))
        }).value {
            #expect(status1.repoPath == repoAID)
        } else {
            Issue.record("Expected status for active window 1")
        }

        coordinator.markWindowActive(window2)
        if case let .status(status2) = try await Task.detached(operation: {
            try client.send(.status(repoPath: nil))
        }).value {
            #expect(status2.repoPath == repoBID)
        } else {
            Issue.record("Expected status for active window 2")
        }

        // 3. Closing Window 2 removes it and keeps shared IPC server alive for Window 1
        coordinator.handleWindowDidClose(window2)
        #expect(coordinator.windows.count == 1)
        #expect(coordinator.activeAppState?.windowID == window1.windowID)

        if case let .status(afterClose) = try await Task.detached(operation: {
            try client.send(.status(repoPath: nil))
        }).value {
            #expect(afterClose.repoPath == repoAID)
        } else {
            Issue.record("Expected IPC server to remain active after closing secondary window")
        }
    }

    @Test("Shortcut actions .newWindow and .closeWindow trigger coordinator and guard unsaved edits")
    @MainActor
    func newWindowAndCloseWindowShortcutExecution() async throws {
        let repoA = try makeTempRepo(prefix: "vg-act-a", initialFile: "a.txt", modifiedLine: "delta")
        defer { try? FileManager.default.removeItem(at: repoA) }

        let shortID = String(UUID().uuidString.prefix(8))
        let suiteName = "vibegit.test.mw.act.\(shortID)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let coordinator = AppCoordinator(
            runConfigStore: RunConfigurationStore(fileURL: repoA.appendingPathComponent(".act-configs.json")),
            shortcutManager: ShortcutManager(defaults: defaults, keyPrefix: "mw.act"),
            repoDefaults: defaults,
            enableIPCServer: false
        )
        defer { coordinator.handleApplicationWillTerminate() }

        var openCount = 0
        coordinator.registerOpenWindowAction {
            openCount += 1
        }

        let window1 = coordinator.createWindowState(autoLoadSavedRepos: false)
        _ = await window1.addRepo(at: repoA.path, selectAfterAdd: true, persist: false)
        var closeCount = 0
        window1.onCloseWindowRequested = {
            closeCount += 1
        }

        #expect(window1.canExecute(.newWindow) == true)
        window1.executeShortcutAction(.newWindow)
        #expect(openCount == 1)

        // Open a diff and create unsaved edits; closeWindow should prompt instead of immediately closing
        let file = try #require(window1.workingChanges.first)
        await window1.openWorkingDiff(for: file)
        window1.updateEditedRightContent("unsaved-edit\n")
        #expect(window1.hasUnsavedDiffEdits == true)

        #expect(window1.canExecute(.closeWindow) == true)
        window1.executeShortcutAction(.closeWindow)
        #expect(closeCount == 0)
        #expect(window1.showUnsavedChangesAlert == true)

        await window1.confirmDiscardAndProceed()
        #expect(closeCount == 1)
    }

    @Test("Detaching a tab creates an isolated detached editor window preserving unsaved edits")
    @MainActor
    func detachTabCreatesIsolatedDetachedWindowPreservingUnsavedEdits() async throws {
        let repoA = try makeTempRepo(prefix: "vg-detach-a", initialFile: "a.txt", modifiedLine: "delta-a")
        defer { try? FileManager.default.removeItem(at: repoA) }

        let shortID = String(UUID().uuidString.prefix(8))
        let suiteName = "vibegit.test.mw.detach.\(shortID)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let coordinator = AppCoordinator(
            runConfigStore: RunConfigurationStore(fileURL: repoA.appendingPathComponent(".detach-configs.json")),
            shortcutManager: ShortcutManager(defaults: defaults, keyPrefix: "mw.detach"),
            repoDefaults: defaults,
            enableIPCServer: false
        )
        defer { coordinator.handleApplicationWillTerminate() }

        var openDetachedCount = 0
        coordinator.registerOpenDetachedEditorWindowAction {
            openDetachedCount += 1
        }

        let window1 = coordinator.createWindowState(autoLoadSavedRepos: false)
        _ = await window1.addRepo(at: repoA.path, selectAfterAdd: true, persist: false)
        let file = try #require(window1.workingChanges.first)
        await window1.openWorkingDiff(for: file)
        window1.updateEditedRightContent("unsaved-detached-edit\n")
        let tabID = try #require(window1.activeWorkspaceTabID)

        let dropPoint = NSPoint(x: 400, y: 500)
        #expect(coordinator.detachTab(tabID, from: window1, at: dropPoint) == true)
        #expect(openDetachedCount == 1)
        #expect(window1.workspaceTabs.isEmpty)
        #expect(window1.hasUnsavedDiffEdits == false)

        let created = coordinator.createDetachedEditorWindowState()
        let detached = created.state
        #expect(created.initialScreenPoint == dropPoint)
        #expect(detached.isDetachedEditorWindow == true)
        #expect(detached.workspaceTabs.count == 1)
        #expect(detached.activeWorkspaceTabID == tabID)
        #expect(detached.hasUnsavedDiffEdits == true)
        #expect(detached.editedRightContent == "unsaved-detached-edit\n")

        // Single-tab detached window cannot be detached again into a duplicate window
        #expect(coordinator.detachTab(tabID, from: detached, at: NSPoint(x: 450, y: 520)) == false)
        #expect(openDetachedCount == 1)

        // Detached editor window does not pollute main workspace active repo indicators
        #expect(coordinator.otherWindowActiveRepoIDs(excluding: window1.windowID).isEmpty)
    }

    @Test("Docking a detached tab back to the main window transfers edits and auto-closes the empty window")
    @MainActor
    func dockAndTransferTabBetweenWindowsAndAutoCloseEmptyDetachedWindow() async throws {
        let repoA = try makeTempRepo(prefix: "vg-dock-a", initialFile: "a.txt", modifiedLine: "delta-a")
        defer { try? FileManager.default.removeItem(at: repoA) }

        let shortID = String(UUID().uuidString.prefix(8))
        let suiteName = "vibegit.test.mw.dock.\(shortID)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let coordinator = AppCoordinator(
            runConfigStore: RunConfigurationStore(fileURL: repoA.appendingPathComponent(".dock-configs.json")),
            shortcutManager: ShortcutManager(defaults: defaults, keyPrefix: "mw.dock"),
            repoDefaults: defaults,
            enableIPCServer: false
        )
        defer { coordinator.handleApplicationWillTerminate() }

        let window1 = coordinator.createWindowState(autoLoadSavedRepos: false)
        _ = await window1.addRepo(at: repoA.path, selectAfterAdd: true, persist: false)
        let file = try #require(window1.workingChanges.first)
        await window1.openWorkingDiff(for: file)
        window1.updateEditedRightContent("roundtrip-edit\n")
        let tabID = try #require(window1.activeWorkspaceTabID)

        #expect(coordinator.detachTab(tabID, from: window1, at: nil) == true)
        let detached = coordinator.createDetachedEditorWindowState().state
        #expect(coordinator.canDockToMainWindow(for: detached) == true)

        var closeCount = 0
        detached.onCloseWindowRequested = {
            closeCount += 1
        }

        #expect(coordinator.dockTabToMainWindow(tabID, from: detached) == true)
        #expect(detached.workspaceTabs.isEmpty)
        #expect(closeCount == 1)
        #expect(window1.workspaceTabs.count == 1)
        #expect(window1.activeWorkspaceTabID == tabID)
        #expect(window1.hasUnsavedDiffEdits == true)
        #expect(window1.editedRightContent == "roundtrip-edit\n")
    }

    @Test("Closing the last tab in a detached editor window requests window close")
    @MainActor
    func closingLastTabInDetachedWindowRequestsWindowClose() async throws {
        let repoA = try makeTempRepo(prefix: "vg-close-det", initialFile: "a.txt", modifiedLine: "delta-a")
        defer { try? FileManager.default.removeItem(at: repoA) }

        let shortID = String(UUID().uuidString.prefix(8))
        let suiteName = "vibegit.test.mw.closedet.\(shortID)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let coordinator = AppCoordinator(
            runConfigStore: RunConfigurationStore(fileURL: repoA.appendingPathComponent(".closedet-configs.json")),
            shortcutManager: ShortcutManager(defaults: defaults, keyPrefix: "mw.closedet"),
            repoDefaults: defaults,
            enableIPCServer: false
        )
        defer { coordinator.handleApplicationWillTerminate() }

        let window1 = coordinator.createWindowState(autoLoadSavedRepos: false)
        _ = await window1.addRepo(at: repoA.path, selectAfterAdd: true, persist: false)
        let file = try #require(window1.workingChanges.first)
        await window1.openWorkingDiff(for: file)
        let tabID = try #require(window1.activeWorkspaceTabID)

        #expect(coordinator.detachTab(tabID, from: window1, at: nil) == true)
        let detached = coordinator.createDetachedEditorWindowState().state
        var closeCount = 0
        detached.onCloseWindowRequested = {
            closeCount += 1
        }

        detached.closeWorkspaceTab(id: tabID)
        #expect(detached.workspaceTabs.isEmpty)
        #expect(closeCount == 1)
    }

    @Test("moveWorkspaceTab reorders tabs within the tab bar")
    @MainActor
    func moveWorkspaceTabReordersTabs() async throws {
        let repoA = try makeTempRepo(prefix: "vg-reorder", initialFile: "a.txt", modifiedLine: "delta-a")
        defer { try? FileManager.default.removeItem(at: repoA) }
        let fileB = repoA.appendingPathComponent("b.txt")
        try "second\n".write(to: fileB, atomically: true, encoding: .utf8)

        let shortID = String(UUID().uuidString.prefix(8))
        let suiteName = "vibegit.test.mw.reorder.\(shortID)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let coordinator = AppCoordinator(
            runConfigStore: RunConfigurationStore(fileURL: repoA.appendingPathComponent(".reorder-configs.json")),
            shortcutManager: ShortcutManager(defaults: defaults, keyPrefix: "mw.reorder"),
            repoDefaults: defaults,
            enableIPCServer: false
        )
        defer { coordinator.handleApplicationWillTerminate() }

        let window1 = coordinator.createWindowState(autoLoadSavedRepos: false)
        _ = await window1.addRepo(at: repoA.path, selectAfterAdd: true, persist: false)
        await window1.openWorkingDiff(for: FileChange(path: "a.txt", status: .modified), openAsSourceTab: true)
        await window1.openWorkingDiff(for: FileChange(path: "b.txt", status: .untracked), openAsSourceTab: true)
        #expect(window1.workspaceTabs.map(\.fileName) == ["a.txt", "b.txt"])

        let bTabID = try #require(window1.workspaceTabs.last?.id)
        window1.moveWorkspaceTab(id: bTabID, toIndex: 0)
        #expect(window1.workspaceTabs.map(\.fileName) == ["b.txt", "a.txt"])
    }
}
