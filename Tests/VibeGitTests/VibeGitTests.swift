import Foundation
import Testing
@testable import VibeGit

@Suite("VibeGit Day 1 Probe Tests")
struct VibeGitTests {
    @Test("MemoryMonitor reports positive memory footprint")
    func memoryMonitorReportsPositive() {
        let mb = MemoryMonitor.currentMemoryMB()
        #expect(mb > 0)
        #expect(mb < 2000)
    }

    @Test("DiffParser extracts hunks and side-by-side highlights")
    func diffParserExtractsHunksAndHighlights() {
        let unified = """
        diff --git a/hello.txt b/hello.txt
        index 1111111..2222222 100644
        --- a/hello.txt
        +++ b/hello.txt
        @@ -1,3 +1,4 @@
         line1
        -line2
        +line2_modified
        +line2_extra
         line3
        """
        let left = "line1\nline2\nline3\n"
        let right = "line1\nline2_modified\nline2_extra\nline3\n"

        let result = DiffParser.buildSideBySide(
            leftContent: left,
            rightContent: right,
            unifiedDiff: unified
        )

        #expect(result.hunks.count == 1)
        #expect(result.hunks[0].oldStart == 1)
        #expect(result.hunks[0].newStart == 1)
        #expect(result.hunks[0].rawPatch.contains("--- a/hello.txt"))
        #expect(result.hunks[0].rawPatch.contains("+++ b/hello.txt"))
        #expect(result.leftHighlights[2] == .modified)
        #expect(result.rightHighlights[2] == .modified)
        #expect(result.rightHighlights[3] == .modified)
    }

    @Test("GitRunner inspects status, log, workingDiff, and worktrees in temp repo")
    func gitRunnerTempRepoFlow() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("vibegit-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let repoPath = tempDir.path
        try runSyncGit(["init"], in: repoPath)
        try runSyncGit(["config", "user.name", "Test User"], in: repoPath)
        try runSyncGit(["config", "user.email", "test@example.com"], in: repoPath)

        let fileURL = tempDir.appendingPathComponent("main.swift")
        try "print(\"hello\")\n".write(to: fileURL, atomically: true, encoding: .utf8)
        try runSyncGit(["add", "main.swift"], in: repoPath)
        try runSyncGit(["commit", "-m", "initial commit"], in: repoPath)

        // Modify file in working tree
        try "print(\"hello vibegit\")\n".write(to: fileURL, atomically: true, encoding: .utf8)

        let runner = GitRunner()
        let validated = await runner.validateRepo(at: repoPath)
        #expect(validated != nil)

        let changes = try await runner.status(at: repoPath)
        #expect(changes.count == 1)
        #expect(changes[0].path == "main.swift")
        #expect(changes[0].status == .modified)

        let commits = try await runner.log(at: repoPath, limit: 100)
        #expect(commits.count == 1)
        #expect(commits[0].subject == "initial commit")

        let diff = try await runner.workingDiff(at: repoPath, filePath: "main.swift", isUntracked: false)
        #expect(diff.headContent.contains("hello"))
        #expect(diff.workingContent.contains("vibegit"))
        #expect(diff.unifiedDiff.contains("+print(\"hello vibegit\")"))

        let worktrees = await runner.listWorktrees(at: repoPath)
        #expect(worktrees.count == 1)
        #expect(worktrees[0].isMain == true)
    }

    @Test("AppState batch-imports multiple folders and parent directories containing child repos")
    @MainActor
    func appStateBatchImportMultipleFolders() async throws {
        let savedKey = "vibegit.savedRepoPaths"
        let previousSaved = UserDefaults.standard.stringArray(forKey: savedKey)
        UserDefaults.standard.removeObject(forKey: savedKey)
        defer {
            if let previousSaved {
                UserDefaults.standard.set(previousSaved, forKey: savedKey)
            } else {
                UserDefaults.standard.removeObject(forKey: savedKey)
            }
        }

        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("vibegit-batch-\(UUID().uuidString)")
        let directRepo1 = tempRoot.appendingPathComponent("repo-one")
        let directRepo2 = tempRoot.appendingPathComponent("repo-two")
        let parentDir = tempRoot.appendingPathComponent("workspace")
        let childRepoA = parentDir.appendingPathComponent("child-a")
        let childRepoB = parentDir.appendingPathComponent("child-b")
        let nonGitDir = tempRoot.appendingPathComponent("plain-folder")

        for dir in [directRepo1, directRepo2, childRepoA, childRepoB, nonGitDir] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        for repo in [directRepo1, directRepo2, childRepoA, childRepoB] {
            try runSyncGit(["init"], in: repo.path)
        }

        let state = AppState()
        await state.addRepos(urls: [directRepo1, directRepo2, parentDir, nonGitDir])

        let importedPaths = Set(state.repos.map { URL(fileURLWithPath: $0.path).resolvingSymlinksInPath().path })
        for expected in [directRepo1, directRepo2, childRepoA, childRepoB, nonGitDir] {
            #expect(importedPaths.contains(expected.resolvingSymlinksInPath().path))
        }

        let nonGitRepoItem = state.repos.first {
            URL(fileURLWithPath: $0.path).resolvingSymlinksInPath().path == nonGitDir.resolvingSymlinksInPath().path
        }
        #expect(nonGitRepoItem != nil)
        #expect(nonGitRepoItem?.isGitRepo == false)

        if let id = nonGitRepoItem?.id {
            await state.initializeGitRepo(for: id)
            let updatedItem = state.repos.first { $0.id == id }
            #expect(updatedItem?.isGitRepo == true)
            #expect(FileManager.default.fileExists(atPath: nonGitDir.appendingPathComponent(".git").path))
        }
    }

    @Test("CommitMessageGenerator normalizes URLs, detects local endpoints, sanitizes fences, and parses JSON")
    func commitMessageGeneratorHelpers() throws {
        let openaiURL = try CommitMessageGenerator.buildChatCompletionsURL(from: "https://api.openai.com/v1/")
        #expect(openaiURL.absoluteString == "https://api.openai.com/v1/chat/completions")

        let directURL = try CommitMessageGenerator.buildChatCompletionsURL(from: "http://localhost:11434/v1/chat/completions")
        #expect(directURL.absoluteString == "http://localhost:11434/v1/chat/completions")
        #expect(CommitMessageGenerator.isLocalEndpoint(directURL) == true)
        #expect(CommitMessageGenerator.isLocalEndpoint(openaiURL) == false)

        let fenced = """
        ```text
        feat(commit): 支持 AI 生成提交信息
        ```
        """
        #expect(CommitMessageGenerator.sanitizeGeneratedMessage(fenced) == "feat(commit): 支持 AI 生成提交信息")

        let quoted = "\"fix: 修复空 diff 报错\""
        #expect(CommitMessageGenerator.sanitizeGeneratedMessage(quoted) == "fix: 修复空 diff 报错")

        let json = """
        {
          "choices": [
            {
              "message": {
                "content": "```\\nfeat: 添加 AI 生成按钮\\n```"
              }
            }
          ]
        }
        """.data(using: .utf8)!
        let parsed = try CommitMessageGenerator.parseChatCompletionResponse(json)
        #expect(parsed == "feat: 添加 AI 生成按钮")
    }

    @Test("GitRunner.commitDiffContext collects tracked diff, untracked content, and amend context")
    func gitRunnerCommitDiffContext() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("vibegit-diffctx-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let repoPath = tempDir.path
        try runSyncGit(["init"], in: repoPath)
        try runSyncGit(["config", "user.name", "Test User"], in: repoPath)
        try runSyncGit(["config", "user.email", "test@example.com"], in: repoPath)

        let trackedURL = tempDir.appendingPathComponent("app.swift")
        try "let v = 1\n".write(to: trackedURL, atomically: true, encoding: .utf8)
        try runSyncGit(["add", "app.swift"], in: repoPath)
        try runSyncGit(["commit", "-m", "feat: initial app"], in: repoPath)

        // Modify tracked file and add untracked file
        try "let v = 2\n".write(to: trackedURL, atomically: true, encoding: .utf8)
        let untrackedURL = tempDir.appendingPathComponent("notes.md")
        try "# Notes\nhello world\n".write(to: untrackedURL, atomically: true, encoding: .utf8)

        let runner = GitRunner()
        let workingCtx = try await runner.commitDiffContext(
            at: repoPath,
            files: [
                FileChange(path: "app.swift", status: .modified, isChecked: true),
                FileChange(path: "notes.md", status: .untracked, isChecked: true)
            ],
            amend: false
        )
        #expect(workingCtx.previousMessage == nil)
        #expect(workingCtx.diffText.contains("+let v = 2"))
        #expect(workingCtx.diffText.contains("+++ b/notes.md"))
        #expect(workingCtx.diffText.contains("hello world"))

        // Amend with no newly checked files should inspect HEAD
        let amendCtx = try await runner.commitDiffContext(
            at: repoPath,
            files: [],
            amend: true
        )
        #expect(amendCtx.previousMessage == "feat: initial app")
        #expect(amendCtx.diffText.contains("+let v = 1"))
    }

    @Test("AppState.refreshActiveRepo picks up external edits and preserves unsaved diff edits")
    @MainActor
    func appStateRefreshPicksUpExternalEditsAndPreservesUnsavedEdits() async throws {
        let savedKey = "vibegit.savedRepoPaths"
        let previousSaved = UserDefaults.standard.stringArray(forKey: savedKey)
        UserDefaults.standard.removeObject(forKey: savedKey)
        defer {
            if let previousSaved {
                UserDefaults.standard.set(previousSaved, forKey: savedKey)
            } else {
                UserDefaults.standard.removeObject(forKey: savedKey)
            }
        }

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("vibegit-refresh-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let repoPath = tempDir.path
        try runSyncGit(["init"], in: repoPath)
        try runSyncGit(["config", "user.name", "Test User"], in: repoPath)
        try runSyncGit(["config", "user.email", "test@example.com"], in: repoPath)

        let fileURL = tempDir.appendingPathComponent("hello.txt")
        try "v1\n".write(to: fileURL, atomically: true, encoding: .utf8)
        try runSyncGit(["add", "hello.txt"], in: repoPath)
        try runSyncGit(["commit", "-m", "init"], in: repoPath)

        let state = AppState()
        await state.addRepo(at: repoPath, selectAfterAdd: true, persist: false)
        #expect(state.workingChanges.isEmpty)

        // External file edit without switching repos
        try "v2\n".write(to: fileURL, atomically: true, encoding: .utf8)
        await state.refreshActiveRepo()
        #expect(state.workingChanges.count == 1)
        #expect(state.workingChanges[0].path == "hello.txt")
        #expect(state.diffResult?.rightContent == "v2\n")

        // Simulate unsaved user edits in the right pane and another external change
        state.updateEditedRightContent("user-unsaved-edit\n")
        #expect(state.hasUnsavedDiffEdits == true)

        let extraURL = tempDir.appendingPathComponent("extra.txt")
        try "extra\n".write(to: extraURL, atomically: true, encoding: .utf8)
        await state.refreshActiveRepo()

        #expect(state.workingChanges.count == 2)
        #expect(state.hasUnsavedDiffEdits == true)
        #expect(state.editedRightContent == "user-unsaved-edit\n")
    }

    private func runSyncGit(_ args: [String], in directory: String) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.currentDirectoryURL = URL(fileURLWithPath: directory)
        process.arguments = args
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        _ = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)
    }
}
