import Foundation
import Testing
@testable import GitWish
@testable import GitWishCore

@Suite("Worktree Shared Configurations Tests", .serialized)
struct WorktreeSharedConfigTests {
    private func runGit(_ args: [String], in dir: String) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["git"] + args
        process.currentDirectoryURL = URL(fileURLWithPath: dir)
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe
        try process.run()
        process.waitUntilExit()
        let out = String(data: stdoutPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        if process.terminationStatus != 0 {
            let err = String(data: stderrPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            throw NSError(
                domain: "git",
                code: Int(process.terminationStatus),
                userInfo: [NSLocalizedDescriptionKey: "git \(args.joined(separator: " ")) failed: \(err)"]
            )
        }
        return out
    }

    private func realpathURL(_ url: URL) -> URL {
        if let cResolved = realpath(url.path, nil) {
            defer { free(cResolved) }
            return URL(fileURLWithPath: String(cString: cResolved), isDirectory: true)
        }
        return url.standardizedFileURL
    }

    private func makeRepoWithWorktrees() throws -> (root: URL, main: URL, wt1: URL, wt2: URL) {
        let fm = FileManager.default
        let root = fm.temporaryDirectory
            .appendingPathComponent("gitwish-wt-\(UUID().uuidString.prefix(8))", isDirectory: true)
        let mainDir = root.appendingPathComponent("main-repo", isDirectory: true)
        let wt1Dir = root.appendingPathComponent("wt-feature-a", isDirectory: true)
        let wt2Dir = root.appendingPathComponent("wt-feature-b", isDirectory: true)
        try fm.createDirectory(at: mainDir, withIntermediateDirectories: true)

        _ = try runGit(["init", "-b", "main"], in: mainDir.path)
        _ = try runGit(["config", "user.name", "Test User"], in: mainDir.path)
        _ = try runGit(["config", "user.email", "test@example.com"], in: mainDir.path)
        try "hello\n".write(to: mainDir.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
        _ = try runGit(["add", "README.md"], in: mainDir.path)
        _ = try runGit(["commit", "-m", "initial"], in: mainDir.path)

        _ = try runGit(["worktree", "add", "-b", "feature-a", wt1Dir.path], in: mainDir.path)
        _ = try runGit(["worktree", "add", "-b", "feature-b", wt2Dir.path], in: mainDir.path)

        return (realpathURL(root), realpathURL(mainDir), realpathURL(wt1Dir), realpathURL(wt2Dir))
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

    @Test("GitProjectIdentity resolves primary repo, linked worktree, non-git dir, and submodule-like .git file")
    func gitProjectIdentityResolution() throws {
        let fm = FileManager.default
        let fixture = try makeRepoWithWorktrees()
        defer { try? fm.removeItem(at: fixture.root) }

        let mainID = GitProjectIdentity.resolveLocal(repoPath: fixture.main.path)
        let wt1ID = GitProjectIdentity.resolveLocal(repoPath: fixture.wt1.path)
        let wt2ID = GitProjectIdentity.resolveLocal(repoPath: fixture.wt2.path)

        #expect(mainID.isLinkedWorktree == false)
        #expect(mainID.projectKey == fixture.main.path)
        #expect(mainID.primaryWorktreePath == fixture.main.path)

        #expect(wt1ID.isLinkedWorktree == true)
        #expect(wt1ID.projectKey == fixture.main.path)
        #expect(wt1ID.primaryWorktreePath == fixture.main.path)
        #expect(wt1ID.commonGitDirURL?.path == fixture.main.appendingPathComponent(".git").path)
        #expect(wt1ID.gitDirURL?.path != wt1ID.commonGitDirURL?.path)

        #expect(wt2ID.isLinkedWorktree == true)
        #expect(wt2ID.projectKey == mainID.projectKey)

        // Non-Git directory
        let plainDir = fixture.root.appendingPathComponent("plain-folder", isDirectory: true)
        try fm.createDirectory(at: plainDir, withIntermediateDirectories: true)
        let plainResolved = realpathURL(plainDir).path
        let plainID = GitProjectIdentity.resolveLocal(repoPath: plainDir.path)
        #expect(plainID.isLinkedWorktree == false)
        #expect(plainID.projectKey == plainResolved)
        #expect(plainID.gitDirURL == nil)
        #expect(plainID.commonGitDirURL == nil)

        // Submodule-like `.git` file (no `commondir` file inside gitdir)
        let subDir = fixture.root.appendingPathComponent("sub-mod", isDirectory: true)
        let subGitDir = fixture.root.appendingPathComponent("sub-gitdir", isDirectory: true)
        try fm.createDirectory(at: subDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: subGitDir, withIntermediateDirectories: true)
        try "gitdir: \(subGitDir.path)\n".write(
            to: subDir.appendingPathComponent(".git"),
            atomically: true,
            encoding: .utf8
        )
        let subResolved = realpathURL(subDir).path
        let subID = GitProjectIdentity.resolveLocal(repoPath: subDir.path)
        #expect(subID.isLinkedWorktree == false)
        #expect(subID.projectKey == subResolved)
        #expect(subID.primaryWorktreePath == subResolved)
        #expect(subID.gitDirURL?.path == subID.commonGitDirURL?.path)
    }

    @Test("RunConfigurationStore shares configs via main repo, isolates local overrides, and writes exclude to commonGitDir")
    func runConfigStoreWorktreeSharingAndCommonExclude() throws {
        let fm = FileManager.default
        let fixture = try makeRepoWithWorktrees()
        defer { try? fm.removeItem(at: fixture.root) }

        let store = RunConfigurationStore(fileURL: fixture.root.appendingPathComponent("app-support.json"))

        let api = RunConfiguration(
            name: "API Server",
            mode: .service,
            steps: [RunStep(name: "Serve", command: "echo port=${PORT}")],
            lifecycle: RunLifecycleConfig(port: 3000),
            source: .manual
        )
        let tests = RunConfiguration(
            name: "Tests",
            mode: .oneshot,
            steps: [RunStep(name: "Run", command: "echo test")],
            source: .manual
        )

        // Save from linked worktree wt1 -> writes to <main>/.gitwish/run-configs.json
        store.saveProjectConfigurations([api, tests], for: fixture.wt1.path)
        #expect(fm.fileExists(atPath: RunConfigurationStore.projectConfigURL(for: fixture.main.path).path))
        #expect(!fm.fileExists(atPath: RunConfigurationStore.projectConfigURL(for: fixture.wt1.path).path))

        // Both main and wt2 immediately see the shared configs
        let mainConfigs = try #require(store.loadProjectConfigurations(for: fixture.main.path))
        let wt2Configs = try #require(store.loadProjectConfigurations(for: fixture.wt2.path))
        #expect(mainConfigs.map(\.name) == ["API Server", "Tests"])
        #expect(wt2Configs.map(\.name) == ["API Server", "Tests"])

        // Save local overrides in wt1 (port 4001, env DEBUG=1, hide Tests)
        let wt1Local = RunLocalOverrideDocument(
            overrides: [
                RunLocalOverrideEntry(
                    id: api.id,
                    name: api.name,
                    port: 4001,
                    environmentVariables: [RunEnvVar(key: "DEBUG", value: "1")]
                ),
                RunLocalOverrideEntry(id: tests.id, name: tests.name, disabled: true)
            ]
        )
        store.saveLocalOverrideDocument(wt1Local, for: fixture.wt1.path)

        // Must be added to <main>/.git/info/exclude (common git dir), NOT only worktree-local gitdir
        let commonExcludeURL = fixture.main.appendingPathComponent(".git/info/exclude")
        let excludeText = try String(contentsOf: commonExcludeURL, encoding: .utf8)
        #expect(excludeText.contains(".gitwish/run-configs.local.json"))

        // Git status in wt1 must stay clean (local override file is ignored)
        let wt1Status = try runGit(["status", "--porcelain"], in: fixture.wt1.path)
        #expect(!wt1Status.contains("run-configs.local.json"))

        // wt1 sees merged overrides; main and wt2 stay completely unaffected
        let wt1Merged = try #require(store.loadProjectConfigurations(for: fixture.wt1.path))
        #expect(wt1Merged.count == 1)
        #expect(wt1Merged[0].lifecycle?.port == 4001)
        #expect(wt1Merged[0].environmentVariables.contains(where: { $0.key == "DEBUG" && $0.value == "1" }))
        #expect(wt1Merged[0].isLocalOverride == true)

        let mainAfter = try #require(store.loadProjectConfigurations(for: fixture.main.path))
        #expect(mainAfter.count == 2)
        #expect(mainAfter[0].lifecycle?.port == 3000)
        #expect(mainAfter[0].isLocalOverride == false)

        let wt2After = try #require(store.loadProjectConfigurations(for: fixture.wt2.path))
        #expect(wt2After.count == 2)
        #expect(wt2After[0].lifecycle?.port == 3000)

        // AppSupport fallback shares configurations across worktrees via projectKey while keeping selectedID per-worktree
        let sshStore = RunConfigurationStore(fileURL: fixture.root.appendingPathComponent("ssh-app-support.json"))
        let sshMainID = "ssh://dev@example.com/srv/app"
        let sshWtID = "ssh://dev@example.com/srv/app-wt"
        let remoteCfg1 = RunConfiguration(name: "Remote Build", command: "make build", source: .manual)
        let remoteCfg2 = RunConfiguration(name: "Remote Test", command: "make test", source: .manual)
        sshStore.saveState(
            RepoRunConfigurationState(configurations: [remoteCfg1, remoteCfg2], selectedConfigurationID: remoteCfg1.id),
            for: sshMainID,
            projectKey: sshMainID
        )
        sshStore.saveSelectedConfigurationID(remoteCfg2.id, for: sshWtID)

        let loadedRemoteMain = try #require(sshStore.state(for: sshMainID, projectKey: sshMainID))
        let loadedRemoteWt = try #require(sshStore.state(for: sshWtID, projectKey: sshMainID))
        #expect(loadedRemoteMain.configurations.map(\.name) == ["Remote Build", "Remote Test"])
        #expect(loadedRemoteWt.configurations.map(\.name) == ["Remote Build", "Remote Test"])
        #expect(loadedRemoteMain.selectedConfigurationID == remoteCfg1.id)
        #expect(loadedRemoteWt.selectedConfigurationID == remoteCfg2.id)
    }

    @Test("RunConfigurationStore falls back to worktree-local run-configs.json when main lacks it")
    func runConfigStoreFallbackToWorktreeSharedFile() throws {
        let fm = FileManager.default
        let fixture = try makeRepoWithWorktrees()
        defer { try? fm.removeItem(at: fixture.root) }

        let store = RunConfigurationStore(fileURL: fixture.root.appendingPathComponent("app-support.json"))
        let branchCfg = RunConfiguration(name: "Branch Only", command: "echo branch", source: .manual)
        let wtURL = RunConfigurationStore.projectConfigURL(for: fixture.wt1.path)
        try fm.createDirectory(at: wtURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(RunConfigFileDocument(schemaVersion: 2, configurations: [branchCfg]))
        try data.write(to: wtURL)

        let loaded = try #require(store.loadSharedProjectConfigurations(for: fixture.wt1.path))
        #expect(loaded.map(\.name) == ["Branch Only"])
    }

    @Test("excludedVersionPaths shares across worktrees, migrates legacy keys, and survives worktree removal")
    @MainActor
    func excludedVersionPathsSharingMigrationAndRemoval() async throws {
        let fm = FileManager.default
        let fixture = try makeRepoWithWorktrees()
        defer { try? fm.removeItem(at: fixture.root) }

        try "local\n".write(to: fixture.main.appendingPathComponent(".env.local"), atomically: true, encoding: .utf8)
        try "local\n".write(to: fixture.wt1.appendingPathComponent(".env.local"), atomically: true, encoding: .utf8)

        let suiteName = "gitwish.test.wt.excl.\(UUID().uuidString.prefix(8))"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        // Seed legacy entry keyed by worktree path -> must migrate to main projectKey on AppState init
        let legacyData = try JSONEncoder().encode([fixture.wt1.path: ["legacy.log"]])
        defaults.set(legacyData, forKey: "gitwish.excludedVersionPathsByRepoID")

        let store = RunConfigurationStore(fileURL: fixture.root.appendingPathComponent("excl-configs.json"))
        let state = AppState(runConfigStore: store, repoDefaults: defaults, autoLoadSavedRepos: false, enableIPCServer: false)
        defer { state.cleanupForWindowClose() }

        #expect(state.excludedVersionPathsByRepoID[fixture.main.path]?.contains("legacy.log") == true)
        #expect(state.excludedVersionPathsByRepoID[fixture.wt1.path] == nil)

        let mainID = try #require(await state.addRepo(at: fixture.main.path, selectAfterAdd: true, persist: true))
        let wt1ID = fixture.wt1.path
        #expect(state.repos.contains(where: { $0.id == wt1ID }))

        // Move file to unversioned in main -> visible in wt1 too
        await state.moveWorkingFiles([".env.local"], from: .untracked, to: .unversioned)
        #expect(state.excludedVersionPaths.contains(".env.local"))

        await state.selectRepo(id: wt1ID)
        #expect(state.excludedVersionPaths.contains(".env.local"))
        #expect(state.excludedVersionPaths.contains("legacy.log"))

        // Remove linked worktree wt1 -> shared projectKey entry must stay intact for main
        await state.removeRepo(id: wt1ID)
        #expect(state.repos.contains(where: { $0.id == mainID }))
        #expect(state.excludedVersionPathsByRepoID[fixture.main.path]?.contains(".env.local") == true)
    }

    @Test("AppCoordinator syncs shared run configs, local overrides, excluded paths, and external edits across worktree windows")
    @MainActor
    func coordinatorSyncsWorktreeWindowsAndExternalEdits() async throws {
        let fm = FileManager.default
        let fixture = try makeRepoWithWorktrees()
        defer { try? fm.removeItem(at: fixture.root) }

        try "secret\n".write(to: fixture.main.appendingPathComponent("scratch.tmp"), atomically: true, encoding: .utf8)
        try "secret\n".write(to: fixture.wt1.appendingPathComponent("scratch.tmp"), atomically: true, encoding: .utf8)

        let suiteName = "gitwish.test.wt.coord.\(UUID().uuidString.prefix(8))"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = RunConfigurationStore(fileURL: fixture.root.appendingPathComponent("coord-configs.json"))
        let coordinator = AppCoordinator(
            runConfigStore: store,
            shortcutManager: ShortcutManager(defaults: defaults, keyPrefix: "wt.coord"),
            repoDefaults: defaults,
            enableIPCServer: false
        )
        defer { coordinator.handleApplicationWillTerminate() }

        let winMain = coordinator.createWindowState(autoLoadSavedRepos: false)
        let mainID = try #require(await winMain.addRepo(at: fixture.main.path, selectAfterAdd: true, persist: true))
        let wt1ID = fixture.wt1.path

        coordinator.enqueueNextWindowRepoID(wt1ID)
        let winWt1 = coordinator.createWindowState(autoLoadSavedRepos: false)
        let wtLoaded = await waitUntil {
            winWt1.activeRepoID == wt1ID && !winWt1.workingChanges.isEmpty
        }
        #expect(wtLoaded)

        // Window 1 saves two shared configs
        let devCfg = RunConfiguration(
            name: "Dev",
            mode: .service,
            steps: [RunStep(name: "Start", command: "echo ${PORT}")],
            lifecycle: RunLifecycleConfig(port: 3000),
            source: .manual
        )
        let lintCfg = RunConfiguration(
            name: "Lint",
            mode: .oneshot,
            steps: [RunStep(name: "Check", command: "echo lint")],
            source: .manual
        )
        winMain.saveRunConfigurations([devCfg, lintCfg], selectedID: devCfg.id, for: mainID)

        #expect(winMain.runConfigurationsByRepo[mainID]?.map(\.name) == ["Dev", "Lint"])
        #expect(winWt1.runConfigurationsByRepo[wt1ID]?.map(\.name) == ["Dev", "Lint"])

        // Window 2 selects Lint and sets a local port override (4001) on Dev
        winWt1.selectRunConfiguration(id: lintCfg.id)
        let localOverride = RunLocalOverrideDocument(
            overrides: [RunLocalOverrideEntry(id: devCfg.id, name: devCfg.name, port: 4001)]
        )
        winWt1.saveRunConfigurationsWithLocalOverrides(
            sharedConfigs: [devCfg, lintCfg],
            localOverrideDoc: localOverride,
            selectedID: lintCfg.id,
            for: wt1ID
        )

        // Window 1 keeps shared port 3000 and its own selection (Dev)
        #expect(winMain.runConfigurationsByRepo[mainID]?.first(where: { $0.id == devCfg.id })?.lifecycle?.port == 3000)
        #expect(winMain.selectedRunConfigIDByRepo[mainID] == devCfg.id)
        // Window 2 keeps local port 4001 and its own selection (Lint)
        #expect(winWt1.runConfigurationsByRepo[wt1ID]?.first(where: { $0.id == devCfg.id })?.lifecycle?.port == 4001)
        #expect(winWt1.selectedRunConfigIDByRepo[wt1ID] == lintCfg.id)

        // Window 1 updates shared config -> Window 2 receives update while preserving local port 4001 and selection
        let buildCfg = RunConfiguration(name: "Build", command: "echo build", source: .manual)
        winMain.saveRunConfigurations([devCfg, lintCfg, buildCfg], selectedID: devCfg.id, for: mainID)

        let wt1DevAfter = winWt1.runConfigurationsByRepo[wt1ID]?.first(where: { $0.id == devCfg.id })
        #expect(winWt1.runConfigurationsByRepo[wt1ID]?.map(\.name) == ["Dev", "Lint", "Build"])
        #expect(wt1DevAfter?.lifecycle?.port == 4001)
        #expect(winWt1.selectedRunConfigIDByRepo[wt1ID] == lintCfg.id)

        // Window 1 moves scratch.tmp to unversioned -> Window 2 updates excludedVersionPaths & dirtyCount immediately
        await winMain.moveWorkingFiles(["scratch.tmp"], from: .untracked, to: .unversioned)
        #expect(winWt1.excludedVersionPaths.contains("scratch.tmp"))
        let wt1Item = try #require(winWt1.repos.first(where: { $0.id == wt1ID }))
        #expect(wt1Item.dirtyCount == 0)

        // External edit to <main>/.gitwish/run-configs.json -> reloadRunConfigurationsIfDiskChanged preserves wt1 override
        let extCfg = RunConfiguration(name: "Deploy", command: "echo deploy", source: .manual)
        let sharedURL = RunConfigurationStore.projectConfigURL(for: fixture.main.path)
        let extDoc = RunConfigFileDocument(schemaVersion: 2, configurations: [devCfg, lintCfg, buildCfg, extCfg])
        let extData = try JSONEncoder().encode(extDoc)
        try await Task.sleep(for: .milliseconds(50))
        try extData.write(to: sharedURL, options: [.atomic])
        try fm.setAttributes([.modificationDate: Date().addingTimeInterval(2)], ofItemAtPath: sharedURL.path)

        winWt1.reloadRunConfigurationsIfDiskChanged(for: wt1ID, broadcastIfSharedChanged: true)
        #expect(winWt1.runConfigurationsByRepo[wt1ID]?.map(\.name) == ["Dev", "Lint", "Build", "Deploy"])
        #expect(winWt1.runConfigurationsByRepo[wt1ID]?.first(where: { $0.id == devCfg.id })?.lifecycle?.port == 4001)
        #expect(winMain.runConfigurationsByRepo[mainID]?.map(\.name) == ["Dev", "Lint", "Build", "Deploy"])
    }
}
