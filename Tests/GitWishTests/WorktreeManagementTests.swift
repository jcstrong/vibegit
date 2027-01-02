import Foundation
import Testing
@testable import GitWish

@Suite("Worktree Management Tests")
struct WorktreeManagementTests {
    private func runSyncGit(_ args: [String], in directory: String) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.currentDirectoryURL = URL(fileURLWithPath: directory)
        process.arguments = args
        let errPipe = Pipe()
        process.standardOutput = Pipe()
        process.standardError = errPipe
        try process.run()
        process.waitUntilExit()
        if process.terminationStatus != 0 {
            let err = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            throw NSError(
                domain: "WorktreeManagementTests",
                code: Int(process.terminationStatus),
                userInfo: [NSLocalizedDescriptionKey: "git \(args.joined(separator: " ")) failed: \(err)"]
            )
        }
    }

    private func makeTempRepo() throws -> (root: URL, mainRepo: URL) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("gitwish-wt-test-\(UUID().uuidString)")
        let mainRepo = root.appendingPathComponent("demo")
        try FileManager.default.createDirectory(at: mainRepo, withIntermediateDirectories: true)

        try runSyncGit(["init", "-b", "main"], in: mainRepo.path)
        try runSyncGit(["config", "user.name", "Test User"], in: mainRepo.path)
        try runSyncGit(["config", "user.email", "test@example.com"], in: mainRepo.path)
        try "hello\n".write(to: mainRepo.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
        try runSyncGit(["add", "README.md"], in: mainRepo.path)
        try runSyncGit(["commit", "-m", "initial commit"], in: mainRepo.path)

        return (root, mainRepo)
    }

    @Test("WorktreeOwnerKind detects Antigravity, Orca, GitWish, and local paths")
    func ownerKindDetection() {
        #expect(WorktreeOwnerKind.detect(path: "/Users/jun/.gemini/antigravity/worktrees/vibegit/feat") == .antigravity)
        #expect(WorktreeOwnerKind.detect(path: "/Users/jun/.antigravity/worktrees/vibegit/feat") == .antigravity)
        #expect(WorktreeOwnerKind.detect(path: "/Users/jun/orca/workspaces/vibegit/fish") == .orca)
        #expect(WorktreeOwnerKind.detect(path: "/Users/jun/.gitwish/worktrees/vibegit/wt1") == .gitwish)
        #expect(WorktreeOwnerKind.detect(path: "/Volumes/Code/vibegit-worktrees/feat") == .local)

        #expect(WorktreeOwnerKind.antigravity.isExternalTool == true)
        #expect(WorktreeOwnerKind.orca.isExternalTool == true)
        #expect(WorktreeOwnerKind.gitwish.isExternalTool == false)
        #expect(WorktreeOwnerKind.local.isExternalTool == false)
    }

    @Test("WorktreePathHelper sanitizes branch names and avoids directory collisions")
    func pathHelperSanitizationAndCollision() throws {
        #expect(WorktreePathHelper.sanitizeBranchForDirectory("feat/worktree-ui") == "feat-worktree-ui")
        #expect(WorktreePathHelper.sanitizeBranchForDirectory("fix: space name") == "fix-space-name")
        #expect(WorktreePathHelper.sanitizeBranchForDirectory("..//--") == "worktree")
        #expect(WorktreePathHelper.sanitizeBranchForDirectory("  ") == "worktree")

        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("gitwish-path-test-\(UUID().uuidString)")
        let mainRepo = root.appendingPathComponent("vibegit")
        try FileManager.default.createDirectory(at: mainRepo, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let first = WorktreePathHelper.suggestedDirectoryPath(mainRepoPath: mainRepo.path, branchName: "feat/a")
        #expect(first == root.appendingPathComponent("vibegit-worktrees/feat-a").path)

        try FileManager.default.createDirectory(atPath: first, withIntermediateDirectories: true)
        let second = WorktreePathHelper.suggestedDirectoryPath(mainRepoPath: mainRepo.path, branchName: "feat/a")
        #expect(second == root.appendingPathComponent("vibegit-worktrees/feat-a-2").path)
    }

    @Test("GitRunner manages full worktree lifecycle: add, list, aheadBehind, rename, move, remove, prune, deleteBranch")
    func gitRunnerFullWorktreeLifecycle() async throws {
        let (root, mainRepo) = try makeTempRepo()
        defer { try? FileManager.default.removeItem(at: root) }

        let runner = GitRunner()
        let wtNewPath = root.appendingPathComponent("wt-feat").path

        // 1. Add worktree with new branch
        try await runner.addWorktree(
            at: mainRepo.path,
            destinationPath: wtNewPath,
            newBranch: "feat/test-wt",
            startPoint: "main"
        )

        var list = await runner.listWorktrees(at: mainRepo.path)
        #expect(list.count == 2)
        let createdWT = try #require(list.first(where: { WorktreePathHelper.normalizePath($0.path) == WorktreePathHelper.normalizePath(wtNewPath) }))
        #expect(createdWT.branch == "feat/test-wt")
        #expect(createdWT.isMain == false)
        #expect(createdWT.isDetached == false)
        #expect(createdWT.isPrunable == false)

        // Initially ahead/behind is 0/0
        let initialAB = await runner.aheadBehindRefs(at: mainRepo.path, baseRef: "main", targetRef: "feat/test-wt")
        #expect(initialAB == AheadBehind(ahead: 0, behind: 0))

        // Commit in worktree -> ahead == 1
        try "feat change\n".write(
            to: URL(fileURLWithPath: wtNewPath).appendingPathComponent("feat.txt"),
            atomically: true,
            encoding: .utf8
        )
        try runSyncGit(["add", "feat.txt"], in: wtNewPath)
        try runSyncGit(["commit", "-m", "feat commit"], in: wtNewPath)

        // Commit in main -> behind == 1
        try "main change\n".write(
            to: mainRepo.appendingPathComponent("main.txt"),
            atomically: true,
            encoding: .utf8
        )
        try runSyncGit(["add", "main.txt"], in: mainRepo.path)
        try runSyncGit(["commit", "-m", "main commit"], in: mainRepo.path)

        let abAfterCommits = await runner.aheadBehindRefs(at: mainRepo.path, baseRef: "main", targetRef: "feat/test-wt")
        #expect(abAfterCommits == AheadBehind(ahead: 1, behind: 1))

        // 2. Rename branch without moving directory
        try await runner.renameBranch(at: mainRepo.path, oldName: "feat/test-wt", newName: "feat/renamed")
        list = await runner.listWorktrees(at: mainRepo.path)
        let renamedWT = try #require(list.first(where: { WorktreePathHelper.normalizePath($0.path) == WorktreePathHelper.normalizePath(wtNewPath) }))
        #expect(renamedWT.branch == "feat/renamed")

        // 3. Move worktree directory
        let wtMovedPath = root.appendingPathComponent("wt-moved").path
        try await runner.moveWorktree(at: mainRepo.path, from: wtNewPath, to: wtMovedPath)
        list = await runner.listWorktrees(at: mainRepo.path)
        #expect(list.contains(where: { WorktreePathHelper.normalizePath($0.path) == WorktreePathHelper.normalizePath(wtMovedPath) }))
        #expect(!FileManager.default.fileExists(atPath: wtNewPath))

        // 4. Dirty removal fails without force, succeeds with force
        try "dirty\n".write(
            to: URL(fileURLWithPath: wtMovedPath).appendingPathComponent("dirty.txt"),
            atomically: true,
            encoding: .utf8
        )
        var nonForceFailed = false
        do {
            try await runner.removeWorktree(at: mainRepo.path, worktreePath: wtMovedPath, force: false)
        } catch {
            nonForceFailed = true
        }
        #expect(nonForceFailed == true)

        try await runner.removeWorktree(at: mainRepo.path, worktreePath: wtMovedPath, force: true)
        list = await runner.listWorktrees(at: mainRepo.path)
        #expect(list.count == 1)

        // 5. Delete unmerged branch fails without force, succeeds with force
        var safeDeleteFailed = false
        do {
            try await runner.deleteBranch(at: mainRepo.path, name: "feat/renamed", force: false)
        } catch {
            safeDeleteFailed = true
        }
        #expect(safeDeleteFailed == true)
        try await runner.deleteBranch(at: mainRepo.path, name: "feat/renamed", force: true)

        // 6. Add worktree with existing branch, manually delete directory -> detect prunable & prune
        try runSyncGit(["branch", "existing-br"], in: mainRepo.path)
        let wtPrunePath = root.appendingPathComponent("wt-prune").path
        let existingBranch = BranchInfo(name: "existing-br", isCurrent: false, isRemote: false, upstream: nil)
        try await runner.addWorktree(at: mainRepo.path, destinationPath: wtPrunePath, existingBranch: existingBranch)

        try FileManager.default.removeItem(atPath: wtPrunePath)
        list = await runner.listWorktrees(at: mainRepo.path)
        let prunableWT = try #require(list.first(where: { WorktreePathHelper.normalizePath($0.path) == WorktreePathHelper.normalizePath(wtPrunePath) }))
        #expect(prunableWT.isPrunable == true)

        try await runner.pruneWorktrees(at: mainRepo.path)
        list = await runner.listWorktrees(at: mainRepo.path)
        #expect(list.count == 1)
    }

    @Test("AppState loads worktree statuses accurately and switches away when deleting active worktree")
    @MainActor
    func appStateWorktreeStatusesAndDeleteActive() async throws {
        let (root, mainRepo) = try makeTempRepo()
        defer { try? FileManager.default.removeItem(at: root) }

        let runner = GitRunner()
        let wtMergedPath = root.appendingPathComponent("wt-merged").path
        let wtAheadPath = root.appendingPathComponent("wt-ahead").path
        try await runner.addWorktree(at: mainRepo.path, destinationPath: wtMergedPath, newBranch: "br-merged", startPoint: "main")
        try await runner.addWorktree(at: mainRepo.path, destinationPath: wtAheadPath, newBranch: "br-ahead", startPoint: "main")

        // Make wt-ahead have 1 commit ahead and 1 dirty file
        try "a\n".write(to: URL(fileURLWithPath: wtAheadPath).appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        try runSyncGit(["add", "a.txt"], in: wtAheadPath)
        try runSyncGit(["commit", "-m", "ahead commit"], in: wtAheadPath)
        try "dirty\n".write(to: URL(fileURLWithPath: wtAheadPath).appendingPathComponent("dirty.txt"), atomically: true, encoding: .utf8)

        let defaultsSuiteName = "gitwish.test.wt.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: defaultsSuiteName)!
        defer { defaults.removePersistentDomain(forName: defaultsSuiteName) }

        let appState = AppState(
            repoDefaults: defaults,
            autoLoadSavedRepos: false,
            enableIPCServer: false
        )
        _ = await appState.addRepo(at: mainRepo.path, selectAfterAdd: true, persist: false)
        await appState.loadWorktreeStatuses()

        #expect(appState.worktreeStatuses.count == 3)
        let mergedStatus = try #require(appState.worktreeStatuses.first(where: { $0.info.branch == "br-merged" }))
        #expect(mergedStatus.healthStatus == .merged)
        #expect(mergedStatus.isMergedIntoMain == true)

        let aheadStatus = try #require(appState.worktreeStatuses.first(where: { $0.info.branch == "br-ahead" }))
        #expect(aheadStatus.healthStatus == .dirty(count: 1))
        #expect(aheadStatus.aheadBehindMain.ahead == 1)

        // Switch to wt-merged, then delete it -> AppState must safely switch back to main
        await appState.switchToWorktree(path: wtMergedPath)
        #expect(WorktreePathHelper.normalizePath(appState.activeRepo?.path ?? "") == WorktreePathHelper.normalizePath(wtMergedPath))

        let deleted = await appState.deleteWorktree(mergedStatus, force: false, deleteLocalBranch: true)
        #expect(deleted == true)
        #expect(WorktreePathHelper.normalizePath(appState.activeRepo?.path ?? "") == WorktreePathHelper.normalizePath(mainRepo.path))
        #expect(appState.worktreeStatuses.count == 2)
    }
}
