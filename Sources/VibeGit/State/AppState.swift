import Foundation
import Observation
import AppKit

enum DiffTarget: Equatable {
    case workingFile(FileChange)
    case commitFile(commitHash: String, file: FileChange)

    var filePath: String {
        switch self {
        case let .workingFile(file): return file.path
        case let .commitFile(_, file): return file.path
        }
    }

    var isEditable: Bool {
        switch self {
        case let .workingFile(file): return file.status != .deleted
        case .commitFile: return false
        }
    }
}

@MainActor
@Observable
final class AppState {
    private let git = GitRunner()
    private let commitMessageGenerator = CommitMessageGenerator()
    private let repoDefaultsKey = "vibegit.savedRepoPaths"

    var repos: [RepoItem] = []
    var activeRepoID: String?

    // Active repo working state (cleared on repo switch to keep memory minimal)
    var workingChanges: [FileChange] = []
    var commits: [CommitEntry] = []
    var logSearchText: String = ""
    var selectedCommitID: String?
    var commitFiles: [FileChange] = []

    // Commit form
    var commitMessage: String = ""
    var isAmend: Bool = false
    var aiConfig: AIConfig = AIConfig.load()
    var isGeneratingCommitMessage: Bool = false
    var showAISettingsSheet: Bool = false
    private var generateMessageTask: Task<Void, Never>?

    // Diff state
    var diffTarget: DiffTarget?
    var diffResult: DiffSideResult?
    var editedRightContent: String = ""
    var hasUnsavedDiffEdits: Bool = false

    // Status & Metrics
    var perfMetrics = PerfMetrics()
    var isLoading = false
    var errorMessage: String?
    var statusBanner: String?

    private var memoryTimer: Timer?
    private var lastAutoRefreshTime: Date = .distantPast

    var activeRepo: RepoItem? {
        repos.first { $0.id == activeRepoID }
    }

    var filteredCommits: [CommitEntry] {
        let query = logSearchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !query.isEmpty else { return commits }
        return commits.filter {
            $0.subject.lowercased().contains(query) ||
            $0.shortHash.lowercased().contains(query) ||
            $0.author.lowercased().contains(query)
        }
    }

    init() {
        startMemoryMonitor()
        Task {
            await loadSavedRepos()
        }
    }

    private func startMemoryMonitor() {
        perfMetrics.memoryMB = MemoryMonitor.currentMemoryMB()
        memoryTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.perfMetrics.memoryMB = MemoryMonitor.currentMemoryMB()
            }
        }
    }

    // MARK: - Repo Management

    func loadSavedRepos() async {
        let saved = UserDefaults.standard.stringArray(forKey: repoDefaultsKey) ?? []
        var pathsToLoad = saved
        if pathsToLoad.isEmpty {
            let cwd = FileManager.default.currentDirectoryPath
            if await git.validateRepo(at: cwd) != nil {
                pathsToLoad = [cwd]
            }
        }
        for path in pathsToLoad {
            await addRepo(at: path, selectAfterAdd: false)
        }
        if activeRepoID == nil, let first = repos.first {
            await selectRepo(id: first.id)
        }
    }

    private func persistRepoPaths() {
        let primaryPaths = repos.filter { !$0.isWorktree }.map(\.path)
        UserDefaults.standard.set(primaryPaths, forKey: repoDefaultsKey)
    }

    func openRepoPicker() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.prompt = "添加 Git 仓库"
        panel.message = "按住 ⌘ 或 ⇧ 可同时选择多个仓库文件夹，或选择包含多个仓库的父目录"

        if panel.runModal() == .OK {
            let urls = panel.urls
            Task {
                await addRepos(urls: urls)
            }
        }
    }

    func addRepos(urls: [URL]) async {
        guard !urls.isEmpty else { return }
        errorMessage = nil

        var discoveredPaths: [String] = []
        var seenPaths = Set<String>()

        for url in urls {
            let path = url.path
            if let rootPath = await git.validateRepo(at: path) {
                if seenPaths.insert(rootPath).inserted {
                    discoveredPaths.append(rootPath)
                }
            } else {
                let childRepos = await discoverChildRepos(in: url)
                if !childRepos.isEmpty {
                    for childRoot in childRepos where seenPaths.insert(childRoot).inserted {
                        discoveredPaths.append(childRoot)
                    }
                } else {
                    let standardized = url.standardizedFileURL.path
                    var isDir: ObjCBool = false
                    if FileManager.default.fileExists(atPath: standardized, isDirectory: &isDir), isDir.boolValue {
                        if seenPaths.insert(standardized).inserted {
                            discoveredPaths.append(standardized)
                        }
                    }
                }
            }
        }

        var newlyAddedPaths: [String] = []
        var newlyAddedNonGitCount = 0
        for path in discoveredPaths {
            if let addedPath = await addRepo(at: path, selectAfterAdd: false, persist: false) {
                newlyAddedPaths.append(addedPath)
                if repos.first(where: { $0.id == addedPath })?.isGitRepo == false {
                    newlyAddedNonGitCount += 1
                }
            }
        }

        if !newlyAddedPaths.isEmpty {
            persistRepoPaths()
        }

        if let targetToSelect = newlyAddedPaths.first ?? discoveredPaths.first {
            await selectRepo(id: targetToSelect)
        }

        if !newlyAddedPaths.isEmpty {
            if newlyAddedNonGitCount > 0 {
                statusBanner = "已添加 \(newlyAddedPaths.count) 个文件夹（含 \(newlyAddedNonGitCount) 个未初始化 Git）"
            } else {
                statusBanner = "已添加 \(newlyAddedPaths.count) 个仓库"
            }
        } else if !discoveredPaths.isEmpty {
            statusBanner = "所选文件夹均已在列表中"
        }
    }

    private func discoverChildRepos(in parentURL: URL) async -> [String] {
        let fm = FileManager.default
        guard let children = try? fm.contentsOfDirectory(
            at: parentURL,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        var found: [String] = []
        for child in children.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            let isDir = (try? child.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            guard isDir else { continue }
            let gitMarker = child.appendingPathComponent(".git").path
            guard fm.fileExists(atPath: gitMarker) else { continue }
            if let rootPath = await git.validateRepo(at: child.path) {
                found.append(rootPath)
            }
        }
        return found
    }

    @discardableResult
    func addRepo(at rawPath: String, selectAfterAdd: Bool = true, persist: Bool = true) async -> String? {
        if let rootPath = await git.validateRepo(at: rawPath) {
            if repos.contains(where: { $0.path == rootPath }) {
                if selectAfterAdd {
                    await selectRepo(id: rootPath)
                }
                return nil
            }

            async let branchTask = git.currentBranch(at: rootPath)
            async let worktreesTask = git.listWorktrees(at: rootPath)
            async let statusTask = try? git.status(at: rootPath)

            let branch = await branchTask
            let worktrees = await worktreesTask
            let changes = await statusTask ?? []

            let item = RepoItem(
                name: URL(fileURLWithPath: rootPath).lastPathComponent,
                path: rootPath,
                branch: branch,
                dirtyCount: changes.count,
                worktrees: worktrees,
                isWorktree: false,
                parentRepoPath: nil,
                isGitRepo: true
            )
            repos.append(item)

            // Automatically attach secondary worktrees underneath for quick Vibe Coding switching
            for wt in worktrees where !wt.isMain && !repos.contains(where: { $0.path == wt.path }) {
                let wtChanges = (try? await git.status(at: wt.path)) ?? []
                let wtItem = RepoItem(
                    name: "\(item.name) [\(wt.branch)]",
                    path: wt.path,
                    branch: wt.branch,
                    dirtyCount: wtChanges.count,
                    worktrees: [],
                    isWorktree: true,
                    parentRepoPath: rootPath,
                    isGitRepo: true
                )
                repos.append(wtItem)
            }

            if persist {
                persistRepoPaths()
            }
            if selectAfterAdd {
                await selectRepo(id: rootPath)
            }
            return rootPath
        }

        // Non-Git folder: allow adding so user can run `git init` from the right pane
        let standardizedPath = URL(fileURLWithPath: rawPath).standardizedFileURL.path
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: standardizedPath, isDirectory: &isDir), isDir.boolValue else {
            errorMessage = "目录不存在: \(rawPath)"
            return nil
        }

        if repos.contains(where: { $0.path == standardizedPath }) {
            if selectAfterAdd {
                await selectRepo(id: standardizedPath)
            }
            return nil
        }

        let item = RepoItem(
            name: URL(fileURLWithPath: standardizedPath).lastPathComponent,
            path: standardizedPath,
            branch: "未初始化 Git",
            dirtyCount: 0,
            worktrees: [],
            isWorktree: false,
            parentRepoPath: nil,
            isGitRepo: false
        )
        repos.append(item)

        if persist {
            persistRepoPaths()
        }
        if selectAfterAdd {
            await selectRepo(id: standardizedPath)
        }
        return standardizedPath
    }

    func removeRepo(id: String) async {
        repos.removeAll { $0.id == id || $0.parentRepoPath == id }
        persistRepoPaths()
        if activeRepoID == id {
            clearActiveCaches()
            activeRepoID = repos.first?.id
            if let nextID = activeRepoID {
                await selectRepo(id: nextID)
            }
        }
    }

    func selectRepo(index: Int) async {
        guard index >= 0 && index < repos.count else { return }
        await selectRepo(id: repos[index].id)
    }

    func selectRepo(id: String) async {
        guard activeRepoID != id else { return }
        // Release heavy caches from previous repo to keep memory flat across many repos
        clearActiveCaches()
        activeRepoID = id
        await refreshActiveRepo()
    }

    private func clearActiveCaches() {
        generateMessageTask?.cancel()
        generateMessageTask = nil
        isGeneratingCommitMessage = false
        workingChanges = []
        commits = []
        selectedCommitID = nil
        commitFiles = []
        diffTarget = nil
        diffResult = nil
        editedRightContent = ""
        hasUnsavedDiffEdits = false
    }

    // MARK: - Refresh Active Repository

    func refreshActiveRepoOnActivate() {
        guard activeRepo != nil, !isLoading else { return }
        let now = Date()
        guard now.timeIntervalSince(lastAutoRefreshTime) >= 0.5 else { return }
        lastAutoRefreshTime = now
        Task { await refreshActiveRepo() }
    }

    func refreshActiveRepo() async {
        guard let repo = activeRepo else { return }
        let repoPath = repo.path
        isLoading = true
        errorMessage = nil

        if !repo.isGitRepo {
            if await git.validateRepo(at: repoPath) != nil {
                if let idx = repos.firstIndex(where: { $0.id == repoPath }) {
                    repos[idx].isGitRepo = true
                }
            } else {
                clearActiveCaches()
                perfMetrics.statusDurationMs = 0
                perfMetrics.logDurationMs = 0
                perfMetrics.logCount = 0
                perfMetrics.memoryMB = MemoryMonitor.currentMemoryMB()
                isLoading = false
                return
            }
        }

        let statusStart = DispatchTime.now()
        do {
            let branch = await git.currentBranch(at: repoPath)
            let worktrees = await git.listWorktrees(at: repoPath)
            let previousChecked = Dictionary(uniqueKeysWithValues: workingChanges.map { ($0.path, $0.isChecked) })
            var freshChanges = try await git.status(at: repoPath)
            for idx in freshChanges.indices {
                if let wasChecked = previousChecked[freshChanges[idx].path] {
                    freshChanges[idx].isChecked = wasChecked
                }
            }
            let statusElapsedMs = Double(DispatchTime.now().uptimeNanoseconds - statusStart.uptimeNanoseconds) / 1_000_000.0

            let logStart = DispatchTime.now()
            let freshCommits = try await git.log(at: repoPath, limit: 5000)
            let logElapsedMs = Double(DispatchTime.now().uptimeNanoseconds - logStart.uptimeNanoseconds) / 1_000_000.0

            // Ensure active repo did not switch mid-flight
            guard activeRepoID == repoPath else { return }

            workingChanges = freshChanges
            commits = freshCommits
            perfMetrics.statusDurationMs = statusElapsedMs
            perfMetrics.logDurationMs = logElapsedMs
            perfMetrics.logCount = freshCommits.count
            perfMetrics.memoryMB = MemoryMonitor.currentMemoryMB()

            if let idx = repos.firstIndex(where: { $0.id == repoPath }) {
                repos[idx].branch = branch
                repos[idx].dirtyCount = freshChanges.count
                repos[idx].worktrees = worktrees
            }

            // Refresh currently open diff if still relevant
            if case let .workingFile(file) = diffTarget {
                if !hasUnsavedDiffEdits {
                    if let updated = freshChanges.first(where: { $0.path == file.path }) {
                        await openWorkingDiff(for: updated)
                    } else {
                        diffTarget = nil
                        diffResult = nil
                    }
                }
            } else if diffTarget == nil, let firstChange = freshChanges.first {
                await openWorkingDiff(for: firstChange)
            }
        } catch {
            errorMessage = error.localizedDescription
        }
        isLoading = false
    }

    func initializeGitRepo(for repoID: String) async {
        guard let idx = repos.firstIndex(where: { $0.id == repoID }) else { return }
        let repo = repos[idx]
        do {
            try await git.initRepo(at: repo.path)
            repos[idx].isGitRepo = true
            statusBanner = "已初始化 Git 仓库: \(repo.name)"
            if activeRepoID == repoID {
                await refreshActiveRepo()
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    // MARK: - Working Tree & Commit Actions

    func toggleFileCheck(path: String) {
        guard let idx = workingChanges.firstIndex(where: { $0.path == path }) else { return }
        workingChanges[idx].isChecked.toggle()
    }

    func setAllChecked(_ checked: Bool) {
        for idx in workingChanges.indices {
            workingChanges[idx].isChecked = checked
        }
    }

    func saveAIConfig(_ config: AIConfig) {
        aiConfig = config
        config.save()
        statusBanner = "已保存 AI 配置"
    }

    func cancelGenerateCommitMessage() {
        generateMessageTask?.cancel()
        generateMessageTask = nil
        isGeneratingCommitMessage = false
        statusBanner = "已取消生成"
    }

    func generateCommitMessage() {
        if isGeneratingCommitMessage {
            cancelGenerateCommitMessage()
            return
        }
        guard let repo = activeRepo else { return }
        if !aiConfig.isReadyForRequest {
            showAISettingsSheet = true
            statusBanner = "请先配置 AI 接口参数"
            return
        }

        let repoID = repo.id
        let repoPath = repo.path
        let checkedFiles = workingChanges.filter(\.isChecked)
        let amend = isAmend
        let config = aiConfig

        guard !checkedFiles.isEmpty || amend else {
            errorMessage = "请先勾选要提交的文件"
            return
        }

        isGeneratingCommitMessage = true
        errorMessage = nil
        statusBanner = "正在生成提交信息..."

        generateMessageTask = Task { [weak self] in
            guard let self else { return }
            defer {
                self.isGeneratingCommitMessage = false
                self.generateMessageTask = nil
            }
            do {
                let context = try await self.git.commitDiffContext(
                    at: repoPath,
                    files: checkedFiles,
                    amend: amend
                )
                try Task.checkCancellation()
                let generated = try await self.commitMessageGenerator.generate(
                    diffContext: context.diffText,
                    config: config,
                    amendMessage: context.previousMessage
                )
                try Task.checkCancellation()
                guard self.activeRepoID == repoID else { return }
                self.commitMessage = generated
                self.statusBanner = "已生成提交信息"
            } catch is CancellationError {
                // Cancellation status is handled by cancelGenerateCommitMessage() / repo switch.
            } catch {
                guard self.activeRepoID == repoID else { return }
                self.statusBanner = nil
                self.errorMessage = error.localizedDescription
            }
        }
    }

    func performCommit() async {
        guard let repo = activeRepo else { return }
        let selectedFiles = workingChanges.filter(\.isChecked).map(\.path)
        do {
            try await git.commit(
                at: repo.path,
                files: selectedFiles,
                message: commitMessage,
                amend: isAmend
            )
            commitMessage = ""
            isAmend = false
            statusBanner = "提交成功"
            await refreshActiveRepo()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func revertFile(_ file: FileChange) async {
        guard let repo = activeRepo else { return }
        do {
            try await git.revertFile(at: repo.path, file: file)
            statusBanner = "已回滚 \(file.path)"
            await refreshActiveRepo()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func revertHunk(_ hunk: DiffHunk) async {
        guard let repo = activeRepo else { return }
        do {
            try await git.applyReversePatch(at: repo.path, patch: hunk.rawPatch)
            statusBanner = "已回滚代码块 \(hunk.summary)"
            await refreshActiveRepo()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    // MARK: - Diff & Log Selection

    func openWorkingDiff(for file: FileChange) async {
        guard let repo = activeRepo else { return }
        diffTarget = .workingFile(file)
        do {
            let result = try await git.workingDiff(
                at: repo.path,
                filePath: file.path,
                isUntracked: file.status == .untracked
            )
            let parsed = DiffParser.buildSideBySide(
                leftContent: result.headContent,
                rightContent: result.workingContent,
                unifiedDiff: result.unifiedDiff
            )
            diffResult = parsed
            editedRightContent = parsed.rightContent
            hasUnsavedDiffEdits = false
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func selectCommit(hash: String) async {
        guard let repo = activeRepo else { return }
        selectedCommitID = hash
        do {
            commitFiles = try await git.commitFiles(at: repo.path, commitHash: hash)
            if let first = commitFiles.first {
                await openCommitDiff(commitHash: hash, file: first)
            } else {
                diffTarget = nil
                diffResult = nil
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func openCommitDiff(commitHash: String, file: FileChange) async {
        guard let repo = activeRepo else { return }
        diffTarget = .commitFile(commitHash: commitHash, file: file)
        do {
            let result = try await git.commitFileDiff(
                at: repo.path,
                commitHash: commitHash,
                filePath: file.path
            )
            let parsed = DiffParser.buildSideBySide(
                leftContent: result.parentContent,
                rightContent: result.commitContent,
                unifiedDiff: result.unifiedDiff
            )
            diffResult = parsed
            editedRightContent = parsed.rightContent
            hasUnsavedDiffEdits = false
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func updateEditedRightContent(_ newText: String) {
        editedRightContent = newText
        hasUnsavedDiffEdits = (newText != diffResult?.rightContent)
    }

    func saveEditedRightContent() async {
        guard let repo = activeRepo,
              case let .workingFile(file) = diffTarget else { return }
        let fileURL = URL(fileURLWithPath: repo.path).appendingPathComponent(file.path)
        do {
            try editedRightContent.write(to: fileURL, atomically: true, encoding: .utf8)
            hasUnsavedDiffEdits = false
            statusBanner = "已保存 \(file.path)"
            await refreshActiveRepo()
        } catch {
            errorMessage = "保存文件失败: \(error.localizedDescription)"
        }
    }
}
