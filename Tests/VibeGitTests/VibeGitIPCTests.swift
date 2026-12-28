import Foundation
import Testing
@testable import VibeGit
@testable import VibeGitCore

@Suite("VibeGit IPC, Standalone Git & CLIInstaller Tests", .serialized)
struct VibeGitIPCTests {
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
            throw NSError(domain: "git", code: Int(process.terminationStatus), userInfo: [NSLocalizedDescriptionKey: "git \(args.joined(separator: " ")) failed: \(out)"])
        }
    }

    private func makeTempRepo() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("vg-ipc-repo-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try runGit(["init"], in: dir.path)
        try runGit(["config", "user.name", "Test User"], in: dir.path)
        try runGit(["config", "user.email", "test@example.com"], in: dir.path)
        return dir
    }

    @Test("IPCServer + IPCClient + AppState end-to-end (status, checked commitContext, setCommitMessage, error, run-config propose/add)")
    @MainActor
    func ipcServerClientAndAppStateEndToEnd() async throws {
        let repoDir = try makeTempRepo()
        defer { try? FileManager.default.removeItem(at: repoDir) }

        let fileA = repoDir.appendingPathComponent("a.txt")
        let fileB = repoDir.appendingPathComponent("b.txt")
        try "line1\n".write(to: fileA, atomically: true, encoding: .utf8)
        try "line1\n".write(to: fileB, atomically: true, encoding: .utf8)
        try runGit(["add", "."], in: repoDir.path)
        try runGit(["commit", "-m", "initial"], in: repoDir.path)

        try "line1\nchecked-change\n".write(to: fileA, atomically: true, encoding: .utf8)
        try "line1\nunchecked-change\n".write(to: fileB, atomically: true, encoding: .utf8)

        let shortID = String(UUID().uuidString.prefix(8))
        let socketURL = URL(fileURLWithPath: "/tmp/vg-t-\(shortID).sock")
        let configStoreURL = repoDir.appendingPathComponent(".test-run-configs.json")
        let store = RunConfigurationStore(fileURL: configStoreURL)

        let suiteName = "vibegit.test.ipc.\(shortID)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let state = AppState(
            runConfigStore: store,
            repoDefaults: defaults,
            autoLoadSavedRepos: false,
            enableIPCServer: false
        )
        state.startIPCServer(at: socketURL)
        defer {
            state.stopIPCServer()
            state.terminateAllTerminals()
        }

        await state.addRepo(at: repoDir.path, selectAfterAdd: true, persist: false)
        // Check ONLY a.txt and uncheck b.txt in GUI state.
        if let idxB = state.workingChanges.firstIndex(where: { $0.path == "b.txt" }) {
            state.workingChanges[idxB].isChecked = false
        }
        if let idxA = state.workingChanges.firstIndex(where: { $0.path == "a.txt" }) {
            state.workingChanges[idxA].isChecked = true
        }

        let client = IPCClient(socketURL: socketURL, timeoutSeconds: 5)

        // 1. Ping
        if case let .message(msg) = try await Task.detached(operation: { try client.send(.ping) }).value {
            #expect(msg.message == "pong")
        } else {
            Issue.record("Expected pong message")
        }

        // 2. Status reflects GUI checked flags
        if case let .status(status) = try await Task.detached(operation: { try client.send(.status(repoPath: nil)) }).value {
            #expect(status.source == "gui")
            #expect(status.changes.first(where: { $0.path == "a.txt" })?.checked == true)
            #expect(status.changes.first(where: { $0.path == "b.txt" })?.checked == false)
        } else {
            Issue.record("Expected status payload")
        }

        // 3. commitContext includes ONLY GUI-checked file diff
        if case let .commitContext(ctx) = try await Task.detached(operation: { try client.send(.commitContext(repoPath: nil, amend: nil, paths: nil)) }).value {
            #expect(ctx.source == "gui")
            #expect(ctx.checkedPaths == ["a.txt"])
            #expect(ctx.diffText.contains("checked-change"))
            #expect(!ctx.diffText.contains("unchecked-change"))
        } else {
            Issue.record("Expected commitContext payload")
        }

        // 4. setCommitMessage populates GUI input without committing
        _ = try await Task.detached(operation: { try client.send(.setCommitMessage(repoPath: nil, message: "feat: update a.txt")) }).value
        #expect(state.commitMessage == "feat: update a.txt")

        // 5. errorLast + setErrorExplanation round-trip
        state.errorInfo = RepoErrorInfo(title: "Push 失败", detail: "fatal: custom error XYZ")
        if case let .errorLast(err) = try await Task.detached(operation: { try client.send(.errorLast(repoPath: nil)) }).value {
            #expect(err.hasError == true)
            #expect(err.title == "Push 失败")
            #expect(err.detail?.contains("XYZ") == true)
        } else {
            Issue.record("Expected errorLast payload")
        }
        _ = try await Task.detached(operation: { try client.send(.setErrorExplanation(repoPath: nil, markdown: "### 解释\n请检查钩子脚本。")) }).value
        #expect(state.errorAnalysisResult == "### 解释\n请检查钩子脚本。")

        // 6. runConfigPropose opens proposal with safety warnings and confirm persists as .agent
        let proposal = RunConfigCLIProposal(
            summary: "推荐开发与危险命令",
            configurations: [
                RunConfigCLIInput(name: "Dev Server", command: "npm run dev", mode: .service, port: 3000),
                RunConfigCLIInput(name: "Unsafe", command: "rm -rf /tmp/demo-cache", mode: .oneshot)
            ]
        )
        if case let .runConfigAction(res) = try await Task.detached(operation: { try client.send(.runConfigPropose(repoPath: nil, proposal: proposal)) }).value {
            #expect(res.status == "proposed")
            #expect(res.count == 2)
            #expect(!res.warnings.isEmpty)
        } else {
            Issue.record("Expected runConfigAction payload")
        }
        let pending = try #require(state.pendingRunConfigProposal)
        #expect(pending.configurations.count == 2)
        let devCfg = try #require(pending.configurations.first(where: { $0.name == "Dev Server" }))
        state.confirmPendingRunConfigProposal(selectedIDs: [devCfg.id])
        #expect(state.pendingRunConfigProposal == nil)
        #expect(state.activeRunConfigurations.contains { $0.name == "Dev Server" && $0.source == .agent && $0.targetPort == 3000 })

        // 7. runConfigAdd adds and replaces existing config
        let addInput = RunConfigCLIInput(name: "Build", command: "swift build", mode: .oneshot)
        if case let .runConfigAction(added) = try await Task.detached(operation: { try client.send(.runConfigAdd(repoPath: nil, config: addInput, replaceExisting: true)) }).value {
            #expect(added.status == "added")
        }
        let replaceInput = RunConfigCLIInput(name: "Build", command: "swift build -c release", mode: .oneshot)
        if case let .runConfigAction(updated) = try await Task.detached(operation: { try client.send(.runConfigAdd(repoPath: nil, config: replaceInput, replaceExisting: true)) }).value {
            #expect(updated.status == "updated")
        }
        let buildConfig = try #require(state.activeRunConfigurations.first(where: { $0.name == "Build" }))
        #expect(buildConfig.command == "swift build -c release")
        #expect(buildConfig.source == .agent)
    }

    @Test("StandaloneGitHelper parses 2-way and diff3 conflicts, enforces marker guard, and marks resolved")
    func standaloneGitHelperConflictsFlow() throws {
        // Pure parser checks for diff3 markers
        let diff3Content = """
        before
        <<<<<<< HEAD
        ours line
        ||||||| base
        base line
        =======
        theirs line
        >>>>>>> feature
        after
        """
        let diff3Hunks = StandaloneGitHelper.parseConflictHunks(from: diff3Content)
        #expect(diff3Hunks.count == 1)
        #expect(diff3Hunks[0].ours == "ours line")
        #expect(diff3Hunks[0].base == "base line")
        #expect(diff3Hunks[0].theirs == "theirs line")
        #expect(diff3Hunks[0].startLine == 2)
        #expect(diff3Hunks[0].endLine == 8)
        #expect(StandaloneGitHelper.hasConflictMarkers(in: diff3Content) == true)
        #expect(StandaloneGitHelper.hasConflictMarkers(in: "clean merged content\n") == false)

        // Real git merge conflict end-to-end
        let repoDir = try makeTempRepo()
        defer { try? FileManager.default.removeItem(at: repoDir) }

        let target = repoDir.appendingPathComponent("shared.txt")
        try "base\n".write(to: target, atomically: true, encoding: .utf8)
        try runGit(["add", "shared.txt"], in: repoDir.path)
        try runGit(["commit", "-m", "base"], in: repoDir.path)

        try runGit(["checkout", "-b", "feature"], in: repoDir.path)
        try "from feature\n".write(to: target, atomically: true, encoding: .utf8)
        try runGit(["add", "shared.txt"], in: repoDir.path)
        try runGit(["commit", "-m", "feature"], in: repoDir.path)

        try runGit(["checkout", "-"], in: repoDir.path)
        try "from main\n".write(to: target, atomically: true, encoding: .utf8)
        try runGit(["add", "shared.txt"], in: repoDir.path)
        try runGit(["commit", "-m", "main"], in: repoDir.path)

        // Merge fails with conflict (expected non-zero exit)
        try? runGit(["merge", "feature"], in: repoDir.path)

        let list = try StandaloneGitHelper.listConflicts(at: repoDir.path)
        #expect(list.conflicts.count == 1)
        #expect(list.conflicts[0].path == "shared.txt")
        #expect(list.conflicts[0].code == "UU")

        let detail = try StandaloneGitHelper.showConflict(at: repoDir.path, relativePath: "shared.txt")
        #expect(detail.base?.contains("base") == true)
        #expect(detail.ours?.contains("from main") == true)
        #expect(detail.theirs?.contains("from feature") == true)
        #expect(detail.hunks.count == 1)

        // markResolved must reject unresolved markers
        #expect(throws: (any Error).self) {
            try StandaloneGitHelper.markResolved(at: repoDir.path, relativePath: "shared.txt")
        }

        // After resolving markers, markResolved stages the file without committing
        try "from main and feature\n".write(to: target, atomically: true, encoding: .utf8)
        let resolved = try StandaloneGitHelper.markResolved(at: repoDir.path, relativePath: "shared.txt")
        #expect(resolved.staged == true)
        #expect(resolved.remainingConflicts == 0)
        // Verify merge is still in progress (never auto-committed or continued)
        let flags = StandaloneGitHelper.operationFlags(at: repoDir.path)
        #expect(flags.isMerging == true)
    }

    @Test("CLIInstaller installs symlink to target directory and uninstalls cleanly")
    func cliInstallerInstallAndUninstall() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("vg-cli-install-\(UUID().uuidString.prefix(8))", isDirectory: true)
        let installDir = tempDir.appendingPathComponent("bin", isDirectory: true)
        let fakeBin = tempDir.appendingPathComponent("vibegit")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        try "#!/bin/sh\necho ok\n".write(to: fakeBin, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeBin.path)

        let installedURL = try CLIInstaller.install(from: fakeBin, into: installDir)
        #expect(installedURL.path == installDir.appendingPathComponent("vibegit").path)
        let linkDest = try FileManager.default.destinationOfSymbolicLink(atPath: installedURL.path)
        #expect(URL(fileURLWithPath: linkDest).resolvingSymlinksInPath().standardizedFileURL.path == fakeBin.resolvingSymlinksInPath().standardizedFileURL.path)

        try CLIInstaller.uninstall(from: installDir)
        #expect(!FileManager.default.fileExists(atPath: installedURL.path))
    }
}
