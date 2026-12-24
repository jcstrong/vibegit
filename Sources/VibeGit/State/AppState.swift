import Foundation
import Observation
import AppKit

enum BottomPanelMode: String, Sendable {
    case gitLog
    case terminal
}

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
    private let fileWatcher = FileWatcherService()
    private let repoDefaultsKey = "vibegit.savedRepoPaths"
    private let showLogPanelDefaultsKey = "vibegit.showLogPanel"
    private let editorFontSizeDefaultsKey = "vibegit.editorFontSize"
    private let showPerfMetricsDefaultsKey = "vibegit.showPerfMetrics"

    static let logPageSize = 300

    // Layout toggles, popovers, split reset & editor font size
    var showRepoSwitcherPopover: Bool = false
    var showBottomPanel: Bool = true
    var activeBottomPanel: BottomPanelMode = .gitLog
    var showPerfMetrics: Bool = true
    var layoutResetToken: Int = 0
    var editorFontSize: CGFloat = XcodeTheme.defaultCodeFontSize

    var isGitLogVisible: Bool { showBottomPanel && activeBottomPanel == .gitLog }
    var isTerminalVisible: Bool { showBottomPanel && activeBottomPanel == .terminal }

    let terminalManager = TerminalSessionManager()

    var activeTerminalRepoKey: String { activeRepo?.id ?? "__home__" }
    var activeTerminalWorkingDirectory: String { activeRepo?.path ?? NSHomeDirectory() }

    var repos: [RepoItem] = []
    var activeRepoID: String?

    // Active repo working state (cleared on repo switch to keep memory minimal)
    var workingChanges: [FileChange] = []
    var commits: [CommitEntry] = []
    var hasMoreCommits: Bool = false
    var isLoadingMoreCommits: Bool = false
    var logSearchText: String = ""
    var isFullHistorySearchActive: Bool = false
    var selectedCommitID: String?
    var selectedCommitDetail: CommitDetail?
    var isLoadingCommitDetail: Bool = false
    var commitFiles: [FileChange] = []

    // Branches & Remotes
    var branches: [BranchInfo] = []
    var isBranchLoading: Bool = false
    var isRemoteOperating: Bool = false

    // Commit form
    var commitMessage: String = ""
    var isAmend: Bool = false
    var aiConfig: AIConfig = AIConfig.load()
    var isGeneratingCommitMessage: Bool = false
    var showAISettingsSheet: Bool = false
    private var generateMessageTask: Task<Void, Never>?

    // External Editor Settings
    var installedEditors: [ExternalEditor] = ExternalEditorService.installedEditors()
    var defaultExternalEditorID: String = ExternalEditorService.defaultEditorID
    var doubleClickOpensExternal: Bool = ExternalEditorService.doubleClickOpensExternal

    // Diff state
    var diffTarget: DiffTarget?
    var diffResult: DiffSideResult?
    var diffDisplayMode: DiffDisplayMode = .sideBySide
    var preferredDiffDisplayMode: DiffDisplayMode = .sideBySide
    var editedRightContent: String = ""
    var hasUnsavedDiffEdits: Bool = false
    var diffClearToken: Int = 0
    var hunkJumpToken: Int = 0
    var hunkJumpOffset: Int = 0

    // Confirmation alerts
    var showUnsavedChangesAlert: Bool = false
    var selectionSyncToken: Int = 0
    private var pendingUnsavedAction: (() async -> Void)?
    var pendingDiscardFile: FileChange?
    var pendingUndoLastCommit: CommitEntry?

    // Missing file alert (e.g. commit file deleted from working tree)
    var missingFileAlertMessage: String?

    // Status, Errors & Metrics
    var perfMetrics = PerfMetrics()
    var isLoading = false
    var errorMessage: String?
    var errorInfo: RepoErrorInfo?
    var showErrorDetailSheet: Bool = false
    var isAnalyzingError: Bool = false
    var errorAnalysisResult: String?
    var errorAnalysisFailure: String?
    private var analyzeErrorTask: Task<Void, Never>?
    var statusBanner: String?

    private var memoryTimer: Timer?
    private var lastAutoRefreshTime: Date = .distantPast
    private var suppressFileWatcherUntil: Date = .distantPast
    private var lastKnownHeadHash: String?
    private var diffLoadTask: Task<Void, Never>?
    private var commitDetailTask: Task<Void, Never>?

    var activeRepo: RepoItem? {
        repos.first { $0.id == activeRepoID }
    }

    var defaultExternalEditor: ExternalEditor {
        installedEditors.first(where: { $0.id == defaultExternalEditorID })
            ?? ExternalEditorService.resolvedDefaultEditor(from: installedEditors)
    }

    var filteredCommits: [CommitEntry] {
        if isFullHistorySearchActive {
            return commits
        }
        let query = logSearchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !query.isEmpty else { return commits }
        return commits.filter {
            $0.subject.lowercased().contains(query) ||
            $0.shortHash.lowercased().contains(query) ||
            $0.author.lowercased().contains(query)
        }
    }

    init() {
        if UserDefaults.standard.object(forKey: showLogPanelDefaultsKey) != nil {
            showBottomPanel = UserDefaults.standard.bool(forKey: showLogPanelDefaultsKey)
        }
        if UserDefaults.standard.object(forKey: showPerfMetricsDefaultsKey) != nil {
            showPerfMetrics = UserDefaults.standard.bool(forKey: showPerfMetricsDefaultsKey)
        }
        if let savedFontSize = UserDefaults.standard.object(forKey: editorFontSizeDefaultsKey) as? Double {
            editorFontSize = min(max(CGFloat(savedFontSize), XcodeTheme.minCodeFontSize), XcodeTheme.maxCodeFontSize)
        }
        terminalManager.onTabProcessExited = { [weak self] repoKey, tabID in
            guard let self else { return }
            let wasLast = self.terminalManager.closeTab(id: tabID, for: repoKey)
            if wasLast, repoKey == self.activeTerminalRepoKey, self.isTerminalVisible {
                self.showBottomPanel = false
                UserDefaults.standard.set(false, forKey: self.showLogPanelDefaultsKey)
            }
        }
        if showPerfMetrics {
            startMemoryMonitor()
        }
        Task {
            await loadSavedRepos()
        }
    }

    func setShowPerfMetrics(_ enabled: Bool) {
        showPerfMetrics = enabled
        UserDefaults.standard.set(enabled, forKey: showPerfMetricsDefaultsKey)
        if enabled {
            startMemoryMonitor()
        } else {
            stopMemoryMonitor()
        }
    }

    func handleAppDidResignActive() {
        stopMemoryMonitor()
    }

    func handleAppDidBecomeActive() {
        if showPerfMetrics {
            startMemoryMonitor()
        }
        refreshActiveRepoOnActivate()
    }

    func setUserDiffDisplayMode(_ mode: DiffDisplayMode) {
        preferredDiffDisplayMode = mode
        diffDisplayMode = mode
    }

    func triggerHunkJump(offset: Int) {
        hunkJumpOffset = offset
        hunkJumpToken += 1
    }

    func toggleRepoSwitcherPopover() {
        showRepoSwitcherPopover.toggle()
    }

    func toggleBottomPanel(_ mode: BottomPanelMode) {
        if showBottomPanel && activeBottomPanel == mode {
            showBottomPanel = false
            UserDefaults.standard.set(false, forKey: showLogPanelDefaultsKey)
        } else {
            activeBottomPanel = mode
            showBottomPanel = true
            UserDefaults.standard.set(true, forKey: showLogPanelDefaultsKey)
            if mode == .terminal {
                terminalManager.ensureInitialTab(
                    for: activeTerminalRepoKey,
                    workingDirectory: activeTerminalWorkingDirectory,
                    fontSize: editorFontSize
                )
                terminalManager.focusRequestToken += 1
            }
        }
    }

    func createNewTerminalTab() {
        if !isTerminalVisible {
            activeBottomPanel = .terminal
            showBottomPanel = true
            UserDefaults.standard.set(true, forKey: showLogPanelDefaultsKey)
        }
        terminalManager.createTab(
            for: activeTerminalRepoKey,
            workingDirectory: activeTerminalWorkingDirectory,
            fontSize: editorFontSize
        )
    }

    func selectTerminalTab(id: UUID) {
        terminalManager.selectTab(id: id, for: activeTerminalRepoKey)
    }

    func closeTerminalTab(id: UUID) {
        let wasLast = terminalManager.closeTab(id: id, for: activeTerminalRepoKey)
        if wasLast, isTerminalVisible {
            showBottomPanel = false
            UserDefaults.standard.set(false, forKey: showLogPanelDefaultsKey)
        }
    }

    func terminateAllTerminals() {
        terminalManager.terminateAllSessions()
    }

    func resetDefaultLayout() {
        PersistentSplitDefaults.clearAllSavedLayouts()
        showBottomPanel = true
        activeBottomPanel = .gitLog
        UserDefaults.standard.set(true, forKey: showLogPanelDefaultsKey)
        layoutResetToken += 1
        statusBanner = "已重置默认窗口布局"
    }

    func setEditorFontSize(_ newSize: CGFloat) {
        let clamped = min(max(newSize, XcodeTheme.minCodeFontSize), XcodeTheme.maxCodeFontSize)
        editorFontSize = clamped
        UserDefaults.standard.set(Double(clamped), forKey: editorFontSizeDefaultsKey)
        terminalManager.updateFontSize(clamped)
    }

    func increaseEditorFontSize() {
        setEditorFontSize(editorFontSize + XcodeTheme.codeFontStep)
    }

    func decreaseEditorFontSize() {
        setEditorFontSize(editorFontSize - XcodeTheme.codeFontStep)
    }

    func resetEditorFontSize() {
        setEditorFontSize(XcodeTheme.defaultCodeFontSize)
    }

    private func startMemoryMonitor() {
        stopMemoryMonitor()
        perfMetrics.memoryMB = MemoryMonitor.currentMemoryMB()
        memoryTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.perfMetrics.memoryMB = MemoryMonitor.currentMemoryMB()
            }
        }
    }

    private func stopMemoryMonitor() {
        memoryTimer?.invalidate()
        memoryTimer = nil
    }

    private func reportError(_ error: Error, title: String = "操作失败") {
        cancelAnalyzeError()
        errorAnalysisResult = nil
        errorAnalysisFailure = nil
        if let gitErr = error as? GitError {
            let short = gitErr.errorDescription ?? title
            errorMessage = short
            errorInfo = RepoErrorInfo(title: title, detail: gitErr.fullDetail)
        } else {
            let desc = error.localizedDescription
            errorMessage = desc
            errorInfo = RepoErrorInfo(title: title, detail: desc)
        }
    }

    func clearError() {
        cancelAnalyzeError()
        errorMessage = nil
        errorInfo = nil
        errorAnalysisResult = nil
        errorAnalysisFailure = nil
        showErrorDetailSheet = false
    }

    // MARK: - Unsaved Edits Guard

    func requestNavigationWithUnsavedGuard(_ action: @escaping () async -> Void) {
        if hasUnsavedDiffEdits {
            pendingUnsavedAction = action
            showUnsavedChangesAlert = true
        } else {
            Task { await action() }
        }
    }

    func confirmSaveAndProceed() async {
        showUnsavedChangesAlert = false
        let action = pendingUnsavedAction
        pendingUnsavedAction = nil
        let saved = await saveEditedRightContent()
        if saved, let action {
            await action()
        }
    }

    func confirmDiscardAndProceed() async {
        showUnsavedChangesAlert = false
        hasUnsavedDiffEdits = false
        if let original = diffResult?.rightContent {
            editedRightContent = original
        }
        let action = pendingUnsavedAction
        pendingUnsavedAction = nil
        if let action {
            await action()
        }
    }

    func cancelPendingNavigation() {
        showUnsavedChangesAlert = false
        pendingUnsavedAction = nil
        selectionSyncToken += 1
    }

    // MARK: - External Editor Settings & Actions

    func saveExternalEditorSettings(editorID: String, doubleClickExternal: Bool) {
        defaultExternalEditorID = editorID
        doubleClickOpensExternal = doubleClickExternal
        ExternalEditorService.defaultEditorID = editorID
        ExternalEditorService.doubleClickOpensExternal = doubleClickExternal
        statusBanner = "已保存外部编辑器设置"
    }

    func refreshInstalledEditors() {
        installedEditors = ExternalEditorService.installedEditors()
    }

    func openInExternalEditor(relativePath: String, editor: ExternalEditor? = nil) {
        guard let repo = activeRepo else { return }
        let fileURL = URL(fileURLWithPath: repo.path).appendingPathComponent(relativePath)
        if let err = ExternalEditorService.open(fileURL: fileURL, with: editor ?? defaultExternalEditor) {
            missingFileAlertMessage = err
        }
    }

    func revealInFinder(relativePath: String) {
        guard let repo = activeRepo else { return }
        let fileURL = URL(fileURLWithPath: repo.path).appendingPathComponent(relativePath)
        if let err = ExternalEditorService.revealInFinder(fileURL: fileURL) {
            missingFileAlertMessage = err
        }
    }

    func openWorkingCopyFromHistory(file: FileChange) {
        guard let repo = activeRepo else { return }
        let fileURL = URL(fileURLWithPath: repo.path).appendingPathComponent(file.path)
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            missingFileAlertMessage = "文件「\(file.path)」已在当前工作区中被删除，无法打开工作区版本。"
            return
        }
        let workingFile = workingChanges.first(where: { $0.path == file.path })
            ?? FileChange(path: file.path, status: .modified, isChecked: false)
        requestNavigationWithUnsavedGuard { [weak self] in
            await self?.openWorkingDiff(for: workingFile, preferredMode: .sourceOnly)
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
        clearError()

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
            async let aheadBehindTask = git.aheadBehind(at: rootPath)

            let branch = await branchTask
            let worktrees = await worktreesTask
            let changes = await statusTask ?? []
            let ab = await aheadBehindTask

            let item = RepoItem(
                name: URL(fileURLWithPath: rootPath).lastPathComponent,
                path: rootPath,
                branch: branch,
                dirtyCount: changes.count,
                worktrees: worktrees,
                isWorktree: false,
                parentRepoPath: nil,
                isGitRepo: true,
                aheadBehind: ab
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
        let removedIDs = repos.filter { $0.id == id || $0.parentRepoPath == id }.map(\.id)
        for removedID in removedIDs {
            terminalManager.closeAllTabs(for: removedID)
        }
        repos.removeAll { $0.id == id || $0.parentRepoPath == id }
        persistRepoPaths()
        if activeRepoID == id {
            fileWatcher.stop()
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
        fileWatcher.stop()
        clearActiveCaches()
        activeRepoID = id
        if isTerminalVisible {
            terminalManager.ensureInitialTab(
                for: activeTerminalRepoKey,
                workingDirectory: activeTerminalWorkingDirectory,
                fontSize: editorFontSize
            )
            terminalManager.focusRequestToken += 1
        }
        await refreshActiveRepo(forceReloadLog: true)
        startWatchingActiveRepo()
    }

    private func startWatchingActiveRepo() {
        guard let repo = activeRepo, repo.isGitRepo else {
            fileWatcher.stop()
            return
        }
        let repoPath = repo.path
        fileWatcher.watch(path: repoPath) { [weak self] scope in
            guard let self, self.activeRepoID == repoPath, !self.isLoading else { return }
            if scope == .workingTreeOnly && Date() < self.suppressFileWatcherUntil {
                return
            }
            Task { @MainActor in
                switch scope {
                case .workingTreeOnly:
                    await self.refreshWorkingStatusOnly()
                case .gitMetadataChanged:
                    await self.smartRefreshActiveRepo()
                }
            }
        }
    }

    private func clearActiveCaches() {
        generateMessageTask?.cancel()
        generateMessageTask = nil
        diffLoadTask?.cancel()
        diffLoadTask = nil
        commitDetailTask?.cancel()
        commitDetailTask = nil
        isGeneratingCommitMessage = false
        workingChanges = []
        commits = []
        hasMoreCommits = false
        isLoadingMoreCommits = false
        isFullHistorySearchActive = false
        logSearchText = ""
        selectedCommitID = nil
        selectedCommitDetail = nil
        isLoadingCommitDetail = false
        commitFiles = []
        branches = []
        lastKnownHeadHash = nil
        diffTarget = nil
        diffResult = nil
        editedRightContent = ""
        hasUnsavedDiffEdits = false
        diffClearToken += 1
    }

    func closeDiff() {
        diffLoadTask?.cancel()
        diffLoadTask = nil
        diffTarget = nil
        diffResult = nil
        editedRightContent = ""
        hasUnsavedDiffEdits = false
        diffClearToken += 1
    }

    // MARK: - Refresh Active Repository

    func refreshActiveRepoOnActivate() {
        guard activeRepo != nil, !isLoading else { return }
        let now = Date()
        guard now.timeIntervalSince(lastAutoRefreshTime) >= 0.5 else { return }
        lastAutoRefreshTime = now
        Task {
            await smartRefreshActiveRepo()
        }
    }

    /// Compares HEAD hash and working status without blindly reloading full git log.
    private func smartRefreshActiveRepo() async {
        guard let repo = activeRepo, repo.isGitRepo else { return }
        let currentHead = await git.headHash(at: repo.path)
        let headChanged = (currentHead != lastKnownHeadHash)
        if headChanged {
            await refreshActiveRepo(forceReloadLog: true)
        } else {
            await refreshWorkingStatusOnly()
        }
    }

    func refreshWorkingStatusOnly() async {
        guard let repo = activeRepo, repo.isGitRepo else { return }
        let repoPath = repo.path
        let statusStart = DispatchTime.now()
        do {
            async let branchTask = git.currentBranch(at: repoPath)
            async let abTask = git.aheadBehind(at: repoPath)
            let previousChecked = Dictionary(uniqueKeysWithValues: workingChanges.map { ($0.path, $0.isChecked) })
            let statusResult = try await git.statusWithGuard(at: repoPath)
            var freshChanges = statusResult.changes
            for idx in freshChanges.indices {
                if let wasChecked = previousChecked[freshChanges[idx].path] {
                    freshChanges[idx].isChecked = wasChecked
                }
            }
            if statusResult.collapsedUntrackedDirs {
                statusBanner = "检测到大量未跟踪文件，已按目录折叠显示"
            }
            let branch = await branchTask
            let ab = await abTask
            let statusElapsedMs = Double(DispatchTime.now().uptimeNanoseconds - statusStart.uptimeNanoseconds) / 1_000_000.0

            guard activeRepoID == repoPath else { return }

            workingChanges = freshChanges
            perfMetrics.statusDurationMs = statusElapsedMs
            perfMetrics.memoryMB = MemoryMonitor.currentMemoryMB()

            if let idx = repos.firstIndex(where: { $0.id == repoPath }) {
                repos[idx].branch = branch
                repos[idx].dirtyCount = freshChanges.count
                repos[idx].aheadBehind = ab
            }

            if case let .workingFile(file) = diffTarget, !hasUnsavedDiffEdits {
                if let updated = freshChanges.first(where: { $0.path == file.path }) {
                    await openWorkingDiff(for: updated, forcePreview: diffResult?.isTruncatedPreview == true)
                } else {
                    closeDiff()
                }
            }
        } catch {
            // Silent ignore on background auto-refresh unless user explicitly triggered
        }
    }

    func refreshActiveRepo(forceReloadLog: Bool = true) async {
        guard let repo = activeRepo else { return }
        let repoPath = repo.path
        isLoading = true
        clearError()

        if !repo.isGitRepo {
            if await git.validateRepo(at: repoPath) != nil {
                if let idx = repos.firstIndex(where: { $0.id == repoPath }) {
                    repos[idx].isGitRepo = true
                }
                startWatchingActiveRepo()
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
            async let branchTask = git.currentBranch(at: repoPath)
            async let worktreesTask = git.listWorktrees(at: repoPath)
            async let abTask = git.aheadBehind(at: repoPath)
            async let headTask = git.headHash(at: repoPath)

            let previousChecked = Dictionary(uniqueKeysWithValues: workingChanges.map { ($0.path, $0.isChecked) })
            let statusResult = try await git.statusWithGuard(at: repoPath)
            var freshChanges = statusResult.changes
            for idx in freshChanges.indices {
                if let wasChecked = previousChecked[freshChanges[idx].path] {
                    freshChanges[idx].isChecked = wasChecked
                }
            }
            if statusResult.collapsedUntrackedDirs {
                statusBanner = "检测到大量未跟踪文件，已按目录折叠显示"
            }

            let branch = await branchTask
            let worktrees = await worktreesTask
            let ab = await abTask
            let headHash = await headTask
            let statusElapsedMs = Double(DispatchTime.now().uptimeNanoseconds - statusStart.uptimeNanoseconds) / 1_000_000.0

            let shouldReloadLog = forceReloadLog || (headHash != lastKnownHeadHash) || commits.isEmpty
            if shouldReloadLog {
                let logStart = DispatchTime.now()
                let grepQuery = isFullHistorySearchActive ? logSearchText : nil
                let freshCommits = try await git.log(
                    at: repoPath,
                    limit: Self.logPageSize,
                    skip: 0,
                    grep: grepQuery
                )
                let logElapsedMs = Double(DispatchTime.now().uptimeNanoseconds - logStart.uptimeNanoseconds) / 1_000_000.0

                guard activeRepoID == repoPath else { return }
                commits = freshCommits
                hasMoreCommits = freshCommits.count >= Self.logPageSize
                perfMetrics.logDurationMs = logElapsedMs
                perfMetrics.logCount = freshCommits.count
            }

            guard activeRepoID == repoPath else { return }

            lastKnownHeadHash = headHash
            workingChanges = freshChanges
            perfMetrics.statusDurationMs = statusElapsedMs
            perfMetrics.memoryMB = MemoryMonitor.currentMemoryMB()

            if let idx = repos.firstIndex(where: { $0.id == repoPath }) {
                repos[idx].branch = branch
                repos[idx].dirtyCount = freshChanges.count
                repos[idx].worktrees = worktrees
                repos[idx].aheadBehind = ab
            }

            // Refresh currently open diff if still relevant
            if case let .workingFile(file) = diffTarget {
                if !hasUnsavedDiffEdits {
                    if let updated = freshChanges.first(where: { $0.path == file.path }) {
                        await openWorkingDiff(for: updated, forcePreview: diffResult?.isTruncatedPreview == true)
                    } else {
                        closeDiff()
                    }
                }
            } else if diffTarget == nil, let firstChange = freshChanges.first {
                await openWorkingDiff(for: firstChange)
            }

            // Auto-preload the latest commit's detail & file tree into the bottom log panel
            // without overwriting the active working-tree Diff in the top workspace.
            if selectedCommitID == nil, let latestCommit = commits.first {
                await preloadCommitMetadata(hash: latestCommit.hash)
            }
        } catch {
            reportError(error, title: "刷新仓库失败")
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
                await refreshActiveRepo(forceReloadLog: true)
                startWatchingActiveRepo()
            }
        } catch {
            reportError(error, title: "初始化 Git 失败")
        }
    }

    // MARK: - Paginated Commit Log & Full-History Search

    func loadMoreCommits() async {
        guard let repo = activeRepo,
              repo.isGitRepo,
              hasMoreCommits,
              !isLoadingMoreCommits else { return }
        let repoPath = repo.path
        let currentCount = commits.count
        let grepQuery = isFullHistorySearchActive ? logSearchText : nil
        isLoadingMoreCommits = true
        defer { isLoadingMoreCommits = false }

        do {
            let nextPage = try await git.log(
                at: repoPath,
                limit: Self.logPageSize,
                skip: currentCount,
                grep: grepQuery
            )
            guard activeRepoID == repoPath else { return }
            commits.append(contentsOf: nextPage)
            hasMoreCommits = nextPage.count >= Self.logPageSize
            perfMetrics.logCount = commits.count
            perfMetrics.memoryMB = MemoryMonitor.currentMemoryMB()
        } catch {
            reportError(error, title: "加载更多提交失败")
        }
    }

    func searchFullHistory() async {
        guard let repo = activeRepo, repo.isGitRepo else { return }
        let query = logSearchText.trimmingCharacters(in: .whitespacesAndNewlines)
        if query.isEmpty {
            await clearFullHistorySearch()
            return
        }
        let repoPath = repo.path
        isFullHistorySearchActive = true
        isLoadingMoreCommits = true
        defer { isLoadingMoreCommits = false }

        let logStart = DispatchTime.now()
        do {
            let results = try await git.log(
                at: repoPath,
                limit: Self.logPageSize,
                skip: 0,
                grep: query
            )
            guard activeRepoID == repoPath else { return }
            commits = results
            hasMoreCommits = results.count >= Self.logPageSize
            perfMetrics.logDurationMs = Double(DispatchTime.now().uptimeNanoseconds - logStart.uptimeNanoseconds) / 1_000_000.0
            perfMetrics.logCount = results.count
            statusBanner = "全量历史匹配 \(results.count) 条提交"
        } catch {
            reportError(error, title: "搜索历史提交失败")
        }
    }

    func clearFullHistorySearch() async {
        guard isFullHistorySearchActive else { return }
        isFullHistorySearchActive = false
        logSearchText = ""
        await refreshActiveRepo(forceReloadLog: true)
    }

    // MARK: - Branch & Remote Operations

    func loadBranches() async {
        guard let repo = activeRepo, repo.isGitRepo else { return }
        isBranchLoading = true
        let list = await git.listBranches(at: repo.path)
        if activeRepoID == repo.path {
            branches = list
        }
        isBranchLoading = false
    }

    func switchBranch(_ branch: BranchInfo) async {
        guard let repo = activeRepo, repo.isGitRepo else { return }
        isBranchLoading = true
        clearError()
        do {
            try await git.switchBranch(at: repo.path, branch: branch)
            statusBanner = "已切换到分支 \(branch.name)"
            await refreshActiveRepo(forceReloadLog: true)
            await loadBranches()
        } catch {
            reportError(error, title: "切换分支失败")
        }
        isBranchLoading = false
    }

    func createBranch(name: String, startPoint: String? = nil) async -> Bool {
        guard let repo = activeRepo, repo.isGitRepo else { return false }
        isBranchLoading = true
        clearError()
        defer { isBranchLoading = false }
        do {
            try await git.createBranch(at: repo.path, name: name, startPoint: startPoint)
            statusBanner = "已创建并切换到分支 \(name)"
            await refreshActiveRepo(forceReloadLog: true)
            await loadBranches()
            return true
        } catch {
            reportError(error, title: "创建分支失败")
            return false
        }
    }

    func fetchActiveRepo() async {
        guard let repo = activeRepo, repo.isGitRepo, !isRemoteOperating else { return }
        isRemoteOperating = true
        clearError()
        statusBanner = "正在 Fetch..."
        defer { isRemoteOperating = false }
        do {
            try await git.fetch(at: repo.path)
            statusBanner = "Fetch 完成"
            await refreshActiveRepo(forceReloadLog: false)
        } catch {
            statusBanner = nil
            reportError(error, title: "Fetch 失败")
        }
    }

    func pullActiveRepo() async {
        guard let repo = activeRepo, repo.isGitRepo, !isRemoteOperating else { return }
        isRemoteOperating = true
        clearError()
        statusBanner = "正在 Pull..."
        defer { isRemoteOperating = false }
        do {
            try await git.pull(at: repo.path)
            statusBanner = "Pull 完成"
            await refreshActiveRepo(forceReloadLog: true)
        } catch {
            statusBanner = nil
            reportError(error, title: "Pull 失败")
        }
    }

    func pushActiveRepo() async {
        guard let repo = activeRepo, repo.isGitRepo, !isRemoteOperating else { return }
        isRemoteOperating = true
        clearError()
        statusBanner = "正在 Push..."
        defer { isRemoteOperating = false }
        do {
            try await git.push(at: repo.path)
            statusBanner = "Push 完成"
            await refreshActiveRepo(forceReloadLog: false)
        } catch {
            statusBanner = nil
            reportError(error, title: "Push 失败")
        }
    }

    // MARK: - Working Tree & Commit Actions

    func toggleFileCheck(path: String) {
        guard let idx = workingChanges.firstIndex(where: { $0.path == path }) else { return }
        workingChanges[idx].isChecked.toggle()
    }

    func setPathsChecked(_ paths: [String], checked: Bool) {
        let pathSet = Set(paths)
        for idx in workingChanges.indices where pathSet.contains(workingChanges[idx].path) {
            workingChanges[idx].isChecked = checked
        }
    }

    func setAllChecked(_ checked: Bool) {
        for idx in workingChanges.indices {
            workingChanges[idx].isChecked = checked
        }
    }

    func setAmend(_ enabled: Bool) {
        isAmend = enabled
        guard enabled,
              let repo = activeRepo,
              repo.isGitRepo,
              commitMessage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let repoPath = repo.path
        Task {
            if let latest = await git.latestCommitMessage(at: repoPath),
               activeRepoID == repoPath,
               isAmend,
               commitMessage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                commitMessage = latest
            }
        }
    }

    func saveAIConfig(_ config: AIConfig) {
        aiConfig = config
        config.save()
        statusBanner = "已保存 AI 配置"
    }

    func cancelAnalyzeError() {
        analyzeErrorTask?.cancel()
        analyzeErrorTask = nil
        isAnalyzingError = false
    }

    func analyzeCurrentError() {
        if isAnalyzingError {
            cancelAnalyzeError()
            return
        }
        guard let info = errorInfo else { return }
        if !aiConfig.isReadyForRequest {
            showErrorDetailSheet = false
            showAISettingsSheet = true
            statusBanner = "请先配置 AI 接口参数"
            return
        }

        isAnalyzingError = true
        errorAnalysisResult = nil
        errorAnalysisFailure = nil

        let errorID = info.id
        let title = info.title
        let detail = info.detail
        let config = aiConfig

        analyzeErrorTask = Task { [weak self] in
            guard let self else { return }
            defer {
                self.isAnalyzingError = false
                self.analyzeErrorTask = nil
            }
            do {
                let analysis = try await self.commitMessageGenerator.analyzeError(
                    title: title,
                    detail: detail,
                    config: config
                )
                try Task.checkCancellation()
                guard self.errorInfo?.id == errorID else { return }
                self.errorAnalysisResult = analysis
            } catch is CancellationError {
                // Handled by cancelAnalyzeError() / error reset.
            } catch {
                guard self.errorInfo?.id == errorID else { return }
                self.errorAnalysisFailure = error.localizedDescription
            }
        }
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
        clearError()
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
                // Handled by cancelGenerateCommitMessage() / repo switch.
            } catch {
                guard self.activeRepoID == repoID else { return }
                self.statusBanner = nil
                self.reportError(error, title: "生成提交信息失败")
            }
        }
    }

    var canCommit: Bool {
        activeRepo?.isGitRepo == true &&
        !commitMessage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        (isAmend || workingChanges.contains(where: \.isChecked))
    }

    @discardableResult
    func performCommit() async -> Bool {
        guard let repo = activeRepo, canCommit else { return false }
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
            await refreshActiveRepo(forceReloadLog: true)
            return true
        } catch {
            reportError(error, title: "提交失败")
            return false
        }
    }

    func performCommitAndPush() async {
        let committed = await performCommit()
        if committed {
            await pushActiveRepo()
        }
    }

    func requestDiscardFile(_ file: FileChange) {
        pendingDiscardFile = file
    }

    func confirmDiscardFile() async {
        guard let file = pendingDiscardFile else { return }
        pendingDiscardFile = nil
        await revertFile(file)
    }

    func cancelDiscardFile() {
        pendingDiscardFile = nil
    }

    func requestUndoLastCommit(_ commit: CommitEntry) {
        pendingUndoLastCommit = commit
    }

    func confirmUndoLastCommit() async {
        guard let repo = activeRepo, pendingUndoLastCommit != nil else { return }
        pendingUndoLastCommit = nil
        clearError()
        do {
            let restoredMessage = try await git.undoLastCommitSoft(at: repo.path)
            if let restoredMessage, !restoredMessage.isEmpty {
                commitMessage = restoredMessage
            }
            selectedCommitID = nil
            selectedCommitDetail = nil
            commitFiles = []
            statusBanner = "已撤销最近一次提交（更改已保留在工作区）"
            await refreshActiveRepo(forceReloadLog: true)
        } catch {
            reportError(error, title: "撤销提交失败")
        }
    }

    func cancelUndoLastCommit() {
        pendingUndoLastCommit = nil
    }

    func revertFile(_ file: FileChange) async {
        guard let repo = activeRepo else { return }
        do {
            try await git.revertFile(at: repo.path, file: file)
            if case let .workingFile(openFile) = diffTarget, openFile.path == file.path {
                closeDiff()
            }
            statusBanner = "已回滚 \(file.path)"
            await refreshActiveRepo(forceReloadLog: false)
        } catch {
            reportError(error, title: "回滚文件失败")
        }
    }

    func revertHunk(_ hunk: DiffHunk) async {
        guard let repo = activeRepo else { return }
        do {
            try await git.applyReversePatch(at: repo.path, patch: hunk.rawPatch)
            statusBanner = "已回滚代码块 \(hunk.summary)"
            await refreshActiveRepo(forceReloadLog: false)
        } catch {
            reportError(error, title: "回滚代码块失败")
        }
    }

    // MARK: - Diff & Log Selection

    func openWorkingDiff(
        for file: FileChange,
        preferredMode: DiffDisplayMode? = nil,
        forcePreview: Bool = false
    ) async {
        guard let repo = activeRepo else { return }
        let repoPath = repo.path
        diffLoadTask?.cancel()
        diffTarget = .workingFile(file)
        if let preferredMode {
            diffDisplayMode = preferredMode
        } else if file.status == .untracked || file.status == .added || file.status == .deleted {
            // Pure add/delete files have one empty side; auto-switch to single-column to avoid half-empty screen
            diffDisplayMode = .unified
        } else {
            diffDisplayMode = preferredDiffDisplayMode
        }

        let task = Task { [weak self] in
            guard let self else { return }
            do {
                let parsed = try await self.git.workingDiff(
                    at: repoPath,
                    filePath: file.path,
                    status: file.status,
                    forcePreview: forcePreview
                )
                guard !Task.isCancelled, self.activeRepoID == repoPath else { return }
                self.diffResult = parsed
                self.editedRightContent = parsed.rightContent
                self.hasUnsavedDiffEdits = false
            } catch {
                guard !Task.isCancelled else { return }
                self.reportError(error, title: "加载 Diff 失败")
            }
        }
        diffLoadTask = task
        await task.value
    }

    /// Loads commit detail and changed file list for the bottom log panel without altering the open Diff.
    func preloadCommitMetadata(hash: String) async {
        guard let repo = activeRepo else { return }
        let repoPath = repo.path
        selectedCommitID = hash
        commitDetailTask?.cancel()
        isLoadingCommitDetail = true

        let task = Task { [weak self] in
            guard let self else { return }
            do {
                async let filesTask = self.git.commitFiles(at: repoPath, commitHash: hash)
                async let detailTask = self.git.commitDetail(at: repoPath, commitHash: hash)
                let (files, detail) = try await (filesTask, detailTask)
                guard !Task.isCancelled, self.activeRepoID == repoPath, self.selectedCommitID == hash else { return }
                self.commitFiles = files
                self.selectedCommitDetail = detail
                self.isLoadingCommitDetail = false
            } catch {
                guard !Task.isCancelled else { return }
                self.isLoadingCommitDetail = false
            }
        }
        commitDetailTask = task
        await task.value
    }

    func selectCommit(hash: String) async {
        guard let repo = activeRepo else { return }
        let repoPath = repo.path
        selectedCommitID = hash
        commitDetailTask?.cancel()
        isLoadingCommitDetail = true

        let task = Task { [weak self] in
            guard let self else { return }
            do {
                async let filesTask = self.git.commitFiles(at: repoPath, commitHash: hash)
                async let detailTask = self.git.commitDetail(at: repoPath, commitHash: hash)
                let (files, detail) = try await (filesTask, detailTask)
                guard !Task.isCancelled, self.activeRepoID == repoPath, self.selectedCommitID == hash else { return }
                self.commitFiles = files
                self.selectedCommitDetail = detail
                self.isLoadingCommitDetail = false
                if let first = files.first {
                    await self.openCommitDiff(commitHash: hash, file: first)
                } else {
                    self.closeDiff()
                }
            } catch {
                guard !Task.isCancelled else { return }
                self.isLoadingCommitDetail = false
                self.reportError(error, title: "加载提交详情失败")
            }
        }
        commitDetailTask = task
        await task.value
    }

    func openCommitDiff(commitHash: String, file: FileChange, forcePreview: Bool = false) async {
        guard let repo = activeRepo else { return }
        let repoPath = repo.path
        diffLoadTask?.cancel()
        diffTarget = .commitFile(commitHash: commitHash, file: file)
        if diffDisplayMode == .sourceOnly {
            diffDisplayMode = .sideBySide
        }

        let task = Task { [weak self] in
            guard let self else { return }
            do {
                let parsed = try await self.git.commitFileDiff(
                    at: repoPath,
                    commitHash: commitHash,
                    filePath: file.path,
                    oldPath: file.oldPath,
                    forcePreview: forcePreview
                )
                guard !Task.isCancelled, self.activeRepoID == repoPath else { return }
                self.diffResult = parsed
                self.editedRightContent = parsed.rightContent
                self.hasUnsavedDiffEdits = false
            } catch {
                guard !Task.isCancelled else { return }
                self.reportError(error, title: "加载历史 Diff 失败")
            }
        }
        diffLoadTask = task
        await task.value
    }

    func forcePreviewCurrentDiff() async {
        guard let target = diffTarget else { return }
        switch target {
        case let .workingFile(file):
            await openWorkingDiff(for: file, forcePreview: true)
        case let .commitFile(commitHash, file):
            await openCommitDiff(commitHash: commitHash, file: file, forcePreview: true)
        }
    }

    func updateEditedRightContent(_ newText: String) {
        guard let result = diffResult,
              result.guardReason == nil,
              !result.isTruncatedPreview,
              !result.isNonUTF8 else { return }
        editedRightContent = newText
        hasUnsavedDiffEdits = (newText != result.rightContent)
    }

    @discardableResult
    func saveEditedRightContent() async -> Bool {
        guard let repo = activeRepo,
              case let .workingFile(file) = diffTarget,
              let result = diffResult,
              result.guardReason == nil,
              !result.isTruncatedPreview,
              !result.isNonUTF8 else { return false }
        let fileURL = URL(fileURLWithPath: repo.path).appendingPathComponent(file.path)
        do {
            // Suppress self-triggered FSEvents working-tree refresh for 800ms
            suppressFileWatcherUntil = Date().addingTimeInterval(0.8)
            try editedRightContent.write(to: fileURL, atomically: true, encoding: .utf8)
            hasUnsavedDiffEdits = false
            statusBanner = "已保存 \(file.path)"
            await refreshWorkingStatusOnly()
            return true
        } catch {
            reportError(error, title: "保存文件失败")
            return false
        }
    }
}
