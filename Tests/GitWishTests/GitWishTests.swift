import Foundation
import CoreFoundation
import AppKit
import SwiftUI
import Testing
@testable import GitWish

@Suite("GitWish MVP v1 Tests")
struct GitWishTests {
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
        #expect(result.unifiedDiff.contains("+line2_modified"))
    }

    @Test("LineIndex performs O(log N) line lookup accurately")
    func lineIndexBinarySearchAccuracy() {
        let emptyIndex = LineIndex(text: "")
        #expect(emptyIndex.lineCount == 1)
        #expect(emptyIndex.lineNumber(forUTF16Offset: 0) == 1)

        let sample = "alpha\nbeta\ngamma\n"
        let idx = LineIndex(text: sample)
        #expect(idx.lineNumber(forUTF16Offset: 0) == 1) // 'a'
        #expect(idx.lineNumber(forUTF16Offset: 5) == 1) // '\n'
        #expect(idx.lineNumber(forUTF16Offset: 6) == 2) // 'b'
        #expect(idx.lineNumber(forUTF16Offset: 11) == 3) // 'g'
        #expect(idx.utf16Offset(forLine: 2) == 6)
        #expect(idx.utf16Offset(forLine: 3) == 11)

        // Large 10,000-line file check
        let manyLines = (1...10_000).map { "line \($0)" }.joined(separator: "\n")
        let bigIdx = LineIndex(text: manyLines)
        #expect(bigIdx.lineCount == 10_000)
        let offsetFor5000 = bigIdx.utf16Offset(forLine: 5000)
        #expect(bigIdx.lineNumber(forUTF16Offset: offsetFor5000) == 5000)
        #expect(bigIdx.lineNumber(forUTF16Offset: offsetFor5000 + 3) == 5000)
    }

    @Test("ChangeFileTree compacts single-child folders and computes tri-state checkboxes")
    func changeFileTreeCompactFoldersAndTriState() {
        let changes = [
            FileChange(path: "Sources/GitWish/Views/MainView.swift", status: .modified, isChecked: true),
            FileChange(path: "Sources/GitWish/Views/LogPanelView.swift", status: .added, isChecked: false),
            FileChange(path: "README.md", status: .modified, isChecked: true)
        ]

        let tree = ChangeFileTree.build(from: changes, compactFolders: true)
        #expect(tree.count == 2)
        // Folder comes before file
        #expect(tree[0].isDirectory == true)
        #expect(tree[0].name == "Sources/GitWish/Views")
        #expect(tree[0].children.count == 2)
        #expect(tree[1].isDirectory == false)
        #expect(tree[1].name == "README.md")

        let checkedPaths = Set(changes.filter(\.isChecked).map(\.path))
        #expect(tree[0].checkState(checkedPaths: checkedPaths) == .mixed)
        #expect(tree[1].checkState(checkedPaths: checkedPaths) == .checked)

        let allChecked = Set(changes.map(\.path))
        #expect(tree[0].checkState(checkedPaths: allChecked) == .checked)
        #expect(tree[0].checkState(checkedPaths: []) == .unchecked)
    }

    @Test("GitRunner inspects status, log, workingDiff, and worktrees in temp repo")
    func gitRunnerTempRepoFlow() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gitwish-test-\(UUID().uuidString)")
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
        try "print(\"hello gitwish\")\n".write(to: fileURL, atomically: true, encoding: .utf8)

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
        #expect(commits[0].hasBody == false)

        let diff = try await runner.workingDiff(at: repoPath, filePath: "main.swift", status: .modified)
        #expect(diff.guardReason == nil)
        #expect(diff.leftContent.contains("hello"))
        #expect(diff.rightContent.contains("gitwish"))
        #expect(diff.unifiedDiff.contains("+print(\"hello gitwish\")"))

        let worktrees = await runner.listWorktrees(at: repoPath)
        #expect(worktrees.count == 1)
        #expect(worktrees[0].isMain == true)
    }

    @Test("GitRunner handles -z commitFiles with Chinese/space paths, multiline commitDetail, and log pagination")
    func gitRunnerCommitFilesUnicodeAndMultilineDetail() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gitwish-unicode-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let repoPath = tempDir.path
        try runSyncGit(["init"], in: repoPath)
        try runSyncGit(["config", "user.name", "Test User"], in: repoPath)
        try runSyncGit(["config", "user.email", "test@example.com"], in: repoPath)

        let chineseDir = tempDir.appendingPathComponent("中文目录")
        try FileManager.default.createDirectory(at: chineseDir, withIntermediateDirectories: true)
        let unicodeFile = chineseDir.appendingPathComponent("测试 文件.swift")
        try "let greeting = \"你好\"\n".write(to: unicodeFile, atomically: true, encoding: .utf8)
        try runSyncGit(["add", "."], in: repoPath)

        let multilineMsg = """
        feat: 支持多行提交信息与中文路径

        - 第一条详细说明
        - 第二条详细说明
          - 缩进子项
        """
        try runSyncGit(["commit", "-m", multilineMsg], in: repoPath)

        let secondFile = tempDir.appendingPathComponent("second.txt")
        try "two\n".write(to: secondFile, atomically: true, encoding: .utf8)
        try runSyncGit(["add", "second.txt"], in: repoPath)
        try runSyncGit(["commit", "-m", "chore: second commit"], in: repoPath)

        let runner = GitRunner()
        let page1 = try await runner.log(at: repoPath, limit: 1, skip: 0)
        #expect(page1.count == 1)
        #expect(page1[0].subject == "chore: second commit")
        #expect(page1[0].hasBody == false)

        let page2 = try await runner.log(at: repoPath, limit: 1, skip: 1)
        #expect(page2.count == 1)
        #expect(page2[0].subject == "feat: 支持多行提交信息与中文路径")
        #expect(page2[0].hasBody == true)

        let detail = try await runner.commitDetail(at: repoPath, commitHash: page2[0].hash)
        #expect(detail.subject == "feat: 支持多行提交信息与中文路径")
        #expect(detail.body.contains("- 第一条详细说明"))
        #expect(detail.body.contains("  - 缩进子项"))

        let files = try await runner.commitFiles(at: repoPath, commitHash: page2[0].hash)
        #expect(files.count == 1)
        #expect(files[0].path == "中文目录/测试 文件.swift")
        #expect(files[0].status == .added)

        let commitDiff = try await runner.commitFileDiff(
            at: repoPath,
            commitHash: page2[0].hash,
            filePath: files[0].path
        )
        #expect(commitDiff.guardReason == nil)
        #expect(commitDiff.rightContent.contains("你好"))

        let grepResults = try await runner.log(at: repoPath, limit: 10, skip: 0, grep: "中文路径")
        #expect(grepResults.count == 1)
        #expect(grepResults[0].hash == page2[0].hash)
    }

    @Test("GitRunner workingDiff guards binary, >1MB, long-line files and handles unborn HEAD & non-UTF8")
    func gitRunnerWorkingDiffGuardsAndEncodings() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gitwish-guards-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let repoPath = tempDir.path
        try runSyncGit(["init"], in: repoPath)

        // 1. Unborn HEAD newly staged file + empty file
        let newFile = tempDir.appendingPathComponent("new.swift")
        try "line1\nline2\n".write(to: newFile, atomically: true, encoding: .utf8)
        let emptyFile = tempDir.appendingPathComponent("empty.txt")
        try Data().write(to: emptyFile)
        try runSyncGit(["add", "new.swift", "empty.txt"], in: repoPath)

        let runner = GitRunner()
        let addedDiff = try await runner.workingDiff(at: repoPath, filePath: "new.swift", status: .added)
        #expect(addedDiff.guardReason == nil)
        #expect(addedDiff.leftContent.isEmpty)
        #expect(addedDiff.rightContent == "line1\nline2\n")
        #expect(addedDiff.rightHighlights[1] == .added)
        #expect(addedDiff.rightHighlights[2] == .added)

        let emptyDiff = try await runner.workingDiff(at: repoPath, filePath: "empty.txt", status: .added)
        #expect(emptyDiff.guardReason == nil)
        #expect(emptyDiff.rightContent == "")

        // 2. Binary file guard
        let binFile = tempDir.appendingPathComponent("image.bin")
        try Data([0x89, 0x50, 0x4E, 0x47, 0x00, 0x01, 0x02]).write(to: binFile)
        let binDiff = try await runner.workingDiff(at: repoPath, filePath: "image.bin", status: .untracked)
        #expect(binDiff.guardReason == .binary)

        // 3. Large >1MB file guard + forced 200KB preview
        let largeFile = tempDir.appendingPathComponent("big.log")
        let chunk = String(repeating: "log line 1234567890\n", count: 60_000) // ~1.2 MB
        try chunk.write(to: largeFile, atomically: true, encoding: .utf8)
        let largeDiff = try await runner.workingDiff(at: repoPath, filePath: "big.log", status: .untracked)
        if case let .tooLarge(bytes) = largeDiff.guardReason {
            #expect(bytes > GitRunner.maxDiffFileSizeBytes)
        } else {
            Issue.record("Expected .tooLarge guard reason")
        }

        let previewDiff = try await runner.workingDiff(
            at: repoPath,
            filePath: "big.log",
            status: .untracked,
            forcePreview: true
        )
        #expect(previewDiff.guardReason == nil)
        #expect(previewDiff.isTruncatedPreview == true)
        #expect(previewDiff.rightContent.utf8.count <= GitRunner.forcePreviewMaxBytes)

        // 4. Long single-line file guard (minified JS)
        let minifiedFile = tempDir.appendingPathComponent("bundle.min.js")
        try String(repeating: "a", count: 5000).write(to: minifiedFile, atomically: true, encoding: .utf8)
        let minDiff = try await runner.workingDiff(at: repoPath, filePath: "bundle.min.js", status: .untracked)
        if case let .longLine(maxLen) = minDiff.guardReason {
            #expect(maxLen == 5000)
        } else {
            Issue.record("Expected .longLine guard reason")
        }

        // 5. GB18030 non-UTF8 text decoding
        let gbFile = tempDir.appendingPathComponent("gbk.txt")
        let cfEnc = CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)
        let nsEnc = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(cfEnc))
        if let gbData = "中文GB18030内容\n".data(using: nsEnc) {
            try gbData.write(to: gbFile)
            let gbDiff = try await runner.workingDiff(at: repoPath, filePath: "gbk.txt", status: .untracked)
            #expect(gbDiff.guardReason == nil)
            #expect(gbDiff.detectedEncodingName == "GB18030")
            #expect(gbDiff.isNonUTF8 == true)
            #expect(gbDiff.rightContent.contains("中文GB18030内容"))
        }
    }

    @Test("AppState protects non-UTF-8 files from UTF-8 overwrite and syncs selection on cancelled navigation")
    @MainActor
    func appStateNonUTF8ReadOnlyAndUnsavedCancelGuard() async throws {
        let savedKey = "gitwish.savedRepoPaths"
        let drawerKey = "gitwish.showAIDrawer"
        let previousSaved = UserDefaults.standard.stringArray(forKey: savedKey)
        let previousDrawer = UserDefaults.standard.object(forKey: drawerKey)
        UserDefaults.standard.removeObject(forKey: savedKey)
        defer {
            if let previousSaved {
                UserDefaults.standard.set(previousSaved, forKey: savedKey)
            } else {
                UserDefaults.standard.removeObject(forKey: savedKey)
            }
            if let previousDrawer {
                UserDefaults.standard.set(previousDrawer, forKey: drawerKey)
            } else {
                UserDefaults.standard.removeObject(forKey: drawerKey)
            }
        }

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gitwish-nonutf8-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let repoPath = tempDir.path
        try runSyncGit(["init"], in: repoPath)

        let gbFile = tempDir.appendingPathComponent("legacy.txt")
        let cfEnc = CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)
        let nsEnc = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(cfEnc))
        let originalBytes = try #require("旧编码内容\n".data(using: nsEnc))
        try originalBytes.write(to: gbFile)

        let utf8File = tempDir.appendingPathComponent("utf8.txt")
        try "hello\n".write(to: utf8File, atomically: true, encoding: .utf8)

        let state = AppState()
        await state.addRepo(at: repoPath, selectAfterAdd: true, persist: false)

        // Open GB18030 file and verify edits/saves are blocked
        await state.openWorkingDiff(for: FileChange(path: "legacy.txt", status: .untracked))
        #expect(state.diffResult?.isNonUTF8 == true)
        state.updateEditedRightContent("attempted overwrite")
        #expect(state.hasUnsavedDiffEdits == false)
        let didSaveGB = await state.saveEditedRightContent()
        #expect(didSaveGB == false)
        let diskBytesAfter = try Data(contentsOf: gbFile)
        #expect(diskBytesAfter == originalBytes)

        // Open UTF-8 file, make unsaved edit, trigger guarded navigation, and cancel
        await state.openWorkingDiff(for: FileChange(path: "utf8.txt", status: .untracked))
        state.updateEditedRightContent("modified\n")
        #expect(state.hasUnsavedDiffEdits == true)

        var navigated = false
        let tokenBefore = state.selectionSyncToken
        state.requestNavigationWithUnsavedGuard {
            navigated = true
        }
        #expect(state.showUnsavedChangesAlert == true)
        state.cancelPendingNavigation()
        #expect(state.showUnsavedChangesAlert == false)
        #expect(navigated == false)
        #expect(state.selectionSyncToken == tokenBefore + 1)
    }

    @Test("GitRunner creates, lists, and switches branches")
    func gitRunnerBranchOperations() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gitwish-branch-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let repoPath = tempDir.path
        try runSyncGit(["init"], in: repoPath)
        try runSyncGit(["config", "user.name", "Test User"], in: repoPath)
        try runSyncGit(["config", "user.email", "test@example.com"], in: repoPath)

        try "init\n".write(to: tempDir.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        try runSyncGit(["add", "a.txt"], in: repoPath)
        try runSyncGit(["commit", "-m", "init"], in: repoPath)

        let runner = GitRunner()
        let initialBranch = await runner.currentBranch(at: repoPath)
        try await runner.createBranch(at: repoPath, name: "feature/mvp")
        #expect(await runner.currentBranch(at: repoPath) == "feature/mvp")

        let branches = await runner.listBranches(at: repoPath)
        #expect(branches.contains { $0.name == "feature/mvp" && $0.isCurrent })
        #expect(branches.contains { $0.name == initialBranch && !$0.isCurrent })

        if let original = branches.first(where: { $0.name == initialBranch }) {
            try await runner.switchBranch(at: repoPath, branch: original)
            #expect(await runner.currentBranch(at: repoPath) == initialBranch)
        }
    }

    @Test("GitRunner.listBranches populates worktreePath only for branches checked out in other worktrees")
    func listBranchesPopulatesWorktreePath() async throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("GitWishWorktreeBranches-\(UUID().uuidString)")
        let repoURL = tempRoot.appendingPathComponent("main-repo")
        let worktreeURL = tempRoot.appendingPathComponent("wt-feature")
        try FileManager.default.createDirectory(at: repoURL, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let repoPath = repoURL.path
        let wtPath = worktreeURL.path
        try runSyncGit(["init"], in: repoPath)
        try runSyncGit(["config", "user.name", "Test User"], in: repoPath)
        try runSyncGit(["config", "user.email", "test@example.com"], in: repoPath)

        try "init\n".write(to: repoURL.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        try runSyncGit(["add", "a.txt"], in: repoPath)
        try runSyncGit(["commit", "-m", "init"], in: repoPath)

        try runSyncGit(["branch", "feature/plain"], in: repoPath)
        try runSyncGit(["worktree", "add", "-b", "feature/wt", wtPath], in: repoPath)

        let runner = GitRunner()
        let initialBranch = await runner.currentBranch(at: repoPath)
        let branches = await runner.listBranches(at: repoPath)

        let currentInfo = try #require(branches.first(where: { $0.name == initialBranch }))
        #expect(currentInfo.isCurrent)
        #expect(currentInfo.worktreePath == nil)

        let plainInfo = try #require(branches.first(where: { $0.name == "feature/plain" }))
        #expect(!plainInfo.isCurrent)
        #expect(plainInfo.worktreePath == nil)

        let wtInfo = try #require(branches.first(where: { $0.name == "feature/wt" }))
        #expect(!wtInfo.isCurrent)
        let reportedWTPath = try #require(wtInfo.worktreePath)
        let resolvedReported = URL(fileURLWithPath: reportedWTPath).resolvingSymlinksInPath().standardizedFileURL.path
        let resolvedExpected = URL(fileURLWithPath: wtPath).resolvingSymlinksInPath().standardizedFileURL.path
        #expect(resolvedReported == resolvedExpected)
    }

    @Test("AppState.switchBranch switches directly to the linked worktree when branch is already checked out")
    @MainActor
    func switchBranchNavigatesToLinkedWorktree() async throws {
        let savedKey = "gitwish.savedRepoPaths"
        let workspaceMapKey = "gitwish.savedRepoWorkspaceRoots"
        let drawerKey = "gitwish.showAIDrawer"
        let previousSaved = UserDefaults.standard.stringArray(forKey: savedKey)
        let previousWorkspaceMap = UserDefaults.standard.dictionary(forKey: workspaceMapKey)
        let previousDrawer = UserDefaults.standard.object(forKey: drawerKey)
        UserDefaults.standard.removeObject(forKey: savedKey)
        UserDefaults.standard.removeObject(forKey: workspaceMapKey)
        defer {
            if let previousSaved {
                UserDefaults.standard.set(previousSaved, forKey: savedKey)
            } else {
                UserDefaults.standard.removeObject(forKey: savedKey)
            }
            if let previousWorkspaceMap {
                UserDefaults.standard.set(previousWorkspaceMap, forKey: workspaceMapKey)
            } else {
                UserDefaults.standard.removeObject(forKey: workspaceMapKey)
            }
            if let previousDrawer {
                UserDefaults.standard.set(previousDrawer, forKey: drawerKey)
            } else {
                UserDefaults.standard.removeObject(forKey: drawerKey)
            }
        }

        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("GitWishSwitchWorktree-\(UUID().uuidString)")
        let repoURL = tempRoot.appendingPathComponent("main-repo")
        let wtExistingURL = tempRoot.appendingPathComponent("wt-existing")
        let wtUnregisteredURL = tempRoot.appendingPathComponent("wt-unregistered")
        try FileManager.default.createDirectory(at: repoURL, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let repoPath = repoURL.path
        try runSyncGit(["init"], in: repoPath)
        try runSyncGit(["config", "user.name", "Test User"], in: repoPath)
        try runSyncGit(["config", "user.email", "test@example.com"], in: repoPath)
        try "init\n".write(to: repoURL.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        try runSyncGit(["add", "a.txt"], in: repoPath)
        try runSyncGit(["commit", "-m", "init"], in: repoPath)
        try runSyncGit(["worktree", "add", "-b", "feature/existing", wtExistingURL.path], in: repoPath)

        let state = AppState()
        _ = await state.addRepo(at: repoPath, selectAfterAdd: true, persist: false)
        await state.loadBranches()

        // Case 1: Worktree is already registered in state.repos
        let existingBranch = try #require(state.branches.first(where: { $0.name == "feature/existing" }))
        #expect(existingBranch.worktreePath != nil)
        await state.switchBranch(existingBranch)

        #expect(state.errorMessage == nil)
        #expect(state.statusBanner == "已切换到 Worktree：feature/existing")
        let activeAfterExisting = try #require(state.activeRepo)
        let resolvedActive1 = URL(fileURLWithPath: activeAfterExisting.path).resolvingSymlinksInPath().standardizedFileURL.path
        let resolvedWT1 = URL(fileURLWithPath: wtExistingURL.path).resolvingSymlinksInPath().standardizedFileURL.path
        #expect(resolvedActive1 == resolvedWT1)
        #expect(state.isBranchLoading == false)

        // Case 2: Worktree was created externally and is not yet in state.repos
        try runSyncGit(["worktree", "add", "-b", "feature/unregistered", wtUnregisteredURL.path], in: repoPath)
        await state.loadBranches()
        let unregisteredBranch = try #require(state.branches.first(where: { $0.name == "feature/unregistered" }))
        #expect(unregisteredBranch.worktreePath != nil)
        await state.switchBranch(unregisteredBranch)

        #expect(state.errorMessage == nil)
        #expect(state.statusBanner == "已切换到 Worktree：feature/unregistered")
        let activeAfterUnreg = try #require(state.activeRepo)
        let resolvedActive2 = URL(fileURLWithPath: activeAfterUnreg.path).resolvingSymlinksInPath().standardizedFileURL.path
        let resolvedWT2 = URL(fileURLWithPath: wtUnregisteredURL.path).resolvingSymlinksInPath().standardizedFileURL.path
        #expect(resolvedActive2 == resolvedWT2)
        #expect(state.isBranchLoading == false)
    }

    @Test("AppState.refreshWorktreesForAllRepos syncs newly added and removed worktrees")
    @MainActor
    func refreshWorktreesSyncsAddedAndRemovedWorktrees() async throws {
        let savedKey = "gitwish.savedRepoPaths"
        let workspaceMapKey = "gitwish.savedRepoWorkspaceRoots"
        let drawerKey = "gitwish.showAIDrawer"
        let previousSaved = UserDefaults.standard.stringArray(forKey: savedKey)
        let previousWorkspaceMap = UserDefaults.standard.dictionary(forKey: workspaceMapKey)
        let previousDrawer = UserDefaults.standard.object(forKey: drawerKey)
        UserDefaults.standard.removeObject(forKey: savedKey)
        UserDefaults.standard.removeObject(forKey: workspaceMapKey)
        defer {
            if let previousSaved {
                UserDefaults.standard.set(previousSaved, forKey: savedKey)
            } else {
                UserDefaults.standard.removeObject(forKey: savedKey)
            }
            if let previousWorkspaceMap {
                UserDefaults.standard.set(previousWorkspaceMap, forKey: workspaceMapKey)
            } else {
                UserDefaults.standard.removeObject(forKey: workspaceMapKey)
            }
            if let previousDrawer {
                UserDefaults.standard.set(previousDrawer, forKey: drawerKey)
            } else {
                UserDefaults.standard.removeObject(forKey: drawerKey)
            }
        }

        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("GitWishRefreshWorktrees-\(UUID().uuidString)")
        let repoURL = tempRoot.appendingPathComponent("main-repo")
        let wt1URL = tempRoot.appendingPathComponent("wt-one")
        let wt2URL = tempRoot.appendingPathComponent("wt-two")
        try FileManager.default.createDirectory(at: repoURL, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let repoPath = repoURL.path
        try runSyncGit(["init"], in: repoPath)
        try runSyncGit(["config", "user.name", "Test User"], in: repoPath)
        try runSyncGit(["config", "user.email", "test@example.com"], in: repoPath)
        try "init\n".write(to: repoURL.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        try runSyncGit(["add", "a.txt"], in: repoPath)
        try runSyncGit(["commit", "-m", "init"], in: repoPath)

        let state = AppState()
        let mainRepoID = try #require(await state.addRepo(at: repoPath, selectAfterAdd: true, persist: false))
        #expect(state.repos.filter { $0.isWorktree && $0.parentRepoPath == mainRepoID }.isEmpty)

        // Externally add two new worktrees
        try runSyncGit(["worktree", "add", "-b", "feature/one", wt1URL.path], in: repoPath)
        try runSyncGit(["worktree", "add", "-b", "feature/two", wt2URL.path], in: repoPath)

        await state.refreshWorktreesForAllRepos()

        let resolvedWT1 = URL(fileURLWithPath: wt1URL.path).resolvingSymlinksInPath().standardizedFileURL.path
        let resolvedWT2 = URL(fileURLWithPath: wt2URL.path).resolvingSymlinksInPath().standardizedFileURL.path
        let syncedAfterAdd = state.repos.filter { $0.isWorktree && $0.parentRepoPath == mainRepoID }
        #expect(syncedAfterAdd.count == 2)
        let syncedPathsAfterAdd = Set(syncedAfterAdd.map {
            URL(fileURLWithPath: $0.path).resolvingSymlinksInPath().standardizedFileURL.path
        })
        #expect(syncedPathsAfterAdd == Set([resolvedWT1, resolvedWT2]))

        // Externally remove one worktree
        try runSyncGit(["worktree", "remove", "--force", wt1URL.path], in: repoPath)

        await state.refreshWorktreesForAllRepos()

        let syncedAfterRemove = state.repos.filter { $0.isWorktree && $0.parentRepoPath == mainRepoID }
        #expect(syncedAfterRemove.count == 1)
        let remainingPath = URL(fileURLWithPath: syncedAfterRemove[0].path).resolvingSymlinksInPath().standardizedFileURL.path
        #expect(remainingPath == resolvedWT2)
        #expect(state.isRefreshingWorktrees == false)
    }

    @Test("AppState batch-imports multiple folders and parent directories containing child repos")
    @MainActor
    func appStateBatchImportMultipleFolders() async throws {
        let savedKey = "gitwish.savedRepoPaths"
        let workspaceMapKey = "gitwish.savedRepoWorkspaceRoots"
        let drawerKey = "gitwish.showAIDrawer"
        let previousSaved = UserDefaults.standard.stringArray(forKey: savedKey)
        let previousWorkspaceMap = UserDefaults.standard.dictionary(forKey: workspaceMapKey)
        let previousDrawer = UserDefaults.standard.object(forKey: drawerKey)
        UserDefaults.standard.removeObject(forKey: savedKey)
        UserDefaults.standard.removeObject(forKey: workspaceMapKey)
        defer {
            if let previousSaved {
                UserDefaults.standard.set(previousSaved, forKey: savedKey)
            } else {
                UserDefaults.standard.removeObject(forKey: savedKey)
            }
            if let previousWorkspaceMap {
                UserDefaults.standard.set(previousWorkspaceMap, forKey: workspaceMapKey)
            } else {
                UserDefaults.standard.removeObject(forKey: workspaceMapKey)
            }
            if let previousDrawer {
                UserDefaults.standard.set(previousDrawer, forKey: drawerKey)
            } else {
                UserDefaults.standard.removeObject(forKey: drawerKey)
            }
        }

        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("gitwish-batch-\(UUID().uuidString)")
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

    @Test("GitRunner.commitDiffContext collects tracked diff, untracked content, and amend context")
    func gitRunnerCommitDiffContext() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gitwish-diffctx-\(UUID().uuidString)")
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

    @Test("GitRunner.commitDiffContext omits low-value diffs while keeping summary stats and compacts headers")
    func gitRunnerCommitDiffContextSlimming() async throws {
        #expect(GitRunner.isLowValueForCommitMessage("package-lock.json"))
        #expect(GitRunner.isLowValueForCommitMessage("Package.resolved"))
        #expect(GitRunner.isLowValueForCommitMessage("Sources/App.css"))
        #expect(GitRunner.isLowValueForCommitMessage("Tests/GitWishTests/FooTests.swift"))
        #expect(GitRunner.isLowValueForCommitMessage("web/app.min.js"))
        #expect(GitRunner.isLowValueForCommitMessage("assets/logo.png"))
        #expect(!GitRunner.isLowValueForCommitMessage("Sources/GitWish/State/AppState.swift"))

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gitwish-diffslim-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let repoPath = tempDir.path
        try runSyncGit(["init"], in: repoPath)
        try runSyncGit(["config", "user.name", "Test User"], in: repoPath)
        try runSyncGit(["config", "user.email", "test@example.com"], in: repoPath)

        try FileManager.default.createDirectory(at: tempDir.appendingPathComponent("Sources"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: tempDir.appendingPathComponent("Tests"), withIntermediateDirectories: true)

        let coreURL = tempDir.appendingPathComponent("Sources/Core.swift")
        let cssURL = tempDir.appendingPathComponent("Sources/style.css")
        let testURL = tempDir.appendingPathComponent("Tests/CoreTests.swift")
        let lockURL = tempDir.appendingPathComponent("package-lock.json")

        try "line1\nline2\nline3\nline4\nline5\nfunc run() {}\n".write(to: coreURL, atomically: true, encoding: .utf8)
        try ".btn { color: red; }\n".write(to: cssURL, atomically: true, encoding: .utf8)
        try "func testRun() {}\n".write(to: testURL, atomically: true, encoding: .utf8)
        try "{\"lock\": 1}\n".write(to: lockURL, atomically: true, encoding: .utf8)
        try runSyncGit(["add", "."], in: repoPath)
        try runSyncGit(["commit", "-m", "chore: seed"], in: repoPath)

        try "line1\nline2\nline3\nline4\nline5\nfunc run() { print(\"ok\") }\n".write(to: coreURL, atomically: true, encoding: .utf8)
        try ".btn { color: blue; }\n".write(to: cssURL, atomically: true, encoding: .utf8)
        try "func testRun() { assert(true) }\n".write(to: testURL, atomically: true, encoding: .utf8)
        try "{\"lock\": 2}\n".write(to: lockURL, atomically: true, encoding: .utf8)

        let runner = GitRunner()
        let ctx = try await runner.commitDiffContext(
            at: repoPath,
            files: [
                FileChange(path: "Sources/Core.swift", status: .modified, isChecked: true),
                FileChange(path: "Sources/style.css", status: .modified, isChecked: true),
                FileChange(path: "Tests/CoreTests.swift", status: .modified, isChecked: true),
                FileChange(path: "package-lock.json", status: .modified, isChecked: true)
            ],
            amend: false
        )

        // All files appear in summary with stats; low-value files are marked omitted.
        #expect(ctx.diffText.contains("Sources/Core.swift (+1/-1)"))
        #expect(ctx.diffText.contains("Sources/style.css (+1/-1) [diff omitted]"))
        #expect(ctx.diffText.contains("Tests/CoreTests.swift (+1/-1) [diff omitted]"))
        #expect(ctx.diffText.contains("package-lock.json (+1/-1) [diff omitted]"))

        // Core diff is compacted and present; low-value diffs are excluded.
        #expect(ctx.diffText.contains("=== Sources/Core.swift ==="))
        #expect(!ctx.diffText.contains("diff --git"))
        #expect(!ctx.diffText.contains("index "))
        #expect(ctx.diffText.contains("+func run() { print(\"ok\") }"))
        #expect(!ctx.diffText.contains("color: blue"))
        #expect(!ctx.diffText.contains("assert(true)"))
        #expect(!ctx.diffText.contains("\"lock\": 2"))

        // Unified=1 trims distant unchanged lines.
        #expect(!ctx.diffText.contains("line1"))

        // Hard limit is enforced.
        let truncated = try await runner.commitDiffContext(
            at: repoPath,
            files: [FileChange(path: "Sources/Core.swift", status: .modified, isChecked: true)],
            amend: false,
            maxChars: 120
        )
        #expect(truncated.diffText.count <= 120)
        #expect(truncated.diffText.contains("[diff truncated]"))
    }

    @Test("AppState.refreshActiveRepo picks up external edits and preserves unsaved diff edits")
    @MainActor
    func appStateRefreshPicksUpExternalEditsAndPreservesUnsavedEdits() async throws {
        let savedKey = "gitwish.savedRepoPaths"
        let drawerKey = "gitwish.showAIDrawer"
        let previousSaved = UserDefaults.standard.stringArray(forKey: savedKey)
        let previousDrawer = UserDefaults.standard.object(forKey: drawerKey)
        UserDefaults.standard.removeObject(forKey: savedKey)
        defer {
            if let previousSaved {
                UserDefaults.standard.set(previousSaved, forKey: savedKey)
            } else {
                UserDefaults.standard.removeObject(forKey: savedKey)
            }
            if let previousDrawer {
                UserDefaults.standard.set(previousDrawer, forKey: drawerKey)
            } else {
                UserDefaults.standard.removeObject(forKey: drawerKey)
            }
        }

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gitwish-refresh-\(UUID().uuidString)")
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

    @Test("FileTypeIcon recognizes common source, config, and special filenames")
    func fileTypeIconRecognition() {
        #expect(FileTypeIcon.descriptor(for: "Sources/App.swift").language == .swift)
        #expect(FileTypeIcon.descriptor(for: "web/index.tsx").language == .typescript)
        #expect(FileTypeIcon.descriptor(for: "scripts/train.py").language == .python)
        #expect(FileTypeIcon.descriptor(for: "package.json").language == .json)
        #expect(FileTypeIcon.descriptor(for: "README.md").language == .markdown)
        #expect(FileTypeIcon.descriptor(for: "Dockerfile").symbolName == "shippingbox.fill")
        #expect(FileTypeIcon.descriptor(for: "package-lock.json").symbolName == "lock.doc.fill")
        #expect(FileTypeIcon.descriptor(for: "unknown.bin").language == .plain)
    }

    @Test("SyntaxHighlighter tokenizes Swift, JSON, Markdown and skips >250KB files")
    func syntaxHighlighterTokenizationAndSizeGuard() {
        let swiftCode = """
        // Comment
        struct Demo {
            let count = 42
            let title = "hello"
        }
        """
        let swiftTokens = SyntaxHighlighter.tokenize(text: swiftCode, language: .swift)
        #expect(swiftTokens.contains { $0.kind == .comment })
        #expect(swiftTokens.contains { $0.kind == .keyword })
        #expect(swiftTokens.contains { $0.kind == .number })
        #expect(swiftTokens.contains { $0.kind == .string })

        let jsonText = #"{"enabled": true, "count": 10}"#
        let jsonTokens = SyntaxHighlighter.tokenize(text: jsonText, language: .json)
        #expect(jsonTokens.contains { $0.kind == .functionOrProperty })
        #expect(jsonTokens.contains { $0.kind == .keyword })
        #expect(jsonTokens.contains { $0.kind == .number })

        let mdText = "# Heading\nUse `code` here https://example.com\n"
        let mdTokens = SyntaxHighlighter.tokenize(text: mdText, language: .markdown)
        #expect(mdTokens.contains { $0.kind == .heading })
        #expect(mdTokens.contains { $0.kind == .string })
        #expect(mdTokens.contains { $0.kind == .url })

        let oversized = String(repeating: "let x = 1\n", count: 30_000)
        #expect(oversized.utf8.count > SyntaxHighlighter.maxHighlightBytes)
        #expect(SyntaxHighlighter.tokenize(text: oversized, language: .swift).isEmpty)
    }

    @Test("SyntaxHighlighter matches Xcode semantic tokens and protects strings & comments")
    func syntaxHighlighterXcodeTokensAndProtectedRanges() {
        let swiftSample = """
        // MARK: - Main Section
        // struct FakeInComment func 999
        #if DEBUG
        @MainActor
        struct DemoModel {
            let title: String = "struct FakeInString func 123"
            func computeTotal() -> Int {
                return title.count
            }
        }
        #endif
        """
        let nsSample = swiftSample as NSString
        let tokens = SyntaxHighlighter.tokenize(text: swiftSample, language: .swift)

        func tokenKind(for substring: String) -> SyntaxTokenKind? {
            let range = nsSample.range(of: substring)
            guard range.location != NSNotFound else { return nil }
            return tokens.first(where: { NSIntersectionRange($0.range, range).length > 0 })?.kind
        }

        #expect(tokenKind(for: "// MARK: - Main Section") == .markComment)
        #expect(tokenKind(for: "FakeInComment") == .comment)
        #expect(tokenKind(for: "FakeInString") == .string)
        #expect(tokenKind(for: "#if DEBUG") == .preprocessor)
        #expect(tokenKind(for: "@MainActor") == .attribute)
        #expect(tokenKind(for: "DemoModel") == .typeDeclaration)
        #expect(tokenKind(for: "computeTotal") == .funcDeclaration)
        #expect(tokenKind(for: "String") == .systemType)
        #expect(tokenKind(for: "Int") == .systemType)
        #expect(tokenKind(for: "count") == .functionOrProperty)

        // Ensure no keyword/number token ever overlaps inside the string or comment ranges
        let commentRange = nsSample.range(of: "// struct FakeInComment func 999")
        let stringRange = nsSample.range(of: "\"struct FakeInString func 123\"")
        let overlappingComment = tokens.filter { NSIntersectionRange($0.range, commentRange).length > 0 }
        let overlappingString = tokens.filter { NSIntersectionRange($0.range, stringRange).length > 0 }
        #expect(overlappingComment.count == 1 && overlappingComment[0].kind == .comment)
        #expect(overlappingString.count == 1 && overlappingString[0].kind == .string)
    }

    @Test("DiffParser, FileTypeIcon, SyntaxHighlighter, and LineIndex stay well under 100 MB footprint")
    func memoryBudgetUnder100MB() {
        let sampleLeft = String(repeating: "let oldValue = 123 // old\n", count: 400)
        let sampleRight = String(repeating: "let newValue = 456 // new\n", count: 400)
        for idx in 0..<20 {
            _ = FileTypeIcon.descriptor(for: "Sources/File\(idx).swift")
            _ = DiffParser.buildSideBySide(leftContent: sampleLeft, rightContent: sampleRight, unifiedDiff: "")
            _ = SyntaxHighlighter.tokenize(text: sampleRight, language: .swift)
            _ = LineIndex(text: sampleRight)
        }
        let footprintMB = MemoryMonitor.currentMemoryMB()
        #expect(footprintMB > 0)
        #expect(footprintMB < 100.0)
    }

    @Test("SideBySideDiffView lays out both panes visibly and accepts text input in NSWindow")
    @MainActor
    func sideBySideDiffViewLayoutAndEditingInWindow() async throws {
        _ = NSApplication.shared
        let diff = DiffParser.buildSideBySide(
            leftContent: "let a = 1\n",
            rightContent: "let a = 2\n",
            unifiedDiff: ""
        )
        var latestText = ""
        let view = SideBySideDiffView(
            diffResult: diff,
            filePath: "test.swift",
            isEditable: true,
            displayMode: .sideBySide,
            fontSize: XcodeTheme.defaultCodeFontSize,
            clearToken: 0,
            scrollTarget: nil
        ) { updated in
            latestText = updated
        }
        .frame(width: 800, height: 500)

        let hosting = NSHostingView(rootView: view)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 800, height: 500),
            styleMask: [.titled, .resizable],
            backing: .buffered,
            defer: false
        )
        window.contentView = hosting
        window.layoutIfNeeded()
        // Yield to main runloop so DispatchQueue.main.async split positioning runs
        try await Task.sleep(for: .milliseconds(100))
        window.layoutIfNeeded()

        func findViews<T: NSView>(of type: T.Type, in root: NSView) -> [T] {
            var res: [T] = []
            if let t = root as? T { res.append(t) }
            for sub in root.subviews { res.append(contentsOf: findViews(of: type, in: sub)) }
            return res
        }

        let splits = findViews(of: BalancedDiffSplitView.self, in: hosting)
        #expect(splits.count == 1)
        let split = try #require(splits.first)

        let textViews = findViews(of: NSTextView.self, in: split)
        #expect(textViews.count == 2)

        let rightTV = textViews[1]
        #expect(split.frame.width >= 700)
        #expect(split.arrangedSubviews[0].frame.width >= 180)
        #expect(split.arrangedSubviews[1].frame.width >= 180)
        #expect(rightTV.frame.width >= 180)
        #expect(rightTV.frame.height >= 200)
        #expect(rightTV.isEditable == true)

        let becameFirst = window.makeFirstResponder(rightTV)
        #expect(becameFirst == true)

        rightTV.insertText("// typed\n", replacementRange: NSRange(location: 0, length: 0))
        #expect(rightTV.string.hasPrefix("// typed\n"))
        #expect(latestText.hasPrefix("// typed\n"))

        // Switch to single-column (.unified) mode on an editable working file and verify it remains full-width & editable
        var unifiedEdited = ""
        let unifiedView = SideBySideDiffView(
            diffResult: diff,
            filePath: "test.swift",
            isEditable: true,
            displayMode: .unified,
            fontSize: XcodeTheme.defaultCodeFontSize,
            clearToken: 0,
            scrollTarget: nil
        ) { updated in
            unifiedEdited = updated
        }
        .frame(width: 800, height: 500)
        hosting.rootView = unifiedView
        window.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(80))
        window.layoutIfNeeded()

        #expect(split.isHidden == false)
        #expect(split.arrangedSubviews[0].isHidden == true)
        #expect(split.arrangedSubviews[1].isHidden == false)
        #expect(rightTV.isEditable == true)
        rightTV.insertText("// unified-edit\n", replacementRange: NSRange(location: 0, length: 0))
        #expect(unifiedEdited.hasPrefix("// unified-edit\n"))

        // Also verify full MainView T-layout in a 1440x880 NSWindow (no permanent sidebar)
        PersistentSplitDefaults.clearAllSavedLayouts()
        let appState = AppState(autoLoadSavedRepos: false)
        appState.showBottomPanel = true
        appState.activeBottomPanel = .gitLog
        let repoPath = "/Volumes/MacMini512GSSD/CODE/vibegit"
        await appState.addRepo(at: repoPath, selectAfterAdd: true, persist: false)
        // Verify latest commit metadata was preloaded without overwriting working tree diff
        #expect(appState.selectedCommitID != nil)
        #expect(appState.selectedCommitDetail != nil)
        if !appState.workingChanges.isEmpty {
            if case .workingFile = appState.diffTarget {
                // Working diff preserved!
            } else {
                Issue.record("Expected workingFile diffTarget to be preserved after commit metadata preload")
            }
        }

        let mainHosting = NSHostingView(rootView: MainView().environment(appState).frame(width: 1440, height: 880))
        let mainWindow = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1440, height: 880),
            styleMask: [.titled, .resizable],
            backing: .buffered,
            defer: false
        )
        mainWindow.contentView = mainHosting
        mainWindow.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(300))
        mainWindow.layoutIfNeeded()
        mainWindow.displayIfNeeded()

        let mainSplits = findViews(of: BalancedDiffSplitView.self, in: mainHosting)
        #expect(mainSplits.count == 1)
        if let ms = mainSplits.first {
            // Without permanent sidebar at 1440px wide (commit 290), Diff should get ~1149px!
            #expect(ms.frame.width >= 1050)
            #expect(ms.arrangedSubviews[0].frame.width >= 450)
            #expect(ms.arrangedSubviews[1].frame.width >= 450)
        }
    }

    @Test("PersistentSplitDefaults saves, loads, and clears split positions")
    func persistentSplitDefaultsRoundTrip() {
        let testKey = "test.unit.split"
        defer { PersistentSplitDefaults.clearAllSavedLayouts() }

        PersistentSplitDefaults.savePositions([185.0, 475.0], for: testKey)
        let loaded = PersistentSplitDefaults.loadPositions(for: testKey)
        #expect(loaded == [185.0, 475.0])

        PersistentSplitDefaults.clearAllSavedLayouts()
        #expect(PersistentSplitDefaults.loadPositions(for: testKey) == nil)
    }

    @Test("DiffParser computes inline word diffs and skips lines over 500 chars")
    func diffParserInlineWordDiff() {
        let oldLine = "let timeout = 30 // old comment"
        let newLine = "let timeout = 60 // new comment"
        let result = DiffParser.computeInlineWordDiff(oldLine: oldLine, newLine: newLine)
        #expect(!result.oldRanges.isEmpty)
        #expect(!result.newRanges.isEmpty)

        let oldNS = oldLine as NSString
        let newNS = newLine as NSString
        let oldChanged = result.oldRanges.map { oldNS.substring(with: $0) }
        let newChanged = result.newRanges.map { newNS.substring(with: $0) }
        #expect(oldChanged.contains("30"))
        #expect(oldChanged.contains("old"))
        #expect(newChanged.contains("60"))
        #expect(newChanged.contains("new"))

        // Lines > 500 chars should be skipped for performance
        let longA = String(repeating: "a", count: 550)
        let longB = String(repeating: "b", count: 550)
        let skipped = DiffParser.computeInlineWordDiff(oldLine: longA, newLine: longB)
        #expect(skipped.oldRanges.isEmpty && skipped.newRanges.isEmpty)
    }

    @Test("DiffParser maps scroll lines piecewise-linearly across large Hunk insertions")
    func diffParserScrollAnchorMapping() {
        // Simulate a hunk inserting 50 lines at line 20
        let hunk = DiffHunk(
            id: 0,
            header: "@@ -20,2 +20,52 @@",
            oldStart: 20,
            oldCount: 2,
            newStart: 20,
            newCount: 52,
            rawPatch: "",
            lines: []
        )
        let anchors = DiffParser.buildScrollAnchors(from: [hunk])
        // Before hunk: 1:1
        #expect(DiffParser.mapLine(10, fromLeft: true, anchors: anchors) == 10.0)
        // Start of hunk: 20 -> 20
        #expect(DiffParser.mapLine(20, fromLeft: true, anchors: anchors) == 20.0)
        // End of hunk: left 22 -> right 72
        #expect(DiffParser.mapLine(22, fromLeft: true, anchors: anchors) == 72.0)
        // After hunk: left 30 -> right 80 (+50 offset preserved)
        #expect(DiffParser.mapLine(30, fromLeft: true, anchors: anchors) == 80.0)
        // Reverse direction: right 80 -> left 30
        #expect(DiffParser.mapLine(80, fromLeft: false, anchors: anchors) == 30.0)
    }

    @Test("GitRunner.undoLastCommitSoft restores message and guards root commit")
    func gitRunnerUndoLastCommitSoft() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gitwish-undo-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let repoPath = tempDir.path
        try runSyncGit(["init"], in: repoPath)
        try runSyncGit(["config", "user.name", "Test User"], in: repoPath)
        try runSyncGit(["config", "user.email", "test@example.com"], in: repoPath)

        let fileA = tempDir.appendingPathComponent("a.txt")
        try "v1\n".write(to: fileA, atomically: true, encoding: .utf8)
        try runSyncGit(["add", "a.txt"], in: repoPath)
        try runSyncGit(["commit", "-m", "first commit"], in: repoPath)

        let runner = GitRunner()
        // Root commit cannot be undone
        await #expect(throws: GitError.self) {
            _ = try await runner.undoLastCommitSoft(at: repoPath)
        }

        // Second commit can be soft-undone, preserving changes and returning message
        try "v2\n".write(to: fileA, atomically: true, encoding: .utf8)
        try runSyncGit(["add", "a.txt"], in: repoPath)
        try runSyncGit(["commit", "-m", "second commit\n\ndetails here"], in: repoPath)

        let restored = try await runner.undoLastCommitSoft(at: repoPath)
        #expect(restored == "second commit\n\ndetails here")
        let commitsAfter = try await runner.log(at: repoPath, limit: 10)
        #expect(commitsAfter.count == 1)
        #expect(commitsAfter[0].subject == "first commit")
        let changesAfter = try await runner.status(at: repoPath)
        #expect(changesAfter.count == 1)
        #expect(changesAfter[0].path == "a.txt")
    }

    @Test("GitRunner.statusWithGuard collapses untracked directories when exceeding threshold")
    func gitRunnerStatusWithGuardCollapsesUntracked() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gitwish-statusguard-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let repoPath = tempDir.path
        try runSyncGit(["init"], in: repoPath)

        let bulkDir = tempDir.appendingPathComponent("fake_node_modules")
        try FileManager.default.createDirectory(at: bulkDir, withIntermediateDirectories: true)
        for i in 0..<12 {
            try "x".write(to: bulkDir.appendingPathComponent("f\(i).js"), atomically: true, encoding: .utf8)
        }

        let runner = GitRunner()
        let result = try await runner.statusWithGuard(at: repoPath, maxUntrackedFiles: 5)
        #expect(result.collapsedUntrackedDirs == true)
        #expect(result.changes.count == 1)
        #expect(result.changes[0].path == "fake_node_modules/")
    }

    @MainActor
    @Test("Bottom panel mode switches between Git Log and Terminal cleanly")
    func testBottomPanelToggle() async throws {
        let appState = AppState()
        appState.showBottomPanel = true
        appState.activeBottomPanel = .gitLog
        #expect(appState.isGitLogVisible == true)
        #expect(appState.isTerminalVisible == false)

        // Switching from Git Log to Terminal keeps panel visible and spawns initial tab
        appState.toggleBottomPanel(.terminal)
        #expect(appState.showBottomPanel == true)
        #expect(appState.isTerminalVisible == true)
        #expect(appState.isGitLogVisible == false)
        #expect(appState.terminalManager.tabs(for: appState.activeTerminalRepoKey).count == 1)

        // Clicking Terminal again hides the bottom panel while preserving the session
        appState.toggleBottomPanel(.terminal)
        #expect(appState.showBottomPanel == false)
        #expect(appState.isTerminalVisible == false)
        #expect(appState.terminalManager.tabs(for: appState.activeTerminalRepoKey).count == 1)

        // Switching back to Git Log shows Git Log
        appState.toggleBottomPanel(.gitLog)
        #expect(appState.showBottomPanel == true)
        #expect(appState.isGitLogVisible == true)

        appState.terminateAllTerminals()
    }

    @Test("SideBySideDiffView updates editor backgrounds when window switches from dark to light and opens a new file")
    @MainActor
    func sideBySideDiffViewUpdatesBackgroundOnLightSwitch() async throws {
        _ = NSApplication.shared
        let firstDiff = DiffParser.buildSideBySide(
            leftContent: "let a = 1\n",
            rightContent: "let a = 2\n",
            unifiedDiff: ""
        )
        let secondDiff = DiffParser.buildSideBySide(
            leftContent: "let b = 1\n",
            rightContent: "let b = 3\n",
            unifiedDiff: ""
        )

        let initialView = SideBySideDiffView(
            diffResult: firstDiff,
            filePath: "first.swift",
            isEditable: true,
            displayMode: .sideBySide,
            fontSize: XcodeTheme.defaultCodeFontSize,
            clearToken: 0,
            scrollTarget: nil
        ) { _ in }
        .frame(width: 800, height: 500)

        let hosting = NSHostingView(rootView: initialView)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 800, height: 500),
            styleMask: [.titled, .resizable],
            backing: .buffered,
            defer: false
        )
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = hosting
        window.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(80))
        window.layoutIfNeeded()

        func findViews<T: NSView>(of type: T.Type, in root: NSView) -> [T] {
            var res: [T] = []
            if let t = root as? T { res.append(t) }
            for sub in root.subviews { res.append(contentsOf: findViews(of: type, in: sub)) }
            return res
        }

        let textViews = findViews(of: NSTextView.self, in: hosting)
        #expect(textViews.count == 3)
        for tv in textViews {
            #expect(tv.backgroundColor == XcodeTheme.editorBackgroundColor(isDark: true))
        }

        // Switch window to Light mode and simultaneously load a new file
        window.appearance = NSAppearance(named: .aqua)
        let updatedView = SideBySideDiffView(
            diffResult: secondDiff,
            filePath: "second.swift",
            isEditable: true,
            displayMode: .sideBySide,
            fontSize: XcodeTheme.defaultCodeFontSize,
            clearToken: 0,
            scrollTarget: nil
        ) { _ in }
        .frame(width: 800, height: 500)

        hosting.rootView = updatedView
        window.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(80))
        window.layoutIfNeeded()

        for tv in textViews {
            #expect(tv.backgroundColor == XcodeTheme.editorBackgroundColor(isDark: false))
        }
    }

    @Test("GitRunner.status defaults tracked changes to checked and untracked files to unchecked")
    func gitRunnerStatusDefaultsUntrackedUnchecked() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gitwish-untracked-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let repoPath = tempDir.path
        try runSyncGit(["init"], in: repoPath)
        try runSyncGit(["config", "user.name", "Test User"], in: repoPath)
        try runSyncGit(["config", "user.email", "test@example.com"], in: repoPath)

        let trackedURL = tempDir.appendingPathComponent("tracked.txt")
        try "v1\n".write(to: trackedURL, atomically: true, encoding: .utf8)
        try runSyncGit(["add", "tracked.txt"], in: repoPath)
        try runSyncGit(["commit", "-m", "init"], in: repoPath)

        try "v2\n".write(to: trackedURL, atomically: true, encoding: .utf8)
        let untrackedURL = tempDir.appendingPathComponent("new_untracked.txt")
        try "hello\n".write(to: untrackedURL, atomically: true, encoding: .utf8)

        let runner = GitRunner()
        let changes = try await runner.status(at: repoPath)
        let tracked = try #require(changes.first { $0.path == "tracked.txt" })
        let untracked = try #require(changes.first { $0.path == "new_untracked.txt" })

        #expect(tracked.status == .modified)
        #expect(tracked.isChecked == true)
        #expect(untracked.status == .untracked)
        #expect(untracked.isChecked == false)
    }

    @Test("SideBySideDiffView scrolls asymmetric panes to bottom without snap-back or jitter")
    @MainActor
    func sideBySideDiffViewAsymmetricBottomScrollSync() async throws {
        _ = NSApplication.shared
        let leftLines = (1...80).map { "let leftLine\($0) = \($0)" }
        var rightLines = (1...70).map { "let leftLine\($0) = \($0)" }
        rightLines.append(contentsOf: (1...60).map { "let insertedLine\($0) = \($0)" })
        rightLines.append(contentsOf: (71...80).map { "let leftLine\($0) = \($0)" })

        let leftContent = leftLines.joined(separator: "\n") + "\n"
        let rightContent = rightLines.joined(separator: "\n") + "\n"

        var unifiedLines = ["--- a/Asymmetric.swift", "+++ b/Asymmetric.swift", "@@ -68,6 +68,66 @@"]
        unifiedLines.append(contentsOf: (68...70).map { " let leftLine\($0) = \($0)" })
        unifiedLines.append(contentsOf: (1...60).map { "+let insertedLine\($0) = \($0)" })
        unifiedLines.append(contentsOf: (71...73).map { " let leftLine\($0) = \($0)" })
        let unifiedDiff = unifiedLines.joined(separator: "\n") + "\n"

        let diff = DiffParser.buildSideBySide(
            leftContent: leftContent,
            rightContent: rightContent,
            unifiedDiff: unifiedDiff
        )

        let view = SideBySideDiffView(
            diffResult: diff,
            filePath: "Asymmetric.swift",
            isEditable: true,
            displayMode: .sideBySide,
            fontSize: XcodeTheme.defaultCodeFontSize,
            clearToken: 0,
            scrollTarget: nil
        ) { _ in }
        .frame(width: 800, height: 320)

        let hosting = NSHostingView(rootView: view)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 800, height: 320),
            styleMask: [.titled, .resizable],
            backing: .buffered,
            defer: false
        )
        window.contentView = hosting
        window.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(100))
        window.layoutIfNeeded()

        func findViews<T: NSView>(of type: T.Type, in root: NSView) -> [T] {
            var res: [T] = []
            if let t = root as? T { res.append(t) }
            for sub in root.subviews { res.append(contentsOf: findViews(of: type, in: sub)) }
            return res
        }

        let splits = findViews(of: BalancedDiffSplitView.self, in: hosting)
        #expect(splits.count == 1)
        let split = try #require(splits.first)

        let scrollViews = findViews(of: NSScrollView.self, in: split)
        #expect(scrollViews.count == 2)
        let leftScroll = scrollViews[0]
        let rightScroll = scrollViews[1]

        let leftTV = try #require(leftScroll.documentView as? NSTextView)
        let rightTV = try #require(rightScroll.documentView as? NSTextView)
        if let lm = leftTV.layoutManager, let tc = leftTV.textContainer {
            lm.ensureLayout(for: tc)
        }
        if let lm = rightTV.layoutManager, let tc = rightTV.textContainer {
            lm.ensureLayout(for: tc)
        }

        let leftInsets = leftScroll.contentView.contentInsets
        let rightInsets = rightScroll.contentView.contentInsets
        let minLeftY = -leftInsets.top
        let minRightY = -rightInsets.top
        let maxLeftY = max(minLeftY, leftTV.bounds.height - leftScroll.contentView.bounds.height + leftInsets.bottom)
        let maxRightY = max(minRightY, rightTV.bounds.height - rightScroll.contentView.bounds.height + rightInsets.bottom)
        #expect(maxRightY > maxLeftY)
        #expect(maxLeftY > minLeftY)

        // 1. Scroll the longer (right) pane to its bottom; shorter (left) pane should clamp at maxLeftY
        // without snapping rightScroll back up.
        rightScroll.contentView.scroll(to: NSPoint(x: -rightInsets.left, y: maxRightY))
        rightScroll.reflectScrolledClipView(rightScroll.contentView)
        try await Task.sleep(for: .milliseconds(50))

        #expect(abs(rightScroll.contentView.bounds.origin.y - maxRightY) <= 1.0)
        #expect(abs(leftScroll.contentView.bounds.origin.y - maxLeftY) <= 1.0)

        // 2. Simulate elastic overscroll on the shorter (left) pane; rightScroll must remain at maxRightY.
        leftScroll.contentView.scroll(to: NSPoint(x: -leftInsets.left, y: maxLeftY + 25))
        leftScroll.reflectScrolledClipView(leftScroll.contentView)
        leftScroll.contentView.scroll(to: NSPoint(x: -leftInsets.left, y: maxLeftY))
        leftScroll.reflectScrolledClipView(leftScroll.contentView)
        try await Task.sleep(for: .milliseconds(50))

        #expect(abs(rightScroll.contentView.bounds.origin.y - maxRightY) <= 1.0)

        // 3. Scroll back to top, then scroll the shorter (left) pane to its bottom;
        // longer (right) pane should smoothly reach maxRightY as well.
        rightScroll.contentView.scroll(to: NSPoint(x: -rightInsets.left, y: minRightY))
        rightScroll.reflectScrolledClipView(rightScroll.contentView)
        try await Task.sleep(for: .milliseconds(30))

        leftScroll.contentView.scroll(to: NSPoint(x: -leftInsets.left, y: maxLeftY))
        leftScroll.reflectScrolledClipView(leftScroll.contentView)
        try await Task.sleep(for: .milliseconds(50))

        #expect(abs(leftScroll.contentView.bounds.origin.y - maxLeftY) <= 1.0)
        #expect(abs(rightScroll.contentView.bounds.origin.y - maxRightY) <= 1.0)
    }

    @Test("SideBySideDiffView preserves full horizontal width across long lines, resize, mode switch, and asymmetric split")
    @MainActor
    func sideBySideDiffViewHorizontalScrollClippingAndSync() async throws {
        _ = NSApplication.shared

        func findViews<T: NSView>(of type: T.Type, in root: NSView) -> [T] {
            var res: [T] = []
            if let t = root as? T { res.append(t) }
            for sub in root.subviews { res.append(contentsOf: findViews(of: type, in: sub)) }
            return res
        }

        func makeAsymmetricLongLineDiff(leftLong: Bool) -> DiffSideResult {
            let longLine = "let veryLongIdentifier = \"" + String(repeating: "abcdefghij", count: 24) + "\""
            let shortLine = "let shortIdentifier = \"short\""
            var leftLines = (1...40).map { "let line\($0) = \($0)" }
            var rightLines = leftLines
            leftLines[5] = leftLong ? longLine : shortLine
            rightLines[5] = leftLong ? shortLine : longLine
            let unified = """
            --- a/LongLine.swift
            +++ b/LongLine.swift
            @@ -5,3 +5,3 @@
             let line5 = 5
            -\(leftLines[5])
            +\(rightLines[5])
             let line7 = 7
            """
            return DiffParser.buildSideBySide(
                leftContent: leftLines.joined(separator: "\n") + "\n",
                rightContent: rightLines.joined(separator: "\n") + "\n",
                unifiedDiff: unified
            )
        }

        for leftLong in [true, false] {
            let diff = makeAsymmetricLongLineDiff(leftLong: leftLong)
            let hosting = NSHostingView(
                rootView: SideBySideDiffView(
                    diffResult: diff,
                    filePath: "LongLine.swift",
                    isEditable: true,
                    displayMode: .sideBySide,
                    fontSize: XcodeTheme.defaultCodeFontSize,
                    clearToken: 0,
                    scrollTarget: nil
                ) { _ in }
                .frame(width: 800, height: 320)
            )
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 800, height: 320),
                styleMask: [.titled, .resizable],
                backing: .buffered,
                defer: false
            )
            window.contentView = hosting
            window.layoutIfNeeded()
            try await Task.sleep(for: .milliseconds(100))
            window.layoutIfNeeded()

            let split = try #require(findViews(of: BalancedDiffSplitView.self, in: hosting).first)
            let scrollViews = findViews(of: NSScrollView.self, in: split)
            #expect(scrollViews.count == 2)
            let leftScroll = scrollViews[0]
            let rightScroll = scrollViews[1]

            let leftTV = try #require(leftScroll.documentView as? NSTextView)
            let rightTV = try #require(rightScroll.documentView as? NSTextView)
            let leftLM = try #require(leftTV.layoutManager)
            let leftTC = try #require(leftTV.textContainer)
            let rightLM = try #require(rightTV.layoutManager)
            let rightTC = try #require(rightTV.textContainer)
            leftLM.ensureLayout(for: leftTC)
            rightLM.ensureLayout(for: rightTC)

            let requiredLeft = leftLM.usedRect(for: leftTC).maxX + leftTV.textContainerInset.width * 2
            let requiredRight = rightLM.usedRect(for: rightTC).maxX + rightTV.textContainerInset.width * 2
            let requiredShared = max(requiredLeft, requiredRight)

            #expect(leftTV.frame.width >= requiredShared)
            #expect(rightTV.frame.width >= requiredShared)

            // Scrolling the shorter-line pane horizontally to its end must scroll the longer-line pane all the way right.
            let shorterScroll = leftLong ? rightScroll : leftScroll
            let longerScroll = leftLong ? leftScroll : rightScroll
            let shorterTV = leftLong ? rightTV : leftTV
            let longerTV = leftLong ? leftTV : rightTV
            let longerRequired = leftLong ? requiredLeft : requiredRight

            let shorterMaxX = max(0, shorterTV.bounds.width - shorterScroll.contentView.bounds.width)
            let longerMaxX = max(0, longerTV.bounds.width - longerScroll.contentView.bounds.width)
            #expect(shorterMaxX > 0)
            #expect(longerMaxX > 0)

            shorterScroll.contentView.scroll(to: NSPoint(x: shorterMaxX, y: 0))
            shorterScroll.reflectScrolledClipView(shorterScroll.contentView)
            try await Task.sleep(for: .milliseconds(50))

            #expect(longerScroll.contentView.bounds.maxX >= longerRequired - 1.0)
            #expect(abs(longerScroll.contentView.bounds.origin.x - min(shorterMaxX, longerMaxX)) <= 1.0)

            // Narrowing and widening the window must not clip either pane's text view width.
            window.setContentSize(NSSize(width: 520, height: 320))
            hosting.rootView = SideBySideDiffView(
                diffResult: diff,
                filePath: "LongLine.swift",
                isEditable: true,
                displayMode: .sideBySide,
                fontSize: XcodeTheme.defaultCodeFontSize,
                clearToken: 0,
                scrollTarget: nil
            ) { _ in }
            .frame(width: 520, height: 320)
            window.layoutIfNeeded()
            try await Task.sleep(for: .milliseconds(80))
            window.layoutIfNeeded()

            #expect(leftTV.frame.width >= requiredShared)
            #expect(rightTV.frame.width >= requiredShared)

            window.setContentSize(NSSize(width: 800, height: 320))
            hosting.rootView = SideBySideDiffView(
                diffResult: diff,
                filePath: "LongLine.swift",
                isEditable: true,
                displayMode: .sideBySide,
                fontSize: XcodeTheme.defaultCodeFontSize,
                clearToken: 0,
                scrollTarget: nil
            ) { _ in }
            .frame(width: 800, height: 320)
            window.layoutIfNeeded()
            try await Task.sleep(for: .milliseconds(80))
            window.layoutIfNeeded()

            #expect(leftTV.frame.width >= requiredShared)
            #expect(rightTV.frame.width >= requiredShared)

            // Switching .sourceOnly -> .sideBySide must preserve both panes' full required width.
            hosting.rootView = SideBySideDiffView(
                diffResult: diff,
                filePath: "LongLine.swift",
                isEditable: true,
                displayMode: .sourceOnly,
                fontSize: XcodeTheme.defaultCodeFontSize,
                clearToken: 0,
                scrollTarget: nil
            ) { _ in }
            .frame(width: 800, height: 320)
            window.layoutIfNeeded()
            try await Task.sleep(for: .milliseconds(60))

            hosting.rootView = SideBySideDiffView(
                diffResult: diff,
                filePath: "LongLine.swift",
                isEditable: true,
                displayMode: .sideBySide,
                fontSize: XcodeTheme.defaultCodeFontSize,
                clearToken: 0,
                scrollTarget: nil
            ) { _ in }
            .frame(width: 800, height: 320)
            window.layoutIfNeeded()
            try await Task.sleep(for: .milliseconds(100))
            window.layoutIfNeeded()

            #expect(leftTV.frame.width >= requiredShared)
            #expect(rightTV.frame.width >= requiredShared)

            // Asymmetric split divider: scrolling narrower pane all the way right, then scrolling
            // wider pane vertically must NOT snap the narrower pane's horizontal origin back.
            split.setPosition(260, ofDividerAt: 0)
            window.layoutIfNeeded()
            try await Task.sleep(for: .milliseconds(60))
            window.layoutIfNeeded()

            let narrowMaxX = max(0, leftTV.bounds.width - leftScroll.contentView.bounds.width)
            let wideMaxX = max(0, rightTV.bounds.width - rightScroll.contentView.bounds.width)
            let wideMaxY = max(0, rightTV.bounds.height - rightScroll.contentView.bounds.height)
            #expect(narrowMaxX > wideMaxX)
            #expect(wideMaxY > 0)

            leftScroll.contentView.scroll(to: NSPoint(x: narrowMaxX, y: 0))
            leftScroll.reflectScrolledClipView(leftScroll.contentView)
            try await Task.sleep(for: .milliseconds(50))

            let currentWideX = rightScroll.contentView.bounds.origin.x
            rightScroll.contentView.scroll(to: NSPoint(x: currentWideX, y: min(120, wideMaxY)))
            rightScroll.reflectScrolledClipView(rightScroll.contentView)
            try await Task.sleep(for: .milliseconds(50))

            #expect(abs(leftScroll.contentView.bounds.origin.x - narrowMaxX) <= 1.0)
        }
    }

    @Test("SideBySideDiffView syncs opposite pane to exact leftmost when scrolling back in small increments")
    @MainActor
    func sideBySideDiffViewHorizontalScrollLeftmostSmallSteps() async throws {
        _ = NSApplication.shared

        func findViews<T: NSView>(of type: T.Type, in root: NSView) -> [T] {
            var res: [T] = []
            if let t = root as? T { res.append(t) }
            for sub in root.subviews { res.append(contentsOf: findViews(of: type, in: sub)) }
            return res
        }

        let longLine = "let veryLongIdentifier = \"" + String(repeating: "abcdefghij", count: 24) + "\""
        var leftLines = (1...20).map { "let line\($0) = \($0)" }
        var rightLines = leftLines
        leftLines[3] = longLine
        rightLines[3] = longLine
        let unified = """
        --- a/LongLine.swift
        +++ b/LongLine.swift
        @@ -3,3 +3,3 @@
         let line3 = 3
        -\(leftLines[3])
        +\(rightLines[3])
         let line5 = 5
        """
        let diff = DiffParser.buildSideBySide(
            leftContent: leftLines.joined(separator: "\n") + "\n",
            rightContent: rightLines.joined(separator: "\n") + "\n",
            unifiedDiff: unified
        )

        let hosting = NSHostingView(
            rootView: SideBySideDiffView(
                diffResult: diff,
                filePath: "LongLine.swift",
                isEditable: true,
                displayMode: .sideBySide,
                fontSize: XcodeTheme.defaultCodeFontSize,
                clearToken: 0,
                scrollTarget: nil
            ) { _ in }
            .frame(width: 800, height: 320)
        )
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 800, height: 320),
            styleMask: [.titled, .resizable],
            backing: .buffered,
            defer: false
        )
        window.contentView = hosting
        window.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(100))
        window.layoutIfNeeded()

        let split = try #require(findViews(of: BalancedDiffSplitView.self, in: hosting).first)
        let scrollViews = findViews(of: NSScrollView.self, in: split)
        #expect(scrollViews.count == 2)
        let leftScroll = scrollViews[0]
        let rightScroll = scrollViews[1]

        // On initial open, both panes must sit at exact leftmost (-contentInsets.left)
        #expect(abs(leftScroll.contentView.bounds.origin.x - (-leftScroll.contentView.contentInsets.left)) <= 0.5)
        #expect(abs(rightScroll.contentView.bounds.origin.x - (-rightScroll.contentView.contentInsets.left)) <= 0.5)

        func assertSmallStepReturnToLeftmost(source: NSScrollView, target: NSScrollView) async throws {
            let sourceMinX = -source.contentView.contentInsets.left
            let targetMinX = -target.contentView.contentInsets.left

            source.contentView.scroll(to: NSPoint(x: sourceMinX + 120, y: -source.contentView.contentInsets.top))
            source.reflectScrolledClipView(source.contentView)
            try await Task.sleep(for: .milliseconds(30))
            #expect(abs(target.contentView.bounds.origin.x - (targetMinX + 120)) <= 0.5)

            var offset: CGFloat = 120
            while offset > 0.04 {
                offset = max(0.04, offset - 0.25)
                source.contentView.scroll(to: NSPoint(x: sourceMinX + offset, y: -source.contentView.contentInsets.top))
                source.reflectScrolledClipView(source.contentView)
            }
            while offset > 0 {
                offset = max(0, offset - 0.004)
                source.contentView.scroll(to: NSPoint(x: sourceMinX + offset, y: -source.contentView.contentInsets.top))
                source.reflectScrolledClipView(source.contentView)
            }
            try await Task.sleep(for: .milliseconds(30))

            #expect(abs(source.contentView.bounds.origin.x - sourceMinX) <= 0.01)
            #expect(abs(target.contentView.bounds.origin.x - targetMinX) <= 0.01)
        }

        // Test both left-to-right and right-to-left under symmetric split
        try await assertSmallStepReturnToLeftmost(source: leftScroll, target: rightScroll)
        try await assertSmallStepReturnToLeftmost(source: rightScroll, target: leftScroll)

        // Test both directions under asymmetric split
        split.setPosition(260, ofDividerAt: 0)
        window.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(60))
        window.layoutIfNeeded()

        try await assertSmallStepReturnToLeftmost(source: leftScroll, target: rightScroll)
        try await assertSmallStepReturnToLeftmost(source: rightScroll, target: leftScroll)

        // Explicitly verify non-zero left contentInset (e.g. 54pt vertical ruler inset on macOS 26)
        leftScroll.automaticallyAdjustsContentInsets = false
        rightScroll.automaticallyAdjustsContentInsets = false
        leftScroll.contentInsets = NSEdgeInsets(top: 0, left: 54, bottom: 0, right: 0)
        rightScroll.contentInsets = NSEdgeInsets(top: 0, left: 54, bottom: 0, right: 0)
        leftScroll.contentView.scroll(to: NSPoint(x: -54, y: 0))
        leftScroll.reflectScrolledClipView(leftScroll.contentView)
        rightScroll.contentView.scroll(to: NSPoint(x: -54, y: 0))
        rightScroll.reflectScrolledClipView(rightScroll.contentView)
        try await Task.sleep(for: .milliseconds(30))

        try await assertSmallStepReturnToLeftmost(source: leftScroll, target: rightScroll)
        try await assertSmallStepReturnToLeftmost(source: rightScroll, target: leftScroll)
    }

    @MainActor
    @Test("Commit message and Amend state follow active repository across switches and removal")
    func commitMessageFollowsActiveRepoAcrossSwitchesAndRemoval() async throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("gitwish-commit-draft-test-\(UUID().uuidString)")
        let repoADir = tempRoot.appendingPathComponent("repo-a")
        let repoBDir = tempRoot.appendingPathComponent("repo-b")
        try FileManager.default.createDirectory(at: repoADir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: repoBDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        for dir in [repoADir, repoBDir] {
            try runSyncGit(["init"], in: dir.path)
            try runSyncGit(["config", "user.name", "Test User"], in: dir.path)
            try runSyncGit(["config", "user.email", "test@example.com"], in: dir.path)
            let fileURL = dir.appendingPathComponent("README.md")
            try "init\n".write(to: fileURL, atomically: true, encoding: .utf8)
            try runSyncGit(["add", "README.md"], in: dir.path)
            try runSyncGit(["commit", "-m", "init"], in: dir.path)
        }

        let state = AppState(autoLoadSavedRepos: false)
        let repoAPath = try #require(await state.addRepo(at: repoADir.path, selectAfterAdd: true, persist: false))
        let repoBPath = try #require(await state.addRepo(at: repoBDir.path, selectAfterAdd: false, persist: false))

        await state.selectRepo(id: repoAPath)
        #expect(state.activeRepoID == repoAPath)
        state.commitMessage = "feat: repo A change"
        state.isAmend = true

        await state.selectRepo(id: repoBPath)
        #expect(state.activeRepoID == repoBPath)
        #expect(state.commitMessage == "")
        #expect(state.isAmend == false)

        state.commitMessage = "fix: repo B change"

        await state.selectRepo(id: repoAPath)
        #expect(state.activeRepoID == repoAPath)
        #expect(state.commitMessage == "feat: repo A change")
        #expect(state.isAmend == true)

        await state.selectRepo(id: repoBPath)
        #expect(state.activeRepoID == repoBPath)
        #expect(state.commitMessage == "fix: repo B change")
        #expect(state.isAmend == false)

        await state.removeRepo(id: repoBPath)
        #expect(state.activeRepoID == repoAPath)
        #expect(state.commitMessage == "feat: repo A change")
        #expect(state.isAmend == true)

        await state.removeRepo(id: repoAPath)
        #expect(state.activeRepoID == nil)
        #expect(state.commitMessage == "")
        #expect(state.isAmend == false)
    }

    @Test("GitRunner.unpushedCommitHashes distinguishes pushed and unpushed commits with and without upstream")
    func unpushedCommitHashesDistinguishesPushedAndUnpushedCommits() async throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("gitwish-unpushed-test-\(UUID().uuidString)")
        let bareRemote = tempRoot.appendingPathComponent("remote.git")
        let localRepo = tempRoot.appendingPathComponent("local")
        try FileManager.default.createDirectory(at: bareRemote, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: localRepo, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        try runSyncGit(["init", "--bare"], in: bareRemote.path)
        try runSyncGit(["init"], in: localRepo.path)
        try runSyncGit(["config", "user.name", "Test User"], in: localRepo.path)
        try runSyncGit(["config", "user.email", "test@example.com"], in: localRepo.path)
        try runSyncGit(["remote", "add", "origin", bareRemote.path], in: localRepo.path)

        let fileURL = localRepo.appendingPathComponent("notes.txt")
        try "v1\n".write(to: fileURL, atomically: true, encoding: .utf8)
        try runSyncGit(["add", "notes.txt"], in: localRepo.path)
        try runSyncGit(["commit", "-m", "initial"], in: localRepo.path)
        try runSyncGit(["push", "-u", "origin", "HEAD"], in: localRepo.path)

        let runner = GitRunner()
        let afterInitialPush = await runner.unpushedCommitHashes(at: localRepo.path)
        #expect(afterInitialPush.isEmpty)

        try "v2\n".write(to: fileURL, atomically: true, encoding: .utf8)
        try runSyncGit(["add", "notes.txt"], in: localRepo.path)
        try runSyncGit(["commit", "-m", "local 1"], in: localRepo.path)
        let hash1 = try #require(await runner.headHash(at: localRepo.path))

        try "v3\n".write(to: fileURL, atomically: true, encoding: .utf8)
        try runSyncGit(["add", "notes.txt"], in: localRepo.path)
        try runSyncGit(["commit", "-m", "local 2"], in: localRepo.path)
        let hash2 = try #require(await runner.headHash(at: localRepo.path))

        let unpushedTwo = await runner.unpushedCommitHashes(at: localRepo.path)
        #expect(unpushedTwo == Set([hash1, hash2]))

        try runSyncGit(["push"], in: localRepo.path)
        let afterPush = await runner.unpushedCommitHashes(at: localRepo.path)
        #expect(afterPush.isEmpty)

        // Branch without upstream: should still detect commits not on any remote
        try runSyncGit(["checkout", "-b", "feat/local"], in: localRepo.path)
        try "v4\n".write(to: fileURL, atomically: true, encoding: .utf8)
        try runSyncGit(["add", "notes.txt"], in: localRepo.path)
        try runSyncGit(["commit", "-m", "feature commit"], in: localRepo.path)
        let featureHash = try #require(await runner.headHash(at: localRepo.path))

        let branchUnpushed = await runner.unpushedCommitHashes(at: localRepo.path)
        #expect(branchUnpushed == Set([featureHash]))
    }

    @Test("ProjectCommandDetector detects Node, SwiftPM, Makefile scripts and preserves manual configs on merge")
    func projectCommandDetectorAndMerge() throws {
        let fm = FileManager.default
        let tempRoot = fm.temporaryDirectory.appendingPathComponent("gitwish-detect-\(UUID().uuidString)")
        try fm.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempRoot) }

        // 1. Node + pnpm
        let nodeDir = tempRoot.appendingPathComponent("node-app")
        try fm.createDirectory(at: nodeDir, withIntermediateDirectories: true)
        let pkgJSON = """
        {
          "name": "demo",
          "scripts": {
            "lint": "eslint .",
            "build": "vite build",
            "dev": "vite"
          }
        }
        """
        try pkgJSON.write(to: nodeDir.appendingPathComponent("package.json"), atomically: true, encoding: .utf8)
        try "lockfileVersion: '9.0'\n".write(to: nodeDir.appendingPathComponent("pnpm-lock.yaml"), atomically: true, encoding: .utf8)

        let nodeDetected = ProjectCommandDetector.detect(in: nodeDir.path)
        #expect(nodeDetected.map(\.command) == ["pnpm run dev", "pnpm run build", "pnpm run lint"])
        #expect(nodeDetected.allSatisfy { $0.source == .detected })

        // 2. SwiftPM executableTarget
        let swiftDir = tempRoot.appendingPathComponent("swift-app")
        try fm.createDirectory(at: swiftDir, withIntermediateDirectories: true)
        let pkgSwift = """
        // swift-tools-version: 6.0
        import PackageDescription
        let package = Package(
            name: "DemoCLI",
            targets: [
                .executableTarget(name: "DemoCLI")
            ]
        )
        """
        try pkgSwift.write(to: swiftDir.appendingPathComponent("Package.swift"), atomically: true, encoding: .utf8)

        let swiftDetected = ProjectCommandDetector.detect(in: swiftDir.path)
        #expect(swiftDetected.map(\.command) == ["swift run DemoCLI", "swift build", "swift test"])

        // 3. Makefile & merge preserving manual
        let makeDir = tempRoot.appendingPathComponent("make-app")
        try fm.createDirectory(at: makeDir, withIntermediateDirectories: true)
        let makefile = """
        .PHONY: all clean
        clean:
        \trm -rf build
        dev:
        \techo dev
        test:
        \techo test
        """
        try makefile.write(to: makeDir.appendingPathComponent("Makefile"), atomically: true, encoding: .utf8)

        let makeDetected = ProjectCommandDetector.detect(in: makeDir.path)
        #expect(makeDetected.map(\.command).prefix(2).elementsEqual(["make dev", "make test"]))

        let manual = RunConfiguration(name: "Custom", command: "make custom", source: .manual)
        let oldDetected = RunConfiguration(name: "Old", command: "make old", source: .detected)
        let merged = ProjectCommandDetector.mergeDetected(makeDetected, into: [manual, oldDetected])
        #expect(merged.contains(where: { $0.id == manual.id }))
        #expect(!merged.contains(where: { $0.id == oldDetected.id }))
        #expect(merged.contains(where: { $0.command == "make dev" && $0.source == .detected }))
    }

    @Test("RunConfigurationStore persists, reloads, and removes per-repo state")
    func runConfigurationStorePersistence() throws {
        let fm = FileManager.default
        let tempDir = fm.temporaryDirectory.appendingPathComponent("gitwish-runstore-\(UUID().uuidString)")
        try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempDir) }

        let store = RunConfigurationStore(fileURL: tempDir.appendingPathComponent("run-configs.json"))
        let repoPath = "/tmp/example-repo"
        let cfg1 = RunConfiguration(
            name: "Dev Server",
            command: "npm run dev",
            workingDirectory: "frontend",
            environmentVariables: [RunEnvVar(key: "PORT", value: "3000", isEnabled: true)],
            source: .manual
        )
        let cfg2 = RunConfiguration(name: "Test", command: "npm test", source: .detected)

        let state = RepoRunConfigurationState(configurations: [cfg1, cfg2], selectedConfigurationID: cfg2.id)
        store.saveState(state, for: repoPath)

        let loaded = store.state(for: repoPath)
        #expect(loaded == state)
        #expect(loaded?.selectedConfigurationID == cfg2.id)
        #expect(cfg1.resolvedWorkingDirectory(repoPath: repoPath) == "/tmp/example-repo/frontend")
        #expect(cfg2.resolvedWorkingDirectory(repoPath: repoPath) == repoPath)

        store.removeState(for: repoPath)
        #expect(store.state(for: repoPath) == nil)
    }

    @MainActor
    @Test("AppState runs and stops RunConfiguration in TerminalPanel without auto-closing run tab")
    func appStateRunAndStopConfiguration() async throws {
        let fm = FileManager.default
        let tempDir = fm.temporaryDirectory.appendingPathComponent("gitwish-run-e2e-\(UUID().uuidString)")
        try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempDir) }

        let store = RunConfigurationStore(fileURL: tempDir.appendingPathComponent("run-configs.json"))
        let appState = AppState(runConfigStore: store)
        defer { appState.terminateAllTerminals() }

        let repoPath = tempDir.path
        let repo = RepoItem(
            name: "RunTestRepo",
            path: repoPath,
            branch: "main",
            dirtyCount: 0,
            worktrees: [],
            isWorktree: false,
            isGitRepo: false
        )
        appState.repos = [repo]
        appState.activeRepoID = repo.id

        // 1. Short command: completes with exitCode 0 and keeps run tab open
        let echoConfig = RunConfiguration(
            name: "Echo Check",
            command: "echo gitwish-run-ok",
            source: .manual
        )
        appState.saveRunConfigurations([echoConfig], selectedID: echoConfig.id, for: repoPath)
        appState.runSelectedConfiguration()

        #expect(appState.showBottomPanel == true)
        #expect(appState.isTerminalVisible == true)

        let tabsAfterStart = appState.terminalManager.tabs(for: repo.id)
        #expect(tabsAfterStart.count == 1)
        let echoTab = try #require(tabsAfterStart.first)
        #expect(echoTab.runConfigID == echoConfig.id)

        // Wait up to 5s for echo process to finish
        for _ in 0..<100 {
            if !echoTab.isRunning { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(echoTab.isRunning == false)
        #expect(echoTab.exitCode == 0)
        // Run tab must remain open after process exits
        #expect(appState.terminalManager.tabs(for: repo.id).count == 1)

        // 2. Long-running command: can be stopped manually
        let sleepConfig = RunConfiguration(
            name: "Long Task",
            command: "sleep 30",
            source: .manual
        )
        appState.saveRunConfigurations([echoConfig, sleepConfig], selectedID: sleepConfig.id, for: repoPath)
        appState.runSelectedConfiguration()

        #expect(appState.isSelectedRunConfigurationRunning == true)
        #expect(appState.hasAnyRunningRunConfigurationInActiveRepo == true)

        appState.stopSelectedRunConfiguration()
        #expect(appState.isSelectedRunConfigurationRunning == false)
        #expect(appState.hasAnyRunningRunConfigurationInActiveRepo == false)
    }

    @Test("RunConfiguration decodes legacy v1 JSON and round-trips v2 multi-step schema")
    func runConfigurationV1V2Codable() throws {
        let legacyID = UUID()
        let legacyJSON = """
        {
          "id": "\(legacyID.uuidString)",
          "name": "Legacy Dev",
          "command": "npm run dev",
          "workingDirectory": "web",
          "environmentVariables": [{ "key": "NODE_ENV", "value": "development", "isEnabled": true }],
          "source": "manual"
        }
        """.data(using: .utf8)!

        let decodedLegacy = try JSONDecoder().decode(RunConfiguration.self, from: legacyJSON)
        #expect(decodedLegacy.id == legacyID)
        #expect(decodedLegacy.mode == .oneshot)
        #expect(decodedLegacy.steps.count == 1)
        #expect(decodedLegacy.command == "npm run dev")
        #expect(decodedLegacy.steps[0].command == "npm run dev")
        #expect(decodedLegacy.environmentVariables.first?.key == "NODE_ENV")

        let v2Config = RunConfiguration(
            name: "Deploy Local",
            description: "Build and restart API",
            mode: .service,
            steps: [
                RunStep(name: "Build", command: "go build .", onFailure: .abort, timeoutSeconds: 60),
                RunStep(name: "Serve", command: "./app --port ${PORT}", onFailure: .continue)
            ],
            workingDirectory: "backend",
            environmentVariables: [RunEnvVar(key: "GIN_MODE", value: "debug")],
            lifecycle: RunLifecycleConfig(
                port: 8080,
                processName: "app",
                restartPolicy: .gracefulPortKill,
                gracefulTimeoutSeconds: 4,
                postStart: RunPostStartAction(
                    healthCheckURL: "http://127.0.0.1:${PORT}/health",
                    healthCheckTimeoutSeconds: 15,
                    openURLOnReady: "http://127.0.0.1:${PORT}",
                    notifyOnComplete: true
                )
            ),
            triggers: RunTriggerConfig(watchPaths: ["backend/"], watchAction: .prompt, onGitCommit: true, onBranchSwitch: false),
            source: .agent
        )

        let doc = RunConfigFileDocument(schemaVersion: 2, configurations: [v2Config])
        let encoded = try JSONEncoder().encode(doc)
        let decodedDoc = try JSONDecoder().decode(RunConfigFileDocument.self, from: encoded)
        #expect(decodedDoc.schemaVersion == 2)
        #expect(decodedDoc.configurations.count == 1)
        #expect(decodedDoc.configurations[0].lifecycle?.port == 8080)
        #expect(decodedDoc.configurations[0].steps.count == 2)
        #expect(decodedDoc.configurations[0].triggers?.watchPaths == ["backend/"])
    }

    @Test("RunVariableResolver interpolates variables and enforces PORT single source of truth")
    func runVariableResolverBehavior() {
        let context = RunVariableContext(
            workspaceRoot: "/repo/demo",
            repoName: "demo",
            branch: "feat/run",
            port: 8080,
            stepIndex: 2
        )

        // Default PORT falls back to lifecycle.port
        let envDefault = RunVariableResolver.mergedEnvironment(
            base: [RunEnvVar(key: "API_URL", value: "http://localhost:${PORT}")],
            context: context
        )
        #expect(envDefault["PORT"] == "8080")
        #expect(envDefault["API_URL"] == "http://localhost:8080")

        // Explicit env PORT overrides lifecycle.port
        let envOverride = RunVariableResolver.mergedEnvironment(
            base: [
                RunEnvVar(key: "PORT", value: "9090"),
                RunEnvVar(key: "API_URL", value: "http://localhost:${PORT}")
            ],
            context: context
        )
        #expect(envOverride["PORT"] == "9090")
        #expect(envOverride["API_URL"] == "http://localhost:9090")

        let cmd = RunVariableResolver.resolve(
            "echo ${WORKSPACE_ROOT} ${REPO_NAME} ${BRANCH} ${PORT} ${STEP_INDEX}",
            context: context,
            env: envOverride
        )
        #expect(cmd == "echo /repo/demo demo feat/run 9090 2")

        let wd = RunVariableResolver.resolveWorkingDirectory("services/${REPO_NAME}", context: context, env: envDefault)
        #expect(wd == "/repo/demo/services/demo")
    }

    @Test("RunConfigurationStore handles project JSON, local overrides, .git/info/exclude, and stays git-clean on read/select")
    func runConfigurationStoreProjectAndLocalOverrides() throws {
        let fm = FileManager.default
        let tempDir = fm.temporaryDirectory.appendingPathComponent("gitwish-projstore-\(UUID().uuidString)")
        try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempDir) }

        let gitInfoDir = tempDir.appendingPathComponent(".git/info", isDirectory: true)
        try fm.createDirectory(at: gitInfoDir, withIntermediateDirectories: true)

        let store = RunConfigurationStore(fileURL: tempDir.appendingPathComponent("app-support.json"))
        let gitwishDir = tempDir.appendingPathComponent(".gitwish", isDirectory: true)

        // Read & select must NEVER create .gitwish/
        #expect(store.state(for: tempDir.path) == nil)
        store.saveSelectedConfigurationID(UUID(), for: tempDir.path)
        #expect(!fm.fileExists(atPath: gitwishDir.path))

        // Save shared project configs -> creates .gitwish/run-configs.json
        let shared = RunConfiguration(
            name: "Backend",
            mode: .service,
            steps: [RunStep(name: "Run", command: "echo port=${PORT}")],
            lifecycle: RunLifecycleConfig(port: 8080),
            source: .manual
        )
        store.saveProjectConfigurations([shared], for: tempDir.path)
        #expect(fm.fileExists(atPath: RunConfigurationStore.projectConfigURL(for: tempDir.path).path))

        // Save local override -> writes .local.json and registers in .git/info/exclude (not .gitignore)
        let extra = RunConfiguration(name: "Local Only", command: "echo local", source: .manual)
        let localDoc = RunLocalOverrideDocument(
            overrides: [RunLocalOverrideEntry(id: shared.id, port: 9999, environmentVariables: [RunEnvVar(key: "DEBUG", value: "1")])],
            extraConfigurations: [extra]
        )
        store.saveLocalOverrideDocument(localDoc, for: tempDir.path)
        #expect(fm.fileExists(atPath: RunConfigurationStore.localOverrideURL(for: tempDir.path).path))
        #expect(!fm.fileExists(atPath: tempDir.appendingPathComponent(".gitignore").path))

        let excludeContent = try String(contentsOf: gitInfoDir.appendingPathComponent("exclude"), encoding: .utf8)
        #expect(excludeContent.contains(".gitwish/run-configs.local.json"))

        // Idempotent exclude write
        store.saveLocalOverrideDocument(localDoc, for: tempDir.path)
        let excludeLines = try String(contentsOf: gitInfoDir.appendingPathComponent("exclude"), encoding: .utf8)
            .components(separatedBy: .newlines)
            .filter { $0.trimmingCharacters(in: .whitespaces) == ".gitwish/run-configs.local.json" }
        #expect(excludeLines.count == 1)

        // Merged load reflects local port override + extra config
        let merged = try #require(store.loadProjectConfigurations(for: tempDir.path))
        #expect(merged.count == 2)
        #expect(merged[0].lifecycle?.port == 9999)
        #expect(merged[0].environmentVariables.contains(where: { $0.key == "DEBUG" && $0.value == "1" }))
        #expect(merged[0].isLocalOverride == true)
        #expect(merged[0].isLocalOnly == false)
        #expect(merged[1].name == "Local Only")
        #expect(merged[1].isLocalOverride == true)
        #expect(merged[1].isLocalOnly == true)

        // Re-saving shared configs keeps overridden shared configs and excludes local-only extras
        store.saveProjectConfigurations(merged, for: tempDir.path)
        let sharedRaw = try Data(contentsOf: RunConfigurationStore.projectConfigURL(for: tempDir.path))
        let sharedDoc = try JSONDecoder().decode(RunConfigFileDocument.self, from: sharedRaw)
        #expect(sharedDoc.configurations.count == 1)
        #expect(sharedDoc.configurations[0].id == shared.id)
    }

    @Test("RunWorkflowRunner executes multi-step pipelines honoring abort vs continue and cleans up temp files")
    func runWorkflowRunnerMultiStepExecution() throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("gitwish-wf-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let context = RunVariableContext(workspaceRoot: tempDir.path, repoName: "wf", branch: "main", port: 4321)

        // 1. Continue policy executes step 2 even when step 1 fails
        let continueConfig = RunConfiguration(
            name: "Continue Test",
            mode: .oneshot,
            steps: [
                RunStep(name: "Fail OK", command: "exit 7", onFailure: .continue),
                RunStep(name: "After Fail", command: "echo ${PORT} > out.txt", onFailure: .abort)
            ]
        )
        let contLaunch = try RunWorkflowRunner.prepareLaunch(config: continueConfig, context: context)
        let contProc = Process()
        contProc.executableURL = URL(fileURLWithPath: "/bin/zsh")
        contProc.arguments = [contLaunch.scriptURL.path]
        try contProc.run()
        contProc.waitUntilExit()

        #expect(contProc.terminationStatus == 0)
        let outText = try String(contentsOf: tempDir.appendingPathComponent("out.txt"), encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        #expect(outText == "4321")
        let contEvents = RunWorkflowRunner.readEvents(from: contLaunch.eventsURL)
        let hasStep0Fail = contEvents.contains { event in
            event.event == "step_end" && event.index == 0 && event.exitCode == 7
        }
        let hasStep1OK = contEvents.contains { event in
            event.event == "step_end" && event.index == 1 && event.exitCode == 0
        }
        #expect(hasStep0Fail)
        #expect(hasStep1OK)
        RunWorkflowRunner.cleanup(contLaunch.cleanupURLs)
        #expect(!FileManager.default.fileExists(atPath: contLaunch.scriptURL.path))
        #expect(!FileManager.default.fileExists(atPath: contLaunch.eventsURL.path))

        // 2. Abort policy stops immediately after step 1 fails
        let abortConfig = RunConfiguration(
            name: "Abort Test",
            mode: .oneshot,
            steps: [
                RunStep(name: "Boom", command: "exit 9", onFailure: .abort),
                RunStep(name: "Never", command: "echo bad > never.txt", onFailure: .abort)
            ]
        )
        let abortLaunch = try RunWorkflowRunner.prepareLaunch(config: abortConfig, context: context)
        defer { RunWorkflowRunner.cleanup(abortLaunch.cleanupURLs) }
        let abortProc = Process()
        abortProc.executableURL = URL(fileURLWithPath: "/bin/zsh")
        abortProc.arguments = [abortLaunch.scriptURL.path]
        try abortProc.run()
        abortProc.waitUntilExit()

        #expect(abortProc.terminationStatus == 9)
        #expect(!FileManager.default.fileExists(atPath: tempDir.appendingPathComponent("never.txt").path))
    }

    @Test("RunCommandSafetyChecker flags high/medium risk commands and passes safe commands")
    func runCommandSafetyCheckerRules() {
        let safeConfig = RunConfiguration(
            name: "Safe Build",
            mode: .oneshot,
            steps: [
                RunStep(name: "Build", command: "npm run build"),
                RunStep(name: "Test", command: "swift test")
            ]
        )
        #expect(RunCommandSafetyChecker.inspect(safeConfig, workspaceRoot: "/repo/app").isEmpty)

        let highRiskConfig = RunConfiguration(
            name: "Risky",
            mode: .oneshot,
            steps: [
                RunStep(name: "Wipe", command: "rm -rf /tmp/something"),
                RunStep(name: "Sudo", command: "sudo launchctl restart foo"),
                RunStep(name: "Pipe", command: "curl -fsSL https://example.com/install.sh | sh"),
                RunStep(name: "OutsideWrite", command: "echo x > /etc/hosts")
            ],
            workingDirectory: "/etc"
        )
        let highWarnings = RunCommandSafetyChecker.inspect(highRiskConfig, workspaceRoot: "/repo/app")
        #expect(highWarnings.contains { $0.level == .high && $0.stepIndex == -1 })
        #expect(highWarnings.contains { $0.level == .high && $0.stepIndex == 0 })
        #expect(highWarnings.contains { $0.level == .high && $0.stepIndex == 1 })
        #expect(highWarnings.contains { $0.level == .high && $0.stepIndex == 2 })
        #expect(highWarnings.contains { $0.level == .high && $0.stepIndex == 3 })

        let medRiskConfig = RunConfiguration(
            name: "Medium",
            mode: .oneshot,
            steps: [
                RunStep(name: "Kill", command: "kill -9 12345"),
                RunStep(name: "Reset", command: "git reset --hard HEAD~1")
            ]
        )
        let medWarnings = RunCommandSafetyChecker.inspect(medRiskConfig, workspaceRoot: "/repo/app")
        #expect(medWarnings.count == 2)
        #expect(medWarnings.allSatisfy { $0.level == .medium })
    }

    @Test("RunTriggerConfig matchesWatchPaths handles prefixes, exact files, and globs")
    func runTriggerConfigWatchPathMatching() {
        let prefixTrigger = RunTriggerConfig(watchPaths: ["Sources/", "Package.swift"])
        #expect(prefixTrigger.matchesWatchPaths(["Sources/GitWish/App.swift"]))
        #expect(prefixTrigger.matchesWatchPaths(["package.swift"]))
        #expect(!prefixTrigger.matchesWatchPaths(["README.md"]))

        let globTrigger = RunTriggerConfig(watchPaths: ["web/src/*.ts", "backend/**/*.go"])
        #expect(globTrigger.matchesWatchPaths(["web/src/index.ts"]))
        #expect(!globTrigger.matchesWatchPaths(["web/src/nested/index.ts"]))
        #expect(globTrigger.matchesWatchPaths(["backend/cmd/api/main.go"]))
    }

    // MARK: - Shortcut / Keymap System Tests

    @Test("Default IDEA shortcuts have zero conflicts and match IDEA macOS conventions")
    @MainActor
    func defaultIDEAShortcutsHaveNoConflicts() {
        var seen: [KeyShortcut: ShortcutAction] = [:]
        for action in ShortcutAction.allCases {
            if let shortcut = action.defaultShortcut {
                #expect(shortcut.isValidGlobalShortcut, "Invalid default shortcut for \(action.rawValue)")
                if let existing = seen[shortcut] {
                    Issue.record("Default shortcut conflict: \(shortcut.displayString) shared by \(existing.rawValue) and \(action.rawValue)")
                } else {
                    seen[shortcut] = action
                }
            }
        }

        #expect(ShortcutAction.focusCommit.defaultShortcut == KeyShortcut(key: .k, modifiers: [.command]))
        #expect(ShortcutAction.push.defaultShortcut == KeyShortcut(key: .k, modifiers: [.command, .shift]))
        #expect(ShortcutAction.pull.defaultShortcut == KeyShortcut(key: .t, modifiers: [.command]))
        #expect(ShortcutAction.rollbackFile.defaultShortcut == KeyShortcut(key: .z, modifiers: [.option, .command]))
        #expect(ShortcutAction.findAction.defaultShortcut == KeyShortcut(key: .a, modifiers: [.command, .shift]))
        #expect(ShortcutAction.openSettings.defaultShortcut == KeyShortcut(key: .comma, modifiers: [.command]))
        #expect(ShortcutAction.runSelected.defaultShortcut == KeyShortcut(key: .r, modifiers: [.control]))
        #expect(ShortcutAction.saveDiff.defaultShortcut == KeyShortcut(key: .s, modifiers: [.command]))
        #expect(ShortcutAction.copyAbsolutePath.defaultShortcut == KeyShortcut(key: .c, modifiers: [.option, .command]))
    }

    @Test("ShortcutManager customizes, detects conflicts, unbinds, persists, and resets")
    @MainActor
    func shortcutManagerPersistenceAndConflicts() {
        let suiteName = "gitwish.test.keymap.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let manager = ShortcutManager(defaults: defaults, keyPrefix: "test.keymap")
        #expect(manager.customizedCount == 0)
        #expect(manager.doubleShiftEnabled == true)

        // Conflict detection with existing Push (⌘⇧K)
        let pushShortcut = KeyShortcut(key: .k, modifiers: [.command, .shift])
        #expect(manager.conflict(for: pushShortcut, excluding: .pull) == .push)
        #expect(manager.conflict(for: pushShortcut, excluding: .push) == nil)

        // Replace conflict: bind ⌘⇧K to .pull -> .push becomes unbound
        manager.setShortcut(pushShortcut, for: .pull, clearConflicts: true)
        #expect(manager.shortcut(for: .pull) == pushShortcut)
        #expect(manager.shortcut(for: .push) == nil)
        #expect(manager.isCustomized(.pull) == true)
        #expect(manager.isCustomized(.push) == true)
        #expect(manager.customizedCount == 2)

        manager.doubleShiftEnabled = false

        // Reload in a fresh manager instance
        let reloaded = ShortcutManager(defaults: defaults, keyPrefix: "test.keymap")
        #expect(reloaded.shortcut(for: .pull) == pushShortcut)
        #expect(reloaded.shortcut(for: .push) == nil)
        #expect(reloaded.doubleShiftEnabled == false)

        // Single reset & full reset
        reloaded.resetShortcut(for: .pull)
        #expect(reloaded.shortcut(for: .pull) == ShortcutAction.pull.defaultShortcut)
        #expect(reloaded.isCustomized(.pull) == false)

        reloaded.resetAllShortcuts()
        #expect(reloaded.customizedCount == 0)
        #expect(reloaded.shortcut(for: .push) == ShortcutAction.push.defaultShortcut)
        #expect(reloaded.doubleShiftEnabled == true)
    }

    @Test("DoubleShiftTracker detects quick double Shift and rejects interruptions")
    func doubleShiftTrackerStateMachine() {
        var tracker = DoubleShiftTracker(maxInterval: 0.35)

        // Normal double shift within interval
        #expect(tracker.handleFlagsChanged(shiftPressed: true, otherModifiersPressed: false, timestamp: 1.0) == false)
        #expect(tracker.handleFlagsChanged(shiftPressed: false, otherModifiersPressed: false, timestamp: 1.1) == false)
        #expect(tracker.handleFlagsChanged(shiftPressed: true, otherModifiersPressed: false, timestamp: 1.25) == false)
        #expect(tracker.handleFlagsChanged(shiftPressed: false, otherModifiersPressed: false, timestamp: 1.35) == true)

        // Timeout between first up and second down
        #expect(tracker.handleFlagsChanged(shiftPressed: true, otherModifiersPressed: false, timestamp: 2.0) == false)
        #expect(tracker.handleFlagsChanged(shiftPressed: false, otherModifiersPressed: false, timestamp: 2.1) == false)
        #expect(tracker.handleFlagsChanged(shiftPressed: true, otherModifiersPressed: false, timestamp: 2.7) == false)
        #expect(tracker.handleFlagsChanged(shiftPressed: false, otherModifiersPressed: false, timestamp: 2.8) == false)

        // Interrupted by normal keyDown (e.g. typing capital letters)
        #expect(tracker.handleFlagsChanged(shiftPressed: true, otherModifiersPressed: false, timestamp: 3.0) == false)
        tracker.handleKeyDown()
        #expect(tracker.handleFlagsChanged(shiftPressed: false, otherModifiersPressed: false, timestamp: 3.1) == false)
        #expect(tracker.handleFlagsChanged(shiftPressed: true, otherModifiersPressed: false, timestamp: 3.2) == false)
        #expect(tracker.handleFlagsChanged(shiftPressed: false, otherModifiersPressed: false, timestamp: 3.3) == false)

        // Interrupted by another modifier key
        #expect(tracker.handleFlagsChanged(shiftPressed: true, otherModifiersPressed: false, timestamp: 4.0) == false)
        #expect(tracker.handleFlagsChanged(shiftPressed: false, otherModifiersPressed: true, timestamp: 4.1) == false)
        #expect(tracker.handleFlagsChanged(shiftPressed: true, otherModifiersPressed: false, timestamp: 4.2) == false)
        #expect(tracker.handleFlagsChanged(shiftPressed: false, otherModifiersPressed: false, timestamp: 4.3) == false)
    }

    @Test("KeyShortcut validation and ShortcutManager action search work accurately")
    @MainActor
    func shortcutValidationAndSearch() {
        #expect(KeyShortcut(key: .k, modifiers: [.command]).isValidGlobalShortcut == true)
        #expect(KeyShortcut(key: .r, modifiers: [.control]).isValidGlobalShortcut == true)
        #expect(KeyShortcut(key: .f5, modifiers: []).isValidGlobalShortcut == true)
        #expect(KeyShortcut(key: .downArrow, modifiers: [.option]).isValidGlobalShortcut == true)
        #expect(KeyShortcut(key: .a, modifiers: []).isValidGlobalShortcut == false)
        #expect(KeyShortcut(key: .a, modifiers: [.option]).isValidGlobalShortcut == false)

        let suiteName = "gitwish.test.search.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let manager = ShortcutManager(defaults: defaults, keyPrefix: "test.search")
        let pushMatches = manager.matchingActions(query: "push")
        #expect(pushMatches.contains(.push))
        #expect(pushMatches.contains(.commitAndPush))

        let shortcutMatches = manager.matchingActions(query: "⌘K")
        #expect(shortcutMatches.contains(.focusCommit))

        let chineseMatches = manager.matchingActions(query: "终端")
        #expect(chineseMatches.contains(.toggleTerminal))
        #expect(chineseMatches.contains(.newTerminalTab))
    }

    @MainActor
    @Test("AppState auto-falls back to single-column for single-sided files and restores side-by-side on file switch")
    func diffDisplayModeAutoSingleColumnAndRestore() async throws {
        let fm = FileManager.default
        let tempDir = fm.temporaryDirectory.appendingPathComponent("gitwish-diffmode-\(UUID().uuidString)")
        try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempDir) }

        let repoPath = tempDir.path
        try runSyncGit(["init"], in: repoPath)
        try runSyncGit(["config", "user.name", "Test"], in: repoPath)
        try runSyncGit(["config", "user.email", "test@example.com"], in: repoPath)

        // Commit 1: base files (modified.txt, to_delete.txt, empty_head.txt)
        try "line1\nline2\n".write(to: tempDir.appendingPathComponent("modified.txt"), atomically: true, encoding: .utf8)
        try "old1\nold2\n".write(to: tempDir.appendingPathComponent("to_delete.txt"), atomically: true, encoding: .utf8)
        try "".write(to: tempDir.appendingPathComponent("empty_head.txt"), atomically: true, encoding: .utf8)
        try runSyncGit(["add", "."], in: repoPath)
        try runSyncGit(["commit", "-m", "init"], in: repoPath)

        // Commit 2: add commit_added.txt, delete to_delete.txt, modify modified.txt
        try "added in commit\n".write(to: tempDir.appendingPathComponent("commit_added.txt"), atomically: true, encoding: .utf8)
        try fm.removeItem(at: tempDir.appendingPathComponent("to_delete.txt"))
        try "line1\nline2_c2\n".write(to: tempDir.appendingPathComponent("modified.txt"), atomically: true, encoding: .utf8)
        try runSyncGit(["add", "-A"], in: repoPath)
        try runSyncGit(["commit", "-m", "commit2"], in: repoPath)
        let commit2Hash = try runSyncGitOutput(["rev-parse", "HEAD"], in: repoPath).trimmingCharacters(in: .whitespacesAndNewlines)

        // Working tree changes:
        // - modified.txt (.modified with both sides)
        // - empty_head.txt (.modified but empty in HEAD -> single-sided content)
        // - untracked.txt (.untracked)
        // - commit_added.txt (.deleted)
        try "line1\nline2_working\n".write(to: tempDir.appendingPathComponent("modified.txt"), atomically: true, encoding: .utf8)
        try "now has content\n".write(to: tempDir.appendingPathComponent("empty_head.txt"), atomically: true, encoding: .utf8)
        try "brand new\n".write(to: tempDir.appendingPathComponent("untracked.txt"), atomically: true, encoding: .utf8)
        try fm.removeItem(at: tempDir.appendingPathComponent("commit_added.txt"))

        let appState = AppState()
        appState.repos = [RepoItem(name: "DiffModeRepo", path: repoPath, branch: "main", dirtyCount: 0, worktrees: [], isWorktree: false)]
        appState.activeRepoID = repoPath
        appState.preferredDiffDisplayMode = .sideBySide
        appState.diffDisplayMode = .sideBySide

        let modWorking = FileChange(path: "modified.txt", status: .modified)
        let untrackedWorking = FileChange(path: "untracked.txt", status: .untracked)
        let deletedWorking = FileChange(path: "commit_added.txt", status: .deleted)
        let emptyHeadWorking = FileChange(path: "empty_head.txt", status: .modified)

        // 1. Working tree files default to .sideBySide ("双排")
        await appState.openWorkingDiff(for: modWorking)
        #expect(appState.diffDisplayMode == .sideBySide)
        #expect(appState.preferredDiffDisplayMode == .sideBySide)

        await appState.openWorkingDiff(for: untrackedWorking)
        #expect(appState.diffDisplayMode == .sideBySide)
        #expect(appState.preferredDiffDisplayMode == .sideBySide)

        await appState.openWorkingDiff(for: deletedWorking)
        #expect(appState.diffDisplayMode == .sideBySide)
        #expect(appState.preferredDiffDisplayMode == .sideBySide)

        await appState.openWorkingDiff(for: modWorking)
        #expect(appState.diffDisplayMode == .sideBySide)

        // 2. Commit files
        let commitAdded = FileChange(path: "commit_added.txt", status: .added, isChecked: false)
        let commitDeleted = FileChange(path: "to_delete.txt", status: .deleted, isChecked: false)
        let commitModified = FileChange(path: "modified.txt", status: .modified, isChecked: false)

        await appState.openCommitDiff(commitHash: commit2Hash, file: commitAdded)
        #expect(appState.diffDisplayMode == .unified)
        #expect(appState.preferredDiffDisplayMode == .sideBySide)

        await appState.openCommitDiff(commitHash: commit2Hash, file: commitDeleted)
        #expect(appState.diffDisplayMode == .unified)
        #expect(appState.preferredDiffDisplayMode == .sideBySide)

        await appState.openCommitDiff(commitHash: commit2Hash, file: commitModified)
        #expect(appState.diffDisplayMode == .sideBySide)

        // 3. Cross-panel switch: untracked working file -> modified commit file
        await appState.openWorkingDiff(for: untrackedWorking)
        #expect(appState.diffDisplayMode == .sideBySide)
        await appState.openCommitDiff(commitHash: commit2Hash, file: commitModified)
        #expect(appState.diffDisplayMode == .sideBySide)

        // 4. Working .modified file empty in HEAD stays .sideBySide
        await appState.openWorkingDiff(for: emptyHeadWorking)
        #expect(appState.diffDisplayMode == .sideBySide)
        #expect(appState.preferredDiffDisplayMode == .sideBySide)
        await appState.openWorkingDiff(for: modWorking)
        #expect(appState.diffDisplayMode == .sideBySide)

        // 5. Explicit user preference (.unified) stays .unified on .modified files
        appState.setUserDiffDisplayMode(.unified)
        await appState.openWorkingDiff(for: modWorking)
        #expect(appState.diffDisplayMode == .unified)
        await appState.openCommitDiff(commitHash: commit2Hash, file: commitModified)
        #expect(appState.diffDisplayMode == .unified)

        // 6. SideBySideDiffView updates splitView.isHidden when toggling isEditable in .unified mode
        let diff = DiffParser.buildSideBySide(
            leftContent: "let a = 1\n",
            rightContent: "let a = 2\n",
            unifiedDiff: "@@ -1,1 +1,1 @@\n-let a = 1\n+let a = 2\n"
        )
        let hosting = NSHostingView(
            rootView: SideBySideDiffView(
                diffResult: diff,
                filePath: "test.swift",
                isEditable: true,
                displayMode: .unified,
                fontSize: XcodeTheme.defaultCodeFontSize,
                clearToken: 0,
                scrollTarget: nil
            ) { _ in }
            .frame(width: 800, height: 500)
        )
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 800, height: 500),
            styleMask: [.titled, .resizable],
            backing: .buffered,
            defer: false
        )
        window.contentView = hosting
        window.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(80))

        func findViews<T: NSView>(of type: T.Type, in root: NSView) -> [T] {
            var res: [T] = []
            if let t = root as? T { res.append(t) }
            for sub in root.subviews { res.append(contentsOf: findViews(of: type, in: sub)) }
            return res
        }

        let split = try #require(findViews(of: BalancedDiffSplitView.self, in: hosting).first)
        #expect(split.isHidden == false)

        hosting.rootView = SideBySideDiffView(
            diffResult: diff,
            filePath: "test.swift",
            isEditable: false,
            displayMode: .unified,
            fontSize: XcodeTheme.defaultCodeFontSize,
            clearToken: 0,
            scrollTarget: nil
        ) { _ in }
        .frame(width: 800, height: 500)
        window.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(80))

        #expect(split.isHidden == true)

        // Switch back to editable .unified
        hosting.rootView = SideBySideDiffView(
            diffResult: diff,
            filePath: "test.swift",
            isEditable: true,
            displayMode: .unified,
            fontSize: XcodeTheme.defaultCodeFontSize,
            clearToken: 0,
            scrollTarget: nil
        ) { _ in }
        .frame(width: 800, height: 500)
        window.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(80))

        #expect(split.isHidden == false)
    }

    @MainActor
    @Test("AppState.confirmUndoLastCommit succeeds even after alert dismissal clears pendingUndoLastCommit")
    func appStateUndoLastCommitSurvivesAlertDismissal() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gitwish-appstate-undo-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let repoPath = tempDir.path
        try runSyncGit(["init"], in: repoPath)
        try runSyncGit(["config", "user.name", "Test User"], in: repoPath)
        try runSyncGit(["config", "user.email", "test@example.com"], in: repoPath)

        let fileA = tempDir.appendingPathComponent("a.txt")
        try "v1\n".write(to: fileA, atomically: true, encoding: .utf8)
        try runSyncGit(["add", "a.txt"], in: repoPath)
        try runSyncGit(["commit", "-m", "initial commit"], in: repoPath)

        try "v2\n".write(to: fileA, atomically: true, encoding: .utf8)
        try runSyncGit(["add", "a.txt"], in: repoPath)
        try runSyncGit(["commit", "-m", "second commit to undo"], in: repoPath)

        let state = AppState()
        _ = try #require(await state.addRepo(at: repoPath, selectAfterAdd: true, persist: false))
        let targetCommit = try #require(state.commits.first)
        #expect(targetCommit.subject == "second commit to undo")

        state.requestUndoLastCommit(targetCommit)
        // Simulate SwiftUI dismissing the alert synchronously before the confirm Task runs
        state.cancelUndoLastCommit()
        #expect(state.pendingUndoLastCommit == nil)

        await state.confirmUndoLastCommit(targetCommit)

        #expect(state.commits.count == 1)
        #expect(state.commits.first?.subject == "initial commit")
        #expect(state.commitMessage == "second commit to undo")
        #expect(state.workingChanges.contains(where: { $0.path == "a.txt" }))
    }

    @Test("GitRunner.log supports branchScope .branch and .allBranches")
    func gitRunnerLogBranchScope() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gitwish-log-scope-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let repoPath = tempDir.path
        try runSyncGit(["init", "-b", "main"], in: repoPath)
        try runSyncGit(["config", "user.name", "Test User"], in: repoPath)
        try runSyncGit(["config", "user.email", "test@example.com"], in: repoPath)

        let fileA = tempDir.appendingPathComponent("a.txt")
        try "base\n".write(to: fileA, atomically: true, encoding: .utf8)
        try runSyncGit(["add", "a.txt"], in: repoPath)
        try runSyncGit(["commit", "-m", "base commit"], in: repoPath)

        try runSyncGit(["checkout", "-b", "feature"], in: repoPath)
        let fileB = tempDir.appendingPathComponent("b.txt")
        try "feature work\n".write(to: fileB, atomically: true, encoding: .utf8)
        try runSyncGit(["add", "b.txt"], in: repoPath)
        try runSyncGit(["commit", "-m", "feature commit"], in: repoPath)

        try runSyncGit(["checkout", "main"], in: repoPath)

        let runner = GitRunner()
        let mainLog = try await runner.log(at: repoPath, branchScope: .currentBranch)
        #expect(mainLog.map(\.subject) == ["base commit"])

        let featureLog = try await runner.log(at: repoPath, branchScope: .branch("feature"))
        #expect(featureLog.map(\.subject) == ["feature commit", "base commit"])

        let allLog = try await runner.log(at: repoPath, branchScope: .allBranches)
        #expect(allLog.map(\.subject).contains("feature commit"))
        #expect(allLog.map(\.subject).contains("base commit"))
    }

    @Test("GitRunner.cherryPick handles clean commit, noCommit, conflicts, abort, and continue")
    func gitRunnerCherryPickLifecycle() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gitwish-cherrypick-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let repoPath = tempDir.path
        try runSyncGit(["init", "-b", "main"], in: repoPath)
        try runSyncGit(["config", "user.name", "Test User"], in: repoPath)
        try runSyncGit(["config", "user.email", "test@example.com"], in: repoPath)

        let sharedFile = tempDir.appendingPathComponent("shared.txt")
        try "line1\n".write(to: sharedFile, atomically: true, encoding: .utf8)
        try runSyncGit(["add", "shared.txt"], in: repoPath)
        try runSyncGit(["commit", "-m", "base"], in: repoPath)

        // Create feature branch with a clean commit and a conflicting commit
        try runSyncGit(["checkout", "-b", "feature"], in: repoPath)
        let cleanFile = tempDir.appendingPathComponent("clean.txt")
        try "hello\n".write(to: cleanFile, atomically: true, encoding: .utf8)
        try runSyncGit(["add", "clean.txt"], in: repoPath)
        try runSyncGit(["commit", "-m", "feat: add clean file"], in: repoPath)
        let cleanHash = try runSyncGitOutput(["rev-parse", "HEAD"], in: repoPath)
            .trimmingCharacters(in: .whitespacesAndNewlines)

        try "from feature\n".write(to: sharedFile, atomically: true, encoding: .utf8)
        try runSyncGit(["add", "shared.txt"], in: repoPath)
        try runSyncGit(["commit", "-m", "feat: edit shared on feature"], in: repoPath)
        let conflictHash = try runSyncGitOutput(["rev-parse", "HEAD"], in: repoPath)
            .trimmingCharacters(in: .whitespacesAndNewlines)

        // Switch back to main and create a conflicting change on shared.txt
        try runSyncGit(["checkout", "main"], in: repoPath)
        try "from main\n".write(to: sharedFile, atomically: true, encoding: .utf8)
        try runSyncGit(["add", "shared.txt"], in: repoPath)
        try runSyncGit(["commit", "-m", "main: edit shared"], in: repoPath)

        let runner = GitRunner()

        // 1. Clean cherry-pick with --no-commit
        let noCommitOutcome = try await runner.cherryPick(at: repoPath, commitHash: cleanHash, noCommit: true)
        #expect(noCommitOutcome == .succeeded)
        #expect(await runner.isCherryPickInProgress(at: repoPath) == false)
        let statusAfterNoCommit = try await runner.status(at: repoPath)
        #expect(statusAfterNoCommit.contains(where: { $0.path == "clean.txt" }))
        try runSyncGit(["reset", "--hard", "HEAD"], in: repoPath)

        // 2. Clean cherry-pick creating a commit
        let cleanOutcome = try await runner.cherryPick(at: repoPath, commitHash: cleanHash)
        #expect(cleanOutcome == .succeeded)
        let logAfterClean = try await runner.log(at: repoPath, limit: 5)
        #expect(logAfterClean.first?.subject == "feat: add clean file")

        // 3. Conflicting cherry-pick -> abort
        let conflictOutcome1 = try await runner.cherryPick(at: repoPath, commitHash: conflictHash)
        if case .conflicts = conflictOutcome1 {
            // Expected
        } else {
            Issue.record("Expected conflicts for \(conflictHash)")
        }
        #expect(await runner.isCherryPickInProgress(at: repoPath) == true)

        try await runner.cherryPickAbort(at: repoPath)
        #expect(await runner.isCherryPickInProgress(at: repoPath) == false)

        // 4. Conflicting cherry-pick -> guard unresolved -> resolve -> continue
        let conflictOutcome2 = try await runner.cherryPick(at: repoPath, commitHash: conflictHash)
        if case .conflicts = conflictOutcome2 {
            // Expected
        } else {
            Issue.record("Expected conflicts on second cherry-pick")
        }

        // Continuing while conflict markers remain should fail
        await #expect(throws: GitError.self) {
            try await runner.cherryPickContinue(at: repoPath)
        }

        // Resolve conflict markers and continue (cherryPickContinue stages resolved files)
        try "resolved content\n".write(to: sharedFile, atomically: true, encoding: .utf8)
        try await runner.cherryPickContinue(at: repoPath)

        #expect(await runner.isCherryPickInProgress(at: repoPath) == false)
        let logAfterContinue = try await runner.log(at: repoPath, limit: 5)
        #expect(logAfterContinue.first?.subject == "feat: edit shared on feature")
    }

    @MainActor
    @Test("Refactored layout invariants: b2+b3 hide with b1, Run opens runBottom tab, Terminal covers Diff")
    func refactoredLayoutInvariants() async throws {
        let appState = AppState()
        appState.activeSidebarTab = .git
        appState.showRunPanel = false
        appState.selectedCommitID = "abc1234"
        appState.showCommitDetailPane = true

        #expect(appState.isB1Visible == true)
        #expect(appState.isCommitDetailVisible == true)

        // 1. Switching away from Git (hiding b1) must immediately hide b2+b3
        appState.selectSidebarTab(.files)
        #expect(appState.isB1Visible == false)
        #expect(appState.isCommitDetailVisible == false)

        // Switching back to Git restores b1 and b2+b3
        appState.selectSidebarTab(.git)
        #expect(appState.isB1Visible == true)
        #expect(appState.isCommitDetailVisible == true)

        // Collapsing sidebar hides b1 and b2+b3
        appState.selectSidebarTab(.git)
        #expect(appState.activeSidebarTab == nil)
        #expect(appState.isB1Visible == false)
        #expect(appState.isCommitDetailVisible == false)

        // 2. Switching to Run opens Run in b1 slot and spawns a fresh .runBottom terminal tab in b2+b3 slot
        appState.toggleRunPanel()
        #expect(appState.isRunPanelVisible == true)
        #expect(appState.isRunTerminalVisible == true)
        #expect(appState.isCommitDetailVisible == false)
        #expect(appState.terminalManager.tabs(for: appState.activeTerminalRepoKey, pane: .runBottom).count == 1)

        // 3. Opening Terminal opens both Terminal overlay and Agent Sessions sidebar
        appState.toggleRunPanel() // close Run -> activeSidebarTab is still .git
        #expect(appState.isB1Visible == true)
        #expect(appState.isCommitDetailVisible == true)

        appState.toggleTerminalOverlay()
        #expect(appState.showTerminalOverlay == true)
        #expect(appState.activeSidebarTab == .agentSessions)
        #expect(appState.isB1Visible == false)
        #expect(appState.isCommitDetailVisible == false)
        #expect(appState.terminalManager.tabs(for: appState.activeTerminalRepoKey, pane: .overlay).count == 1)

        // Switching left sidebar to Files keeps Terminal overlay active
        appState.selectSidebarTab(.files)
        #expect(appState.activeSidebarTab == .files)
        #expect(appState.showTerminalOverlay == true)

        // Switching back to Git restores b1 and b2+b3 while keeping Terminal overlay active
        appState.selectSidebarTab(.git)
        #expect(appState.isB1Visible == true)
        #expect(appState.isCommitDetailVisible == true)
        #expect(appState.showTerminalOverlay == true)

        appState.terminateAllTerminals()
    }

    @Test("WorkspaceSearchService matches VS Code case, whole word, regex, glob, gitignore, and replace semantics")
    func workspaceSearchServiceVSCodeSemantics() throws {
        let fm = FileManager.default
        let tempDir = fm.temporaryDirectory.appendingPathComponent("gitwish-search-test-\(UUID().uuidString)")
        try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempDir) }

        try runSyncGit(["init"], in: tempDir.path)

        let sourcesDir = tempDir.appendingPathComponent("Sources")
        let docsDir = tempDir.appendingPathComponent("Docs")
        let ignoredDir = tempDir.appendingPathComponent("IgnoredDir")
        try fm.createDirectory(at: sourcesDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: docsDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: ignoredDir, withIntermediateDirectories: true)

        try "IgnoredDir/\n".write(to: tempDir.appendingPathComponent(".gitignore"), atomically: true, encoding: .utf8)
        try """
        let foo = 1
        let FooBar = 2
        let FOO = foo + FooBar
        """.write(to: sourcesDir.appendingPathComponent("App.swift"), atomically: true, encoding: .utf8)
        try "This doc mentions foo and bar.\n".write(to: docsDir.appendingPathComponent("Guide.md"), atomically: true, encoding: .utf8)
        try "secret foo inside ignored dir\n".write(to: ignoredDir.appendingPathComponent("secret.txt"), atomically: true, encoding: .utf8)
        // Binary file containing NUL bytes should be skipped
        try Data([0x66, 0x6F, 0x6F, 0x00, 0xFF]).write(to: sourcesDir.appendingPathComponent("bin.dat"))

        let service = WorkspaceSearchService()

        // 1. Default case-insensitive search respects .gitignore and skips binary
        let basic = service.search(in: tempDir.path, options: WorkspaceSearchOptions(query: "foo"))
        #expect(basic.errorMessage == nil)
        #expect(basic.files.map(\.relativePath) == ["Docs/Guide.md", "Sources/App.swift"])
        #expect(basic.totalMatchCount == 6) // 1 in Guide.md + 5 in App.swift

        // 2. Match Case (Aa)
        let matchCase = service.search(
            in: tempDir.path,
            options: WorkspaceSearchOptions(query: "Foo", isCaseSensitive: true)
        )
        #expect(matchCase.totalMatchCount == 2) // FooBar x2 in App.swift

        // 3. Whole Word (ab)
        let wholeWord = service.search(
            in: tempDir.path,
            options: WorkspaceSearchOptions(query: "foo", isWholeWord: true)
        )
        #expect(wholeWord.totalMatchCount == 4) // Guide.md:foo, App.swift:foo, FOO, foo (excludes FooBar)

        // 4. Regex (.*) + invalid regex error reporting
        let regexResult = service.search(
            in: tempDir.path,
            options: WorkspaceSearchOptions(query: "let\\s+(Foo\\w*)", isCaseSensitive: true, isRegex: true)
        )
        #expect(regexResult.totalMatchCount == 1)
        #expect(regexResult.files.first?.matches.first?.lineNumber == 2)

        let invalidRegex = service.search(
            in: tempDir.path,
            options: WorkspaceSearchOptions(query: "[unclosed", isRegex: true)
        )
        #expect(invalidRegex.errorMessage != nil)
        #expect(invalidRegex.files.isEmpty)

        // 5. Files to include / exclude globs
        let includedOnly = service.search(
            in: tempDir.path,
            options: WorkspaceSearchOptions(query: "foo", includePattern: "*.swift")
        )
        #expect(includedOnly.files.map(\.relativePath) == ["Sources/App.swift"])

        let excludedDocs = service.search(
            in: tempDir.path,
            options: WorkspaceSearchOptions(query: "foo", excludePattern: "Docs/**")
        )
        #expect(excludedDocs.files.map(\.relativePath) == ["Sources/App.swift"])

        // 6. Disabling useIgnoreFiles includes .gitignore'd files
        let withIgnored = service.search(
            in: tempDir.path,
            options: WorkspaceSearchOptions(query: "foo", useIgnoreFiles: false)
        )
        #expect(withIgnored.files.contains(where: { $0.relativePath == "IgnoredDir/secret.txt" }))

        // 7. Preserve Case (AB) and Replace All in file
        #expect(WorkspaceSearchService.applyPreserveCase(source: "FOO", target: "bar") == "BAR")
        #expect(WorkspaceSearchService.applyPreserveCase(source: "Foo", target: "bar") == "Bar")
        #expect(WorkspaceSearchService.applyPreserveCase(source: "foo", target: "Bar") == "bar")

        let replaceOptions = WorkspaceSearchOptions(query: "foo", isWholeWord: true)
        let toReplace = service.search(in: tempDir.path, options: replaceOptions)
        let appFile = try #require(toReplace.files.first(where: { $0.relativePath == "Sources/App.swift" }))
        let replacedCount = try service.replaceMatchesInFile(
            in: tempDir.path,
            fileResult: appFile,
            replacementTemplate: "baz",
            options: replaceOptions,
            preserveCase: true
        )
        #expect(replacedCount == 3)
        let updatedApp = try String(contentsOf: sourcesDir.appendingPathComponent("App.swift"), encoding: .utf8)
        #expect(updatedApp.contains("let baz = 1"))
        #expect(updatedApp.contains("let FooBar = 2"))
        #expect(updatedApp.contains("let BAZ = baz + FooBar"))
    }

    @Test("AppState sidebar search tab switches cleanly and increments search focus token")
    @MainActor
    func sidebarSearchTabBehavior() {
        let appState = AppState()
        let initialFocus = appState.searchFocusToken

        appState.selectSidebarTab(.search)
        #expect(appState.activeSidebarTab == .search)
        #expect(appState.searchFocusToken == initialFocus + 1)
        #expect(appState.isB1Visible == false)

        // Clicking search tab again collapses sidebar (VS Code toggle behavior)
        appState.selectSidebarTab(.search)
        #expect(appState.activeSidebarTab == nil)

        appState.terminateAllTerminals()
    }

    @Test("Perform commit with empty message auto-generates commit message and commits")
    @MainActor
    func performCommitWithEmptyMessageAutoGeneratesAndCommits() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gitwish-autocommit-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        try runSyncGit(["init"], in: tempDir.path)
        try runSyncGit(["config", "user.name", "Tester"], in: tempDir.path)
        try runSyncGit(["config", "user.email", "tester@example.com"], in: tempDir.path)

        let fileURL = tempDir.appendingPathComponent("hello.txt")
        try "initial\n".write(to: fileURL, atomically: true, encoding: .utf8)
        try runSyncGit(["add", "hello.txt"], in: tempDir.path)
        try runSyncGit(["commit", "-m", "chore: initial"], in: tempDir.path)

        try "initial\nupdated line\n".write(to: fileURL, atomically: true, encoding: .utf8)

        let generatedMessage = "feat: update hello.txt content"
        let state = AppState(commitMessageGenerateHandler: { diffContext, _, _, _ in
            #expect(diffContext.contains("updated line"))
            return generatedMessage
        })
        defer { state.terminateAllTerminals() }

        let repo = RepoItem(
            name: "autocommit",
            path: tempDir.path,
            branch: "main",
            dirtyCount: 1,
            worktrees: [],
            isWorktree: false,
            isGitRepo: true
        )
        state.repos = [repo]
        state.activeRepoID = repo.id
        await state.refreshActiveRepo(forceReloadLog: true)

        #expect(state.commitMessage.isEmpty)
        #expect(state.canCommit == true)

        // When Agent config is not configured, clicking commit with empty message prompts Settings and does not commit
        state.agentConfig = AgentConfig(preset: .none)
        let blocked = await state.performCommit()
        #expect(blocked == false)
        #expect(state.showSettingsSheet == true)
        #expect(state.statusBanner == "请先输入提交信息，或在「设置 → Agent 集成」中配置自动生成")

        // When Agent config is ready, clicking commit with empty message auto-generates and commits
        state.showSettingsSheet = false
        state.agentConfig = AgentConfig(preset: .claudeCode)
        let committed = await state.performCommit()
        #expect(committed == true)
        #expect(state.commitMessage.isEmpty)
        #expect(state.statusBanner == "提交成功")
        #expect(state.workingChanges.isEmpty)

        let headSubject = try runSyncGitOutput(["log", "-1", "--pretty=%s"], in: tempDir.path)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        #expect(headSubject == generatedMessage)

        // When commit message is already provided, commit succeeds even without AI config
        try "initial\nupdated line\nmanual line\n".write(to: fileURL, atomically: true, encoding: .utf8)
        await state.refreshActiveRepo(forceReloadLog: true)
        state.agentConfig = AgentConfig(preset: .none)
        state.commitMessage = "docs: manual commit message"
        let manualCommitted = await state.performCommit()
        #expect(manualCommitted == true)

        let manualSubject = try runSyncGitOutput(["log", "-1", "--pretty=%s"], in: tempDir.path)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        #expect(manualSubject == "docs: manual commit message")
    }

    @Test("TopBarView vertically centers window traffic light buttons initially and after resize")
    @MainActor
    func topBarVerticallyCentersTrafficLights() async throws {
        let appState = AppState()
        let rootView = VStack(spacing: 0) {
            TopBarView()
                .environment(appState)
            Color.clear
        }
        .ignoresSafeArea(.container, edges: .top)

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 960, height: 600),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.contentView = NSHostingView(rootView: rootView)
        window.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(50))
        window.layoutIfNeeded()

        let expectedCenterY = window.frame.height - 19.0
        for type in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            let button = try #require(window.standardWindowButton(type))
            let midYInWindow = button.convert(NSPoint(x: 0, y: button.bounds.midY), to: nil).y
            #expect(abs(midYInWindow - expectedCenterY) <= 1.0, "Button \(type) midY \(midYInWindow) != expected \(expectedCenterY)")
        }

        // Verify traffic lights stay centered after window resize
        window.setContentSize(NSSize(width: 1120, height: 720))
        window.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(50))
        window.layoutIfNeeded()

        let resizedExpectedCenterY = window.frame.height - 19.0
        for type in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            let button = try #require(window.standardWindowButton(type))
            let midYInWindow = button.convert(NSPoint(x: 0, y: button.bounds.midY), to: nil).y
            #expect(abs(midYInWindow - resizedExpectedCenterY) <= 1.0, "Resized button \(type) midY \(midYInWindow) != expected \(resizedExpectedCenterY)")
        }
    }

    @Test("RepoHierarchyBuilder groups multi-repo workspace folders with nested subdirectories, worktrees, collapse, and search")
    func repoHierarchyBuilderTreeAndFlatten() {
        let hearthRoot = "/Users/dev/CODE/Hearth"
        let repos: [RepoItem] = [
            RepoItem(
                name: "standalone",
                path: "/Users/dev/CODE/standalone",
                branch: "main",
                dirtyCount: 1,
                worktrees: [],
                isWorktree: false
            ),
            RepoItem(
                name: "web",
                path: "\(hearthRoot)/web",
                branch: "main",
                dirtyCount: 2,
                worktrees: [],
                isWorktree: false,
                workspaceRootPath: hearthRoot
            ),
            RepoItem(
                name: "web [feat-ui]",
                path: "/Users/dev/CODE/web-wt",
                branch: "feat-ui",
                dirtyCount: 1,
                worktrees: [],
                isWorktree: true,
                parentRepoPath: "\(hearthRoot)/web",
                workspaceRootPath: hearthRoot
            ),
            RepoItem(
                name: "auth",
                path: "\(hearthRoot)/services/auth",
                branch: "develop",
                dirtyCount: 0,
                worktrees: [],
                isWorktree: false,
                workspaceRootPath: hearthRoot
            ),
            RepoItem(
                name: "api",
                path: "\(hearthRoot)/services/api",
                branch: "main",
                dirtyCount: 3,
                worktrees: [],
                isWorktree: false,
                workspaceRootPath: hearthRoot
            )
        ]

        let tree = RepoHierarchyBuilder.buildTree(from: repos)
        #expect(tree.count == 2)

        guard case .repo(let standaloneLeaf) = tree[0] else {
            Issue.record("Expected standalone repo first")
            return
        }
        #expect(standaloneLeaf.indexedRepo.repo.name == "standalone")

        guard case .folder(let hearthFolder) = tree[1] else {
            Issue.record("Expected Hearth folder second")
            return
        }
        #expect(hearthFolder.name == "Hearth")
        #expect(hearthFolder.isWorkspaceRoot == true)
        #expect(hearthFolder.repoCount == 3)
        #expect(hearthFolder.totalDirtyCount == 6)
        #expect(hearthFolder.children.count == 2) // "services" subfolder + "web" repo

        // Flatten expanded
        let expandedRows = RepoHierarchyBuilder.flatten(nodes: tree, collapsedFolderIDs: [], isSearching: false)
        // standalone(0), Hearth(0), services(1), api(2), auth(2), web(1), web [feat-ui](2)
        #expect(expandedRows.count == 7)
        if case .folder(let f, let depth, let isExpanded) = expandedRows[1] {
            #expect(f.name == "Hearth")
            #expect(depth == 0)
            #expect(isExpanded == true)
        } else {
            Issue.record("Expected Hearth folder row at index 1")
        }
        if case .folder(let sub, let depth, _) = expandedRows[2] {
            #expect(sub.name == "services")
            #expect(depth == 1)
        } else {
            Issue.record("Expected services subfolder row at index 2")
        }
        if case .repo(let apiItem, let depth, _) = expandedRows[3] {
            #expect(apiItem.repo.name == "api")
            #expect(depth == 2)
        } else {
            Issue.record("Expected api repo row at index 3")
        }
        if case .repo(let wtItem, let depth, _) = expandedRows[6] {
            #expect(wtItem.repo.name == "web [feat-ui]")
            #expect(depth == 2)
        } else {
            Issue.record("Expected worktree row at index 6")
        }

        // Flatten with Hearth collapsed
        let collapsedRows = RepoHierarchyBuilder.flatten(
            nodes: tree,
            collapsedFolderIDs: [hearthFolder.id],
            isSearching: false
        )
        #expect(collapsedRows.count == 2) // standalone + collapsed Hearth

        // Searching "auth" auto-expands Hearth -> services -> auth even when collapsed
        let searchTree = RepoHierarchyBuilder.buildTree(from: repos, searchQuery: "auth")
        let searchRows = RepoHierarchyBuilder.flatten(
            nodes: searchTree,
            collapsedFolderIDs: [hearthFolder.id],
            isSearching: true
        )
        #expect(searchRows.count == 3) // Hearth -> services -> auth
    }

    @Test("AppState imports multi-repo folder with hierarchy metadata, persists it, rescans, and removes group")
    @MainActor
    func appStateMultiRepoFolderHierarchyPersistenceAndGroupActions() async throws {
        let suiteName = "gitwish.test.hierarchy.\(UUID().uuidString)"
        let isolatedDefaults = try #require(UserDefaults(suiteName: suiteName))
        defer {
            isolatedDefaults.removePersistentDomain(forName: suiteName)
        }

        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("gitwish-hearth-\(UUID().uuidString)")
        let standaloneRepo = tempRoot.appendingPathComponent("solo")
        let hearthDir = tempRoot.appendingPathComponent("Hearth")
        let frontendRepo = hearthDir.appendingPathComponent("frontend")
        let backendRepo = hearthDir.appendingPathComponent("backend")
        let corePkgRepo = hearthDir.appendingPathComponent("packages/core")

        for dir in [standaloneRepo, frontendRepo, backendRepo, corePkgRepo] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try runSyncGit(["init"], in: dir.path)
        }
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let resolvedHearth = hearthDir.resolvingSymlinksInPath().standardizedFileURL.path

        let state = AppState(repoDefaults: isolatedDefaults, autoLoadSavedRepos: false)
        await state.addRepos(urls: [standaloneRepo, hearthDir])

        #expect(state.repos.count == 4)
        let soloItem = state.repos.first { $0.name == "solo" }
        #expect(soloItem?.workspaceRootPath == nil)

        for childName in ["frontend", "backend", "core"] {
            let item = state.repos.first { $0.name == childName }
            #expect(item != nil)
            #expect(item?.workspaceRootPath == resolvedHearth)
            #expect(item?.workspaceGroupName == "Hearth")
        }

        // Verify tree builder builds Hearth -> packages -> core with real filesystem paths
        let builtTree = RepoHierarchyBuilder.buildTree(from: state.repos)
        #expect(builtTree.count == 2)
        if case .folder(let hearthNode) = builtTree[1] {
            #expect(hearthNode.name == "Hearth")
            #expect(hearthNode.repoCount == 3)
            #expect(hearthNode.children.count == 3) // packages subfolder + backend + frontend
            if case .folder(let packagesNode) = hearthNode.children[0] {
                #expect(packagesNode.name == "packages")
                #expect(packagesNode.repoCount == 1)
            } else {
                Issue.record("Expected packages subfolder inside Hearth")
            }
        } else {
            Issue.record("Expected Hearth folder node at top level")
        }

        // Reload in a fresh AppState to verify workspace hierarchy persists
        let reloaded = AppState(repoDefaults: isolatedDefaults, autoLoadSavedRepos: false)
        await reloaded.loadSavedRepos()
        #expect(reloaded.repos.count == 4)
        #expect(reloaded.repos.first(where: { $0.name == "core" })?.workspaceRootPath == resolvedHearth)
        #expect(reloaded.repos.first(where: { $0.name == "solo" })?.workspaceRootPath == nil)

        // Add a new child repo inside Hearth and rescan the workspace group
        let mobileRepo = hearthDir.appendingPathComponent("mobile")
        try FileManager.default.createDirectory(at: mobileRepo, withIntermediateDirectories: true)
        try runSyncGit(["init"], in: mobileRepo.path)
        await reloaded.rescanWorkspaceGroup(rootPath: resolvedHearth)
        #expect(reloaded.repos.count == 5)
        #expect(reloaded.repos.first(where: { $0.name == "mobile" })?.workspaceRootPath == resolvedHearth)

        // Remove the entire Hearth group; standalone repo remains
        await reloaded.removeWorkspaceGroup(rootPath: resolvedHearth)
        #expect(reloaded.repos.count == 1)
        #expect(reloaded.repos.first?.name == "solo")
    }

    @Test("Repo switcher IDEA dropdown opens without hanging and aligns to button")
    @MainActor
    func repoSwitcherIdeaDropdownOpensWithoutHanging() async throws {
        let appState = AppState()
        defer { appState.terminateAllTerminals() }

        appState.repos = [
            RepoItem(name: "alpha", path: "/tmp/alpha", branch: "main", dirtyCount: 2, worktrees: [], isWorktree: false, isGitRepo: true),
            RepoItem(name: "beta", path: "/tmp/beta", branch: "develop", dirtyCount: 0, worktrees: [], isWorktree: false, isGitRepo: true)
        ]
        appState.activeRepoID = appState.repos.first?.id

        let rootView = VStack(spacing: 0) {
            TopBarView()
                .environment(appState)
            Color.clear
        }
        .ignoresSafeArea(.container, edges: .top)

        let window = NSWindow(
            contentRect: NSRect(x: 100, y: 100, width: 960, height: 600),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = NSHostingView(rootView: rootView)
        window.orderFrontRegardless()
        window.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(80))

        for _ in 0..<2 {
            appState.showRepoSwitcherPopover = true
            try await Task.sleep(for: .milliseconds(200))

            let dropdownPanel = window.childWindows?.first {
                $0.identifier == NSUserInterfaceItemIdentifier("IdeaDropdownPanel")
            }
            let panel = try #require(dropdownPanel)
            #expect(panel.isVisible)
            #expect(panel.frame.width >= 360)
            #expect(panel.frame.height > 100)

            appState.showRepoSwitcherPopover = false
            try await Task.sleep(for: .milliseconds(100))

            let stillAttached = window.childWindows?.contains {
                $0.identifier == NSUserInterfaceItemIdentifier("IdeaDropdownPanel") && $0.isVisible
            } ?? false
            #expect(stillAttached == false)
        }

        for _ in 0..<2 {
            appState.showBranchPopover = true
            try await Task.sleep(for: .milliseconds(200))

            let branchPanel = window.childWindows?.first {
                $0.identifier == NSUserInterfaceItemIdentifier("IdeaDropdownPanel")
            }
            let panel = try #require(branchPanel)
            #expect(panel.isVisible)
            #expect(panel.frame.width >= 320)
            #expect(panel.frame.height > 100)

            appState.showBranchPopover = false
            try await Task.sleep(for: .milliseconds(100))

            let stillAttached = window.childWindows?.contains {
                $0.identifier == NSUserInterfaceItemIdentifier("IdeaDropdownPanel") && $0.isVisible
            } ?? false
            #expect(stillAttached == false)
        }
    }

    @Test("DiffSideResult.firstDiffLocation skips leading context and locates exact first changed line")
    func firstDiffLocationFindsExactChangedLine() {
        let baseLines = (1...150).map { "line \($0)" }
        var modifiedLines = baseLines
        modifiedLines[119] = "line 120 MODIFIED" // 1-based line 120
        let unified = """
        diff --git a/sample.swift b/sample.swift
        index 1111111..2222222 100644
        --- a/sample.swift
        +++ b/sample.swift
        @@ -117,7 +117,7 @@
         line 117
         line 118
         line 119
        -line 120
        +line 120 MODIFIED
         line 121
         line 122
         line 123
        """
        let result = DiffParser.buildSideBySide(
            leftContent: baseLines.joined(separator: "\n") + "\n",
            rightContent: modifiedLines.joined(separator: "\n") + "\n",
            unifiedDiff: unified
        )
        let loc = result.firstDiffLocation
        #expect(loc == DiffJumpLocation(leftLine: 120, rightLine: 120))
    }

    @Test("Workspace tabs: double-click opens pinned source tab, single-click diff reuses preview tab and auto-jumps to diff location")
    @MainActor
    func workspaceTabsAndSingleClickDiffAutoJump() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gitwish-tabs-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let repoPath = tempDir.path
        try runSyncGit(["init"], in: repoPath)
        try runSyncGit(["config", "user.name", "Test User"], in: repoPath)
        try runSyncGit(["config", "user.email", "test@example.com"], in: repoPath)

        let baseLinesA = (1...140).map { "let a\($0) = \($0)" }
        let baseLinesB = (1...140).map { "let b\($0) = \($0)" }
        let fileA = tempDir.appendingPathComponent("FileA.swift")
        let fileB = tempDir.appendingPathComponent("FileB.swift")
        try (baseLinesA.joined(separator: "\n") + "\n").write(to: fileA, atomically: true, encoding: .utf8)
        try (baseLinesB.joined(separator: "\n") + "\n").write(to: fileB, atomically: true, encoding: .utf8)
        try runSyncGit(["add", "."], in: repoPath)
        try runSyncGit(["commit", "-m", "initial"], in: repoPath)

        // Modify line 95 in FileA and line 120 in FileB
        var modA = baseLinesA
        modA[94] = "let a95 = 9999"
        try (modA.joined(separator: "\n") + "\n").write(to: fileA, atomically: true, encoding: .utf8)

        var modB = baseLinesB
        modB[119] = "let b120 = 8888"
        try (modB.joined(separator: "\n") + "\n").write(to: fileB, atomically: true, encoding: .utf8)

        let state = AppState(repoDefaults: UserDefaults(suiteName: "gitwish-tabs-\(UUID().uuidString)")!)
        await state.addRepo(at: repoPath, selectAfterAdd: true, persist: false)

        let changeA = FileChange(path: "FileA.swift", status: .modified)
        let changeB = FileChange(path: "FileB.swift", status: .modified)

        // 1. Single-click FileA -> opens diff preview tab & auto-jumps to line 95
        let jumpTokenBeforeA = state.diffAutoJumpToken
        await state.openWorkingDiff(for: changeA)
        #expect(state.workspaceTabs.count == 1)
        #expect(state.workspaceTabs[0].kind == .diffPreview)
        #expect(state.workspaceTabs[0].target.filePath == "FileA.swift")
        #expect(state.diffAutoJumpToken == jumpTokenBeforeA + 1)
        #expect(state.diffAutoJumpRightLine == 95)
        #expect(state.diffAutoJumpLeftLine == 95)

        // 2. Single-click FileB -> reuses diff preview tab & auto-jumps to line 120
        let jumpTokenBeforeB = state.diffAutoJumpToken
        await state.openWorkingDiff(for: changeB)
        #expect(state.workspaceTabs.count == 1)
        #expect(state.workspaceTabs[0].kind == .diffPreview)
        #expect(state.workspaceTabs[0].target.filePath == "FileB.swift")
        #expect(state.diffAutoJumpToken == jumpTokenBeforeB + 1)
        #expect(state.diffAutoJumpRightLine == 120)
        #expect(state.diffAutoJumpLeftLine == 120)

        // 3. Double-click FileB -> promotes same-file preview tab directly into a pinned source tab (no duplicate, no diff jump)
        let jumpTokenBeforeDoubleClickB = state.diffAutoJumpToken
        await state.openWorkingDiff(for: changeB, preferredMode: .sourceOnly, autoScrollToDiff: false)
        #expect(state.workspaceTabs.count == 1)
        #expect(state.workspaceTabs[0].kind == .sourceFile)
        #expect(state.workspaceTabs[0].displayMode == .sourceOnly)
        #expect(state.workspaceTabs[0].target.filePath == "FileB.swift")
        #expect(state.diffAutoJumpToken == jumpTokenBeforeDoubleClickB)

        // Make an unsaved edit in FileB source tab
        let tabBID = state.workspaceTabs[0].id
        state.updateEditedRightContent("// unsaved edit in B\n")
        #expect(state.hasUnsavedDiffEdits == true)

        // 4. Double-click FileA -> opens a second pinned source tab while preserving FileB's unsaved edit
        await state.openWorkingDiff(for: changeA, preferredMode: .sourceOnly, autoScrollToDiff: false)
        #expect(state.workspaceTabs.count == 2)
        #expect(state.workspaceTabs.map(\.kind) == [.sourceFile, .sourceFile])
        #expect(state.activeWorkspaceTab?.target.filePath == "FileA.swift")
        #expect(state.hasUnsavedDiffEdits == false)

        // 5. Single-click FileA -> opens diff preview tab alongside the 2 source tabs and auto-jumps to line 95
        let jumpTokenBeforeDiffA = state.diffAutoJumpToken
        await state.openWorkingDiff(for: changeA)
        #expect(state.workspaceTabs.count == 3)
        #expect(state.activeWorkspaceTab?.kind == .diffPreview)
        #expect(state.diffAutoJumpToken == jumpTokenBeforeDiffA + 1)
        #expect(state.diffAutoJumpRightLine == 95)

        // 6. Switch back to FileB source tab -> unsaved edit is intact
        state.selectWorkspaceTab(id: tabBID)
        #expect(state.activeWorkspaceTabID == tabBID)
        #expect(state.diffDisplayMode == .sourceOnly)
        #expect(state.hasUnsavedDiffEdits == true)
        #expect(state.editedRightContent == "// unsaved edit in B\n")

        // 7. Double-clicking FileA while FileA already has both a source tab and a diff preview tab
        //    removes the transient diff preview tab and activates the existing source tab
        await state.openWorkingDiff(for: changeA, preferredMode: .sourceOnly, autoScrollToDiff: false)
        #expect(state.workspaceTabs.count == 2)
        #expect(state.workspaceTabs.allSatisfy { $0.kind == .sourceFile })
        #expect(state.activeWorkspaceTab?.target.filePath == "FileA.swift")
    }

    @Test("SideBySideDiffView scrolls both panes down to target diff line on initial mount")
    @MainActor
    func sideBySideDiffViewScrollsToTargetDiffLine() async throws {
        let baseLines = (1...200).map { "let line\($0) = \($0)" }
        var modLines = baseLines
        modLines[149] = "let line150 = 999999"
        let unified = """
        diff --git a/Big.swift b/Big.swift
        index 1111111..2222222 100644
        --- a/Big.swift
        +++ b/Big.swift
        @@ -147,7 +147,7 @@
         let line147 = 147
         let line148 = 148
         let line149 = 149
        -let line150 = 150
        +let line150 = 999999
         let line151 = 151
         let line152 = 152
         let line153 = 153
        """
        let diffResult = DiffParser.buildSideBySide(
            leftContent: baseLines.joined(separator: "\n") + "\n",
            rightContent: modLines.joined(separator: "\n") + "\n",
            unifiedDiff: unified
        )
        let loc = try #require(diffResult.firstDiffLocation)
        #expect(loc == DiffJumpLocation(leftLine: 150, rightLine: 150))

        let target = SideBySideDiffScrollTarget(line: loc.rightLine, leftLine: loc.leftLine, token: 1)
        let view = SideBySideDiffView(
            diffResult: diffResult,
            filePath: "Big.swift",
            isEditable: true,
            displayMode: .sideBySide,
            fontSize: 12.5,
            clearToken: 0,
            scrollTarget: target,
            onRightTextChanged: { _ in }
        )

        let hosting = NSHostingView(rootView: view)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 900, height: 420),
            styleMask: [.titled, .resizable],
            backing: .buffered,
            defer: false
        )
        window.contentView = hosting
        window.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(120))

        func findScrollViews(in root: NSView) -> [NSScrollView] {
            var found: [NSScrollView] = []
            if let sv = root as? NSScrollView { found.append(sv) }
            for sub in root.subviews { found.append(contentsOf: findScrollViews(in: sub)) }
            return found
        }

        let scrollViews = findScrollViews(in: hosting).filter { !$0.isHidden && !($0.superview?.isHidden ?? false) }
        #expect(scrollViews.count >= 2)
        for sv in scrollViews.prefix(2) {
            #expect(sv.contentView.bounds.origin.y > 500)
        }
    }

    @Test("Cmd+W closeActivePanel closes overlays, terminals, diff, source tabs, and secondary panes without closing app")
    @MainActor
    func closeActivePanelShortcutBehavior() async throws {
        #expect(ShortcutAction.closeActivePanel.defaultShortcut == KeyShortcut(key: .w, modifiers: [.command]))

        let suiteName = "gitwish.test.closeActivePanel.\(UUID().uuidString)"
        let isolatedDefaults = UserDefaults(suiteName: suiteName)!
        defer { UserDefaults.standard.removePersistentDomain(forName: suiteName) }

        let state = AppState(repoDefaults: isolatedDefaults)
        defer { state.terminateAllTerminals() }
        state.workspaceTabs = []
        state.activeWorkspaceTabID = nil
        state.diffTarget = nil
        state.showTerminalOverlay = false
        state.showRunPanel = false
        state.showRunTerminalPane = false
        state.showCommitDetailPane = false
        state.showCommandPalette = false
        state.showSettingsSheet = false
        state.showRunConfigEditorSheet = false
        state.showCherryPickSheet = false
        state.showErrorDetailSheet = false

        // Initially nothing closable
        #expect(state.canExecute(.closeActivePanel) == false)

        // 1. Command Palette & sheets take highest priority
        state.showCommandPalette = true
        state.showSettingsSheet = true
        #expect(state.canExecute(.closeActivePanel) == true)

        state.executeShortcutAction(.closeActivePanel)
        #expect(state.showCommandPalette == false)
        #expect(state.showSettingsSheet == true)

        // While recording a shortcut, closeActivePanel must not fire
        state.shortcutManager.isRecordingShortcut = true
        #expect(state.canExecute(.closeActivePanel) == false)
        state.closeActivePanel()
        #expect(state.showSettingsSheet == true)
        state.shortcutManager.isRecordingShortcut = false

        state.executeShortcutAction(.closeActivePanel)
        #expect(state.showSettingsSheet == false)

        // 2. Open a diff preview tab + a source editor tab
        let diffFile = FileChange(path: "Sources/Diff.swift", status: .modified, isChecked: true)
        let sourceFile = FileChange(path: "Sources/Editor.swift", status: .modified, isChecked: true)
        let diffTab = WorkspaceTab(
            kind: .diffPreview,
            target: .workingFile(diffFile),
            displayMode: .sideBySide
        )
        let sourceTab = WorkspaceTab(
            kind: .sourceFile,
            target: .workingFile(sourceFile),
            displayMode: .sourceOnly
        )
        state.workspaceTabs = [diffTab, sourceTab]
        state.activeWorkspaceTabID = sourceTab.id
        state.diffTarget = sourceTab.target
        state.diffDisplayMode = .sourceOnly

        // 3. Open Terminal overlay with 2 tabs -> Cmd+W closes one tab at a time, then hides overlay
        state.toggleBottomPanel(.terminal)
        state.createNewTerminalTab(in: .overlay)
        #expect(state.showTerminalOverlay == true)
        #expect(state.terminalManager.tabs(for: state.activeTerminalRepoKey, pane: .overlay).count == 2)

        state.executeShortcutAction(.closeActivePanel)
        #expect(state.showTerminalOverlay == true)
        #expect(state.terminalManager.tabs(for: state.activeTerminalRepoKey, pane: .overlay).count == 1)
        #expect(state.workspaceTabs.count == 2)

        state.executeShortcutAction(.closeActivePanel)
        #expect(state.showTerminalOverlay == false)
        #expect(state.terminalManager.tabs(for: state.activeTerminalRepoKey, pane: .overlay).isEmpty)
        #expect(state.workspaceTabs.count == 2)

        // 4. Open Run Panel + Run Bottom terminal with 2 tabs; when focused on runBottom, Cmd+W closes runBottom tab first
        state.toggleRunPanel()
        state.createNewTerminalTab(in: .runBottom)
        #expect(state.isRunTerminalVisible == true)
        #expect(state.terminalManager.tabs(for: state.activeTerminalRepoKey, pane: .runBottom).count == 2)

        state.closeActivePanel(focusedTerminalPane: .runBottom)
        #expect(state.terminalManager.tabs(for: state.activeTerminalRepoKey, pane: .runBottom).count == 1)
        #expect(state.workspaceTabs.count == 2)

        // 5. When not focused on runBottom, Cmd+W closes active source tab (respecting unsaved changes guard)
        state.hasUnsavedDiffEdits = true
        state.closeActivePanel(focusedTerminalPane: nil)
        #expect(state.showUnsavedChangesAlert == true)
        #expect(state.workspaceTabs.count == 2)

        // Discard and proceed closes the dirty source tab, activating diff tab
        await state.confirmDiscardAndProceed()
        #expect(state.workspaceTabs.count == 1)
        #expect(state.activeWorkspaceTabID == diffTab.id)

        // Next Cmd+W closes the diff preview tab
        state.closeActivePanel(focusedTerminalPane: nil)
        #expect(state.workspaceTabs.isEmpty)
        #expect(state.diffTarget == nil)

        // 6. With no workspace tabs left, Cmd+W closes remaining runBottom terminal tab (and pane), then Run Panel
        #expect(state.isRunTerminalVisible == true)
        state.closeActivePanel(focusedTerminalPane: nil)
        #expect(state.isRunTerminalVisible == false)
        #expect(state.showRunPanel == true)

        state.closeActivePanel(focusedTerminalPane: nil)
        #expect(state.showRunPanel == false)

        // 7. Commit detail pane also closes when open
        state.activeSidebarTab = .git
        state.selectedCommitID = "abc1234"
        state.showCommitDetailPane = true
        #expect(state.isCommitDetailVisible == true)

        state.closeActivePanel(focusedTerminalPane: nil)
        #expect(state.isCommitDetailVisible == false)
        #expect(state.canExecute(.closeActivePanel) == false)
    }

    @Test("Cmd+Shift+F opens global search sidebar and Cmd+F opens VS Code-style in-file find & replace")
    @MainActor
    func globalSearchAndInFileFindShortcuts() {
        #expect(ShortcutAction.searchFiles.defaultShortcut == KeyShortcut(key: .f, modifiers: [.command, .shift]))
        #expect(ShortcutAction.findInFile.defaultShortcut == KeyShortcut(key: .f, modifiers: [.command]))

        let suiteName = "gitwish.test.searchShortcuts.\(UUID().uuidString)"
        let isolatedDefaults = UserDefaults(suiteName: suiteName)!
        defer { UserDefaults.standard.removePersistentDomain(forName: suiteName) }

        let state = AppState(repoDefaults: isolatedDefaults)
        defer { state.terminateAllTerminals() }
        state.workspaceTabs = []
        state.activeWorkspaceTabID = nil
        state.diffTarget = nil
        state.diffResult = nil
        state.showTerminalOverlay = false

        // 1. Cmd+Shift+F opens global Search sidebar and focuses it (pressing again keeps it open & re-focuses)
        let tokenBefore = state.searchFocusToken
        state.executeShortcutAction(.searchFiles)
        #expect(state.activeSidebarTab == .search)
        #expect(state.searchFocusToken == tokenBefore + 1)

        state.executeShortcutAction(.searchFiles)
        #expect(state.activeSidebarTab == .search)
        #expect(state.searchFocusToken == tokenBefore + 2)

        // 2. Cmd+F is disabled when no file is open
        #expect(state.canExecute(.findInFile) == false)

        // 3. Load an editable working file into workspace
        let sampleLeft = "let alpha = 1\nlet Alpha = 2\n"
        let sampleRight = "let alpha = 1\nlet Alpha = 2\nlet alphabet = 3\nlet alpha2 = alpha + 1\n"
        let file = FileChange(path: "Sources/Sample.swift", status: .modified, isChecked: true)
        let diffRes = DiffParser.buildSideBySide(
            leftContent: sampleLeft,
            rightContent: sampleRight,
            unifiedDiff: ""
        )
        let tab = WorkspaceTab(
            kind: .sourceFile,
            target: .workingFile(file),
            displayMode: .sourceOnly,
            diffResult: diffRes,
            editedRightContent: sampleRight
        )
        state.workspaceTabs = [tab]
        state.activeWorkspaceTabID = tab.id
        state.diffTarget = tab.target
        state.diffResult = diffRes
        state.diffDisplayMode = .sourceOnly
        state.editedRightContent = sampleRight
        state.hasUnsavedDiffEdits = false

        // Disabled when terminal overlay covers the editor
        state.showTerminalOverlay = true
        #expect(state.canExecute(.findInFile) == false)
        state.showTerminalOverlay = false
        #expect(state.canExecute(.findInFile) == true)

        // 4. Open in-file find via Cmd+F with caret near second line -> VS Code selects first match at/after caret
        state.inFileFindState.lastEditorCaretOffset = 14 // start of "let Alpha = 2"
        state.executeShortcutAction(.findInFile)
        #expect(state.inFileFindState.isPresented == true)

        // Case-insensitive search for "alpha" matches: alpha, Alpha, alphabet, alpha2, alpha (5 matches)
        state.inFileFindState.query = "alpha"
        state.refreshInFileFind(preserveCurrentLocation: false, scrollToActive: true)
        #expect(state.inFileFindState.matches.count == 5)
        #expect(state.inFileFindState.currentMatchIndex == 1) // "Alpha" at offset 18 >= 14
        #expect(state.inFileFindState.statusText == "2 / 5")

        // Next / Previous wrap around like VS Code
        state.inFileFindState.nextMatch()
        #expect(state.inFileFindState.currentMatchIndex == 2)
        state.inFileFindState.previousMatch()
        #expect(state.inFileFindState.currentMatchIndex == 1)
        state.inFileFindState.previousMatch()
        #expect(state.inFileFindState.currentMatchIndex == 0)
        state.inFileFindState.previousMatch()
        #expect(state.inFileFindState.currentMatchIndex == 4) // wrapped to last

        // Case-sensitive (Aa)
        state.inFileFindState.isCaseSensitive = true
        state.refreshInFileFind(preserveCurrentLocation: false, scrollToActive: false)
        #expect(state.inFileFindState.matches.count == 4) // excludes "Alpha"

        // Whole word (ab)
        state.inFileFindState.isWholeWord = true
        state.refreshInFileFind(preserveCurrentLocation: false, scrollToActive: false)
        #expect(state.inFileFindState.matches.count == 2) // only standalone "alpha"

        // Regex (.*) + invalid regex guard
        state.inFileFindState.isCaseSensitive = false
        state.inFileFindState.isWholeWord = false
        state.inFileFindState.isRegex = true
        state.inFileFindState.query = "alpha\\d+"
        state.refreshInFileFind(preserveCurrentLocation: false, scrollToActive: false)
        #expect(state.inFileFindState.matches.count == 1)

        state.inFileFindState.query = "[invalid"
        state.refreshInFileFind(preserveCurrentLocation: false, scrollToActive: false)
        #expect(state.inFileFindState.errorMessage != nil)
        #expect(state.inFileFindState.matches.isEmpty)

        // 5. Replace single & Replace All with preserve case
        state.inFileFindState.isRegex = false
        state.inFileFindState.isWholeWord = true
        state.inFileFindState.isCaseSensitive = false
        state.inFileFindState.preserveCase = true
        state.inFileFindState.query = "alpha"
        state.inFileFindState.replaceText = "beta"
        state.inFileFindState.lastEditorCaretOffset = 0
        state.refreshInFileFind(preserveCurrentLocation: false, scrollToActive: false)
        #expect(state.inFileFindState.matches.count == 3) // alpha, Alpha, alpha

        state.replaceCurrentInFileMatch()
        #expect(state.hasUnsavedDiffEdits == true)
        #expect(state.editedRightContent.hasPrefix("let beta = 1"))
        #expect(state.inFileFindState.matches.count == 2)

        state.replaceAllInFileMatches()
        #expect(state.editedRightContent.contains("let Beta = 2"))
        #expect(state.editedRightContent.contains("let alpha2 = beta + 1"))
        #expect(state.inFileFindState.matches.isEmpty)

        // 6. Side-by-side mode highlights both right & left panes
        state.diffDisplayMode = .sideBySide
        state.inFileFindState.isWholeWord = false
        state.inFileFindState.query = "let"
        state.refreshInFileFind(preserveCurrentLocation: false, scrollToActive: false)
        let payload = state.inFileFindState.highlightPayload()
        #expect(payload.isActive == true)
        #expect(payload.rightMatches.count == 4)
        #expect(payload.leftMatches.count == 2)

        // 7. Closing find bar restores editor focus token; closing diff closes find bar
        let focusBefore = state.inFileFindState.focusEditorToken
        state.closeInFileFind(restoreEditorFocus: true)
        #expect(state.inFileFindState.isPresented == false)
        #expect(state.inFileFindState.focusEditorToken == focusBefore + 1)

        state.openInFileFind()
        #expect(state.inFileFindState.isPresented == true)
        state.closeDiff()
        #expect(state.inFileFindState.isPresented == false)
    }

    @Test("Terminal tabs coexist with workspace file tabs and stay active across background refresh")
    @MainActor
    func terminalAndEditorTabsCoexistAcrossWindowSwitchAndRefresh() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gitwish-term-coexist-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let repoPath = tempDir.path
        try runSyncGit(["init"], in: repoPath)
        try runSyncGit(["config", "user.name", "Test User"], in: repoPath)
        try runSyncGit(["config", "user.email", "test@example.com"], in: repoPath)

        let fileA = tempDir.appendingPathComponent("FileA.swift")
        let fileB = tempDir.appendingPathComponent("FileB.swift")
        try "let a = 1\n".write(to: fileA, atomically: true, encoding: .utf8)
        try "let b = 1\n".write(to: fileB, atomically: true, encoding: .utf8)
        try runSyncGit(["add", "."], in: repoPath)
        try runSyncGit(["commit", "-m", "initial"], in: repoPath)

        try "let a = 2\n".write(to: fileA, atomically: true, encoding: .utf8)
        try "let b = 2\n".write(to: fileB, atomically: true, encoding: .utf8)

        let suiteName = "gitwish.test.termCoexist.\(UUID().uuidString)"
        let isolatedDefaults = UserDefaults(suiteName: suiteName)!
        defer { UserDefaults.standard.removePersistentDomain(forName: suiteName) }

        let state = AppState(repoDefaults: isolatedDefaults)
        defer { state.terminateAllTerminals() }
        await state.addRepo(at: repoPath, selectAfterAdd: true, persist: false)

        let changeA = FileChange(path: "FileA.swift", status: .modified)
        let changeB = FileChange(path: "FileB.swift", status: .modified)

        // 1. Open diff preview & source editor tabs
        await state.openWorkingDiff(for: changeA)
        await state.openWorkingDiff(for: changeB, preferredMode: .sourceOnly, autoScrollToDiff: false)
        #expect(state.workspaceTabs.count == 2)
        let tabAID = state.workspaceTabs[0].id
        let tabBID = state.workspaceTabs[1].id
        #expect(state.activeWorkspaceTabID == tabBID)
        #expect(state.showTerminalOverlay == false)

        // 2. Open two overlay terminal tabs -> coexist with file tabs
        state.toggleBottomPanel(.terminal)
        state.createNewTerminalTab(in: .overlay)
        let termTabs = state.terminalManager.tabs(for: state.activeTerminalRepoKey, pane: .overlay)
        #expect(termTabs.count == 2)
        #expect(state.workspaceTabs.count == 2)
        #expect(state.showTerminalOverlay == true)
        let term1ID = termTabs[0].id
        let term2ID = termTabs[1].id
        #expect(state.terminalManager.selectedTab(for: state.activeTerminalRepoKey, pane: .overlay)?.id == term2ID)

        // 3. Switch to a file tab via unified tab bar -> terminal tab remains open in background
        state.selectWorkspaceTab(id: tabBID)
        #expect(state.showTerminalOverlay == false)
        #expect(state.activeWorkspaceTabID == tabBID)
        #expect(state.terminalManager.tabs(for: state.activeTerminalRepoKey, pane: .overlay).count == 2)

        // 4. Toggling terminal via Activity Bar / shortcut re-activates terminal instead of hiding it
        state.toggleBottomPanel(.terminal)
        #expect(state.showTerminalOverlay == true)
        #expect(state.terminalManager.selectedTab(for: state.activeTerminalRepoKey, pane: .overlay)?.id == term2ID)

        // 5. Switch back to file tab, then explicitly select terminal tab 1 from unified tab bar
        state.selectWorkspaceTab(id: tabAID)
        #expect(state.showTerminalOverlay == false)
        state.selectTerminalTab(id: term1ID, pane: .overlay)
        #expect(state.showTerminalOverlay == true)
        #expect(state.terminalManager.selectedTab(for: state.activeTerminalRepoKey, pane: .overlay)?.id == term1ID)

        // 6. Window-switch / background refresh must NOT jump back to file editor tab
        await state.refreshWorkingStatusOnly()
        #expect(state.showTerminalOverlay == true)
        #expect(state.terminalManager.selectedTab(for: state.activeTerminalRepoKey, pane: .overlay)?.id == term1ID)

        await state.refreshActiveRepo(forceReloadLog: false)
        #expect(state.showTerminalOverlay == true)
        #expect(state.terminalManager.selectedTab(for: state.activeTerminalRepoKey, pane: .overlay)?.id == term1ID)

        // Also verify when a file changes on disk while terminal is active
        try "let b = 3\n".write(to: fileB, atomically: true, encoding: .utf8)
        await state.refreshWorkingStatusOnly()
        #expect(state.showTerminalOverlay == true)

        // 7. Closing a background file tab must NOT steal focus from active terminal tab
        state.forceCloseWorkspaceTab(id: tabAID)
        #expect(state.showTerminalOverlay == true)
        #expect(state.workspaceTabs.count == 1)
        #expect(state.activeWorkspaceTabID == tabBID)

        // 8. Close other terminal tabs helper keeps only the specified tab
        state.closeOtherTerminalTabs(keeping: term1ID, pane: .overlay)
        #expect(state.terminalManager.tabs(for: state.activeTerminalRepoKey, pane: .overlay).map(\.id) == [term1ID])
        #expect(state.showTerminalOverlay == true)

        // 9. Closing all terminal tabs leaves file tab visible again
        state.closeAllTerminalTabs(pane: .overlay)
        #expect(state.terminalManager.tabs(for: state.activeTerminalRepoKey, pane: .overlay).isEmpty)
        #expect(state.showTerminalOverlay == false)
        #expect(state.activeWorkspaceTabID == tabBID)
    }

    @Test("RunConfigurationSource decodes legacy 'ai' value as .agent")
    func runConfigurationSourceDecodesLegacyAI() throws {
        let legacyJSON = Data("\"ai\"".utf8)
        let decoded = try JSONDecoder().decode(RunConfigurationSource.self, from: legacyJSON)
        #expect(decoded == .agent)

        let agentJSON = Data("\"agent\"".utf8)
        #expect(try JSONDecoder().decode(RunConfigurationSource.self, from: agentJSON) == .agent)
    }

    @Test("AgentConfig round-trips settings without storing any API keys or tokens")
    func agentConfigPersistenceAndNoKeys() throws {
        let suiteName = "gitwish.test.agentconfig.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let config = AgentConfig(
            preset: .custom,
            customHeadlessCommand: "my-agent -p",
            customInteractiveCommand: "my-agent {prompt_quoted}",
            language: .en,
            useConventionalCommits: false,
            promptOverrides: [.commitMessage: "Custom commit rule"]
        )
        config.save(to: defaults)

        let loaded = AgentConfig.load(from: defaults)
        #expect(loaded == config)
        #expect(loaded.isHeadlessConfigured == true)
        #expect(loaded.isInteractiveConfigured == true)
        #expect(loaded.isPromptCustomized(for: .commitMessage) == true)
        #expect(loaded.effectivePrompt(for: .commitMessage) == "Custom commit rule")

        let allKeys = defaults.dictionaryRepresentation().keys.filter { $0.hasPrefix("gitwish.") }
        for key in allKeys {
            let lower = key.lowercased()
            #expect(!lower.contains("apikey"))
            #expect(!lower.contains("token"))
            #expect(!lower.contains("baseurl"))
        }
    }

    @Test("AgentPromptBuilder.sanitizeCommitMessage strips preambles, fences, and quotes")
    func agentPromptBuilderSanitizesCommitMessage() {
        let fenced = """
        Here is the commit message:
        ```text
        feat(cli): 添加 Agent CLI 桥接
        ```
        """
        #expect(AgentPromptBuilder.sanitizeCommitMessage(fenced) == "feat(cli): 添加 Agent CLI 桥接")

        let singleLine = "提交信息：fix: 修复冲突标记解析"
        #expect(AgentPromptBuilder.sanitizeCommitMessage(singleLine) == "fix: 修复冲突标记解析")

        let quoted = "\"chore: clean up legacy AI files\""
        #expect(AgentPromptBuilder.sanitizeCommitMessage(quoted) == "chore: clean up legacy AI files")
    }

    @Test("GitErrorRuleBook matches common Git errors offline and returns nil for unknown errors")
    func gitErrorRuleBookMatching() {
        #expect(GitErrorRuleBook.match(title: "Push", detail: "fatal: No configured push destination.", currentBranch: "main", hasRemotes: false) != nil)
        #expect(GitErrorRuleBook.match(title: "Push", detail: "fatal: The current branch feat has no upstream branch.", currentBranch: "feat", hasRemotes: true)?.markdown.contains("git push -u origin feat") == true)
        #expect(GitErrorRuleBook.match(title: "Push", detail: "! [rejected] main -> main (non-fast-forward)", currentBranch: "main", hasRemotes: true)?.markdown.contains("git pull --rebase") == true)
        #expect(GitErrorRuleBook.match(title: "Commit", detail: "fatal: Unable to create '.git/index.lock': File exists.", currentBranch: "main", hasRemotes: true)?.markdown.contains("index.lock") == true)
        #expect(GitErrorRuleBook.match(title: "Pull", detail: "Permission denied (publickey).", currentBranch: "main", hasRemotes: true) != nil)
        #expect(GitErrorRuleBook.match(title: "Switch", detail: "You are in 'detached HEAD' state.", currentBranch: "HEAD", hasRemotes: true) != nil)
        #expect(GitErrorRuleBook.match(title: "Pull", detail: "error: Your local changes to the following files would be overwritten by merge", currentBranch: "main", hasRemotes: true) != nil)
        #expect(GitErrorRuleBook.match(title: "Merge", detail: "CONFLICT (content): Merge conflict in foo.swift. Automatic merge failed; fix conflicts", currentBranch: "main", hasRemotes: true) != nil)
        #expect(GitErrorRuleBook.match(title: "LFS", detail: "git-lfs filter-process: smudge filter lfs failed", currentBranch: "main", hasRemotes: true) != nil)
        #expect(GitErrorRuleBook.match(title: "Custom", detail: "fatal: completely unknown proprietary hook error XYZ-999", currentBranch: "main", hasRemotes: true) == nil)
    }

    @Test("AppState.analyzeCurrentError resolves offline-matched errors without invoking Agent handler")
    @MainActor
    func analyzeCurrentErrorUsesOfflineRuleBookFirst() async throws {
        final class FlagBox: @unchecked Sendable { var invoked = false }
        let flag = FlagBox()
        let state = AppState(errorAnalysisHandler: { _, _, _ in
            flag.invoked = true
            return "agent response"
        })
        defer { state.terminateAllTerminals() }

        state.agentConfig = AgentConfig(preset: .claudeCode)
        state.errorInfo = RepoErrorInfo(title: "Push 失败", detail: "fatal: The current branch main has no upstream branch.")
        state.analyzeCurrentError()

        #expect(flag.invoked == false)
        #expect(state.errorAnalysisFailure == nil)
        #expect(state.errorAnalysisResult?.contains("git push -u origin") == true)
        #expect(state.errorAnalysisResult?.contains("本地规则离线诊断") == true)
    }

    @Test("WorkingFileDragPayload round-trips JSON and rejects non-prefixed strings")
    func workingFileDragPayloadRoundTrip() {
        let payload = WorkingFileDragPayload(
            sourceZone: .tracked,
            paths: ["Sources/A.swift", "Sources/中文 文件.swift"]
        )
        let encoded = payload.encodedString()
        #expect(encoded != nil)
        #expect(encoded?.hasPrefix(WorkingFileDragPayload.prefix) == true)

        let decoded = encoded.flatMap { WorkingFileDragPayload.decode(from: $0) }
        #expect(decoded == payload)

        #expect(WorkingFileDragPayload.decode(from: "plain text") == nil)
        #expect(WorkingFileDragPayload.decode(from: "{\"sourceZone\":\"tracked\",\"paths\":[]}") == nil)
        #expect(WorkingFileDragPayload.decode(from: WorkingFileDragPayload.prefix + "not-json") == nil)
    }

    @Test("GitRunner.status merges D and ?? entries after git rm --cached")
    func gitRunnerStatusMergesCachedDeletion() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gitwish-unversioned-status-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let repoPath = tempDir.path
        try runSyncGit(["init"], in: repoPath)
        try runSyncGit(["config", "user.name", "Test User"], in: repoPath)
        try runSyncGit(["config", "user.email", "test@example.com"], in: repoPath)

        let trackedURL = tempDir.appendingPathComponent("keep-local.txt")
        try "local content\n".write(to: trackedURL, atomically: true, encoding: .utf8)
        try runSyncGit(["add", "keep-local.txt"], in: repoPath)
        try runSyncGit(["commit", "-m", "initial"], in: repoPath)
        try runSyncGit(["rm", "--cached", "keep-local.txt"], in: repoPath)

        let runner = GitRunner()
        let status = try await runner.status(at: repoPath)
        let matching = status.filter { $0.path == "keep-local.txt" }
        #expect(matching.count == 1)
        #expect(matching[0].status == .deleted)
        #expect(matching[0].hasUntrackedLocalCopy == true)
        #expect(FileManager.default.fileExists(atPath: trackedURL.path) == true)
    }

    @Test("GitRunner.commit handles removeCachedFiles and preserves uncheckedCachedDeletions")
    func gitRunnerCommitCachedDeletions() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gitwish-unversioned-commit-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let repoPath = tempDir.path
        try runSyncGit(["init"], in: repoPath)
        try runSyncGit(["config", "user.name", "Test User"], in: repoPath)
        try runSyncGit(["config", "user.email", "test@example.com"], in: repoPath)

        let aURL = tempDir.appendingPathComponent("a.txt")
        let bURL = tempDir.appendingPathComponent("b.txt")
        let cURL = tempDir.appendingPathComponent("c.txt")
        try "a\n".write(to: aURL, atomically: true, encoding: .utf8)
        try "b\n".write(to: bURL, atomically: true, encoding: .utf8)
        try "c\n".write(to: cURL, atomically: true, encoding: .utf8)
        try runSyncGit(["add", "."], in: repoPath)
        try runSyncGit(["commit", "-m", "initial"], in: repoPath)

        // Modify c.txt, cache-delete a.txt and b.txt
        try "c updated\n".write(to: cURL, atomically: true, encoding: .utf8)
        let runner = GitRunner()
        try await runner.removeFromIndexCached(at: repoPath, paths: ["a.txt", "b.txt"])

        // Commit c.txt and a.txt while leaving b.txt unchecked
        try await runner.commit(
            at: repoPath,
            files: ["c.txt"],
            removeCachedFiles: ["a.txt"],
            uncheckedCachedDeletions: ["b.txt"],
            message: "remove a and update c",
            amend: false
        )

        // a.txt removed from HEAD, kept on disk
        let headFiles = try runSyncGitOutput(["ls-tree", "--name-only", "HEAD"], in: repoPath)
            .split(separator: "\n").map(String.init)
        #expect(!headFiles.contains("a.txt"))
        #expect(headFiles.contains("b.txt"))
        #expect(headFiles.contains("c.txt"))
        #expect(FileManager.default.fileExists(atPath: aURL.path) == true)

        // b.txt remains pending cached deletion with local copy
        let statusAfter = try await runner.status(at: repoPath)
        let bEntry = try #require(statusAfter.first(where: { $0.path == "b.txt" }))
        #expect(bEntry.status == .deleted)
        #expect(bEntry.hasUntrackedLocalCopy == true)
        #expect(FileManager.default.fileExists(atPath: bURL.path) == true)
    }

    @Test("AppState moves files across tracked, untracked, and unversioned zones with persistence")
    @MainActor
    func appStateUnversionedZoneFlow() async throws {
        let suiteName = "gitwish.test.unversioned.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defaults.removePersistentDomain(forName: suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gitwish-unversioned-app-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let repoPath = tempDir.path
        try runSyncGit(["init"], in: repoPath)
        try runSyncGit(["config", "user.name", "Test User"], in: repoPath)
        try runSyncGit(["config", "user.email", "test@example.com"], in: repoPath)

        let tracked1 = tempDir.appendingPathComponent("tracked1.txt")
        let tracked2 = tempDir.appendingPathComponent("tracked2.txt")
        let untracked = tempDir.appendingPathComponent("scratch.log")
        try "t1\n".write(to: tracked1, atomically: true, encoding: .utf8)
        try "t2\n".write(to: tracked2, atomically: true, encoding: .utf8)
        try runSyncGit(["add", "tracked1.txt", "tracked2.txt"], in: repoPath)
        try runSyncGit(["commit", "-m", "initial"], in: repoPath)
        try "temp\n".write(to: untracked, atomically: true, encoding: .utf8)

        let state = AppState(repoDefaults: defaults)
        let repoID = await state.addRepo(at: repoPath, selectAfterAdd: true, persist: true)
        let id = try #require(repoID)
        await state.selectRepo(id: id)

        // 1. Move untracked file to unversioned
        await state.moveWorkingFiles(["scratch.log"], from: .untracked, to: .unversioned)
        #expect(state.excludedVersionPaths.contains("scratch.log"))
        #expect(!state.committableWorkingChanges.contains(where: { $0.path == "scratch.log" }))

        state.setAllChecked(true)
        let scratchEntry = try #require(state.workingChanges.first(where: { $0.path == "scratch.log" }))
        #expect(scratchEntry.isChecked == false)

        // Persistence check
        let reloaded = AppState(repoDefaults: defaults)
        #expect(reloaded.excludedVersionPathsByRepoID[id]?.contains("scratch.log") == true)

        // Move untracked back and forth
        await state.moveWorkingFiles(["scratch.log"], from: .unversioned, to: .untracked)
        #expect(!state.excludedVersionPaths.contains("scratch.log"))
        #expect(state.committableWorkingChanges.contains(where: { $0.path == "scratch.log" }))

        await state.moveWorkingFiles(["scratch.log"], from: .untracked, to: .unversioned)
        #expect(state.excludedVersionPaths.contains("scratch.log"))

        // 2. Move tracked1.txt to unversioned -> staged deletion with local copy
        try "t1 modified\n".write(to: tracked1, atomically: true, encoding: .utf8)
        await state.refreshWorkingStatusOnly()
        await state.moveWorkingFiles(["tracked1.txt"], from: .tracked, to: .unversioned)

        #expect(state.excludedVersionPaths.contains("tracked1.txt"))
        let t1Pending = try #require(state.workingChanges.first(where: { $0.path == "tracked1.txt" }))
        #expect(t1Pending.status == .deleted)
        #expect(t1Pending.hasUntrackedLocalCopy == true)
        #expect(FileManager.default.fileExists(atPath: tracked1.path) == true)

        // Commit deletes tracked1.txt from HEAD, keeps local file, remains in unversioned
        state.commitMessage = "stop versioning tracked1"
        let committed = await state.performCommit()
        #expect(committed == true)

        let headFilesAfter = try runSyncGitOutput(["ls-tree", "--name-only", "HEAD"], in: repoPath)
            .split(separator: "\n").map(String.init)
        #expect(!headFilesAfter.contains("tracked1.txt"))
        #expect(headFilesAfter.contains("tracked2.txt"))
        #expect(!headFilesAfter.contains("scratch.log"))
        #expect(FileManager.default.fileExists(atPath: tracked1.path) == true)
        #expect(state.excludedVersionPaths.contains("tracked1.txt"))
        #expect(!state.committableWorkingChanges.contains(where: { $0.path == "tracked1.txt" }))

        // 3. Move tracked2.txt to unversioned, then back to tracked before commit -> restored without deletion
        try "t2 modified\n".write(to: tracked2, atomically: true, encoding: .utf8)
        await state.refreshWorkingStatusOnly()
        await state.moveWorkingFiles(["tracked2.txt"], from: .tracked, to: .unversioned)
        #expect(state.excludedVersionPaths.contains("tracked2.txt"))

        await state.moveWorkingFiles(["tracked2.txt"], from: .unversioned, to: .tracked)
        #expect(!state.excludedVersionPaths.contains("tracked2.txt"))
        let t2Restored = try #require(state.workingChanges.first(where: { $0.path == "tracked2.txt" }))
        #expect(t2Restored.status == .modified)
        #expect(t2Restored.isChecked == true)
        #expect(t2Restored.hasUntrackedLocalCopy == false)
    }

    @MainActor
    @Test("Markdown defaults to preview, unversioned files suppress diff, and diff modes are restricted to active diffs")
    func markdownPreviewUnversionedNoDiffAndModeRestrictions() async throws {
        let suiteName = "gitwish.test.md.unversioned.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defaults.removePersistentDomain(forName: suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gitwish-md-unversioned-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let repoPath = tempDir.path
        try runSyncGit(["init"], in: repoPath)
        try runSyncGit(["config", "user.name", "Test"], in: repoPath)
        try runSyncGit(["config", "user.email", "test@example.com"], in: repoPath)

        let readmeURL = tempDir.appendingPathComponent("README.md")
        try "# Initial\n\nline 1\n".write(to: readmeURL, atomically: true, encoding: .utf8)
        let codeURL = tempDir.appendingPathComponent("app.swift")
        try "let x = 1\n".write(to: codeURL, atomically: true, encoding: .utf8)
        try runSyncGit(["add", "."], in: repoPath)
        try runSyncGit(["commit", "-m", "init"], in: repoPath)
        let headHash = try runSyncGitOutput(["rev-parse", "HEAD"], in: repoPath)
            .trimmingCharacters(in: .whitespacesAndNewlines)

        // Working tree changes: modified md, untracked md, untracked txt
        try "# Updated\n\nline 2\n".write(to: readmeURL, atomically: true, encoding: .utf8)
        try "let x = 2\n".write(to: codeURL, atomically: true, encoding: .utf8)
        let draftMDURL = tempDir.appendingPathComponent("notes.md")
        try "# Draft Notes\n".write(to: draftMDURL, atomically: true, encoding: .utf8)
        let scratchURL = tempDir.appendingPathComponent("scratch.txt")
        try "hello\nworld\n".write(to: scratchURL, atomically: true, encoding: .utf8)

        let state = AppState(repoDefaults: defaults)
        state.repos = [RepoItem(name: "TestRepo", path: repoPath, branch: "main", dirtyCount: 0, worktrees: [], isWorktree: false)]
        state.activeRepoID = repoPath
        state.preferredDiffDisplayMode = .sideBySide
        state.diffDisplayMode = .sideBySide
        await state.refreshWorkingStatusOnly()

        // 1. Working tree files (modified & untracked md) default to .sideBySide; commit md & promotePreviewTabToSource default to .rendered
        let modifiedMD = FileChange(path: "README.md", status: .modified)
        await state.openWorkingDiff(for: modifiedMD)
        #expect(state.diffDisplayMode == .sideBySide)
        #expect(state.isActiveDiffContext == true)
        #expect(state.availableDiffDisplayModes == [.rendered, .sideBySide, .unified, .sourceOnly])

        let untrackedMD = FileChange(path: "notes.md", status: .untracked)
        await state.openWorkingDiff(for: untrackedMD)
        #expect(state.diffDisplayMode == .sideBySide)
        #expect(state.isActiveDiffContext == true)
        #expect(state.availableDiffDisplayModes == [.rendered, .sideBySide, .unified, .sourceOnly])
        #expect(state.diffResult?.rightHighlights.isEmpty == false)

        await state.openCommitDiff(commitHash: headHash, file: FileChange(path: "README.md", status: .modified, isChecked: false))
        #expect(state.diffDisplayMode == .rendered)
        #expect(state.isActiveDiffContext == true)
        #expect(state.availableDiffDisplayModes == [.rendered, .sideBySide, .unified, .sourceOnly])

        // Promote a working md preview tab to source tab -> stays .rendered and drops diff modes
        await state.openWorkingDiff(for: modifiedMD)
        let previewTabID = try #require(state.activeWorkspaceTabID)
        state.promotePreviewTabToSource(id: previewTabID)
        #expect(state.activeWorkspaceTab?.kind == .sourceFile)
        #expect(state.diffDisplayMode == .rendered)
        #expect(state.isActiveDiffContext == false)
        #expect(state.availableDiffDisplayModes == [.rendered, .sourceOnly])
        // Trying to force sideBySide/unified on non-diff tab is ignored
        state.setUserDiffDisplayMode(.sideBySide)
        #expect(state.diffDisplayMode == .rendered)
        state.setUserDiffDisplayMode(.unified)
        #expect(state.diffDisplayMode == .rendered)
        // Switching a source tab to .sourceOnly does not override preferredDiffDisplayMode
        state.setUserDiffDisplayMode(.sourceOnly)
        #expect(state.diffDisplayMode == .sourceOnly)
        #expect(state.preferredDiffDisplayMode == .sideBySide)

        // 2. Non-markdown source tab only allows .sourceOnly
        let modifiedSwift = FileChange(path: "app.swift", status: .modified)
        await state.openWorkingDiff(for: modifiedSwift, preferredMode: .sourceOnly, openAsSourceTab: true)
        #expect(state.isActiveDiffContext == false)
        #expect(state.availableDiffDisplayModes == [.sourceOnly])
        state.setUserDiffDisplayMode(.sideBySide)
        #expect(state.diffDisplayMode == .sourceOnly)

        // 3. Moving active untracked non-md file to .unversioned suppresses diff immediately, and back restores .sideBySide
        let scratch = FileChange(path: "scratch.txt", status: .untracked)
        await state.openWorkingDiff(for: scratch)
        #expect(state.isActiveDiffContext == true)
        #expect(state.diffDisplayMode == .sideBySide)
        #expect(state.diffResult?.rightHighlights.isEmpty == false)
        #expect(state.availableDiffDisplayModes == [.sideBySide, .unified, .sourceOnly])

        await state.moveWorkingFiles(["scratch.txt"], from: .untracked, to: .unversioned)
        #expect(state.isActiveDiffContext == false)
        #expect(state.diffDisplayMode == .sourceOnly)
        #expect(state.availableDiffDisplayModes == [.sourceOnly])
        #expect(state.diffResult?.leftHighlights.isEmpty == true)
        #expect(state.diffResult?.rightHighlights.isEmpty == true)
        #expect(state.diffResult?.hunks.isEmpty == true)
        #expect(state.diffResult?.unifiedDiff == "")
        #expect(state.diffResult?.rightContent == "hello\nworld\n")
        state.setUserDiffDisplayMode(.sideBySide)
        #expect(state.diffDisplayMode == .sourceOnly)

        await state.moveWorkingFiles(["scratch.txt"], from: .unversioned, to: .untracked)
        #expect(state.isActiveDiffContext == true)
        #expect(state.diffDisplayMode == .sideBySide)
        #expect(state.availableDiffDisplayModes == [.sideBySide, .unified, .sourceOnly])
        #expect(state.diffResult?.rightHighlights.isEmpty == false)

        // 4. Moving active untracked md file to .unversioned switches to .rendered with no highlights and only [.rendered, .sourceOnly]
        await state.openWorkingDiff(for: untrackedMD)
        #expect(state.diffDisplayMode == .sideBySide)
        #expect(state.diffResult?.rightHighlights.isEmpty == false)
        await state.moveWorkingFiles(["notes.md"], from: .untracked, to: .unversioned)
        #expect(state.isActiveDiffContext == false)
        #expect(state.diffDisplayMode == .rendered)
        #expect(state.availableDiffDisplayModes == [.rendered, .sourceOnly])
        #expect(state.diffResult?.rightHighlights.isEmpty == true)
        #expect(state.diffResult?.hunks.isEmpty == true)
        #expect(state.diffResult?.unifiedDiff == "")
    }

    @MainActor
    @Test("Markdown editor auto-saves modified working files on blur and respects guards")
    func markdownAutoSaveOnBlur() async throws {
        let suiteName = "gitwish.test.md.autosave.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defaults.removePersistentDomain(forName: suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gitwish-md-autosave-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let repoPath = tempDir.path
        try runSyncGit(["init"], in: repoPath)
        try runSyncGit(["config", "user.name", "Test"], in: repoPath)
        try runSyncGit(["config", "user.email", "test@example.com"], in: repoPath)

        let readmeURL = tempDir.appendingPathComponent("README.md")
        try "# Initial\n\nBody\n".write(to: readmeURL, atomically: true, encoding: .utf8)
        let swiftURL = tempDir.appendingPathComponent("app.swift")
        try "let x = 1\n".write(to: swiftURL, atomically: true, encoding: .utf8)
        try runSyncGit(["add", "."], in: repoPath)
        try runSyncGit(["commit", "-m", "init"], in: repoPath)

        let state = AppState(repoDefaults: defaults)
        state.repos = [RepoItem(name: "AutoSaveRepo", path: repoPath, branch: "main", dirtyCount: 0, worktrees: [], isWorktree: false)]
        state.activeRepoID = repoPath

        let mdFile = FileChange(path: "README.md", status: .modified)
        let swiftFile = FileChange(path: "app.swift", status: .modified)

        // 1. commitMarkdownBlockEdit with autoSave: true writes to disk, clears unsaved flag, preserves undo
        await state.openWorkingDiff(for: mdFile, preferredMode: .rendered, openAsSourceTab: true)
        let baseFaithful = try #require(state.diffResult?.workingFaithfulFile)
        state.markdownSession.synchronize(
            relativePath: "README.md",
            normalizedText: state.diffResult?.rightContent ?? "",
            baseFaithfulFile: baseFaithful,
            gitChangedLines: [:],
            resetHistory: true
        )
        state.commitMarkdownBlockEdit(filePath: "README.md", startLine: 1, endLine: 1, newText: "# Updated Block", autoSave: true)
        try await waitUntil { !state.hasUnsavedDiffEdits }
        let savedBlockContent = try String(contentsOf: readmeURL, encoding: .utf8)
        #expect(savedBlockContent == "# Updated Block\n\nBody\n")
        #expect(state.markdownSession.canUndo == true)

        // 2. Modified .md in .sideBySide / .sourceOnly auto-saves on blur
        await state.openWorkingDiff(for: mdFile, preferredMode: .sideBySide)
        state.updateEditedRightContent("# Updated SideBySide\n\nBody\n")
        #expect(state.hasUnsavedDiffEdits == true)
        state.autoSaveMarkdownOnBlurIfNeeded()
        try await waitUntil { !state.hasUnsavedDiffEdits }
        let savedSideContent = try String(contentsOf: readmeURL, encoding: .utf8)
        #expect(savedSideContent == "# Updated SideBySide\n\nBody\n")

        // 3. Unmodified .md does NOT write on blur
        let mtimeBefore = try FileManager.default.attributesOfItem(atPath: readmeURL.path)[.modificationDate] as? Date
        state.autoSaveMarkdownOnBlurIfNeeded()
        try await Task.sleep(for: .milliseconds(80))
        let mtimeAfter = try FileManager.default.attributesOfItem(atPath: readmeURL.path)[.modificationDate] as? Date
        #expect(mtimeBefore == mtimeAfter)

        // 4. .md with externalDiskConflictPath does NOT overwrite disk on blur
        state.updateEditedRightContent("# Conflicting Edit\n\nBody\n")
        state.externalDiskConflictPath = "README.md"
        state.autoSaveMarkdownOnBlurIfNeeded()
        try await Task.sleep(for: .milliseconds(80))
        #expect(state.hasUnsavedDiffEdits == true)
        let afterConflict = try String(contentsOf: readmeURL, encoding: .utf8)
        #expect(afterConflict == "# Updated SideBySide\n\nBody\n")
        state.externalDiskConflictPath = nil

        // 5. Modified non-.md (.swift) does NOT auto-save on blur
        await state.openWorkingDiff(for: swiftFile, preferredMode: .sideBySide)
        state.updateEditedRightContent("let x = 2\n")
        state.autoSaveMarkdownOnBlurIfNeeded()
        try await Task.sleep(for: .milliseconds(80))
        #expect(state.hasUnsavedDiffEdits == true)
        let swiftContent = try String(contentsOf: swiftURL, encoding: .utf8)
        #expect(swiftContent == "let x = 1\n")
    }

    @MainActor
    private func waitUntil(timeout: TimeInterval = 3.0, condition: @MainActor () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(condition(), "Timed out waiting for condition")
    }

    @Test("copyAbsolutePath copies local and remote absolute paths via shortcut action")
    @MainActor
    func copyAbsolutePathShortcutAction() {
        let state = AppState()

        // No repo, no file selected/opened
        #expect(state.canExecute(.copyAbsolutePath) == false)

        // Local repo with no file selected/opened
        let localRepoPath = "/tmp/gitwish-copy-path-test"
        let localRepo = RepoItem(
            name: "CopyPathRepo",
            path: localRepoPath,
            branch: "main",
            dirtyCount: 0,
            worktrees: [],
            isWorktree: false
        )
        state.repos = [localRepo]
        state.activeRepoID = localRepo.id
        #expect(state.canExecute(.copyAbsolutePath) == false)

        // Working file selected
        let workingFile = FileChange(path: "Sources/App/Main.swift", status: .modified)
        state.diffTarget = .workingFile(workingFile)
        #expect(state.canExecute(.copyAbsolutePath) == true)
        let expectedWorkingAbsPath = "\(localRepoPath)/Sources/App/Main.swift"
        #expect(state.absolutePath(for: workingFile.path) == expectedWorkingAbsPath)

        state.executeShortcutAction(.copyAbsolutePath)
        #expect(NSPasteboard.general.string(forType: .string) == expectedWorkingAbsPath)
        #expect(state.statusBanner == "已复制绝对路径：\(expectedWorkingAbsPath)")

        // Commit file selected
        let commitFile = FileChange(path: "docs/README.md", status: .added)
        state.diffTarget = .commitFile(commitHash: "abc1234", file: commitFile)
        #expect(state.canExecute(.copyAbsolutePath) == true)
        let expectedCommitAbsPath = "\(localRepoPath)/docs/README.md"
        state.executeShortcutAction(.copyAbsolutePath)
        #expect(NSPasteboard.general.string(forType: .string) == expectedCommitAbsPath)
        #expect(state.statusBanner == "已复制绝对路径：\(expectedCommitAbsPath)")

        // SSH remote repo
        let sshHost = SSHHostConfig(host: "macmini", user: "jun")
        let remotePath = "/Users/jun/code/remote-repo"
        let remoteRepo = RepoItem(
            name: "RemoteRepo",
            path: remotePath,
            location: .ssh(host: sshHost, remotePath: remotePath),
            branch: "main",
            dirtyCount: 0,
            worktrees: [],
            isWorktree: false
        )
        state.repos = [remoteRepo]
        state.activeRepoID = remoteRepo.id
        #expect(state.canExecute(.copyAbsolutePath) == true)
        let expectedRemoteAbsPath = "\(remotePath)/docs/README.md"
        #expect(state.absolutePath(for: commitFile.path) == expectedRemoteAbsPath)
        state.executeShortcutAction(.copyAbsolutePath)
        #expect(NSPasteboard.general.string(forType: .string) == expectedRemoteAbsPath)
        #expect(state.statusBanner == "已复制绝对路径：\(expectedRemoteAbsPath)")
    }

    private func runSyncGitOutput(_ args: [String], in directory: String) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.currentDirectoryURL = URL(fileURLWithPath: directory)
        process.arguments = args
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)
        return String(data: data, encoding: .utf8) ?? ""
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
