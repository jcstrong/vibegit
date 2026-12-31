import Foundation
import Testing
@testable import GitWish

@Suite("CLI Activity History Tests")
struct CLIActivityTests {
    private func runGit(_ args: [String], in directory: String) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.currentDirectoryURL = URL(fileURLWithPath: directory)
        process.arguments = args
        let out = Pipe()
        let err = Pipe()
        process.standardOutput = out
        process.standardError = err
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            let errText = String(data: err.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            throw NSError(domain: "CLIActivityTests", code: Int(process.terminationStatus), userInfo: [NSLocalizedDescriptionKey: errText])
        }
    }

    @MainActor
    @Test("CLIActivityStore tracks lifecycle, unread counts, and markAllRead")
    func storeLifecycleAndUnreadTracking() {
        let store = CLIActivityStore(storageURL: nil, maxRecords: 10)
        #expect(store.records.isEmpty)
        #expect(store.unreadCount == 0)
        #expect(store.hasUnreadFailure == false)
        #expect(store.hasRunningActivity == false)

        let started = Date(timeIntervalSince1970: 1_700_000_000)
        let id = store.beginActivity(
            kind: .commitMessage,
            mode: .headless,
            title: "生成提交信息",
            agentPreset: .claudeCode,
            model: "haiku",
            command: "claude -p",
            workingDirectory: "/tmp/repo",
            repoName: "repo",
            prompt: "diff content",
            startedAt: started
        )

        #expect(store.records.count == 1)
        #expect(store.unreadCount == 1)
        #expect(store.hasRunningActivity == true)
        #expect(store.runningCount == 1)
        #expect(store.record(id: id)?.status == .running)

        store.finishActivity(
            id: id,
            status: .succeeded,
            summary: "feat: add bell icon",
            exitCode: 0,
            stdout: "feat: add bell icon\n",
            stderr: "",
            finishedAt: started.addingTimeInterval(1.25)
        )

        let finished = store.record(id: id)
        #expect(finished?.status == .succeeded)
        #expect(finished?.exitCode == 0)
        #expect(finished?.summary == "feat: add bell icon")
        #expect(finished?.formattedDuration == "1.3s" || finished?.formattedDuration == "1.2s")
        #expect(store.hasRunningActivity == false)
        #expect(store.hasUnreadFailure == false)

        store.recordImmediate(
            kind: .conflictResolution,
            mode: .interactive,
            title: "Agent · 解决冲突",
            summary: "启动失败",
            agentPreset: .codex,
            command: "codex \"$PROMPT\"",
            workingDirectory: "/tmp/repo",
            repoName: "repo",
            status: .failed,
            errorMessage: "executable not found"
        )

        #expect(store.records.count == 2)
        #expect(store.records[0].kind == .conflictResolution)
        #expect(store.unreadCount == 2)
        #expect(store.hasUnreadFailure == true)

        store.markAllRead()
        #expect(store.unreadCount == 0)
        #expect(store.hasUnreadFailure == false)

        store.clearAll()
        #expect(store.records.isEmpty)
    }

    @MainActor
    @Test("CLIActivityStore caps maxRecords and truncates oversized fields")
    func storeCapsAndTruncates() {
        let store = CLIActivityStore(storageURL: nil, maxRecords: 3)
        let huge = String(repeating: "a", count: CLIActivityStore.maxFieldLength + 100)

        for i in 1...5 {
            store.recordImmediate(
                kind: .commitMessage,
                mode: .headless,
                title: "Task \(i)",
                agentPreset: .claudeCode,
                command: "claude -p",
                workingDirectory: "/tmp",
                status: .succeeded,
                prompt: i == 5 ? huge : "ok",
                stdout: i == 5 ? huge : "out",
                stderr: i == 5 ? huge : "err"
            )
        }

        #expect(store.records.count == 3)
        #expect(store.records.map(\.title) == ["Task 5", "Task 4", "Task 3"])

        let latest = store.records[0]
        #expect(latest.prompt?.hasSuffix("…(已截断)") == true)
        #expect(latest.stdout?.hasSuffix("…(已截断)") == true)
        #expect(latest.stderr?.hasSuffix("…(已截断)") == true)
        #expect((latest.prompt?.count ?? 0) < huge.count)
    }

    @MainActor
    @Test("CLIActivityStore persists JSON and normalizes running records to cancelled on reload")
    func storePersistenceRoundTrip() {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gitwish-cli-activity-\(UUID().uuidString)")
        let fileURL = tempDir.appendingPathComponent("cli-activity-history.json")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store1 = CLIActivityStore(storageURL: fileURL)
        let runningID = store1.beginActivity(
            kind: .errorAnalysis,
            mode: .headless,
            title: "报错解释",
            agentPreset: .gemini,
            command: "gemini -p",
            workingDirectory: "/tmp/demo",
            repoName: "demo",
            prompt: "explain error"
        )
        let doneID = store1.recordImmediate(
            kind: .modelDiscovery,
            mode: .headless,
            title: "获取可用模型",
            summary: "获取到 4 个模型",
            agentPreset: .antigravity,
            command: "agy models",
            workingDirectory: "/tmp/demo",
            repoName: "demo",
            status: .succeeded,
            exitCode: 0,
            stdout: "model-a\nmodel-b"
        )

        let store2 = CLIActivityStore(storageURL: fileURL)
        #expect(store2.records.count == 2)

        let reloadedRunning = store2.record(id: runningID)
        #expect(reloadedRunning?.status == .cancelled)
        #expect(reloadedRunning?.finishedAt != nil)

        let reloadedDone = store2.record(id: doneID)
        #expect(reloadedDone?.status == .succeeded)
        #expect(reloadedDone?.summary == "获取到 4 个模型")
        #expect(reloadedDone?.stdout == "model-a\nmodel-b")
        #expect(reloadedDone?.formattedFullDetail.contains("agy models") == true)
    }

    @MainActor
    @Test("AppState records commit message generation success and failure in CLIActivityStore")
    func appStateRecordsCommitGenerationActivity() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gitwish-cli-appstate-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        try runGit(["init"], in: tempDir.path)
        try runGit(["config", "user.name", "Tester"], in: tempDir.path)
        try runGit(["config", "user.email", "tester@example.com"], in: tempDir.path)

        let fileURL = tempDir.appendingPathComponent("app.txt")
        try "v1\n".write(to: fileURL, atomically: true, encoding: .utf8)
        try runGit(["add", "app.txt"], in: tempDir.path)
        try runGit(["commit", "-m", "chore: init"], in: tempDir.path)
        try "v2\n".write(to: fileURL, atomically: true, encoding: .utf8)

        let repo = RepoItem(
            name: "demo-repo",
            path: tempDir.path,
            branch: "main",
            dirtyCount: 1,
            worktrees: [],
            isWorktree: false,
            isGitRepo: true
        )

        // Success case
        let successStore = CLIActivityStore(storageURL: nil)
        let successState = AppState(
            cliActivityStore: successStore,
            autoLoadSavedRepos: false,
            enableIPCServer: false,
            commitMessageGenerateHandler: { _, _, _, _ in
                "feat: bump app.txt to v2\n\n- updated content"
            }
        )
        defer { successState.terminateAllTerminals() }
        successState.agentConfig = AgentConfig(preset: .claudeCode)
        successState.repos = [repo]
        successState.activeRepoID = repo.id
        await successState.refreshActiveRepo(forceReloadLog: false)

        successState.generateCommitMessage()
        for _ in 0..<50 {
            if !successState.isGeneratingCommitMessage && !successStore.records.isEmpty {
                break
            }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        try await Task.sleep(nanoseconds: 50_000_000)

        #expect(successStore.records.count == 1)
        let okRecord = successStore.records[0]
        #expect(okRecord.kind == .commitMessage)
        #expect(okRecord.mode == .headless)
        #expect(okRecord.status == .succeeded)
        #expect(okRecord.summary == "feat: bump app.txt to v2")
        #expect(okRecord.stdout?.contains("feat: bump app.txt to v2") == true)
        #expect(okRecord.prompt?.isEmpty == false)
        #expect(okRecord.repoName == "demo-repo")

        // Failure case
        let failStore = CLIActivityStore(storageURL: nil)
        let failState = AppState(
            cliActivityStore: failStore,
            autoLoadSavedRepos: false,
            enableIPCServer: false,
            commitMessageGenerateHandler: { _, _, _, _ in
                throw AgentBridgeError.nonZeroExit(code: 2, stderr: "boom error")
            }
        )
        defer { failState.terminateAllTerminals() }
        failState.agentConfig = AgentConfig(preset: .claudeCode)
        failState.repos = [repo]
        failState.activeRepoID = repo.id
        await failState.refreshActiveRepo(forceReloadLog: false)

        failState.generateCommitMessage()
        for _ in 0..<50 {
            if !failState.isGeneratingCommitMessage && !failStore.records.isEmpty {
                break
            }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        try await Task.sleep(nanoseconds: 50_000_000)

        #expect(failStore.records.count == 1)
        let errRecord = failStore.records[0]
        #expect(errRecord.kind == .commitMessage)
        #expect(errRecord.status == .failed)
        #expect(errRecord.errorMessage?.contains("boom error") == true)
        #expect(failStore.hasUnreadFailure == true)
    }

    @MainActor
    @Test("AgentSessionStore exposes regularFilteredGroups and sorted gitTaskSessions independently of categoryFilter")
    func agentSessionStoreSeparatesRegularAndGitTaskSessions() {
        let base = Date(timeIntervalSince1970: 1_700_000_000)
        let devA = AgentSessionItem(
            source: .claude,
            sessionID: "dev-a",
            title: "Refactor sidebar layout",
            directory: "/repo",
            updatedAt: base.addingTimeInterval(100)
        )
        let devB = AgentSessionItem(
            source: .codex,
            sessionID: "dev-b",
            title: "Fix diff scroll",
            directory: "/repo",
            updatedAt: base.addingTimeInterval(200)
        )
        let gitOlder = AgentSessionItem(
            source: .claude,
            sessionID: "git-1",
            title: "\(GitWishSessionTag.commit) feat: initial",
            directory: "/repo",
            updatedAt: base.addingTimeInterval(50)
        )
        let gitNewer = AgentSessionItem(
            source: .codex,
            sessionID: "git-2",
            title: "\(GitWishSessionTag.errorFix) fix push rejected",
            directory: "/repo",
            updatedAt: base.addingTimeInterval(300)
        )

        let store = AgentSessionStore(providers: [])
        store.groups = [
            AgentSessionStore.SourceGroup(id: "claude", source: .claude, displayName: "Claude Code", sessions: [devA, gitOlder]),
            AgentSessionStore.SourceGroup(id: "codex", source: .codex, displayName: "Codex", sessions: [devB, gitNewer])
        ]

        // Even if legacy categoryFilter is changed to .gitTasks, dedicated accessors remain separated.
        store.categoryFilter = .gitTasks
        #expect(store.flattenedRegularVisibleSessions.map(\.sessionID) == ["dev-a", "dev-b"])
        #expect(store.gitTaskSessions.map(\.sessionID) == ["git-2", "git-1"])

        // Search filters regularFilteredGroups without affecting gitTaskSessions.
        store.searchText = "scroll"
        #expect(store.flattenedRegularVisibleSessions.map(\.sessionID) == ["dev-b"])
        #expect(store.gitTaskSessions.map(\.sessionID) == ["git-2", "git-1"])
    }
}
