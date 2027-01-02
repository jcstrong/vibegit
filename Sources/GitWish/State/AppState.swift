import Foundation
import Observation
import AppKit
import UniformTypeIdentifiers

enum BottomPanelMode: String, Sendable {
    case gitLog
    case terminal
}

enum PrimarySidebarTab: String, Sendable {
    case files
    case search
    case git
    case agentSessions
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

enum WorkspaceTabKind: Equatable, Sendable {
    /// Reusable preview tab for single-click Diff viewing (working tree or commit diff)
    case diffPreview
    /// Pinned source editor tab opened via double-click / file explorer / search / built-in editor
    case sourceFile
}

struct WorkspaceTab: Identifiable, Equatable {
    let id: UUID
    var kind: WorkspaceTabKind
    var target: DiffTarget
    var displayMode: DiffDisplayMode
    var diffResult: DiffSideResult?
    var editedRightContent: String
    var hasUnsavedEdits: Bool

    init(
        id: UUID = UUID(),
        kind: WorkspaceTabKind,
        target: DiffTarget,
        displayMode: DiffDisplayMode,
        diffResult: DiffSideResult? = nil,
        editedRightContent: String = "",
        hasUnsavedEdits: Bool = false
    ) {
        self.id = id
        self.kind = kind
        self.target = target
        self.displayMode = displayMode
        self.diffResult = diffResult
        self.editedRightContent = editedRightContent
        self.hasUnsavedEdits = hasUnsavedEdits
    }

    var fileName: String {
        (target.filePath as NSString).lastPathComponent
    }
}

struct DetachedEditorSeed {
    let repo: RepoItem
    let tab: WorkspaceTab
    let excludedVersionPathsByRepoID: [String: Set<String>]
    let sourceWindowID: UUID
    let initialScreenPoint: NSPoint?
}

@MainActor
@Observable
final class AppState {
    typealias CommitMessageGenerationHandler = @Sendable (
        _ diffContext: String,
        _ workingDirectory: String,
        _ config: AgentConfig,
        _ amendMessage: String?
    ) async throws -> String

    typealias ErrorAnalysisHandler = @Sendable (
        _ prompt: String,
        _ workingDirectory: String,
        _ config: AgentConfig
    ) async throws -> String

    let windowID: UUID = UUID()
    let isDetachedEditorWindow: Bool
    weak var hostWindow: NSWindow?
    weak var tabBarAnchorView: NSView?
    var onNewWindowRequested: (() -> Void)?
    var onOpenRepoInNewWindowRequested: ((String) -> Void)?
    var onCloseWindowRequested: (() -> Void)?
    var onDetachedFileSaved: ((AppState, String) -> Void)?
    var onRepoListDidChange: ((AppState) -> Void)?
    var onSharedPreferencesDidChange: ((AppState) -> Void)?
    var onRunConfigurationsDidChange: ((AppState, String, String?) -> Void)?

    private let git = GitRunner()
    private let sshTransport = SSHTransport()
    private let agentBridge = AgentBridge()
    private let commitMessageGenerateHandler: CommitMessageGenerationHandler
    private let errorAnalysisHandler: ErrorAnalysisHandler
    private let customCommitMessageGenerateHandler: CommitMessageGenerationHandler?
    private let customErrorAnalysisHandler: ErrorAnalysisHandler?
    let cliActivityStore: CLIActivityStore
    private let runConfigStore: RunConfigurationStore
    private let fileWatcher = FileWatcherService()
    private let repoDefaults: UserDefaults
    private let preferredInitialRepoID: String?
    private let ipcSocketPathProvider: (@Sendable () -> String?)?
    private let repoDefaultsKey = "gitwish.savedRepoPaths"
    private let savedSSHReposDefaultsKey = "gitwish.savedSSHRepos"
    private let repoWorkspaceMapDefaultsKey = "gitwish.savedRepoWorkspaceRoots"
    private let excludedVersionPathsDefaultsKey = "gitwish.excludedVersionPathsByRepoID"
    private let showLogPanelDefaultsKey = "gitwish.showLogPanel"
    private let editorFontSizeDefaultsKey = "gitwish.editorFontSize"
    private let showPerfMetricsDefaultsKey = "gitwish.showPerfMetrics"
    private let leftSidebarWidthDefaultsKey = "gitwish.layout.leftSidebarWidth"
    private let bottomRowHeightDefaultsKey = "gitwish.layout.bottomRowHeight"
    private let b2WidthFractionDefaultsKey = "gitwish.layout.b2WidthFraction"
    private let agentSessionSidebarCollapsedDefaultsKey = "gitwish.terminal.agentSessionsSidebarCollapsed"
    private let markdownAllowRemoteImagesDefaultsKey = "gitwish.markdown.allowRemoteImages"

    static let logPageSize = 300

    // Layout toggles, popovers, split reset & editor font size
    var showRepoSwitcherPopover: Bool = false
    var showSSHConnectSheet: Bool = false
    var showCommandPalette: Bool = false
    var showBranchPopover: Bool = false
    var showCLIActivityPopover: Bool = false
    var selectedCLIActivityRecord: CLIActivityRecord? = nil
    var selectedGitTaskSession: AgentSessionItem? = nil
    var showBottomPanel: Bool = true
    var activeBottomPanel: BottomPanelMode = .gitLog
    var showPerfMetrics: Bool = false
    var layoutResetToken: Int = 0
    var editorFontSize: CGFloat = XcodeTheme.defaultCodeFontSize
    var settingsInitialTab: AppSettingsTab = .general
    var commitMessageFocusToken: Int = 0
    var logSearchFocusToken: Int = 0
    var searchFocusToken: Int = 0

    // New VS Code-style sidebar & synchronized bottom-band state
    var activeSidebarTab: PrimarySidebarTab? = .git
    var lastSidebarTab: PrimarySidebarTab = .git
    var showRunPanel: Bool = false
    var showCommitDetailPane: Bool = false
    var showRunTerminalPane: Bool = false
    var showTerminalOverlay: Bool = false
    var leftSidebarWidth: CGFloat = 310
    var bottomRowHeight: CGFloat = 250
    var b2WidthFraction: CGFloat = 0.42

    var isB1Visible: Bool { activeSidebarTab == .git && !showRunPanel }
    var isRunPanelVisible: Bool { activeSidebarTab != nil && showRunPanel }
    var isLeftBottomSlotVisible: Bool { isB1Visible || isRunPanelVisible }
    var isCommitDetailVisible: Bool { isB1Visible && showCommitDetailPane && selectedCommitID != nil }
    var isRunTerminalVisible: Bool { isRunPanelVisible && showRunTerminalPane }
    var isRightBottomSlotVisible: Bool { isCommitDetailVisible || isRunTerminalVisible }

    var isGitLogVisible: Bool { showBottomPanel && activeBottomPanel == .gitLog }
    var isTerminalVisible: Bool { showBottomPanel && activeBottomPanel == .terminal }

    let terminalManager = TerminalSessionManager()
    let agentSessionStore: AgentSessionStore
    var agentSessionSettings: AgentSessionSettings
    var isAgentSessionSidebarCollapsed: Bool = false
    var pendingAgentSessionPollInterval: Duration = .milliseconds(1500)
    private var pendingAgentSessionPollTask: Task<Void, Never>?
    let shortcutManager: ShortcutManager
    let searchState = WorkspaceSearchState()
    let inFileFindState = InFileFindState()

    private struct RunConfigDiskSignature: Equatable {
        var sharedExists: Bool
        var sharedMtime: Date?
        var sharedSize: Int64
        var localExists: Bool
        var localMtime: Date?
        var localSize: Int64

        static let empty = RunConfigDiskSignature(
            sharedExists: false,
            sharedMtime: nil,
            sharedSize: 0,
            localExists: false,
            localMtime: nil,
            localSize: 0
        )

        func sharedDiffers(from other: RunConfigDiskSignature) -> Bool {
            sharedExists != other.sharedExists || sharedMtime != other.sharedMtime || sharedSize != other.sharedSize
        }
    }

    // Run Configurations (per repository / worktree, shared layer via projectKey)
    var runConfigurationsByRepo: [String: [RunConfiguration]] = [:]
    var selectedRunConfigIDByRepo: [String: UUID] = [:]
    var showRunConfigEditorSheet: Bool = false
    var pendingTriggeredRunConfig: RunConfiguration? = nil
    private var lastAutoTriggerAtByConfigID: [UUID: Date] = [:]
    private var projectKeyCacheByRepoID: [String: String] = [:]
    private var lastLoadedRunConfigSignatureByRepoID: [String: RunConfigDiskSignature] = [:]

    var activeTerminalRepoKey: String { activeRepo?.id ?? "__home__" }
    var activeTerminalWorkingDirectory: String { activeRepo?.path ?? NSHomeDirectory() }

    var repos: [RepoItem] = []
    var activeRepoID: String?

    // Active repo working state (cleared on repo switch to keep memory minimal)
    var workingChanges: [FileChange] = []
    /// Per-project (`projectKey`) GitWish-local paths placed in「不进行版本管理的文件」(never modifies .gitignore / .git/info/exclude).
    /// Shared across all worktrees of the same Git repository.
    var excludedVersionPathsByRepoID: [String: Set<String>] = [:]

    func projectKey(for repo: RepoItem) -> String {
        if let cached = projectKeyCacheByRepoID[repo.id] {
            return cached
        }
        let resolved = GitProjectIdentity.projectKey(
            forRepoID: repo.id,
            parentRepoPath: repo.parentRepoPath,
            isRemote: repo.isRemote
        )
        projectKeyCacheByRepoID[repo.id] = resolved
        return resolved
    }

    func projectKey(forRepoID repoID: String) -> String {
        if let repo = repos.first(where: { $0.id == repoID }) {
            return projectKey(for: repo)
        }
        if let cached = projectKeyCacheByRepoID[repoID] {
            return cached
        }
        let resolved = GitProjectIdentity.projectKey(
            forRepoID: repoID,
            parentRepoPath: nil,
            isRemote: repoID.hasPrefix("ssh://")
        )
        projectKeyCacheByRepoID[repoID] = resolved
        return resolved
    }

    func primaryWorktreePath(for repo: RepoItem) -> String? {
        guard !repo.isRemote, repo.isGitRepo else { return nil }
        return GitProjectIdentity.resolveLocal(repoPath: repo.path).primaryWorktreePath
    }

    var isActiveRepoLinkedWorktree: Bool {
        guard let repo = activeRepo else { return false }
        if repo.isWorktree { return true }
        guard !repo.isRemote, repo.isGitRepo else { return false }
        return GitProjectIdentity.resolveLocal(repoPath: repo.path).isLinkedWorktree
    }

    func excludedVersionPaths(for repo: RepoItem) -> Set<String> {
        excludedVersionPathsByRepoID[projectKey(for: repo)] ?? []
    }

    var excludedVersionPaths: Set<String> {
        guard let repo = activeRepo else { return [] }
        return excludedVersionPaths(for: repo)
    }

    var committableWorkingChanges: [FileChange] {
        let excluded = excludedVersionPaths
        return workingChanges.filter { !($0.status == .untracked && excluded.contains($0.path)) }
    }
    var commits: [CommitEntry] = []
    var unpushedCommitHashes: Set<String> = []
    var hasMoreCommits: Bool = false
    var isLoadingMoreCommits: Bool = false
    var logSearchText: String = ""
    var isFullHistorySearchActive: Bool = false
    var logBranchScope: LogBranchScope = .currentBranch
    var selectedCommitID: String?
    var selectedCommitDetail: CommitDetail?
    var isLoadingCommitDetail: Bool = false
    var commitFiles: [FileChange] = []

    // Branches & Remotes
    var branches: [BranchInfo] = []
    var isBranchLoading: Bool = false
    var isRefreshingWorktrees: Bool = false
    var isRemoteOperating: Bool = false

    // Worktree Management
    var worktreeStatuses: [WorktreeDetailedStatus] = []
    var isWorktreeStatusLoading: Bool = false
    var isWorktreeOperating: Bool = false
    var pendingWorktreeCreateRequest: WorktreeCreateRequest? = nil
    var pendingWorktreeRenameRequest: WorktreeRenameRequest? = nil
    var pendingWorktreeDeleteRequest: WorktreeDeleteRequest? = nil

    // Commit form
    private struct RepoCommitDraft {
        var message: String
        var isAmend: Bool
    }

    var commitMessage: String = ""
    var isAmend: Bool = false
    private var commitDraftsByRepoID: [String: RepoCommitDraft] = [:]
    var agentConfig: AgentConfig = AgentConfig.load()
    var agentAvailability: [AgentPreset: AgentAvailability] = [:]
    var agentModelsByPreset: [AgentPreset: [AgentModelOption]] = [:]
    var loadingAgentModelsPresets: Set<AgentPreset> = []
    var agentModelLoadErrors: [AgentPreset: String] = [:]
    var isDetectingAgents: Bool = false
    var isGeneratingCommitMessage: Bool = false
    var isCommitting: Bool = false
    var showSettingsSheet: Bool = false
    private var generateMessageTask: Task<String, Error>?

    // On-demand & background session-based working-file filter
    private struct SessionScanSignature: Equatable {
        let repoID: String
        let headHash: String
        let dirtyPaths: Set<String>
    }

    struct BatchSessionCommitProgress: Equatable, Sendable {
        enum Phase: Equatable, Sendable {
            case generatingMessage
            case committing
        }

        let currentStep: Int
        let totalSteps: Int
        let sessionTitle: String
        let sessionSource: AgentSessionSource
        let fileCount: Int
        let phase: Phase
        let completedCount: Int

        var fraction: Double {
            let phaseOffset = phase == .committing ? 0.68 : 0.28
            let raw = (Double(currentStep - 1) + phaseOffset) / Double(max(totalSteps, 1))
            return min(max(raw, 0.08), 0.98)
        }
    }

    var sessionFilterMatches: [SessionFileMatch] = []
    var isScanningSessionFilter: Bool = false
    var isBatchCommittingBySession: Bool = false
    var batchCommitProgress: BatchSessionCommitProgress? = nil
    var activeSessionFilterTitle: String? = nil
    private var batchCommitTask: Task<Int, Never>?
    private var isBatchCommitCancelRequested: Bool = false
    private var sessionFilterScanTask: Task<Void, Never>?
    private var sessionFilterBackgroundTask: Task<Void, Never>?
    private var inFlightSessionScanSignature: SessionScanSignature?
    private var sessionFilterScanGeneration: Int = 0
    private var lastSessionScanSignature: SessionScanSignature?
    private var lastSessionScanAt: Date?
    static let backgroundSessionScanCooldownSeconds: TimeInterval = 2.0

    var hasMultipleUncommittedSessions: Bool {
        sessionFilterMatches.count >= 2
    }

    var unattributedWorkingPaths: Set<String> {
        let committablePaths = Set(committableWorkingChanges.map(\.path))
        guard !committablePaths.isEmpty else { return [] }
        let matchedUnion = sessionFilterMatches.reduce(into: Set<String>()) { $0.formUnion($1.matchedPaths) }
        return committablePaths.subtracting(matchedUnion)
    }

    // External Editor Settings
    var installedEditors: [ExternalEditor] = ExternalEditorService.installedEditors()
    var defaultExternalEditorID: String = ExternalEditorService.defaultEditorID
    var doubleClickOpensExternal: Bool = ExternalEditorService.doubleClickOpensExternal

    // Diff & Workspace Tab state
    var workspaceTabs: [WorkspaceTab] = []
    var activeWorkspaceTabID: UUID? = nil
    var diffTarget: DiffTarget?
    var diffResult: DiffSideResult?
    var diffDisplayMode: DiffDisplayMode = .sideBySide
    var preferredDiffDisplayMode: DiffDisplayMode = .sideBySide
    var editedRightContent: String = ""
    var hasUnsavedDiffEdits: Bool = false
    var diffClearToken: Int = 0
    var hunkJumpToken: Int = 0
    var hunkJumpOffset: Int = 0
    var lineJumpToken: Int = 0
    var lineJumpLine: Int = 1
    var lineJumpEndLine: Int? = nil
    var lineJumpColumn: Int? = nil
    var lineJumpLength: Int? = nil
    var diffAutoJumpToken: Int = 0
    var diffAutoJumpLeftLine: Int = 1
    var diffAutoJumpRightLine: Int = 1

    // Markdown Render-First Hybrid Editor (window-scoped lazy WebView host & document session)
    let markdownWebHost = MarkdownWebHost()
    let markdownSession = MarkdownDocumentSession()
    var markdownAllowRemoteImages: Bool = true
    var markdownHeadings: [MarkdownHeadingItem] = []
    var markdownDocumentSyncToken: Int = 0
    var markdownPendingAnchorToken: Int = 0
    private var pendingMarkdownAnchorID: String? = nil
    private var pendingMarkdownExternalChangedBlockIDs: [String]? = nil

    var activeWorkspaceTab: WorkspaceTab? {
        guard let activeWorkspaceTabID else { return nil }
        return workspaceTabs.first(where: { $0.id == activeWorkspaceTabID })
    }

    struct PendingCherryPick: Equatable {
        let commitHash: String
        let shortHash: String
        let subject: String
        let isMergeCommit: Bool
        let noCommit: Bool
    }

    // Confirmation alerts
    var showUnsavedChangesAlert: Bool = false
    var selectionSyncToken: Int = 0
    private var pendingUnsavedAction: (() async -> Void)?
    var pendingDiscardFile: FileChange?
    var pendingUndoLastCommit: CommitEntry?
    var pendingCherryPick: PendingCherryPick?
    var isCherryPickInProgress: Bool = false
    var isCherryPicking: Bool = false
    var showCherryPickSheet: Bool = false

    // Missing file alert (e.g. commit file deleted from working tree)
    var missingFileAlertMessage: String?

    // Status, Errors & Metrics
    var perfMetrics = PerfMetrics()
    var fileTreeRevision: Int = 0
    var isLoading = false
    var errorMessage: String?
    var errorInfo: RepoErrorInfo?
    var showErrorDetailSheet: Bool = false
    var isAnalyzingError: Bool = false
    var errorAnalysisResult: String?
    var errorAnalysisFailure: String?
    private var analyzeErrorTask: Task<Void, Never>?
    var statusBanner: String?

    // CLI / IPC Integration State
    struct PendingRunConfigProposal: Identifiable, Equatable {
        let id: UUID
        let repoPath: String
        let repoName: String
        let summary: String?
        let configurations: [RunConfiguration]
        let warningsByConfigID: [UUID: [RunCommandRiskWarning]]
    }

    var pendingRunConfigProposal: PendingRunConfigProposal? = nil
    var cliInstallStatus: CLIInstaller.InstallStatus? = nil
    var isInstallingCLI: Bool = false
    var cliInstallMessage: String? = nil
    private var ipcServer: IPCServer?
    private final class LockedSocketPathBox: @unchecked Sendable {
        private let lock = NSLock()
        private var path: String?
        func set(_ newValue: String?) { lock.lock(); path = newValue; lock.unlock() }
        func get() -> String? { lock.lock(); defer { lock.unlock() }; return path }
    }
    private let ipcSocketPathBox = LockedSocketPathBox()

    private var memoryTimer: Timer?
    private var lastAutoRefreshTime: Date = .distantPast
    /// Maps repo-relative file path -> SHA-256 hex digest of our most recent write,
    /// replacing the racy global time-window watcher suppression.
    private var lastSelfWriteHashByPath: [String: String] = [:]
    private var activeSaveTask: Task<(saved: Bool, savedRepoID: String?), Never>? = nil
    private var activeSaveToken: UUID? = nil
    private var foregroundDiffLoadCount: Int = 0
    /// Non-nil when a CAS save or FSEvents reload detects external disk edits while editing/unsaved.
    var externalDiskConflictPath: String? = nil
    var externalConflictDiskFileByPath: [String: FaithfulTextFile] = [:]
    var dismissedConflictDiskSHAByPath: [String: String] = [:]
    var isViewingExternalConflictDiff: Bool = false
    var externalConflictDiffResult: DiffSideResult? = nil
    private var preConflictDisplayMode: DiffDisplayMode? = nil
    private var lastKnownHeadHash: String?
    private var isLoadingSavedRepos: Bool = false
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

    init(
        runConfigStore: RunConfigurationStore = RunConfigurationStore(),
        shortcutManager: ShortcutManager = ShortcutManager(),
        cliActivityStore: CLIActivityStore? = nil,
        repoDefaults: UserDefaults = .standard,
        autoLoadSavedRepos: Bool = true,
        enableIPCServer: Bool? = nil,
        agentSessionStore: AgentSessionStore? = nil,
        seedRepos: [RepoItem]? = nil,
        preferredInitialRepoID: String? = nil,
        ipcSocketPathProvider: (@Sendable () -> String?)? = nil,
        commitMessageGenerateHandler: CommitMessageGenerationHandler? = nil,
        errorAnalysisHandler: ErrorAnalysisHandler? = nil,
        isDetachedEditorWindow: Bool = false,
        initialDetachedSeed: DetachedEditorSeed? = nil
    ) {
        self.isDetachedEditorWindow = isDetachedEditorWindow
        self.cliActivityStore = cliActivityStore ?? CLIActivityStore(storageURL: nil)
        self.customCommitMessageGenerateHandler = commitMessageGenerateHandler
        self.customErrorAnalysisHandler = errorAnalysisHandler
        self.repoDefaults = repoDefaults
        self.preferredInitialRepoID = preferredInitialRepoID
        self.ipcSocketPathProvider = ipcSocketPathProvider
        let loadedAgentSessionSettings = AgentSessionSettings.load(from: repoDefaults)
        self.agentSessionSettings = loadedAgentSessionSettings
        self.agentSessionStore = agentSessionStore ?? AgentSessionStore(settings: loadedAgentSessionSettings)
        self.isAgentSessionSidebarCollapsed = repoDefaults.bool(forKey: agentSessionSidebarCollapsedDefaultsKey)
        if let data = repoDefaults.data(forKey: excludedVersionPathsDefaultsKey),
           let decoded = try? JSONDecoder().decode([String: [String]].self, from: data) {
            var migrated: [String: Set<String>] = [:]
            var didMigrateKeys = false
            for (rawKey, paths) in decoded {
                let pKey = GitProjectIdentity.projectKey(
                    forRepoID: rawKey,
                    isRemote: rawKey.hasPrefix("ssh://")
                )
                if pKey != rawKey {
                    didMigrateKeys = true
                }
                migrated[pKey, default: []].formUnion(paths)
            }
            self.excludedVersionPathsByRepoID = migrated
            if didMigrateKeys {
                let encodedDict = migrated.mapValues { $0.sorted() }
                if let migratedData = try? JSONEncoder().encode(encodedDict) {
                    repoDefaults.set(migratedData, forKey: excludedVersionPathsDefaultsKey)
                }
            }
        }
        let bridge = self.agentBridge
        let socketBox = self.ipcSocketPathBox
        let externalSocketProvider = ipcSocketPathProvider
        self.commitMessageGenerateHandler = commitMessageGenerateHandler ?? { diffContext, workingDirectory, config, amendMessage in
            let prompt = AgentPromptBuilder.buildCommitMessagePrompt(
                diffContext: diffContext,
                amendMessage: amendMessage,
                config: config
            )
            var extraEnv: [String: String] = [
                IPCProtocol.envRepoKey: workingDirectory,
                IPCProtocol.envRequestIDKey: UUID().uuidString
            ]
            if let socketPath = externalSocketProvider?() ?? socketBox.get() {
                extraEnv[IPCProtocol.envSocketKey] = socketPath
            }
            let raw = try await bridge.runHeadless(
                prompt: prompt,
                workingDirectory: workingDirectory,
                config: config,
                extraEnv: extraEnv
            )
            return AgentPromptBuilder.sanitizeCommitMessage(raw)
        }
        self.errorAnalysisHandler = errorAnalysisHandler ?? { prompt, workingDirectory, config in
            var extraEnv: [String: String] = [
                IPCProtocol.envRepoKey: workingDirectory,
                IPCProtocol.envRequestIDKey: UUID().uuidString
            ]
            if let socketPath = externalSocketProvider?() ?? socketBox.get() {
                extraEnv[IPCProtocol.envSocketKey] = socketPath
            }
            return try await bridge.runHeadless(
                prompt: prompt,
                workingDirectory: workingDirectory,
                config: config,
                extraEnv: extraEnv
            )
        }
        self.runConfigStore = runConfigStore
        self.shortcutManager = shortcutManager
        if UserDefaults.standard.object(forKey: showLogPanelDefaultsKey) != nil {
            showBottomPanel = UserDefaults.standard.bool(forKey: showLogPanelDefaultsKey)
        }
        activeSidebarTab = .git
        lastSidebarTab = .git
        if let savedSidebarWidth = UserDefaults.standard.object(forKey: leftSidebarWidthDefaultsKey) as? Double {
            leftSidebarWidth = min(max(CGFloat(savedSidebarWidth), 240), 480)
        }
        if let savedBottomHeight = UserDefaults.standard.object(forKey: bottomRowHeightDefaultsKey) as? Double {
            bottomRowHeight = min(max(CGFloat(savedBottomHeight), 150), 460)
        }
        if let savedB2Frac = UserDefaults.standard.object(forKey: b2WidthFractionDefaultsKey) as? Double {
            b2WidthFraction = min(max(CGFloat(savedB2Frac), 0.22), 0.70)
        }
        if UserDefaults.standard.object(forKey: showPerfMetricsDefaultsKey) != nil {
            showPerfMetrics = UserDefaults.standard.bool(forKey: showPerfMetricsDefaultsKey)
        }
        if let savedFontSize = UserDefaults.standard.object(forKey: editorFontSizeDefaultsKey) as? Double {
            editorFontSize = min(max(CGFloat(savedFontSize), XcodeTheme.minCodeFontSize), XcodeTheme.maxCodeFontSize)
        }
        terminalManager.onTabProcessExited = { [weak self] repoKey, tabID in
            guard let self else { return }
            let closedPane = self.terminalManager.tabs(for: repoKey).first(where: { $0.id == tabID })?.pane ?? .overlay
            let wasLastInPane = self.terminalManager.closeTab(id: tabID, for: repoKey)
            if wasLastInPane, repoKey == self.activeTerminalRepoKey {
                if closedPane == .overlay {
                    self.showTerminalOverlay = false
                    self.releaseAgentSessionCacheIfSidebarHidden()
                    if self.isTerminalVisible {
                        self.showBottomPanel = false
                        UserDefaults.standard.set(false, forKey: self.showLogPanelDefaultsKey)
                    }
                } else {
                    self.showRunTerminalPane = false
                }
            }
        }
        terminalManager.onAgentSessionTabExited = { [weak self] repoKey, _, _ in
            guard let self else { return }
            if repoKey == self.activeTerminalRepoKey {
                if !self.terminalManager.hasRunningUnboundAgentSessionTabs(for: repoKey) {
                    self.stopPendingAgentSessionPolling()
                }
                if self.activeSidebarTab == .agentSessions || self.showTerminalOverlay {
                    self.refreshAgentSessions(force: true)
                }
            }
        }
        self.agentSessionStore.onRefreshCompleted = { [weak self] normalizedDirectory, groups in
            self?.reconcilePendingAgentSessionTabs(forDirectory: normalizedDirectory, groups: groups)
        }
        if isDetachedEditorWindow {
            if let saved = UserDefaults.standard.object(forKey: markdownAllowRemoteImagesDefaultsKey) as? Bool {
                markdownAllowRemoteImages = saved
            }
            if let seed = initialDetachedSeed {
                self.repos = [seed.repo]
                self.activeRepoID = seed.repo.id
                self.excludedVersionPathsByRepoID = seed.excludedVersionPathsByRepoID
                self.workspaceTabs = [seed.tab]
                self.applyActiveTabState(seed.tab, activateFileView: true)
                let initialTab = seed.tab
                Task { [weak self] in
                    guard let self else { return }
                    self.startWatchingActiveRepo()
                    if initialTab.diffResult == nil {
                        switch initialTab.target {
                        case let .workingFile(file):
                            await self.openWorkingDiff(
                                for: file,
                                preferredMode: initialTab.displayMode,
                                openAsSourceTab: initialTab.kind == .sourceFile,
                                autoScrollToDiff: initialTab.kind == .diffPreview
                            )
                        case let .commitFile(commitHash, file):
                            await self.openCommitDiff(commitHash: commitHash, file: file, autoScrollToDiff: true)
                        }
                    }
                }
            }
            return
        }
        if showPerfMetrics {
            startMemoryMonitor()
        }
        let isRunningTests = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
            || NSClassFromString("XCTestCase") != nil
        if enableIPCServer ?? !isRunningTests {
            startIPCServer()
        }
        if let saved = UserDefaults.standard.object(forKey: markdownAllowRemoteImagesDefaultsKey) as? Bool {
            markdownAllowRemoteImages = saved
        }
        if let seedRepos, !seedRepos.isEmpty {
            self.repos = seedRepos
        }
        Task {
            await refreshAgentAvailability(autoSelectIfUnset: true)
            if let saved = UserDefaults.standard.object(forKey: markdownAllowRemoteImagesDefaultsKey) as? Bool {
            markdownAllowRemoteImages = saved
        }
        if let seedRepos, !seedRepos.isEmpty {
                if activeRepoID == nil {
                    let targetID = preferredInitialRepoID.flatMap { id in
                        repos.contains(where: { $0.id == id }) ? id : nil
                    } ?? repos.first?.id
                    if let targetID {
                        await selectRepo(id: targetID)
                    }
                }
            } else if autoLoadSavedRepos {
                await loadSavedRepos()
            }
        }
    }

    func cleanupForWindowClose() {
        fileWatcher.stop()
        stopMemoryMonitor()
        cancelAnalyzeError()
        markdownWebHost.teardownImmediately()
        clearActiveCaches()
        agentSessionStore.cancelAndReleaseCache()
        terminateAllTerminals()
        hostWindow = nil
    }

    func syncRepoList(from sourceRepos: [RepoItem]) async {
        let oldActiveID = activeRepoID
        let sourceIDs = Set(sourceRepos.map(\.id))
        let existingByID = Dictionary(uniqueKeysWithValues: repos.map { ($0.id, $0) })

        var merged: [RepoItem] = []
        merged.reserveCapacity(sourceRepos.count)
        for item in sourceRepos {
            if item.id == oldActiveID, var localActive = existingByID[item.id] {
                // Keep live status metrics for this window's active repo while updating hierarchy metadata.
                localActive.workspaceRootPath = item.workspaceRootPath
                merged.append(localActive)
            } else {
                merged.append(item)
            }
        }

        let removedIDs = existingByID.keys.filter { !sourceIDs.contains($0) }
        for removedID in removedIDs {
            terminalManager.closeAllTabs(for: removedID)
            commitDraftsByRepoID.removeValue(forKey: removedID)
            runConfigurationsByRepo.removeValue(forKey: removedID)
            selectedRunConfigIDByRepo.removeValue(forKey: removedID)
            projectKeyCacheByRepoID.removeValue(forKey: removedID)
            lastLoadedRunConfigSignatureByRepoID.removeValue(forKey: removedID)
        }

        repos = merged

        if let oldActiveID, !sourceIDs.contains(oldActiveID) {
            fileWatcher.stop()
            clearActiveCaches()
            commitMessage = ""
            isAmend = false
            activeRepoID = nil
            if let nextID = repos.first?.id {
                await selectRepo(id: nextID)
            }
        }
    }

    func syncSharedPreferences(from source: AppState) {
        if agentConfig != source.agentConfig {
            agentConfig = source.agentConfig
        }
        if agentSessionSettings != source.agentSessionSettings {
            agentSessionSettings = source.agentSessionSettings
            agentSessionStore.updateSettings(source.agentSessionSettings)
            if activeSidebarTab == .agentSessions {
                refreshAgentSessions(force: true)
            }
        }
        installedEditors = source.installedEditors
        defaultExternalEditorID = source.defaultExternalEditorID
        doubleClickOpensExternal = source.doubleClickOpensExternal

        if showPerfMetrics != source.showPerfMetrics {
            showPerfMetrics = source.showPerfMetrics
            if showPerfMetrics {
                startMemoryMonitor()
            } else {
                stopMemoryMonitor()
            }
        }
        if markdownAllowRemoteImages != source.markdownAllowRemoteImages {
            markdownAllowRemoteImages = source.markdownAllowRemoteImages
            markdownDocumentSyncToken += 1
        }
        if editorFontSize != source.editorFontSize {
            editorFontSize = source.editorFontSize
            terminalManager.updateFontSize(source.editorFontSize)
        }
        if excludedVersionPathsByRepoID != source.excludedVersionPathsByRepoID {
            let oldMap = excludedVersionPathsByRepoID
            let newMap = source.excludedVersionPathsByRepoID
            excludedVersionPathsByRepoID = newMap
            if let repo = activeRepo {
                let pKey = projectKey(for: repo)
                if oldMap[pKey] != newMap[pKey] {
                    let excluded = newMap[pKey] ?? []
                    for idx in workingChanges.indices {
                        if workingChanges[idx].status == .untracked && excluded.contains(workingChanges[idx].path) {
                            workingChanges[idx].isChecked = false
                        }
                    }
                    if let repoIdx = repos.firstIndex(where: { $0.id == repo.id }) {
                        repos[repoIdx].dirtyCount = workingChanges.filter { !isPureUnversioned($0, excluded: excluded) }.count
                    }
                }
            }
        }
    }

    func syncRunConfigurations(configs: [RunConfiguration], selectedID: UUID?, for repoPath: String) {
        runConfigurationsByRepo[repoPath] = configs
        selectedRunConfigIDByRepo[repoPath] = selectedID
    }

    func matchesActiveLocalRepoPath(_ normalizedPath: String) -> Bool {
        guard let active = activeRepo, !active.isRemote else { return false }
        return normalizedRepoPath(active.path) == normalizedPath
    }

    func setShowPerfMetrics(_ enabled: Bool) {
        showPerfMetrics = enabled
        UserDefaults.standard.set(enabled, forKey: showPerfMetricsDefaultsKey)
        if enabled {
            startMemoryMonitor()
        } else {
            stopMemoryMonitor()
        }
        onSharedPreferencesDidChange?(self)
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

    func setMarkdownAllowRemoteImages(_ allow: Bool) {
        guard markdownAllowRemoteImages != allow else { return }
        markdownAllowRemoteImages = allow
        UserDefaults.standard.set(allow, forKey: markdownAllowRemoteImagesDefaultsKey)
        // Rebuild WebView CSP header cleanly on next render
        markdownWebHost.teardownImmediately()
        markdownDocumentSyncToken += 1
        onSharedPreferencesDidChange?(self)
    }

    func isMarkdownFile(_ path: String) -> Bool {
        FileTypeIcon.descriptor(for: path).language == .markdown
    }

    func isUnversionedWorkingFile(_ file: FileChange) -> Bool {
        file.status == .untracked && excludedVersionPaths.contains(file.path)
    }

    func isDiffContext(target: DiffTarget, tabKind: WorkspaceTabKind) -> Bool {
        if tabKind == .sourceFile { return false }
        switch target {
        case .commitFile:
            return true
        case let .workingFile(file):
            return !isUnversionedWorkingFile(file)
        }
    }

    var isActiveDiffContext: Bool {
        guard let target = diffTarget else { return false }
        let tabKind = activeWorkspaceTab?.kind ?? .diffPreview
        return isDiffContext(target: target, tabKind: tabKind)
    }

    var availableDiffDisplayModes: [DiffDisplayMode] {
        guard let target = diffTarget else { return DiffDisplayMode.standardModes }
        return DiffDisplayMode.availableModes(for: target.filePath, supportsDiff: isActiveDiffContext)
    }

    func setUserDiffDisplayMode(_ mode: DiffDisplayMode) {
        if mode == .rendered,
           let target = diffTarget,
           let result = diffResult,
           shouldDegradeMarkdownToSource(filePath: target.filePath, fileSizeBytes: result.fileSizeBytes) {
            statusBanner = "文档超过 512 KB，已自动切换至源码模式"
            if diffDisplayMode != .sourceOnly {
                diffDisplayMode = .sourceOnly
                if let activeID = activeWorkspaceTabID,
                   let idx = workspaceTabs.firstIndex(where: { $0.id == activeID }) {
                    workspaceTabs[idx].displayMode = .sourceOnly
                }
            }
            evaluateMarkdownWebHostIdleState()
            return
        }
        if isViewingExternalConflictDiff && mode != .sideBySide {
            isViewingExternalConflictDiff = false
            externalConflictDiffResult = nil
            preConflictDisplayMode = nil
        }
        if diffTarget != nil && !availableDiffDisplayModes.contains(mode) {
            return
        }
        if diffDisplayMode == .rendered && mode != .rendered {
            markdownWebHost.commitActiveBlockIfEditing()
        }
        if isActiveDiffContext && (mode == .sideBySide || mode == .unified) {
            preferredDiffDisplayMode = mode
        }
        diffDisplayMode = mode
        if let activeID = activeWorkspaceTabID,
           let idx = workspaceTabs.firstIndex(where: { $0.id == activeID }) {
            workspaceTabs[idx].displayMode = mode
        }
        evaluateMarkdownWebHostIdleState()
    }

    func shouldDegradeMarkdownToSource(filePath: String, fileSizeBytes: Int) -> Bool {
        isMarkdownFile(filePath) && fileSizeBytes > MarkdownRenderService.previewMaxBytes
    }

    func triggerHunkJump(offset: Int) {
        hunkJumpOffset = offset
        hunkJumpToken += 1
    }

    func toggleRepoSwitcherPopover() {
        showRepoSwitcherPopover.toggle()
    }

    func toggleCommandPalette() {
        showCommandPalette.toggle()
    }

    func openSettings(tab: AppSettingsTab = .general) {
        refreshInstalledEditors()
        Task {
            await refreshAgentAvailability(autoSelectIfUnset: false)
            await refreshCLIInstallStatus()
        }
        settingsInitialTab = tab
        showSettingsSheet = true
    }

    func openBranchPopover() {
        guard activeRepo?.isGitRepo == true else { return }
        showBranchPopover = true
        Task {
            async let branchesTask: Void = loadBranches()
            async let worktreesTask: Void = loadWorktreeStatuses()
            _ = await (branchesTask, worktreesTask)
        }
    }

    func focusCommitMessage() {
        activeSidebarTab = .git
        lastSidebarTab = .git
        commitMessageFocusToken += 1
    }

    func focusLogSearch() {
        activeSidebarTab = .git
        lastSidebarTab = .git
        showRunPanel = false
        if !isGitLogVisible {
            activeBottomPanel = .gitLog
            showBottomPanel = true
            UserDefaults.standard.set(true, forKey: showLogPanelDefaultsKey)
        }
        logSearchFocusToken += 1
    }

    func selectedSingleLineTextFromActiveEditor() -> String? {
        guard let app = NSApp as NSApplication?,
              let targetWindow = hostWindow ?? app.keyWindow,
              let textView = targetWindow.firstResponder as? NSTextView,
              !textView.isFieldEditor else {
            return nil
        }
        let range = textView.selectedRange()
        guard range.length > 0, range.length <= 200 else { return nil }
        let nsText = textView.string as NSString
        guard NSMaxRange(range) <= nsText.length else { return nil }
        let selected = nsText.substring(with: range)
        if selected.contains("\n") || selected.contains("\r") {
            return nil
        }
        return selected
    }

    func openGlobalSearch() {
        activeSidebarTab = .search
        lastSidebarTab = .search
        if let selected = selectedSingleLineTextFromActiveEditor(), !selected.isEmpty {
            searchState.options.query = selected
        }
        searchFocusToken += 1
    }

    var canOpenInFileFind: Bool {
        !showTerminalOverlay
            && diffTarget != nil
            && diffResult != nil
            && diffResult?.guardReason == nil
    }

    var isCurrentFileEditableInWorkspace: Bool {
        guard let target = diffTarget, let result = diffResult else { return false }
        return target.isEditable
            && result.guardReason == nil
            && !result.isTruncatedPreview
            && !result.isNonUTF8
    }

    func openInFileFind(showReplace: Bool = false) {
        guard canOpenInFileFind else { return }
        let selected = selectedSingleLineTextFromActiveEditor()
        inFileFindState.open(
            initialQuery: selected,
            showReplace: showReplace && isCurrentFileEditableInWorkspace
        )
        refreshInFileFind(preserveCurrentLocation: false, scrollToActive: true)
    }

    func closeInFileFind(restoreEditorFocus: Bool = true) {
        inFileFindState.close(restoreEditorFocus: restoreEditorFocus)
    }

    func refreshInFileFind(preserveCurrentLocation: Bool = false, scrollToActive: Bool = true) {
        guard let result = diffResult, result.guardReason == nil else {
            inFileFindState.matches = []
            inFileFindState.leftMatches = []
            inFileFindState.currentMatchIndex = nil
            inFileFindState.errorMessage = nil
            return
        }
        let rightText = hasUnsavedDiffEdits ? editedRightContent : result.rightContent
        inFileFindState.recompute(
            rightText: rightText,
            leftText: result.leftContent,
            unifiedText: result.unifiedDiff,
            displayMode: diffDisplayMode,
            isRightEditable: isCurrentFileEditableInWorkspace,
            preserveCurrentLocation: preserveCurrentLocation,
            scrollToActive: scrollToActive
        )
    }

    func replaceCurrentInFileMatch() {
        guard isCurrentFileEditableInWorkspace,
              inFileFindState.activePane == .right,
              let result = diffResult,
              result.guardReason == nil,
              let activeRange = inFileFindState.activeMatchRange else {
            return
        }
        let currentText = hasUnsavedDiffEdits ? editedRightContent : result.rightContent
        guard let outcome = InFileFindEngine.replaceMatch(
            in: currentText,
            range: activeRange,
            replacementTemplate: inFileFindState.replaceText,
            query: inFileFindState.query,
            isCaseSensitive: inFileFindState.isCaseSensitive,
            isWholeWord: inFileFindState.isWholeWord,
            isRegex: inFileFindState.isRegex,
            preserveCase: inFileFindState.preserveCase
        ) else {
            return
        }
        inFileFindState.lastEditorCaretOffset = NSMaxRange(outcome.replacedRange)
        updateEditedRightContent(outcome.updatedText)
        refreshInFileFind(preserveCurrentLocation: false, scrollToActive: true)
    }

    func replaceAllInFileMatches() {
        guard isCurrentFileEditableInWorkspace,
              inFileFindState.activePane == .right,
              let result = diffResult,
              result.guardReason == nil else {
            return
        }
        let currentText = hasUnsavedDiffEdits ? editedRightContent : result.rightContent
        guard let outcome = InFileFindEngine.replaceAllMatches(
            in: currentText,
            query: inFileFindState.query,
            replacementTemplate: inFileFindState.replaceText,
            isCaseSensitive: inFileFindState.isCaseSensitive,
            isWholeWord: inFileFindState.isWholeWord,
            isRegex: inFileFindState.isRegex,
            preserveCase: inFileFindState.preserveCase
        ), outcome.count > 0 else {
            return
        }
        updateEditedRightContent(outcome.updatedText)
        refreshInFileFind(preserveCurrentLocation: false, scrollToActive: false)
    }

    func persistLayoutMetrics() {
        UserDefaults.standard.set(Double(leftSidebarWidth), forKey: leftSidebarWidthDefaultsKey)
        UserDefaults.standard.set(Double(bottomRowHeight), forKey: bottomRowHeightDefaultsKey)
        UserDefaults.standard.set(Double(b2WidthFraction), forKey: b2WidthFractionDefaultsKey)
    }

    func selectSidebarTab(_ tab: PrimarySidebarTab) {
        if activeSidebarTab == tab {
            activeSidebarTab = nil
            return
        }

        activeSidebarTab = tab
        lastSidebarTab = tab
        if tab == .search {
            searchFocusToken += 1
        }
        if tab == .git {
            showRunPanel = false
        }
        if tab == .agentSessions {
            refreshAgentSessions(force: false)
            startPendingAgentSessionPollingIfNeeded()
        }
    }

    func toggleRunPanel() {
        showRunPanel.toggle()
        if showRunPanel {
            if activeSidebarTab == nil {
                activeSidebarTab = lastSidebarTab
            }
            showRunTerminalPane = true
            terminalManager.createTab(
                for: activeTerminalRepoKey,
                workingDirectory: activeTerminalWorkingDirectory,
                sshHost: activeRepo?.sshHost,
                fontSize: editorFontSize,
                pane: .runBottom
            )
        } else {
            showRunTerminalPane = false
        }
    }

    func closeRunPanel() {
        showRunPanel = false
        showRunTerminalPane = false
    }

    func closeRunTerminalPane() {
        showRunTerminalPane = false
    }

    func closeCommitDetailPane() {
        showCommitDetailPane = false
    }

    func toggleTerminalOverlay() {
        toggleBottomPanel(.terminal)
    }

    private func releaseAgentSessionCacheIfSidebarHidden() {
        if activeSidebarTab != .agentSessions {
            agentSessionStore.cancelAndReleaseCache()
        }
    }

    func closeTerminalOverlay() {
        showTerminalOverlay = false
        releaseAgentSessionCacheIfSidebarHidden()
        if activeBottomPanel == .terminal {
            showBottomPanel = false
            UserDefaults.standard.set(false, forKey: showLogPanelDefaultsKey)
        }
    }

    // MARK: - Agent Session Sidebar

    func toggleAgentSessionSidebar() {
        selectSidebarTab(.agentSessions)
    }

    func setAgentSessionIncludeSubdirectories(_ enabled: Bool) {
        guard agentSessionSettings.includeSubdirectories != enabled else { return }
        agentSessionSettings.includeSubdirectories = enabled
        agentSessionSettings.save(to: repoDefaults)
        agentSessionStore.includeSubdirectories = enabled
        if activeSidebarTab == .agentSessions {
            refreshAgentSessions(force: true)
        }
    }

    func refreshAgentSessions(force: Bool = false, silent: Bool = false) {
        if let repo = activeRepo {
            agentSessionStore.refresh(directory: repo.path, isRemote: repo.isRemote, force: force, silent: silent)
        } else {
            agentSessionStore.refresh(directory: activeTerminalWorkingDirectory, isRemote: false, force: force, silent: silent)
        }
    }

    func saveAgentSessionSettings(_ settings: AgentSessionSettings) {
        agentSessionSettings = settings
        settings.save(to: repoDefaults)
        agentSessionStore.updateSettings(settings)
        if activeSidebarTab == .agentSessions {
            refreshAgentSessions(force: true)
        }
        onSharedPreferencesDidChange?(self)
    }

    @discardableResult
    func openAgentSession(
        _ item: AgentSessionItem,
        forceNewTab: Bool = false,
        startProcess: Bool = true
    ) -> TerminalTab? {
        if activeRepo?.isRemote == true {
            statusBanner = "SSH 远程仓库暂不支持恢复本地 Agent 会话"
            return nil
        }

        let repoKey = activeTerminalRepoKey
        if !forceNewTab,
           let existing = terminalManager.agentSessionTab(
               sessionID: item.sessionID,
               repoKey: repoKey,
               source: item.source
           ) {
            if existing.isRunning {
                selectTerminalTab(id: existing.id, pane: .overlay)
                agentSessionStore.selectedSessionID = item.id
                return existing
            }
            // Exited tab: close old tab before reopening.
            terminalManager.closeTab(id: existing.id, for: repoKey)
        }

        let command = agentSessionStore.resumeCommand(for: item) ?? fallbackResumeCommand(for: item)
        let workingDir = activeRepo?.path ?? item.directory
        let title = "\(item.source.displayName) · \(AgentSessionPathMatcher.sanitizeTitle(item.title, fallback: item.sessionID, maxLength: 24))"

        if !isTerminalVisible {
            activeBottomPanel = .terminal
            showBottomPanel = true
            UserDefaults.standard.set(true, forKey: showLogPanelDefaultsKey)
        }
        showTerminalOverlay = true
        agentSessionStore.selectedSessionID = item.id

        let tab = terminalManager.launchAgentSessionTab(
            for: repoKey,
            workingDirectory: workingDir,
            source: item.source,
            sessionID: item.sessionID,
            title: title,
            shellCommand: command,
            fontSize: editorFontSize,
            startProcess: startProcess
        )
        if activeSidebarTab == .agentSessions {
            refreshAgentSessions(force: false)
        }
        return tab
    }

    @discardableResult
    func startNewAgentSession(
        groupID: String,
        source: AgentSessionSource,
        displayName: String,
        startProcess: Bool = true
    ) -> TerminalTab? {
        if activeRepo?.isRemote == true {
            statusBanner = "SSH 远程仓库暂不支持启动本地 Agent 会话"
            return nil
        }
        let workingDir = activeTerminalWorkingDirectory
        guard let command = agentSessionStore.newSessionCommand(forGroupID: groupID, in: workingDir)
            ?? source.defaultExecutableName else {
            statusBanner = "未配置「\(displayName)」的新建会话命令"
            return nil
        }

        if !isTerminalVisible {
            activeBottomPanel = .terminal
            showBottomPanel = true
            UserDefaults.standard.set(true, forKey: showLogPanelDefaultsKey)
        }
        showTerminalOverlay = true

        let knownSessionIDs = Set(
            agentSessionStore.groups
                .first(where: { $0.id == groupID })?
                .sessions
                .map(\.sessionID) ?? []
        )
        let startedAt = Date()
        agentSessionStore.selectedSessionID = nil

        let tab = terminalManager.launchAgentSessionTab(
            for: activeTerminalRepoKey,
            workingDirectory: workingDir,
            source: source,
            sessionID: nil,
            title: "\(displayName) · 新会话",
            shellCommand: command,
            fontSize: editorFontSize,
            startProcess: startProcess,
            groupID: groupID,
            knownSessionIDs: knownSessionIDs,
            startedAt: startedAt
        )
        startPendingAgentSessionPollingIfNeeded()
        if activeSidebarTab == .agentSessions {
            refreshAgentSessions(force: false)
        }
        return tab
    }

    private func reconcilePendingAgentSessionTabs(
        forDirectory normalizedDirectory: String,
        groups: [AgentSessionStore.SourceGroup]
    ) {
        guard activeRepo?.isRemote != true else { return }
        let activeDir = activeRepo?.path ?? activeTerminalWorkingDirectory
        let normalizedActiveDir = AgentSessionPathMatcher.normalizePath(activeDir)
        guard normalizedDirectory == normalizedActiveDir else { return }

        let repoKey = activeTerminalRepoKey
        let overlayTabs = terminalManager.tabs(for: repoKey, pane: .overlay)
        let selectedOverlayTabID = terminalManager.selectedTab(for: repoKey, pane: .overlay)?.id
        let groupsByID = Dictionary(uniqueKeysWithValues: groups.map { ($0.id, $0) })

        var boundKeys: Set<String> = []
        for tab in overlayTabs {
            guard case let .agentSession(tabSource, sessionID) = tab.kind,
                  let sessionID else {
                continue
            }
            let runtimeKey = "\(tabSource.rawValue):\(sessionID)"
            boundKeys.insert(runtimeKey)
            let matchedGroup = tab.agentSessionGroupID.flatMap { groupsByID[$0] }
                ?? groups.first(where: { $0.source == tabSource })
            if let matchedItem = matchedGroup?.sessions.first(where: { $0.runtimeKey == runtimeKey }) {
                terminalManager.updateFallbackAgentSessionTitle(tabID: tab.id, repoKey: repoKey, item: matchedItem)
            }
        }

        let unboundTabs = overlayTabs
            .filter(\.isUnboundAgentSessionTab)
            .sorted { lhs, rhs in
                let lhsSelectedRunning = (lhs.id == selectedOverlayTabID && lhs.isRunning)
                let rhsSelectedRunning = (rhs.id == selectedOverlayTabID && rhs.isRunning)
                if lhsSelectedRunning != rhsSelectedRunning {
                    return lhsSelectedRunning
                }
                if lhs.isRunning != rhs.isRunning {
                    return lhs.isRunning
                }
                let lhsStart = lhs.pendingSessionStartedAt ?? .distantPast
                let rhsStart = rhs.pendingSessionStartedAt ?? .distantPast
                if lhsStart != rhsStart {
                    return lhsStart < rhsStart
                }
                return lhs.id.uuidString < rhs.id.uuidString
            }

        let timestampTolerance: TimeInterval = 5.0
        for tab in unboundTabs {
            guard let tabSource = tab.agentSessionSource else { continue }
            let matchedGroup = tab.agentSessionGroupID.flatMap { groupsByID[$0] }
                ?? groups.first(where: { $0.source == tabSource })
            guard let group = matchedGroup else { continue }

            let startedAt = tab.pendingSessionStartedAt ?? .distantPast
            let candidates = group.sessions.filter { item in
                !item.isGitWishUtilitySession
                    && item.source == tabSource
                    && !tab.pendingKnownSessionIDs.contains(item.sessionID)
                    && !boundKeys.contains(item.runtimeKey)
                    && item.updatedAt.timeIntervalSince(startedAt) >= -timestampTolerance
            }
            let picked: AgentSessionItem?
            if tab.id == selectedOverlayTabID {
                picked = candidates.max(by: { $0.updatedAt < $1.updatedAt })
            } else {
                picked = candidates.min(by: { $0.updatedAt < $1.updatedAt })
            }
            guard let matchedItem = picked else { continue }

            if terminalManager.bindAgentSession(tabID: tab.id, repoKey: repoKey, item: matchedItem) {
                boundKeys.insert(matchedItem.runtimeKey)
                if tab.id == selectedOverlayTabID {
                    agentSessionStore.selectedSessionID = matchedItem.id
                }
            }
        }

        if !terminalManager.hasRunningUnboundAgentSessionTabs(for: repoKey) {
            stopPendingAgentSessionPolling()
        }
    }

    private func startPendingAgentSessionPollingIfNeeded() {
        guard activeRepo?.isRemote != true,
              terminalManager.hasRunningUnboundAgentSessionTabs(for: activeTerminalRepoKey) else {
            stopPendingAgentSessionPolling()
            return
        }
        guard pendingAgentSessionPollTask == nil else { return }

        pendingAgentSessionPollTask = Task { @MainActor [weak self] in
            defer { self?.pendingAgentSessionPollTask = nil }
            while !Task.isCancelled {
                guard let self else { break }
                let interval = self.pendingAgentSessionPollInterval
                try? await Task.sleep(for: interval)
                guard !Task.isCancelled else { break }
                guard self.activeRepo?.isRemote != true,
                      self.terminalManager.hasRunningUnboundAgentSessionTabs(for: self.activeTerminalRepoKey) else {
                    break
                }
                if self.activeSidebarTab == .agentSessions || self.showTerminalOverlay {
                    self.refreshAgentSessions(force: true, silent: true)
                }
            }
        }
    }

    private func stopPendingAgentSessionPolling() {
        pendingAgentSessionPollTask?.cancel()
        pendingAgentSessionPollTask = nil
    }

    func copyAgentSessionID(_ item: AgentSessionItem) {
        copyTextToPasteboard(item.sessionID)
        statusBanner = "已复制会话 ID"
    }

    func copyAgentSessionResumeCommand(_ item: AgentSessionItem) {
        let command = agentSessionStore.resumeCommand(for: item) ?? fallbackResumeCommand(for: item)
        copyTextToPasteboard(command)
        statusBanner = "已复制恢复命令"
    }

    func revealAgentSessionInFinder(_ item: AgentSessionItem) {
        let path = item.revealPath
        guard FileManager.default.fileExists(atPath: path) else {
            statusBanner = "文件不存在：\(path)"
            return
        }
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
    }

    private func fallbackResumeCommand(for item: AgentSessionItem) -> String {
        let quotedID = AgentBridge.shellSingleQuoted(item.sessionID)
        switch item.source {
        case .claude:
            return "claude --resume \(quotedID)"
        case .antigravityCLI:
            return "agy --conversation \(quotedID)"
        case .opencode:
            return "opencode -s \(quotedID)"
        case .codex:
            return "codex resume \(quotedID)"
        case .custom:
            return quotedID
        }
    }

    var canCloseActivePanel: Bool {
        if shortcutManager.isRecordingShortcut {
            return false
        }
        return showCommandPalette
            || showSettingsSheet
            || pendingRunConfigProposal != nil
            || showRunConfigEditorSheet
            || showCherryPickSheet
            || showErrorDetailSheet
            || showTerminalOverlay
            || !workspaceTabs.isEmpty
            || diffTarget != nil
            || isRunTerminalVisible
            || isCommitDetailVisible
            || showRunPanel
    }

    func focusedTerminalPane() -> TerminalPane? {
        guard let app = NSApp as NSApplication?,
              let targetWindow = hostWindow ?? app.keyWindow,
              let responder = targetWindow.firstResponder as? NSView else {
            return nil
        }
        if isRunTerminalVisible,
           let runTab = terminalManager.selectedTab(for: activeTerminalRepoKey, pane: .runBottom),
           responder === runTab.terminalView || responder.isDescendant(of: runTab.terminalView) {
            return .runBottom
        }
        if showTerminalOverlay,
           let overlayTab = terminalManager.selectedTab(for: activeTerminalRepoKey, pane: .overlay),
           responder === overlayTab.terminalView || responder.isDescendant(of: overlayTab.terminalView) {
            return .overlay
        }
        return nil
    }

    func closeActivePanel(focusedTerminalPane focusedPaneOverride: TerminalPane? = nil) {
        guard !shortcutManager.isRecordingShortcut else { return }

        // 1. Transient overlays & modal sheets
        if showCommandPalette {
            showCommandPalette = false
            return
        }
        if showSettingsSheet {
            showSettingsSheet = false
            return
        }
        if pendingRunConfigProposal != nil {
            pendingRunConfigProposal = nil
            return
        }
        if showRunConfigEditorSheet {
            showRunConfigEditorSheet = false
            return
        }
        if showCherryPickSheet {
            showCherryPickSheet = false
            return
        }
        if showErrorDetailSheet {
            showErrorDetailSheet = false
            return
        }

        // 2. Focus-aware terminal panes
        let focusedPane = focusedPaneOverride ?? focusedTerminalPane()
        if focusedPane == .runBottom && isRunTerminalVisible {
            if let tab = terminalManager.selectedTab(for: activeTerminalRepoKey, pane: .runBottom) {
                closeTerminalTab(id: tab.id, pane: .runBottom)
            } else {
                closeRunTerminalPane()
            }
            return
        }

        if showTerminalOverlay {
            if let tab = terminalManager.selectedTab(for: activeTerminalRepoKey, pane: .overlay) {
                closeTerminalTab(id: tab.id, pane: .overlay)
            } else {
                closeTerminalOverlay()
            }
            return
        }

        // 3. Diff & source editor workspace tabs
        if let activeID = activeWorkspaceTabID ?? workspaceTabs.last?.id {
            closeWorkspaceTab(id: activeID)
            return
        }

        if diffTarget != nil {
            if hasUnsavedDiffEdits {
                requestNavigationWithUnsavedGuard { [weak self] in
                    self?.closeDiff()
                }
            } else {
                closeDiff()
            }
            return
        }

        // 4. Secondary bottom panes when no top-right editor/diff/terminal is open
        if isRunTerminalVisible {
            if let tab = terminalManager.selectedTab(for: activeTerminalRepoKey, pane: .runBottom) {
                closeTerminalTab(id: tab.id, pane: .runBottom)
            } else {
                closeRunTerminalPane()
            }
            return
        }

        if isCommitDetailVisible {
            closeCommitDetailPane()
            return
        }

        if showRunPanel {
            closeRunPanel()
            return
        }
    }

    func handleCommitClick(hash: String) {
        if selectedCommitID == hash && showCommitDetailPane {
            showCommitDetailPane = false
        } else if selectedCommitID == hash {
            showCommitDetailPane = true
            if selectedCommitDetail == nil {
                requestNavigationWithUnsavedGuard { [weak self] in
                    await self?.selectCommit(hash: hash)
                }
            }
        } else {
            showCommitDetailPane = true
            requestNavigationWithUnsavedGuard { [weak self] in
                await self?.selectCommit(hash: hash)
            }
        }
    }

    func openProjectFile(
        relativePath: String,
        line: Int? = nil,
        column: Int? = nil,
        matchLength: Int? = nil,
        anchor: String? = nil
    ) {
        let isMarkdown = FileTypeIcon.descriptor(for: relativePath).language == .markdown
        let targetMode: DiffDisplayMode = (isMarkdown && line == nil) ? .rendered : .sourceOnly

        if let anchor, !anchor.isEmpty {
            pendingMarkdownAnchorID = anchor
            markdownPendingAnchorToken += 1
        }

        if let existingTab = workspaceTabs.first(where: { $0.kind == .sourceFile && $0.target.filePath == relativePath }),
           existingTab.diffResult != nil {
            if activeWorkspaceTabID != existingTab.id {
                selectWorkspaceTab(id: existingTab.id)
            }
            showTerminalOverlay = false
            if let line {
                if diffDisplayMode != .sourceOnly {
                    setUserDiffDisplayMode(.sourceOnly)
                }
                requestLineJump(line: line, column: column, matchLength: matchLength)
            } else if isMarkdown && anchor != nil {
                if diffDisplayMode != .rendered {
                    setUserDiffDisplayMode(.rendered)
                }
            }
            return
        }

        let file = workingChanges.first(where: { $0.path == relativePath })
            ?? FileChange(path: relativePath, status: .modified, isChecked: false)
        Task { [weak self] in
            guard let self else { return }
            await self.openWorkingDiff(
                for: file,
                preferredMode: targetMode,
                openAsSourceTab: true,
                autoScrollToDiff: false
            )
            if let line {
                self.requestLineJump(line: line, column: column, matchLength: matchLength)
            }
        }
    }

    func requestLineJump(line: Int, endLine: Int? = nil, column: Int? = nil, matchLength: Int? = nil) {
        lineJumpLine = max(1, line)
        lineJumpEndLine = endLine.map { max(lineJumpLine, $0) }
        lineJumpColumn = column
        lineJumpLength = matchLength
        lineJumpToken += 1
    }

    func requestDiffAutoJump(leftLine: Int, rightLine: Int) {
        diffAutoJumpLeftLine = max(1, leftLine)
        diffAutoJumpRightLine = max(1, rightLine)
        diffAutoJumpToken += 1
    }

    func selectAdjacentChangedFile(offset: Int) {
        if case let .commitFile(hash, currentFile) = diffTarget {
            guard !commitFiles.isEmpty else { return }
            let currentIndex = commitFiles.firstIndex(where: { $0.path == currentFile.path }) ?? (offset >= 0 ? -1 : 0)
            let nextIndex = (currentIndex + offset + commitFiles.count) % commitFiles.count
            let nextFile = commitFiles[nextIndex]
            requestNavigationWithUnsavedGuard {
                await self.openCommitDiff(commitHash: hash, file: nextFile)
            }
            return
        }

        guard !workingChanges.isEmpty else { return }
        let currentIndex: Int
        if case let .workingFile(currentFile) = diffTarget {
            currentIndex = workingChanges.firstIndex(where: { $0.path == currentFile.path }) ?? (offset >= 0 ? -1 : 0)
        } else {
            currentIndex = offset >= 0 ? -1 : 0
        }
        let nextIndex = (currentIndex + offset + workingChanges.count) % workingChanges.count
        let nextFile = workingChanges[nextIndex]
        requestNavigationWithUnsavedGuard {
            await self.openWorkingDiff(for: nextFile)
        }
    }

    func cycleDiffDisplayMode() {
        let modes = availableDiffDisplayModes
        guard modes.count > 1 else { return }
        if let currentIdx = modes.firstIndex(of: diffDisplayMode) {
            setUserDiffDisplayMode(modes[(currentIdx + 1) % modes.count])
        } else {
            setUserDiffDisplayMode(modes[0])
        }
    }

    func openCurrentDiffInExternalEditor() {
        guard let target = diffTarget else { return }
        openInExternalEditor(relativePath: target.filePath)
    }

    func revealCurrentDiffInFinder() {
        guard let target = diffTarget else { return }
        revealInFinder(relativePath: target.filePath)
    }

    var currentSelectedOrOpenedFilePath: String? {
        diffTarget?.filePath ?? activeWorkspaceTab?.target.filePath
    }

    func absolutePath(for relativePath: String) -> String? {
        guard let repo = activeRepo else { return nil }
        if repo.isRemote {
            return repo.location.appendingRelativePath(relativePath)
        }
        return URL(fileURLWithPath: repo.path).appendingPathComponent(relativePath).path
    }

    func copyAbsolutePath(relativePath: String) {
        guard let fullPath = absolutePath(for: relativePath) else { return }
        copyTextToPasteboard(fullPath)
        statusBanner = "已复制绝对路径：\(fullPath)"
    }

    func copyCurrentFileAbsolutePath() {
        guard let relativePath = currentSelectedOrOpenedFilePath else { return }
        copyAbsolutePath(relativePath: relativePath)
    }

    func discardCurrentWorkingFile() {
        guard case let .workingFile(file) = diffTarget else { return }
        requestDiscardFile(file)
    }

    func canExecute(_ action: ShortcutAction) -> Bool {
        switch action {
        case .findAction, .switchRepo, .searchFiles, .searchLog, .openRepo, .openSettings, .openKeymap,
             .newWindow, .toggleGitLog, .toggleTerminal,
             .increaseFontSize, .decreaseFontSize, .resetFontSize, .resetLayout,
             .newTerminalTab:
            return true
        case .closeWindow:
            return hostWindow != nil || onCloseWindowRequested != nil
        case .focusCommit, .toggleAmend:
            return activeRepo?.isGitRepo == true
        case .commit:
            if diffDisplayMode == .rendered && markdownWebHost.isEditingTextBlock {
                return false
            }
            return canCommit
        case .commitAndPush:
            return canCommit && !isRemoteOperating
        case .push, .pull, .fetch:
            return activeRepo?.isGitRepo == true && !isRemoteOperating
        case .branches:
            return activeRepo?.isGitRepo == true
        case .rollbackFile:
            if case .workingFile = diffTarget { return true }
            return false
        case .refresh:
            return activeRepo != nil && !isLoading
        case .generateCommitMessage:
            let checkedCount = workingChanges.filter(\.isChecked).count
            return isGeneratingCommitMessage || (activeRepo?.isGitRepo == true && (isAmend || checkedCount > 0))
        case .findInFile:
            return canOpenInFileFind
        case .saveDiff:
            return hasUnsavedDiffEdits
        case .nextHunk, .prevHunk:
            return (diffResult?.hunks.isEmpty == false) && diffResult?.guardReason == nil
        case .nextFile, .prevFile:
            if case .commitFile = diffTarget {
                return !commitFiles.isEmpty
            }
            return !workingChanges.isEmpty
        case .cycleDiffMode, .openExternalEditor, .revealInFinder:
            return diffTarget != nil
        case .copyAbsolutePath:
            return activeRepo != nil && currentSelectedOrOpenedFilePath != nil
        case .closeActivePanel:
            return canCloseActivePanel
        case .runSelected, .editRunConfigurations:
            return activeRepo != nil
        case .stopSelected:
            return hasAnyRunningRunConfigurationInActiveRepo
        }
    }

    func executeShortcutAction(_ action: ShortcutAction) {
        guard canExecute(action) else { return }
        switch action {
        case .findAction:
            toggleCommandPalette()
        case .switchRepo:
            toggleRepoSwitcherPopover()
        case .searchFiles:
            openGlobalSearch()
        case .searchLog:
            focusLogSearch()
        case .openRepo:
            openRepoPicker()
        case .openSettings:
            openSettings(tab: .general)
        case .openKeymap:
            openSettings(tab: .keymap)
        case .focusCommit:
            focusCommitMessage()
        case .commit:
            Task { await performCommit() }
        case .commitAndPush:
            Task { await performCommitAndPush() }
        case .push:
            Task { await pushActiveRepo() }
        case .pull:
            Task { await pullActiveRepo() }
        case .fetch:
            Task { await fetchActiveRepo() }
        case .branches:
            openBranchPopover()
        case .rollbackFile:
            discardCurrentWorkingFile()
        case .refresh:
            Task { await refreshActiveRepo(forceReloadLog: true) }
        case .toggleAmend:
            setAmend(!isAmend)
        case .generateCommitMessage:
            generateCommitMessage()
        case .findInFile:
            openInFileFind()
        case .saveDiff:
            Task { await saveEditedRightContent() }
        case .nextHunk:
            triggerHunkJump(offset: 1)
        case .prevHunk:
            triggerHunkJump(offset: -1)
        case .nextFile:
            selectAdjacentChangedFile(offset: 1)
        case .prevFile:
            selectAdjacentChangedFile(offset: -1)
        case .cycleDiffMode:
            cycleDiffDisplayMode()
        case .openExternalEditor:
            openCurrentDiffInExternalEditor()
        case .revealInFinder:
            revealCurrentDiffInFinder()
        case .copyAbsolutePath:
            copyCurrentFileAbsolutePath()
        case .newWindow:
            onNewWindowRequested?()
        case .closeWindow:
            requestCloseCurrentWindow()
        case .closeActivePanel:
            closeActivePanel()
        case .toggleGitLog:
            toggleBottomPanel(.gitLog)
        case .toggleTerminal:
            toggleBottomPanel(.terminal)
        case .increaseFontSize:
            increaseEditorFontSize()
        case .decreaseFontSize:
            decreaseEditorFontSize()
        case .resetFontSize:
            resetEditorFontSize()
        case .resetLayout:
            resetDefaultLayout()
        case .runSelected:
            runSelectedConfiguration()
        case .stopSelected:
            stopSelectedRunConfiguration()
        case .editRunConfigurations:
            showRunConfigEditorSheet = true
        case .newTerminalTab:
            createNewTerminalTab()
        }
    }

    func requestCloseCurrentWindow() {
        let closeAction: () -> Void = { [weak self] in
            guard let self else { return }
            if let onCloseWindowRequested = self.onCloseWindowRequested {
                onCloseWindowRequested()
            } else {
                self.hostWindow?.performClose(nil)
            }
        }
        if hasUnsavedDiffEdits {
            requestNavigationWithUnsavedGuard {
                closeAction()
            }
        } else {
            closeAction()
        }
    }

    func toggleBottomPanel(_ mode: BottomPanelMode) {
        switch mode {
        case .terminal:
            if showTerminalOverlay && activeSidebarTab == .agentSessions {
                showTerminalOverlay = false
                activeSidebarTab = nil
                agentSessionStore.cancelAndReleaseCache()
                if activeBottomPanel == .terminal {
                    showBottomPanel = false
                    UserDefaults.standard.set(false, forKey: showLogPanelDefaultsKey)
                }
            } else {
                activeSidebarTab = .agentSessions
                lastSidebarTab = .agentSessions
                activeBottomPanel = .terminal
                showBottomPanel = true
                showTerminalOverlay = true
                UserDefaults.standard.set(true, forKey: showLogPanelDefaultsKey)
                terminalManager.ensureInitialTab(
                    for: activeTerminalRepoKey,
                    workingDirectory: activeTerminalWorkingDirectory,
                    sshHost: activeRepo?.sshHost,
                    fontSize: editorFontSize,
                    pane: .overlay
                )
                terminalManager.focusRequestToken += 1
                refreshAgentSessions(force: false)
            }
        case .gitLog:
            if showBottomPanel && activeBottomPanel == .gitLog && isB1Visible {
                showBottomPanel = false
                activeSidebarTab = nil
                UserDefaults.standard.set(false, forKey: showLogPanelDefaultsKey)
            } else {
                activeSidebarTab = .git
                lastSidebarTab = .git
                showRunPanel = false
                showTerminalOverlay = false
                agentSessionStore.cancelAndReleaseCache()
                activeBottomPanel = .gitLog
                showBottomPanel = true
                UserDefaults.standard.set(true, forKey: showLogPanelDefaultsKey)
            }
        }
    }

    func createNewTerminalTab(in pane: TerminalPane = .overlay) {
        if pane == .overlay {
            if !isTerminalVisible {
                activeBottomPanel = .terminal
                showBottomPanel = true
                UserDefaults.standard.set(true, forKey: showLogPanelDefaultsKey)
            }
            showTerminalOverlay = true
            if activeSidebarTab == .agentSessions {
                refreshAgentSessions(force: false)
            }
        } else {
            if activeSidebarTab == nil {
                activeSidebarTab = lastSidebarTab
            }
            showRunPanel = true
            showRunTerminalPane = true
        }
        terminalManager.createTab(
            for: activeTerminalRepoKey,
            workingDirectory: activeTerminalWorkingDirectory,
            sshHost: activeRepo?.sshHost,
            fontSize: editorFontSize,
            pane: pane
        )
    }

    func selectTerminalTab(id: UUID, pane: TerminalPane = .overlay) {
        terminalManager.selectTab(id: id, for: activeTerminalRepoKey, pane: pane)
        if pane == .overlay {
            showTerminalOverlay = true
            activeBottomPanel = .terminal
            showBottomPanel = true
            UserDefaults.standard.set(true, forKey: showLogPanelDefaultsKey)
            if let tab = terminalManager.selectedTab(for: activeTerminalRepoKey, pane: .overlay),
               case let .agentSession(source, sessionID) = tab.kind,
               let sessionID {
                let runtimeKey = "\(source.rawValue):\(sessionID)"
                let matchedID = agentSessionStore.groups
                    .flatMap(\.sessions)
                    .first(where: { $0.runtimeKey == runtimeKey })?.id
                agentSessionStore.selectedSessionID = matchedID
            } else {
                agentSessionStore.selectedSessionID = nil
            }
            if activeSidebarTab == .agentSessions {
                refreshAgentSessions(force: false)
            }
        }
    }

    func closeTerminalTab(id: UUID, pane: TerminalPane = .overlay) {
        let wasLast = terminalManager.closeTab(id: id, for: activeTerminalRepoKey)
        if pane == .overlay && !terminalManager.hasRunningUnboundAgentSessionTabs(for: activeTerminalRepoKey) {
            stopPendingAgentSessionPolling()
        }
        if wasLast {
            if pane == .overlay {
                showTerminalOverlay = false
                releaseAgentSessionCacheIfSidebarHidden()
                if isTerminalVisible {
                    showBottomPanel = false
                    UserDefaults.standard.set(false, forKey: showLogPanelDefaultsKey)
                }
            } else {
                showRunTerminalPane = false
            }
        }
    }

    func closeOtherTerminalTabs(keeping id: UUID, pane: TerminalPane = .overlay) {
        let otherIDs = terminalManager.tabs(for: activeTerminalRepoKey, pane: pane)
            .map(\.id)
            .filter { $0 != id }
        for otherID in otherIDs {
            closeTerminalTab(id: otherID, pane: pane)
        }
        if pane == .overlay && showTerminalOverlay {
            selectTerminalTab(id: id, pane: pane)
        }
    }

    func closeAllTerminalTabs(pane: TerminalPane = .overlay) {
        let allIDs = terminalManager.tabs(for: activeTerminalRepoKey, pane: pane).map(\.id)
        for tabID in allIDs {
            closeTerminalTab(id: tabID, pane: pane)
        }
    }

    func terminateAllTerminals() {
        stopPendingAgentSessionPolling()
        terminalManager.terminateAllSessions()
    }

    // MARK: - Run Configurations

    var activeRunConfigurations: [RunConfiguration] {
        guard let repoID = activeRepoID else { return [] }
        return runConfigurationsByRepo[repoID] ?? []
    }

    var selectedRunConfiguration: RunConfiguration? {
        let configs = activeRunConfigurations
        guard !configs.isEmpty else { return nil }
        if let repoID = activeRepoID,
           let selectedID = selectedRunConfigIDByRepo[repoID],
           let match = configs.first(where: { $0.id == selectedID }) {
            return match
        }
        return configs.first
    }

    var isSelectedRunConfigurationRunning: Bool {
        guard let repoID = activeRepoID,
              let selected = selectedRunConfiguration else {
            return false
        }
        return terminalManager.isRunConfigurationRunning(configID: selected.id, for: repoID)
    }

    var selectedRunConfigurationPortStatus: RunPortStatus {
        guard let repoID = activeRepoID,
              let selected = selectedRunConfiguration,
              let tab = terminalManager.runTab(for: selected.id, repoKey: repoID) else {
            return .idle
        }
        return tab.portStatus
    }

    func runTab(for configID: UUID) -> TerminalTab? {
        guard let repoID = activeRepoID else { return nil }
        return terminalManager.runTab(for: configID, repoKey: repoID)
    }

    var hasAnyRunningRunConfigurationInActiveRepo: Bool {
        guard let repoID = activeRepoID else { return false }
        return terminalManager.hasRunningRunConfiguration(for: repoID)
    }

    func isRunConfigurationRunning(_ configID: UUID, for repoID: String? = nil) -> Bool {
        guard let targetID = repoID ?? activeRepoID else { return false }
        return terminalManager.isRunConfigurationRunning(configID: configID, for: targetID)
    }

    func hasRunningRunConfiguration(for repoID: String) -> Bool {
        terminalManager.hasRunningRunConfiguration(for: repoID)
    }

    func sharedRunConfigurationsForEditor(for repo: RepoItem) -> [RunConfiguration] {
        if !repo.isRemote {
            if let shared = runConfigStore.loadSharedProjectConfigurations(for: repo.path) {
                return shared
            }
            if let saved = runConfigStore.state(for: repo.id, projectKey: projectKey(for: repo)) {
                return saved.configurations.filter { !$0.isLocalOnly }
            }
        }
        return (runConfigurationsByRepo[repo.id] ?? []).filter { !$0.isLocalOnly }
    }

    func localRunOverrideDocumentForEditor(for repo: RepoItem) -> RunLocalOverrideDocument {
        guard !repo.isRemote else { return RunLocalOverrideDocument() }
        return runConfigStore.loadLocalOverrideDocument(for: repo.path) ?? RunLocalOverrideDocument()
    }

    private func runConfigDiskSignature(for repoPath: String) -> RunConfigDiskSignature {
        guard !RunConfigurationStore.isRemoteRepoKey(repoPath) else { return .empty }
        let fm = FileManager.default
        let sharedURL = RunConfigurationStore.sharedProjectConfigURL(for: repoPath, fileManager: fm)
        let localURL = RunConfigurationStore.localOverrideURL(for: repoPath)

        func fileMeta(_ url: URL) -> (exists: Bool, mtime: Date?, size: Int64) {
            guard fm.fileExists(atPath: url.path) else { return (false, nil, 0) }
            let attrs = try? fm.attributesOfItem(atPath: url.path)
            let mtime = attrs?[.modificationDate] as? Date
            let size = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
            return (true, mtime, size)
        }

        let shared = fileMeta(sharedURL)
        let local = fileMeta(localURL)
        return RunConfigDiskSignature(
            sharedExists: shared.exists,
            sharedMtime: shared.mtime,
            sharedSize: shared.size,
            localExists: local.exists,
            localMtime: local.mtime,
            localSize: local.size
        )
    }

    func ensureRunConfigurationsLoaded(for repoPath: String) {
        if runConfigurationsByRepo[repoPath] != nil {
            reloadRunConfigurationsIfDiskChanged(for: repoPath)
            return
        }
        let pKey = projectKey(forRepoID: repoPath)
        if let saved = runConfigStore.state(for: repoPath, projectKey: pKey) {
            runConfigurationsByRepo[repoPath] = saved.configurations
            if let selectedID = saved.selectedConfigurationID,
               saved.configurations.contains(where: { $0.id == selectedID }) {
                selectedRunConfigIDByRepo[repoPath] = selectedID
            } else {
                selectedRunConfigIDByRepo[repoPath] = saved.configurations.first?.id
            }
            lastLoadedRunConfigSignatureByRepoID[repoPath] = runConfigDiskSignature(for: repoPath)
            return
        }

        let detected = RunConfigurationStore.isRemoteRepoKey(repoPath)
            ? []
            : ProjectCommandDetector.detect(in: repoPath)
        runConfigurationsByRepo[repoPath] = detected
        selectedRunConfigIDByRepo[repoPath] = detected.first?.id
        lastLoadedRunConfigSignatureByRepoID[repoPath] = runConfigDiskSignature(for: repoPath)
    }

    func reloadRunConfigurations(forProjectKey projectKey: String, updatedWorktreeID: String? = nil) {
        let targetRepoIDs: [String]
        if let wtID = updatedWorktreeID {
            if runConfigurationsByRepo[wtID] != nil || activeRepoID == wtID {
                targetRepoIDs = [wtID]
            } else {
                targetRepoIDs = []
            }
        } else {
            var set = Set<String>()
            for repo in repos where self.projectKey(for: repo) == projectKey {
                if runConfigurationsByRepo[repo.id] != nil || repo.id == activeRepoID {
                    set.insert(repo.id)
                }
            }
            for cachedKey in runConfigurationsByRepo.keys where self.projectKey(forRepoID: cachedKey) == projectKey {
                set.insert(cachedKey)
            }
            targetRepoIDs = Array(set)
        }

        for repoID in targetRepoIDs {
            guard let saved = runConfigStore.state(for: repoID, projectKey: projectKey) else {
                lastLoadedRunConfigSignatureByRepoID[repoID] = runConfigDiskSignature(for: repoID)
                continue
            }
            runConfigurationsByRepo[repoID] = saved.configurations
            if let existingSelected = selectedRunConfigIDByRepo[repoID],
               saved.configurations.contains(where: { $0.id == existingSelected }) {
                // Keep this worktree's active selection intact when shared configs update.
            } else if let savedSelected = saved.selectedConfigurationID,
                      saved.configurations.contains(where: { $0.id == savedSelected }) {
                selectedRunConfigIDByRepo[repoID] = savedSelected
            } else {
                selectedRunConfigIDByRepo[repoID] = saved.configurations.first?.id
            }
            lastLoadedRunConfigSignatureByRepoID[repoID] = runConfigDiskSignature(for: repoID)
        }
    }

    func reloadRunConfigurationsIfDiskChanged(for repoID: String, broadcastIfSharedChanged: Bool = false) {
        guard !RunConfigurationStore.isRemoteRepoKey(repoID) else { return }
        let currentSig = runConfigDiskSignature(for: repoID)
        let previousSig = lastLoadedRunConfigSignatureByRepoID[repoID]
        guard currentSig != previousSig else { return }

        let sharedChanged = previousSig.map { currentSig.sharedDiffers(from: $0) } ?? currentSig.sharedExists
        let pKey = projectKey(forRepoID: repoID)
        let updatedWorktreeID: String? = sharedChanged ? nil : repoID
        reloadRunConfigurations(forProjectKey: pKey, updatedWorktreeID: updatedWorktreeID)
        if broadcastIfSharedChanged {
            onRunConfigurationsDidChange?(self, pKey, updatedWorktreeID)
        }
    }

    func selectRunConfiguration(id: UUID) {
        guard let repoID = activeRepoID else { return }
        let configs = runConfigurationsByRepo[repoID] ?? []
        guard configs.contains(where: { $0.id == id }) else { return }
        selectedRunConfigIDByRepo[repoID] = id
        runConfigStore.saveSelectedConfigurationID(id, for: repoID)
    }

    func saveRunConfigurations(_ configs: [RunConfiguration], selectedID: UUID?, for repoPath: String) {
        let resolvedSelectedID: UUID?
        if let selectedID, configs.contains(where: { $0.id == selectedID }) {
            resolvedSelectedID = selectedID
        } else {
            resolvedSelectedID = configs.first?.id
        }
        let pKey = projectKey(forRepoID: repoPath)

        var isDir: ObjCBool = false
        let isLocalDir = !RunConfigurationStore.isRemoteRepoKey(repoPath)
            && FileManager.default.fileExists(atPath: repoPath, isDirectory: &isDir)
            && isDir.boolValue
        if isLocalDir {
            runConfigStore.saveProjectConfigurations(configs, for: repoPath)
            runConfigStore.saveSelectedConfigurationID(resolvedSelectedID, for: repoPath)
        } else {
            runConfigStore.saveState(
                RepoRunConfigurationState(configurations: configs, selectedConfigurationID: resolvedSelectedID),
                for: repoPath,
                projectKey: pKey
            )
        }

        // Preserve user's explicit selection on the edited repo while siblings keep their own.
        runConfigurationsByRepo[repoPath] = configs
        selectedRunConfigIDByRepo[repoPath] = resolvedSelectedID
        reloadRunConfigurations(forProjectKey: pKey, updatedWorktreeID: nil)
        onRunConfigurationsDidChange?(self, pKey, nil)
    }

    func saveRunConfigurationsWithLocalOverrides(
        sharedConfigs: [RunConfiguration],
        localOverrideDoc: RunLocalOverrideDocument?,
        selectedID: UUID?,
        for repoID: String
    ) {
        let pKey = projectKey(forRepoID: repoID)
        let resolvedSelectedID: UUID?
        if let selectedID, sharedConfigs.contains(where: { $0.id == selectedID }) {
            resolvedSelectedID = selectedID
        } else if let selectedID, localOverrideDoc?.extraConfigurations.contains(where: { $0.id == selectedID }) == true {
            resolvedSelectedID = selectedID
        } else {
            resolvedSelectedID = sharedConfigs.first?.id ?? localOverrideDoc?.extraConfigurations.first?.id
        }

        var isDir: ObjCBool = false
        let isLocalDir = !RunConfigurationStore.isRemoteRepoKey(repoID)
            && FileManager.default.fileExists(atPath: repoID, isDirectory: &isDir)
            && isDir.boolValue
        if isLocalDir {
            runConfigStore.saveProjectConfigurations(sharedConfigs, for: repoID)
            if let localOverrideDoc,
               (!localOverrideDoc.overrides.isEmpty || !localOverrideDoc.extraConfigurations.isEmpty) {
                runConfigStore.saveLocalOverrideDocument(localOverrideDoc, for: repoID)
            } else {
                runConfigStore.removeLocalOverrideDocument(for: repoID)
            }
            runConfigStore.saveSelectedConfigurationID(resolvedSelectedID, for: repoID)
        } else {
            runConfigStore.saveState(
                RepoRunConfigurationState(configurations: sharedConfigs, selectedConfigurationID: resolvedSelectedID),
                for: repoID,
                projectKey: pKey
            )
        }

        runConfigurationsByRepo[repoID] = sharedConfigs
        selectedRunConfigIDByRepo[repoID] = resolvedSelectedID
        reloadRunConfigurations(forProjectKey: pKey, updatedWorktreeID: nil)
        onRunConfigurationsDidChange?(self, pKey, nil)
    }

    func redetectRunConfigurationsForActiveRepo() {
        guard let repo = activeRepo else { return }
        if repo.isRemote {
            statusBanner = "SSH 远程仓库暂不支持自动扫描命令，请点击编辑手动添加远端运行命令"
            return
        }
        let existing = runConfigurationsByRepo[repo.id] ?? []
        let detected = ProjectCommandDetector.detect(in: repo.path)
        let merged = ProjectCommandDetector.mergeDetected(detected, into: existing)
        let currentSelectedID = selectedRunConfigIDByRepo[repo.id]
        let nextSelectedID = merged.contains(where: { $0.id == currentSelectedID }) ? currentSelectedID : merged.first?.id
        saveRunConfigurations(merged, selectedID: nextSelectedID, for: repo.id)
        statusBanner = detected.isEmpty
            ? "未检测到常见项目运行命令"
            : "已检测到 \(detected.count) 个常用运行命令"
    }

    func runSelectedConfiguration() {
        guard activeRepo != nil else { return }
        guard let config = selectedRunConfiguration else {
            showRunConfigEditorSheet = true
            return
        }
        runConfiguration(config)
    }

    func runConfiguration(_ config: RunConfiguration) {
        guard let repo = activeRepo else { return }
        guard config.hasExecutableSteps else {
            showRunConfigEditorSheet = true
            return
        }
        if selectedRunConfigIDByRepo[repo.id] != config.id {
            selectRunConfiguration(id: config.id)
        }
        if activeSidebarTab == nil {
            activeSidebarTab = lastSidebarTab
        }
        showRunPanel = true
        showRunTerminalPane = true
        activeBottomPanel = .terminal
        showBottomPanel = true
        UserDefaults.standard.set(true, forKey: showLogPanelDefaultsKey)
        terminalManager.runConfiguration(
            config,
            repoPath: repo.path,
            repoKey: repo.id,
            branch: repo.branch,
            repoName: repo.name,
            sshHost: repo.sshHost,
            fontSize: editorFontSize
        )
    }

    func stopSelectedRunConfiguration() {
        guard let repoID = activeRepoID else { return }
        if let selected = selectedRunConfiguration,
           terminalManager.isRunConfigurationRunning(configID: selected.id, for: repoID) {
            terminalManager.stopRunConfiguration(configID: selected.id, for: repoID)
            return
        }
        if let runningID = terminalManager.runningRunConfigIDs(for: repoID).first {
            terminalManager.stopRunConfiguration(configID: runningID, for: repoID)
        }
    }

    func stopRunConfiguration(id: UUID) {
        terminalManager.stopRunConfiguration(configID: id, for: activeTerminalRepoKey)
    }

    func resetDefaultLayout() {
        PersistentSplitDefaults.clearAllSavedLayouts()
        UserDefaults.standard.removeObject(forKey: leftSidebarWidthDefaultsKey)
        UserDefaults.standard.removeObject(forKey: bottomRowHeightDefaultsKey)
        UserDefaults.standard.removeObject(forKey: b2WidthFractionDefaultsKey)
        leftSidebarWidth = 310
        bottomRowHeight = 250
        b2WidthFraction = 0.42
        activeSidebarTab = .git
        lastSidebarTab = .git
        showRunPanel = false
        showRunTerminalPane = false
        showTerminalOverlay = false
        agentSessionStore.cancelAndReleaseCache()
        showCommitDetailPane = false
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
        onSharedPreferencesDidChange?(self)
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

    /// Guards single-click diff preview navigation only when the reusable diff preview tab itself has unsaved edits for a different file.
    func requestDiffPreviewNavigationWithUnsavedGuard(
        targetPath: String,
        _ action: @escaping () async -> Void
    ) {
        syncActiveTabFromCurrentDiffState()
        if let previewTab = workspaceTabs.first(where: { $0.kind == .diffPreview }),
           previewTab.hasUnsavedEdits,
           previewTab.target.filePath != targetPath {
            if case let .workingFile(file) = previewTab.target,
               isMarkdownFile(file.path),
               externalDiskConflictPath != file.path {
                let previewTabID = previewTab.id
                let shouldFlushActive = (activeWorkspaceTabID == previewTabID && diffDisplayMode == .rendered)
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if shouldFlushActive {
                        await self.flushActiveMarkdownBlockIntoState()
                    }
                    let saved = await self.saveEditedRightContent(tabID: previewTabID)
                    if saved {
                        await action()
                    }
                }
                return
            }
            if activeWorkspaceTabID != previewTab.id {
                selectWorkspaceTab(id: previewTab.id)
            }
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
        onSharedPreferencesDidChange?(self)
    }

    func refreshInstalledEditors() {
        installedEditors = ExternalEditorService.installedEditors()
    }

    func openInExternalEditor(relativePath: String, editor: ExternalEditor? = nil) {
        guard let repo = activeRepo else { return }
        if let sshHost = repo.sshHost {
            let targetEditor = editor ?? defaultExternalEditor
            let fullRemotePath = repo.location.appendingRelativePath(relativePath)
            if targetEditor.id == "vscode" || targetEditor.id == "cursor" {
                let scheme = targetEditor.id == "cursor" ? "cursor" : "vscode"
                let encodedHost = sshHost.destination.addingPercentEncoding(withAllowedCharacters: .urlHostAllowed) ?? sshHost.destination
                let encodedPath = fullRemotePath.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? fullRemotePath
                let uriStr = "\(scheme)://vscode-remote/ssh-remote+\(encodedHost)\(encodedPath)"
                if let uri = URL(string: uriStr), NSWorkspace.shared.open(uri) {
                    return
                }
            }
            missingFileAlertMessage = "SSH 远程仓库文件请使用内置编辑器编辑，或选择 VS Code / Cursor（需安装 Remote-SSH 扩展）。"
            return
        }
        let fileURL = URL(fileURLWithPath: repo.path).appendingPathComponent(relativePath)
        if let err = ExternalEditorService.open(fileURL: fileURL, with: editor ?? defaultExternalEditor) {
            missingFileAlertMessage = err
        }
    }

    func revealInFinder(relativePath: String) {
        guard let repo = activeRepo else { return }
        if repo.isRemote {
            missingFileAlertMessage = "SSH 远程仓库位于远端主机，无法在本地 Finder 中显示。"
            return
        }
        let fileURL = URL(fileURLWithPath: repo.path).appendingPathComponent(relativePath)
        if let err = ExternalEditorService.revealInFinder(fileURL: fileURL) {
            missingFileAlertMessage = err
        }
    }

    func openWorkingCopyFromHistory(file: FileChange) {
        guard let repo = activeRepo else { return }
        let runner = gitRunner(for: repo)
        let repoPath = repo.path
        Task { [weak self] in
            guard let self else { return }
            let exists = await runner.workingFileExists(in: repoPath, relativePath: file.path)
            guard exists else {
                self.missingFileAlertMessage = "文件「\(file.path)」已在当前工作区中被删除，无法打开工作区版本。"
                return
            }
            let workingFile = self.workingChanges.first(where: { $0.path == file.path })
                ?? FileChange(path: file.path, status: .modified, isChecked: false)
            await self.openWorkingDiff(
                for: workingFile,
                preferredMode: self.isMarkdownFile(workingFile.path) ? .rendered : .sourceOnly,
                openAsSourceTab: true,
                autoScrollToDiff: false
            )
        }
    }

    // MARK: - Repo Management

    func gitRunner(for repo: RepoItem) -> GitRunner {
        git.scoped(to: repo.sshHost)
    }

    func gitRunner(for location: RepoLocation) -> GitRunner {
        git.scoped(to: location.sshHost)
    }

    func testSSHConnection(host: SSHHostConfig) async -> SSHConnectionTestResult {
        await sshTransport.testConnection(host: host)
    }

    func listRemoteDirectories(host: SSHHostConfig, path: String) async throws -> (resolvedPath: String, entries: [RemoteDirectoryEntry]) {
        let resolved = try await sshTransport.resolveRemotePath(host: host, path: path)
        let entries = try await sshTransport.listRemoteDirectory(
            host: host,
            basePath: resolved,
            relativeDir: "",
            ignoredNames: [".DS_Store", ".Trash"],
            directoriesOnly: true
        )
        return (resolved, entries)
    }

    func listProjectDirectory(relativeDir: String, ignoredNames: Set<String>) async throws -> [RemoteDirectoryEntry] {
        guard let repo = activeRepo else { return [] }
        return try await gitRunner(for: repo).listDirectory(
            in: repo.path,
            relativeDir: relativeDir,
            ignoredNames: ignoredNames
        )
    }

    func loadSavedRepos() async {
        guard !isLoadingSavedRepos else { return }
        isLoadingSavedRepos = true
        defer { isLoadingSavedRepos = false }

        let saved = repoDefaults.stringArray(forKey: repoDefaultsKey) ?? []
        let workspaceMap = repoDefaults.dictionary(forKey: repoWorkspaceMapDefaultsKey) as? [String: String] ?? [:]
        let savedSSHRecords = loadSavedSSHRepoRecords()
        var pathsToLoad = saved
        if pathsToLoad.isEmpty && savedSSHRecords.isEmpty {
            let cwd = FileManager.default.currentDirectoryPath
            if await git.validateRepo(at: cwd) != nil {
                pathsToLoad = [cwd]
            }
        }
        for path in pathsToLoad {
            await addRepo(
                at: path,
                workspaceRootPath: workspaceMap[path],
                selectAfterAdd: false,
                persist: false
            )
        }
        for record in savedSSHRecords {
            await addSSHRepo(
                host: record.host,
                remotePath: record.remotePath,
                workspaceRootPath: record.workspaceRootPath,
                selectAfterAdd: false,
                persist: false,
                allowOfflinePlaceholder: true
            )
        }
        if saved.isEmpty && savedSSHRecords.isEmpty && !repos.isEmpty {
            persistRepoPaths()
        }
        if activeRepoID == nil {
            let targetID = preferredInitialRepoID.flatMap { id in
                repos.contains(where: { $0.id == id }) ? id : nil
            } ?? repos.first?.id
            if let targetID {
                await selectRepo(id: targetID)
            }
        }
    }

    private func loadSavedSSHRepoRecords() -> [SavedSSHRepoRecord] {
        guard let data = repoDefaults.data(forKey: savedSSHReposDefaultsKey),
              let decoded = try? JSONDecoder().decode([SavedSSHRepoRecord].self, from: data) else {
            return []
        }
        return decoded
    }

    private func persistRepoPaths() {
        let primaryIDs = Set(repos.filter { !$0.isWorktree }.map(\.id))
        let persistedRepos = repos.filter { repo in
            if !repo.isWorktree { return true }
            // Preserve orphan worktrees whose primary repo is not in `repos`.
            guard let parent = repo.parentRepoPath else { return true }
            return !primaryIDs.contains(parent)
        }
        let localPersistedRepos = persistedRepos.filter { !$0.isRemote }
        let primaryPaths = localPersistedRepos.map(\.path)
        repoDefaults.set(primaryPaths, forKey: repoDefaultsKey)

        let sshRecords: [SavedSSHRepoRecord] = persistedRepos.compactMap { repo in
            guard case let .ssh(host, remotePath) = repo.location else { return nil }
            return SavedSSHRepoRecord(host: host, remotePath: remotePath, workspaceRootPath: repo.workspaceRootPath)
        }
        if sshRecords.isEmpty {
            repoDefaults.removeObject(forKey: savedSSHReposDefaultsKey)
        } else if let encoded = try? JSONEncoder().encode(sshRecords) {
            repoDefaults.set(encoded, forKey: savedSSHReposDefaultsKey)
        }

        var workspaceMap: [String: String] = [:]
        for repo in localPersistedRepos {
            if let workspaceRoot = repo.workspaceRootPath, !workspaceRoot.isEmpty {
                workspaceMap[repo.path] = workspaceRoot
            }
        }
        if workspaceMap.isEmpty {
            repoDefaults.removeObject(forKey: repoWorkspaceMapDefaultsKey)
        } else {
            repoDefaults.set(workspaceMap, forKey: repoWorkspaceMapDefaultsKey)
        }
        onRepoListDidChange?(self)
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

        struct DiscoveredRepoEntry {
            let path: String
            let workspaceRootPath: String?
        }

        var discoveredEntries: [DiscoveredRepoEntry] = []
        var seenPaths = Set<String>()

        for url in urls {
            let path = url.path
            if let rootPath = await git.validateRepo(at: path) {
                if seenPaths.insert(rootPath).inserted {
                    discoveredEntries.append(DiscoveredRepoEntry(path: rootPath, workspaceRootPath: nil))
                }
            } else {
                let childRepos = await discoverChildRepos(in: url)
                if !childRepos.isEmpty {
                    let normalizedWorkspaceRoot = url.resolvingSymlinksInPath().standardizedFileURL.path
                    for childRoot in childRepos where seenPaths.insert(childRoot).inserted {
                        discoveredEntries.append(
                            DiscoveredRepoEntry(path: childRoot, workspaceRootPath: normalizedWorkspaceRoot)
                        )
                    }
                } else {
                    let standardized = url.standardizedFileURL.path
                    var isDir: ObjCBool = false
                    if FileManager.default.fileExists(atPath: standardized, isDirectory: &isDir), isDir.boolValue {
                        if seenPaths.insert(standardized).inserted {
                            discoveredEntries.append(DiscoveredRepoEntry(path: standardized, workspaceRootPath: nil))
                        }
                    }
                }
            }
        }

        var newlyAddedPaths: [String] = []
        var newlyAddedNonGitCount = 0
        var updatedWorkspaceMetadata = false

        for entry in discoveredEntries {
            if let existingIndex = repos.firstIndex(where: { $0.path == entry.path }) {
                if let workspaceRoot = entry.workspaceRootPath,
                   repos[existingIndex].workspaceRootPath != workspaceRoot {
                    repos[existingIndex].workspaceRootPath = workspaceRoot
                    for wtIdx in repos.indices where repos[wtIdx].parentRepoPath == entry.path {
                        repos[wtIdx].workspaceRootPath = workspaceRoot
                    }
                    updatedWorkspaceMetadata = true
                }
                continue
            }

            if let addedPath = await addRepo(
                at: entry.path,
                workspaceRootPath: entry.workspaceRootPath,
                selectAfterAdd: false,
                persist: false
            ) {
                newlyAddedPaths.append(addedPath)
                if repos.first(where: { $0.id == addedPath })?.isGitRepo == false {
                    newlyAddedNonGitCount += 1
                }
            }
        }

        if !newlyAddedPaths.isEmpty || updatedWorkspaceMetadata {
            persistRepoPaths()
        }

        if let targetToSelect = newlyAddedPaths.first ?? discoveredEntries.first?.path {
            await selectRepo(id: targetToSelect)
        }

        if !newlyAddedPaths.isEmpty {
            if newlyAddedNonGitCount > 0 {
                statusBanner = "已添加 \(newlyAddedPaths.count) 个文件夹（含 \(newlyAddedNonGitCount) 个未初始化 Git）"
            } else {
                statusBanner = "已添加 \(newlyAddedPaths.count) 个仓库"
            }
        } else if updatedWorkspaceMetadata {
            statusBanner = "已更新仓库目录层级"
        } else if !discoveredEntries.isEmpty {
            statusBanner = "所选文件夹均已在列表中"
        }
    }

    private func discoverChildRepos(in parentURL: URL, maxDepth: Int = 5) async -> [String] {
        let skippedDirectories: Set<String> = [
            "node_modules", ".build", ".swiftpm", "DerivedData",
            "Pods", "Carthage", "vendor", "target", "dist", "build",
            "__pycache__", ".venv", "venv", ".idea", ".vscode"
        ]
        let fm = FileManager.default
        var found: [String] = []
        var visited = Set<String>()

        func scan(directory: URL, depth: Int) async {
            guard depth <= maxDepth else { return }
            guard let children = try? fm.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                options: [.skipsHiddenFiles]
            ) else {
                return
            }

            let sortedChildren = children.sorted {
                $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending
            }

            for child in sortedChildren {
                let values = try? child.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                guard values?.isDirectory == true, values?.isSymbolicLink != true else { continue }
                if skippedDirectories.contains(child.lastPathComponent) { continue }

                let gitMarker = child.appendingPathComponent(".git").path
                if fm.fileExists(atPath: gitMarker) {
                    if let rootPath = await git.validateRepo(at: child.path),
                       visited.insert(rootPath).inserted {
                        found.append(rootPath)
                    }
                    continue
                }

                await scan(directory: child, depth: depth + 1)
            }
        }

        await scan(directory: parentURL, depth: 1)
        return found
    }

    @discardableResult
    func addRepo(
        at rawPath: String,
        workspaceRootPath: String? = nil,
        selectAfterAdd: Bool = true,
        persist: Bool = true
    ) async -> String? {
        let normalizedWorkspaceRoot = workspaceRootPath.map {
            URL(fileURLWithPath: $0).resolvingSymlinksInPath().standardizedFileURL.path
        }

        if let rootPath = await git.validateRepo(at: rawPath) {
            if let existingIdx = repos.firstIndex(where: { $0.path == rootPath }) {
                if let wsRoot = normalizedWorkspaceRoot, repos[existingIdx].workspaceRootPath == nil {
                    repos[existingIdx].workspaceRootPath = wsRoot
                    for wtIdx in repos.indices where repos[wtIdx].parentRepoPath == rootPath {
                        repos[wtIdx].workspaceRootPath = wsRoot
                    }
                    if persist {
                        persistRepoPaths()
                    }
                }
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

            let identity = GitProjectIdentity.resolveLocal(repoPath: rootPath)
            let matchedPrimary = identity.isLinkedWorktree
                ? identity.primaryWorktreePath.flatMap { primaryPath in
                    repos.first(where: { !$0.isRemote && !$0.isWorktree && normalizedRepoPath($0.path) == primaryPath })
                }
                : nil

            let item = RepoItem(
                name: matchedPrimary.map { "\($0.name) [\(branch)]" } ?? URL(fileURLWithPath: rootPath).lastPathComponent,
                path: rootPath,
                branch: branch,
                dirtyCount: changes.count,
                worktrees: matchedPrimary == nil ? worktrees : [],
                isWorktree: matchedPrimary != nil,
                parentRepoPath: matchedPrimary?.id,
                isGitRepo: true,
                aheadBehind: ab,
                workspaceRootPath: normalizedWorkspaceRoot ?? matchedPrimary?.workspaceRootPath
            )
            repos.append(item)
            projectKeyCacheByRepoID[item.id] = identity.projectKey

            // Automatically attach secondary worktrees underneath when adding a primary checkout
            if matchedPrimary == nil {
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
                        isGitRepo: true,
                        workspaceRootPath: normalizedWorkspaceRoot
                    )
                    repos.append(wtItem)
                    projectKeyCacheByRepoID[wtItem.id] = identity.projectKey
                }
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
            isGitRepo: false,
            workspaceRootPath: normalizedWorkspaceRoot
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

    @discardableResult
    func addSSHRepo(
        host: SSHHostConfig,
        remotePath rawPath: String,
        workspaceRootPath: String? = nil,
        selectAfterAdd: Bool = true,
        persist: Bool = true,
        allowOfflinePlaceholder: Bool = false
    ) async -> String? {
        let trimmedPath = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !host.host.isEmpty, !trimmedPath.isEmpty else {
            errorMessage = "SSH 主机名与远端仓库路径不能为空"
            return nil
        }

        let runner = git.scoped(to: host)
        let resolvedPath: String
        do {
            resolvedPath = try await sshTransport.resolveRemotePath(host: host, path: trimmedPath)
        } catch {
            if allowOfflinePlaceholder {
                let location = RepoLocation.ssh(host: host, remotePath: trimmedPath)
                if !repos.contains(where: { $0.id == location.storageID }) {
                    let placeholder = RepoItem(
                        name: location.lastPathComponent,
                        path: trimmedPath,
                        location: location,
                        branch: "SSH 未连接",
                        dirtyCount: 0,
                        worktrees: [],
                        isWorktree: false,
                        parentRepoPath: nil,
                        isGitRepo: true,
                        workspaceRootPath: workspaceRootPath
                    )
                    repos.append(placeholder)
                }
                return location.storageID
            }
            reportError(error, title: "连接 SSH 远端目录失败")
            return nil
        }

        if let rootPath = await runner.validateRepo(at: resolvedPath) {
            let location = RepoLocation.ssh(host: host, remotePath: rootPath)
            let repoID = location.storageID
            if repos.contains(where: { $0.id == repoID }) {
                if selectAfterAdd {
                    await selectRepo(id: repoID)
                }
                statusBanner = "该 SSH 仓库已在列表中"
                return repoID
            }

            async let branchTask = runner.currentBranch(at: rootPath)
            async let worktreesTask = runner.listWorktrees(at: rootPath)
            async let statusTask = try? runner.status(at: rootPath)
            async let aheadBehindTask = runner.aheadBehind(at: rootPath)

            let branch = await branchTask
            let worktrees = await worktreesTask
            let changes = await statusTask ?? []
            let ab = await aheadBehindTask

            let item = RepoItem(
                name: location.lastPathComponent,
                path: rootPath,
                location: location,
                branch: branch,
                dirtyCount: changes.count,
                worktrees: worktrees,
                isWorktree: false,
                parentRepoPath: nil,
                isGitRepo: true,
                aheadBehind: ab,
                workspaceRootPath: workspaceRootPath
            )
            repos.append(item)

            for wt in worktrees where !wt.isMain {
                let wtLocation = RepoLocation.ssh(host: host, remotePath: wt.path)
                guard !repos.contains(where: { $0.id == wtLocation.storageID }) else { continue }
                let wtChanges = (try? await runner.status(at: wt.path)) ?? []
                let wtItem = RepoItem(
                    name: "\(item.name) [\(wt.branch)]",
                    path: wt.path,
                    location: wtLocation,
                    branch: wt.branch,
                    dirtyCount: wtChanges.count,
                    worktrees: [],
                    isWorktree: true,
                    parentRepoPath: repoID,
                    isGitRepo: true,
                    workspaceRootPath: workspaceRootPath
                )
                repos.append(wtItem)
            }

            if persist {
                persistRepoPaths()
            }
            if selectAfterAdd {
                await selectRepo(id: repoID)
            }
            statusBanner = "已通过 SSH 添加仓库 \(item.name)（\(host.displayLabel)）"
            return repoID
        }

        // Remote directory exists, not initialized as Git yet
        let location = RepoLocation.ssh(host: host, remotePath: resolvedPath)
        let repoID = location.storageID
        if repos.contains(where: { $0.id == repoID }) {
            if selectAfterAdd {
                await selectRepo(id: repoID)
            }
            return repoID
        }

        let item = RepoItem(
            name: location.lastPathComponent,
            path: resolvedPath,
            location: location,
            branch: "未初始化 Git",
            dirtyCount: 0,
            worktrees: [],
            isWorktree: false,
            parentRepoPath: nil,
            isGitRepo: false,
            workspaceRootPath: workspaceRootPath
        )
        repos.append(item)

        if persist {
            persistRepoPaths()
        }
        if selectAfterAdd {
            await selectRepo(id: repoID)
        }
        statusBanner = "已通过 SSH 添加远端目录 \(item.name)（未初始化 Git）"
        return repoID
    }

    func removeRepo(id: String) async {
        let removedRepos = repos.filter { $0.id == id || $0.parentRepoPath == id }
        let removedIDs = removedRepos.map(\.id)
        let removedSet = Set(removedIDs)
        let removedProjectKeys = Set(removedRepos.map { projectKey(for: $0) })

        for removedID in removedIDs {
            terminalManager.closeAllTabs(for: removedID)
            commitDraftsByRepoID.removeValue(forKey: removedID)
            runConfigurationsByRepo.removeValue(forKey: removedID)
            selectedRunConfigIDByRepo.removeValue(forKey: removedID)
            projectKeyCacheByRepoID.removeValue(forKey: removedID)
            lastLoadedRunConfigSignatureByRepoID.removeValue(forKey: removedID)
        }
        repos.removeAll { removedSet.contains($0.id) }
        let remainingProjectKeys = Set(repos.map { projectKey(for: $0) })
        for pKey in removedProjectKeys where !remainingProjectKeys.contains(pKey) {
            excludedVersionPathsByRepoID.removeValue(forKey: pKey)
        }
        persistExcludedVersionPaths()
        persistRepoPaths()
        if let currentActiveID = activeRepoID, removedIDs.contains(currentActiveID) {
            fileWatcher.stop()
            clearActiveCaches()
            commitMessage = ""
            isAmend = false
            activeRepoID = nil
            if let nextID = repos.first?.id {
                await selectRepo(id: nextID)
            }
        }
    }

    func removeWorkspaceGroup(rootPath: String) async {
        let normalizedRoot = URL(fileURLWithPath: rootPath).resolvingSymlinksInPath().standardizedFileURL.path
        let removedRepos = repos
            .filter { $0.workspaceRootPath == normalizedRoot || $0.workspaceRootPath == rootPath }
        let removedIDs = removedRepos.map(\.id)
        guard !removedIDs.isEmpty else { return }

        let removedSet = Set(removedIDs)
        let removedProjectKeys = Set(removedRepos.map { projectKey(for: $0) })
        for removedID in removedIDs {
            terminalManager.closeAllTabs(for: removedID)
            commitDraftsByRepoID.removeValue(forKey: removedID)
            runConfigurationsByRepo.removeValue(forKey: removedID)
            selectedRunConfigIDByRepo.removeValue(forKey: removedID)
            projectKeyCacheByRepoID.removeValue(forKey: removedID)
            lastLoadedRunConfigSignatureByRepoID.removeValue(forKey: removedID)
        }
        repos.removeAll { removedSet.contains($0.id) }
        let remainingProjectKeys = Set(repos.map { projectKey(for: $0) })
        for pKey in removedProjectKeys where !remainingProjectKeys.contains(pKey) {
            excludedVersionPathsByRepoID.removeValue(forKey: pKey)
        }
        persistExcludedVersionPaths()
        persistRepoPaths()

        if let currentActiveID = activeRepoID, removedSet.contains(currentActiveID) {
            fileWatcher.stop()
            clearActiveCaches()
            commitMessage = ""
            isAmend = false
            activeRepoID = nil
            if let nextID = repos.first?.id {
                await selectRepo(id: nextID)
            }
        }
    }

    func rescanWorkspaceGroup(rootPath: String) async {
        await addRepos(urls: [URL(fileURLWithPath: rootPath)])
    }

    func selectRepo(index: Int) async {
        guard index >= 0 && index < repos.count else { return }
        await selectRepo(id: repos[index].id)
    }

    func selectRepo(id: String) async {
        guard activeRepoID != id else { return }
        saveCommitDraft(for: activeRepoID)
        // Release heavy caches from previous repo to keep memory flat across many repos
        stopPendingAgentSessionPolling()
        fileWatcher.stop()
        clearActiveCaches()
        agentSessionStore.cancelAndReleaseCache()
        activeRepoID = id
        restoreCommitDraft(for: id)
        ensureRunConfigurationsLoaded(for: id)
        if showTerminalOverlay {
            terminalManager.ensureInitialTab(
                for: activeTerminalRepoKey,
                workingDirectory: activeTerminalWorkingDirectory,
                sshHost: activeRepo?.sshHost,
                fontSize: editorFontSize
            )
            terminalManager.focusRequestToken += 1
        }
        if activeSidebarTab == .agentSessions {
            refreshAgentSessions(force: true)
        }
        startPendingAgentSessionPollingIfNeeded()
        await refreshActiveRepo(forceReloadLog: true)
        startWatchingActiveRepo()
    }

    private func startWatchingActiveRepo() {
        guard let repo = activeRepo, repo.isGitRepo else {
            fileWatcher.stop()
            return
        }
        let repoID = repo.id
        if repo.isRemote {
            fileWatcher.watchRemotePolling(key: repoID, intervalSeconds: 5.0) { [weak self] _ in
                guard let self, self.activeRepoID == repoID, !self.isLoading else { return }
                Task { @MainActor in
                    await self.smartRefreshActiveRepo()
                }
            }
            return
        }
        let extraConfigWatchDir: String? = {
            guard let primary = primaryWorktreePath(for: repo),
                  normalizedRepoPath(primary) != normalizedRepoPath(repo.path) else {
                return nil
            }
            let dir = (primary as NSString).appendingPathComponent(RunConfigurationStore.projectDirectoryName)
            return FileManager.default.fileExists(atPath: dir) ? dir : nil
        }()
        fileWatcher.watch(
            path: repo.path,
            extraRunConfigWatchDir: extraConfigWatchDir,
            onChange: { [weak self] scope in
                guard let self, self.activeRepoID == repoID, !self.isLoading else { return }
                if self.isDetachedEditorWindow {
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
            },
            onPathsChanged: { [weak self] relativePaths in
                guard let self, self.activeRepoID == repoID else { return }
                self.handleWatchPathsChanged(relativePaths, for: repoID)
            },
            onPathsBatchChanged: { [weak self] relativePaths, didOverflow in
                guard let self, self.activeRepoID == repoID else { return }
                Task { @MainActor in
                    await self.handleExternalFileChanges(
                        relativePaths: relativePaths,
                        didOverflow: didOverflow,
                        repoID: repoID
                    )
                }
            },
            onRunConfigFileChanged: { [weak self] in
                guard let self, self.activeRepoID == repoID else { return }
                self.reloadRunConfigurationsIfDiskChanged(for: repoID, broadcastIfSharedChanged: true)
            }
        )
    }

    private func saveCommitDraft(for repoID: String?) {
        guard let repoID else { return }
        if commitMessage.isEmpty && !isAmend {
            commitDraftsByRepoID.removeValue(forKey: repoID)
        } else {
            commitDraftsByRepoID[repoID] = RepoCommitDraft(message: commitMessage, isAmend: isAmend)
        }
    }

    private func restoreCommitDraft(for repoID: String?) {
        if let repoID, let draft = commitDraftsByRepoID[repoID] {
            commitMessage = draft.message
            isAmend = draft.isAmend
        } else {
            commitMessage = ""
            isAmend = false
        }
    }

    private func clearActiveCaches() {
        generateMessageTask?.cancel()
        generateMessageTask = nil
        sessionFilterScanTask?.cancel()
        sessionFilterScanTask = nil
        sessionFilterBackgroundTask?.cancel()
        sessionFilterBackgroundTask = nil
        inFlightSessionScanSignature = nil
        sessionFilterScanGeneration += 1
        sessionFilterMatches = []
        isScanningSessionFilter = false
        batchCommitTask?.cancel()
        batchCommitTask = nil
        batchCommitProgress = nil
        isBatchCommitCancelRequested = false
        isBatchCommittingBySession = false
        activeSessionFilterTitle = nil
        lastSessionScanSignature = nil
        lastSessionScanAt = nil
        diffLoadTask?.cancel()
        diffLoadTask = nil
        commitDetailTask?.cancel()
        commitDetailTask = nil
        if isGeneratingCommitMessage &&
            (statusBanner == "正在生成提交信息..." || statusBanner == "正在生成提交信息并提交...") {
            statusBanner = nil
        }
        isGeneratingCommitMessage = false
        workingChanges = []
        commits = []
        unpushedCommitHashes = []
        hasMoreCommits = false
        isLoadingMoreCommits = false
        isFullHistorySearchActive = false
        logBranchScope = .currentBranch
        logSearchText = ""
        selectedCommitID = nil
        selectedCommitDetail = nil
        isLoadingCommitDetail = false
        commitFiles = []
        branches = []
        worktreeStatuses = []
        lastKnownHeadHash = nil
        lastSelfWriteHashByPath.removeAll()
        externalDiskConflictPath = nil
        externalConflictDiskFileByPath.removeAll()
        dismissedConflictDiskSHAByPath.removeAll()
        isViewingExternalConflictDiff = false
        externalConflictDiffResult = nil
        preConflictDisplayMode = nil
        markdownHeadings = []
        pendingMarkdownAnchorID = nil
        pendingMarkdownExternalChangedBlockIDs = nil
        markdownWebHost.teardownImmediately()
        isCherryPickInProgress = false
        pendingCherryPick = nil
        workspaceTabs = []
        activeWorkspaceTabID = nil
        diffTarget = nil
        diffResult = nil
        editedRightContent = ""
        hasUnsavedDiffEdits = false
        diffClearToken += 1
    }

    func closeDiff() {
        diffLoadTask?.cancel()
        diffLoadTask = nil
        inFileFindState.close(restoreEditorFocus: false)
        workspaceTabs = []
        activeWorkspaceTabID = nil
        diffTarget = nil
        diffResult = nil
        editedRightContent = ""
        hasUnsavedDiffEdits = false
        diffClearToken += 1
    }

    // MARK: - Refresh Active Repository

    func refreshActiveRepoOnActivate() {
        guard !isDetachedEditorWindow else { return }
        guard let repo = activeRepo, !isLoading else { return }
        let now = Date()
        guard now.timeIntervalSince(lastAutoRefreshTime) >= 0.5 else { return }
        lastAutoRefreshTime = now
        if !repo.isRemote {
            reloadRunConfigurationsIfDiskChanged(for: repo.id, broadcastIfSharedChanged: true)
        }
        if !repo.isGitRepo {
            fileTreeRevision += 1
            return
        }
        Task {
            await smartRefreshActiveRepo()
        }
    }

    /// Compares HEAD hash and working status without blindly reloading full git log.
    private func smartRefreshActiveRepo() async {
        guard let repo = activeRepo, repo.isGitRepo else { return }
        let currentHead = await gitRunner(for: repo).headHash(at: repo.path)
        let headChanged = (currentHead != lastKnownHeadHash)
        if headChanged {
            await refreshActiveRepo(forceReloadLog: true)
        } else {
            await refreshWorkingStatusOnly()
        }
    }

    func refreshWorkingStatusOnly() async {
        guard let repo = activeRepo, repo.isGitRepo else { return }
        let repoID = repo.id
        let repoPath = repo.path
        let runner = gitRunner(for: repo)
        let statusStart = DispatchTime.now()
        do {
            async let branchTask = runner.currentBranch(at: repoPath)
            async let abTask = runner.aheadBehind(at: repoPath)
            async let unpushedTask = runner.unpushedCommitHashes(at: repoPath)
            let previousChecked = Dictionary(uniqueKeysWithValues: workingChanges.map { ($0.path, $0.isChecked) })
            let excluded = excludedVersionPaths(for: repo)
            let statusResult = try await runner.statusWithGuard(at: repoPath)
            var freshChanges = statusResult.changes
            for idx in freshChanges.indices {
                if freshChanges[idx].status == .untracked && excluded.contains(freshChanges[idx].path) {
                    freshChanges[idx].isChecked = false
                } else if let wasChecked = previousChecked[freshChanges[idx].path] {
                    freshChanges[idx].isChecked = wasChecked
                }
            }
            if statusResult.collapsedUntrackedDirs {
                statusBanner = "检测到大量未跟踪文件，已按目录折叠显示"
            }
            let branch = await branchTask
            let ab = await abTask
            let unpushed = await unpushedTask
            let statusElapsedMs = Double(DispatchTime.now().uptimeNanoseconds - statusStart.uptimeNanoseconds) / 1_000_000.0

            guard activeRepoID == repoID else { return }

            workingChanges = freshChanges
            unpushedCommitHashes = unpushed
            fileTreeRevision += 1
            perfMetrics.statusDurationMs = statusElapsedMs
            perfMetrics.memoryMB = MemoryMonitor.currentMemoryMB()

            if let idx = repos.firstIndex(where: { $0.id == repoID }) {
                repos[idx].branch = branch
                repos[idx].dirtyCount = freshChanges.filter { !($0.status == .untracked && excluded.contains($0.path)) }.count
                repos[idx].aheadBehind = ab
            }

            scheduleBackgroundSessionScanIfNeeded()

            if case let .workingFile(file) = diffTarget, !hasUnsavedDiffEdits {
                let currentTab = activeWorkspaceTab
                if let updated = freshChanges.first(where: { $0.path == file.path }) {
                    await openWorkingDiff(
                        for: updated,
                        preferredMode: currentTab?.displayMode,
                        openAsSourceTab: currentTab?.kind == .sourceFile,
                        forcePreview: diffResult?.isTruncatedPreview == true,
                        autoScrollToDiff: false,
                        activateTab: false
                    )
                } else if currentTab?.kind == .sourceFile {
                    if await runner.workingFileExists(in: repoPath, relativePath: file.path) {
                        await openWorkingDiff(
                            for: FileChange(path: file.path, status: .modified, isChecked: false),
                            preferredMode: currentTab?.displayMode,
                            openAsSourceTab: true,
                            forcePreview: diffResult?.isTruncatedPreview == true,
                            autoScrollToDiff: false,
                            activateTab: false
                        )
                    } else if let tabID = currentTab?.id {
                        forceCloseWorkspaceTab(id: tabID)
                    }
                } else if let tabID = currentTab?.id {
                    forceCloseWorkspaceTab(id: tabID)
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
        let repoID = repo.id
        let repoPath = repo.path
        let runner = gitRunner(for: repo)
        isLoading = true
        clearError()

        if !repo.isGitRepo {
            if await runner.validateRepo(at: repoPath) != nil {
                if let idx = repos.firstIndex(where: { $0.id == repoID }) {
                    repos[idx].isGitRepo = true
                }
                startWatchingActiveRepo()
            } else {
                clearActiveCaches()
                fileTreeRevision += 1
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
            async let branchTask = runner.currentBranch(at: repoPath)
            async let worktreesTask = runner.listWorktrees(at: repoPath)
            async let abTask = runner.aheadBehind(at: repoPath)
            async let headTask = runner.headHash(at: repoPath)
            async let unpushedTask = runner.unpushedCommitHashes(at: repoPath)
            async let cherryPickTask = runner.isCherryPickInProgress(at: repoPath)

            let previousChecked = Dictionary(uniqueKeysWithValues: workingChanges.map { ($0.path, $0.isChecked) })
            let excluded = excludedVersionPaths(for: repo)
            let statusResult = try await runner.statusWithGuard(at: repoPath)
            var freshChanges = statusResult.changes
            for idx in freshChanges.indices {
                if freshChanges[idx].status == .untracked && excluded.contains(freshChanges[idx].path) {
                    freshChanges[idx].isChecked = false
                } else if let wasChecked = previousChecked[freshChanges[idx].path] {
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
            let unpushed = await unpushedTask
            let cherryPickInProgress = await cherryPickTask
            let statusElapsedMs = Double(DispatchTime.now().uptimeNanoseconds - statusStart.uptimeNanoseconds) / 1_000_000.0

            let shouldReloadLog = forceReloadLog || (headHash != lastKnownHeadHash) || commits.isEmpty
            if shouldReloadLog {
                let logStart = DispatchTime.now()
                let grepQuery = isFullHistorySearchActive ? logSearchText : nil
                let freshCommits = try await runner.log(
                    at: repoPath,
                    limit: Self.logPageSize,
                    skip: 0,
                    grep: grepQuery,
                    branchScope: logBranchScope
                )
                let logElapsedMs = Double(DispatchTime.now().uptimeNanoseconds - logStart.uptimeNanoseconds) / 1_000_000.0

                guard activeRepoID == repoID else { return }
                commits = freshCommits
                hasMoreCommits = freshCommits.count >= Self.logPageSize
                perfMetrics.logDurationMs = logElapsedMs
                perfMetrics.logCount = freshCommits.count
            }

            guard activeRepoID == repoID else { return }

            lastKnownHeadHash = headHash
            workingChanges = freshChanges
            unpushedCommitHashes = unpushed
            isCherryPickInProgress = cherryPickInProgress
            fileTreeRevision += 1
            perfMetrics.statusDurationMs = statusElapsedMs
            perfMetrics.memoryMB = MemoryMonitor.currentMemoryMB()

            if let idx = repos.firstIndex(where: { $0.id == repoID }) {
                repos[idx].branch = branch
                repos[idx].dirtyCount = freshChanges.filter { !($0.status == .untracked && excluded.contains($0.path)) }.count
                repos[idx].aheadBehind = ab
                syncWorktrees(worktrees, forRepoID: repoID)
            }

            scheduleBackgroundSessionScanIfNeeded()

            // Refresh currently open diff if still relevant
            if case let .workingFile(file) = diffTarget {
                if !hasUnsavedDiffEdits {
                    let currentTab = activeWorkspaceTab
                    if let updated = freshChanges.first(where: { $0.path == file.path }) {
                        await openWorkingDiff(
                            for: updated,
                            preferredMode: currentTab?.displayMode,
                            openAsSourceTab: currentTab?.kind == .sourceFile,
                            forcePreview: diffResult?.isTruncatedPreview == true,
                            autoScrollToDiff: false,
                            activateTab: false
                        )
                    } else if currentTab?.kind == .sourceFile {
                        if await runner.workingFileExists(in: repoPath, relativePath: file.path) {
                            await openWorkingDiff(
                                for: FileChange(path: file.path, status: .modified, isChecked: false),
                                preferredMode: currentTab?.displayMode,
                                openAsSourceTab: true,
                                forcePreview: diffResult?.isTruncatedPreview == true,
                                autoScrollToDiff: false,
                                activateTab: false
                            )
                        } else if let tabID = currentTab?.id {
                            forceCloseWorkspaceTab(id: tabID)
                        }
                    } else if let tabID = currentTab?.id {
                        forceCloseWorkspaceTab(id: tabID)
                    } else {
                        closeDiff()
                    }
                }
            } else if diffTarget == nil, let firstChange = freshChanges.first {
                await openWorkingDiff(for: firstChange, activateTab: false)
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
            try await gitRunner(for: repo).initRepo(at: repo.path)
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
        let repoID = repo.id
        let repoPath = repo.path
        let runner = gitRunner(for: repo)
        let currentCount = commits.count
        let grepQuery = isFullHistorySearchActive ? logSearchText : nil
        isLoadingMoreCommits = true
        defer { isLoadingMoreCommits = false }

        do {
            let nextPage = try await runner.log(
                at: repoPath,
                limit: Self.logPageSize,
                skip: currentCount,
                grep: grepQuery,
                branchScope: logBranchScope
            )
            guard activeRepoID == repoID else { return }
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
        let repoID = repo.id
        let repoPath = repo.path
        let runner = gitRunner(for: repo)
        isFullHistorySearchActive = true
        isLoadingMoreCommits = true
        defer { isLoadingMoreCommits = false }

        let logStart = DispatchTime.now()
        do {
            let results = try await runner.log(
                at: repoPath,
                limit: Self.logPageSize,
                skip: 0,
                grep: query,
                branchScope: logBranchScope
            )
            guard activeRepoID == repoID else { return }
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

    func setLogBranchScope(_ scope: LogBranchScope) async {
        guard logBranchScope != scope else { return }
        logBranchScope = scope
        selectedCommitID = nil
        selectedCommitDetail = nil
        commitFiles = []
        await refreshActiveRepo(forceReloadLog: true)
    }

    // MARK: - Branch & Remote Operations

    func loadBranches() async {
        guard let repo = activeRepo, repo.isGitRepo else { return }
        isBranchLoading = true
        let list = await gitRunner(for: repo).listBranches(at: repo.path)
        if activeRepoID == repo.id {
            branches = list
        }
        isBranchLoading = false
    }

    func switchBranch(_ branch: BranchInfo) async {
        guard let repo = activeRepo, repo.isGitRepo else { return }
        isBranchLoading = true
        clearError()
        defer { isBranchLoading = false }

        // If the branch is already checked out in another worktree, switch directly to that worktree
        let targetWorktree: (path: String, branchName: String)? = {
            if let wtPath = branch.worktreePath {
                return (wtPath, branch.name)
            }
            if branch.isRemote {
                let parts = branch.name.split(separator: "/", maxSplits: 1)
                let localName = parts.count == 2 ? String(parts[1]) : branch.name
                if let wtPath = branches.first(where: { !$0.isRemote && $0.name == localName })?.worktreePath {
                    return (wtPath, localName)
                }
            }
            return nil
        }()

        if let target = targetWorktree {
            await switchToWorktree(at: target.path, branchName: target.branchName, from: repo)
            return
        }

        do {
            try await gitRunner(for: repo).switchBranch(at: repo.path, branch: branch)
            statusBanner = "已切换到分支 \(branch.name)"
            await refreshActiveRepo(forceReloadLog: true)
            await loadBranches()
            fireGitEventTriggers(isCommit: false)
        } catch {
            reportError(error, title: "切换分支失败")
        }
    }

    private func normalizedLocalPath(_ path: String) -> String {
        URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
    }

    private func syncWorktrees(_ worktrees: [WorktreeInfo], forRepoID repoID: String) {
        guard !worktrees.isEmpty,
              let idx = repos.firstIndex(where: { $0.id == repoID }),
              repos[idx].isGitRepo else {
            return
        }
        repos[idx].worktrees = worktrees

        let parent: RepoItem
        if !repos[idx].isWorktree {
            parent = repos[idx]
        } else if let parentID = repos[idx].parentRepoPath,
                  let found = repos.first(where: { $0.id == parentID }) {
            parent = found
        } else {
            return
        }

        let parentKey = parent.isRemote ? parent.id : normalizedLocalPath(parent.path)
        var liveKeys: Set<String> = []

        for wt in worktrees {
            let wtKey: String
            let wtLocation: RepoLocation

            if parent.isRemote {
                guard let host = parent.sshHost else { continue }
                wtLocation = .ssh(host: host, remotePath: wt.path)
                wtKey = wtLocation.storageID
            } else {
                guard FileManager.default.fileExists(atPath: wt.path) else { continue }
                let standardizedPath = URL(fileURLWithPath: wt.path).standardizedFileURL.path
                wtLocation = .local(path: standardizedPath)
                wtKey = normalizedLocalPath(wt.path)
            }

            liveKeys.insert(wtKey)
            if wtKey == parentKey { continue }

            let existingIdx: Int?
            if parent.isRemote {
                existingIdx = repos.firstIndex(where: { $0.id == wtKey })
            } else {
                existingIdx = repos.firstIndex(where: { !$0.isRemote && normalizedLocalPath($0.path) == wtKey })
            }

            if let existingIdx {
                repos[existingIdx].branch = wt.branch
            } else {
                let item = RepoItem(
                    name: "\(parent.name) [\(wt.branch)]",
                    path: wtLocation.path,
                    location: wtLocation,
                    branch: wt.branch,
                    dirtyCount: 0,
                    worktrees: [],
                    isWorktree: true,
                    parentRepoPath: parent.id,
                    isGitRepo: true,
                    workspaceRootPath: parent.workspaceRootPath
                )
                repos.append(item)
            }
        }

        repos.removeAll { item in
            guard item.isWorktree, item.parentRepoPath == parent.id, item.id != activeRepoID else {
                return false
            }
            let itemKey = item.isRemote ? item.id : normalizedLocalPath(item.path)
            return !liveKeys.contains(itemKey)
        }
    }

    func refreshWorktreesForAllRepos() async {
        guard !isRefreshingWorktrees else { return }
        isRefreshingWorktrees = true
        defer { isRefreshingWorktrees = false }

        let targets = repos
            .filter { !$0.isWorktree && $0.isGitRepo }
            .map { (id: $0.id, path: $0.path, runner: gitRunner(for: $0)) }

        guard !targets.isEmpty else { return }

        await withTaskGroup(of: (String, [WorktreeInfo]).self) { group in
            for target in targets {
                group.addTask {
                    let list = await target.runner.listWorktrees(at: target.path)
                    return (target.id, list)
                }
            }
            for await (repoID, worktrees) in group {
                guard !Task.isCancelled else { break }
                syncWorktrees(worktrees, forRepoID: repoID)
            }
        }
    }

    private func switchToWorktree(at worktreePath: String, branchName: String, from repo: RepoItem) async {
        let resolvedParent: (id: String?, namePrefix: String?, workspaceRoot: String?) = {
            if let parentID = repo.parentRepoPath, let parent = repos.first(where: { $0.id == parentID }) {
                return (parentID, parent.name, parent.workspaceRootPath)
            } else if !repo.isWorktree {
                return (repo.id, repo.name, repo.workspaceRootPath)
            } else {
                return (nil, nil, repo.workspaceRootPath)
            }
        }()

        if repo.isRemote {
            guard let host = repo.sshHost else {
                reportError(GitError.invalidInput("SSH 配置缺失，无法切换到远程 Worktree：\(worktreePath)"), title: "切换 Worktree 失败")
                return
            }
            let targetLocation = RepoLocation.ssh(host: host, remotePath: worktreePath)
            if let existing = repos.first(where: { $0.id == targetLocation.storageID }) {
                await selectRepo(id: existing.id)
            } else {
                let itemName = "\(resolvedParent.namePrefix ?? targetLocation.lastPathComponent) [\(branchName)]"
                let newItem = RepoItem(
                    name: itemName,
                    path: worktreePath,
                    location: targetLocation,
                    branch: branchName,
                    dirtyCount: 0,
                    worktrees: [],
                    isWorktree: true,
                    parentRepoPath: resolvedParent.id,
                    isGitRepo: true,
                    workspaceRootPath: resolvedParent.workspaceRoot
                )
                repos.append(newItem)
                await selectRepo(id: newItem.id)
            }
        } else {
            guard FileManager.default.fileExists(atPath: worktreePath) else {
                reportError(
                    GitError.invalidInput("Worktree 目录不存在：\(worktreePath)，可尝试运行 git worktree prune 清理失效记录。"),
                    title: "切换 Worktree 失败"
                )
                return
            }

            let targetNormalized = normalizedLocalPath(worktreePath)
            if let existing = repos.first(where: { !$0.isRemote && normalizedLocalPath($0.path) == targetNormalized }) {
                await selectRepo(id: existing.id)
            } else {
                let standardizedPath = URL(fileURLWithPath: worktreePath).standardizedFileURL.path
                let fallbackPrefix = URL(fileURLWithPath: standardizedPath).lastPathComponent
                let itemName = "\(resolvedParent.namePrefix ?? fallbackPrefix) [\(branchName)]"
                let newItem = RepoItem(
                    name: itemName,
                    path: standardizedPath,
                    branch: branchName,
                    dirtyCount: 0,
                    worktrees: [],
                    isWorktree: true,
                    parentRepoPath: resolvedParent.id,
                    isGitRepo: true,
                    workspaceRootPath: resolvedParent.workspaceRoot
                )
                repos.append(newItem)
                await selectRepo(id: newItem.id)
            }
        }

        statusBanner = "已切换到 Worktree：\(branchName)"
        await loadBranches()
    }

    func createBranch(name: String, startPoint: String? = nil) async -> Bool {
        guard let repo = activeRepo, repo.isGitRepo else { return false }
        isBranchLoading = true
        clearError()
        defer { isBranchLoading = false }
        do {
            try await gitRunner(for: repo).createBranch(at: repo.path, name: name, startPoint: startPoint)
            statusBanner = "已创建并切换到分支 \(name)"
            await refreshActiveRepo(forceReloadLog: true)
            await loadBranches()
            await loadWorktreeStatuses()
            return true
        } catch {
            reportError(error, title: "创建分支失败")
            return false
        }
    }

    // MARK: - Worktree Management

    private func resolvePrimaryRepoContext(for repo: RepoItem, worktrees: [WorktreeInfo]) -> (mainPath: String, mainRepoID: String, primaryName: String, workspaceRootPath: String?) {
        let mainWT = worktrees.first(where: \.isMain)
        let mainPath = mainWT?.path ?? repo.parentRepoPath ?? repo.path
        let normalizedMainPath = WorktreePathHelper.normalizePath(mainPath)

        if let matched = repos.first(where: {
            $0.sshHost == repo.sshHost && WorktreePathHelper.normalizePath($0.path) == normalizedMainPath
        }) {
            return (matched.path, matched.id, matched.name, matched.workspaceRootPath)
        }

        if let parentID = repo.parentRepoPath,
           let parentRepo = repos.first(where: { $0.id == parentID }) {
            return (mainPath, parentRepo.id, parentRepo.name, parentRepo.workspaceRootPath)
        }

        let fallbackLocation = repo.location.withPath(mainPath)
        let fallbackName = fallbackLocation.lastPathComponent.isEmpty ? repo.name : fallbackLocation.lastPathComponent
        return (mainPath, fallbackLocation.storageID, fallbackName, repo.workspaceRootPath)
    }

    func activePrimaryRepoPath() -> String? {
        guard let repo = activeRepo, repo.isGitRepo else { return nil }
        if let mainWT = worktreeStatuses.first(where: { $0.info.isMain }) {
            return mainWT.info.path
        }
        return repo.parentRepoPath ?? repo.path
    }

    func loadWorktreeStatuses() async {
        guard let repo = activeRepo, repo.isGitRepo else {
            worktreeStatuses = []
            return
        }
        let repoID = repo.id
        let runner = gitRunner(for: repo)
        let isRemote = repo.isRemote
        let sshHost = repo.sshHost
        let normalizedActivePath = WorktreePathHelper.normalizePath(repo.path)

        isWorktreeStatusLoading = true
        defer {
            if activeRepoID == repoID {
                isWorktreeStatusLoading = false
            }
        }

        let worktrees = await runner.listWorktrees(at: repo.path)
        guard activeRepoID == repoID else { return }

        guard !worktrees.isEmpty else {
            worktreeStatuses = []
            return
        }

        let primaryCtx = resolvePrimaryRepoContext(for: repo, worktrees: worktrees)
        let mainWT = worktrees.first(where: \.isMain)
        let mainPath = mainWT?.path ?? primaryCtx.mainPath
        let mainBranch: String? = {
            guard let wt = mainWT, !wt.isDetached, wt.branch != "unborn", !wt.branch.isEmpty else {
                return nil
            }
            return wt.branch
        }()

        // Pre-snapshot MainActor state into Sendable dictionaries keyed by normalized path
        var excludedByNormalizedPath: [String: Set<String>] = [:]
        var runningTerminalByNormalizedPath: [String: Bool] = [:]
        var runningRunConfigByNormalizedPath: [String: Bool] = [:]
        let fallbackExcluded = excludedVersionPaths(for: repo)
        for item in repos where item.sshHost == sshHost {
            let norm = WorktreePathHelper.normalizePath(item.path)
            excludedByNormalizedPath[norm] = excludedVersionPaths(for: item)
            runningTerminalByNormalizedPath[norm] = terminalManager.tabs(for: item.id).contains(where: \.isRunning)
            runningRunConfigByNormalizedPath[norm] = hasRunningRunConfiguration(for: item.id)
        }
        if runningTerminalByNormalizedPath[normalizedActivePath] == nil {
            runningTerminalByNormalizedPath[normalizedActivePath] = terminalManager.tabs(for: repoID).contains(where: \.isRunning)
        }
        if runningRunConfigByNormalizedPath[normalizedActivePath] == nil {
            runningRunConfigByNormalizedPath[normalizedActivePath] = hasRunningRunConfiguration(for: repoID)
        }

        let statuses: [WorktreeDetailedStatus] = await withTaskGroup(of: WorktreeDetailedStatus.self) { group in
            for wt in worktrees {
                let normWT = WorktreePathHelper.normalizePath(wt.path)
                let excluded = excludedByNormalizedPath[normWT] ?? fallbackExcluded
                let hasRunningTerminal = runningTerminalByNormalizedPath[normWT] ?? false
                let hasRunningRunConfig = runningRunConfigByNormalizedPath[normWT] ?? false
                let isCurrentActive = (normWT == normalizedActivePath)
                group.addTask {
                    let directoryExists: Bool
                    if isRemote {
                        directoryExists = !wt.isPrunable
                    } else {
                        var isDir: ObjCBool = false
                        directoryExists = FileManager.default.fileExists(atPath: wt.path, isDirectory: &isDir) && isDir.boolValue
                    }

                    let dirtyCount: Int
                    if directoryExists && !wt.isPrunable {
                        let changes = (try? await runner.status(at: wt.path)) ?? []
                        dirtyCount = changes.filter { !($0.status == .untracked && excluded.contains($0.path)) }.count
                    } else {
                        dirtyCount = 0
                    }

                    let ab: AheadBehind
                    if !wt.isMain, let mainBranch, !mainBranch.isEmpty {
                        let targetRef = (!wt.isDetached && wt.branch != "detached" && !wt.branch.isEmpty) ? wt.branch : wt.head
                        if !targetRef.isEmpty {
                            ab = await runner.aheadBehindRefs(at: mainPath, baseRef: mainBranch, targetRef: targetRef)
                        } else {
                            ab = .zero
                        }
                    } else {
                        ab = .zero
                    }

                    let isMergedIntoMain = !wt.isMain && directoryExists && !wt.isPrunable && mainBranch != nil && ab.ahead == 0
                    let ownerKind = WorktreeOwnerKind.detect(path: wt.path)

                    return WorktreeDetailedStatus(
                        info: wt,
                        isCurrentActive: isCurrentActive,
                        directoryExists: directoryExists,
                        dirtyCount: dirtyCount,
                        aheadBehindMain: ab,
                        mainBranchName: mainBranch,
                        isMergedIntoMain: isMergedIntoMain,
                        ownerKind: ownerKind,
                        hasRunningTerminal: hasRunningTerminal,
                        hasRunningRunConfig: hasRunningRunConfig
                    )
                }
            }
            var collected: [WorktreeDetailedStatus] = []
            collected.reserveCapacity(worktrees.count)
            for await item in group {
                collected.append(item)
            }
            return collected
        }

        guard activeRepoID == repoID else { return }

        let sorted = statuses.sorted { lhs, rhs in
            if lhs.info.isMain != rhs.info.isMain { return lhs.info.isMain }
            func rank(_ status: WorktreeDetailedStatus) -> Int {
                switch status.healthStatus {
                case .dirty: return 0
                case .ahead: return 1
                case .clean: return 2
                case .merged: return 3
                case .missing: return 4
                }
            }
            if lhs.isCurrentActive != rhs.isCurrentActive {
                return lhs.isCurrentActive
            }
            let r1 = rank(lhs)
            let r2 = rank(rhs)
            if r1 != r2 { return r1 < r2 }
            return lhs.branchDisplayTitle.localizedStandardCompare(rhs.branchDisplayTitle) == .orderedAscending
        }

        worktreeStatuses = sorted

        // Reconcile repos list with discovered worktrees
        if let primaryIdx = repos.firstIndex(where: { $0.id == primaryCtx.mainRepoID }) {
            repos[primaryIdx].worktrees = worktrees
        }
        for status in sorted {
            let normPath = WorktreePathHelper.normalizePath(status.info.path)
            if let idx = repos.firstIndex(where: {
                $0.sshHost == sshHost && WorktreePathHelper.normalizePath($0.path) == normPath
            }) {
                repos[idx].branch = status.branchDisplayTitle
                repos[idx].dirtyCount = status.dirtyCount
                if repos[idx].isWorktree {
                    repos[idx] = RepoItem(
                        name: "\(primaryCtx.primaryName) [\(status.branchDisplayTitle)]",
                        path: repos[idx].path,
                        location: repos[idx].location,
                        branch: status.branchDisplayTitle,
                        dirtyCount: status.dirtyCount,
                        worktrees: repos[idx].worktrees,
                        isWorktree: true,
                        parentRepoPath: repos[idx].parentRepoPath ?? primaryCtx.mainRepoID,
                        isGitRepo: repos[idx].isGitRepo,
                        aheadBehind: repos[idx].aheadBehind,
                        workspaceRootPath: repos[idx].workspaceRootPath
                    )
                }
            } else if !status.info.isMain && status.directoryExists && !status.info.isPrunable {
                let wtLocation: RepoLocation = sshHost.map { .ssh(host: $0, remotePath: status.info.path) } ?? .local(path: status.info.path)
                let wtItem = RepoItem(
                    name: "\(primaryCtx.primaryName) [\(status.branchDisplayTitle)]",
                    path: status.info.path,
                    location: wtLocation,
                    branch: status.branchDisplayTitle,
                    dirtyCount: status.dirtyCount,
                    worktrees: [],
                    isWorktree: true,
                    parentRepoPath: primaryCtx.mainRepoID,
                    isGitRepo: true,
                    workspaceRootPath: primaryCtx.workspaceRootPath
                )
                repos.append(wtItem)
            }
        }
    }

    func switchToWorktree(
        path: String,
        inNewWindow: Bool = false,
        coordinator: AppCoordinator? = nil
    ) async {
        guard let currentRepo = activeRepo else { return }
        let normalizedTarget = WorktreePathHelper.normalizePath(path)

        var targetID: String? = repos.first(where: {
            $0.sshHost == currentRepo.sshHost && WorktreePathHelper.normalizePath($0.path) == normalizedTarget
        })?.id

        if targetID == nil {
            let worktrees = await gitRunner(for: currentRepo).listWorktrees(at: currentRepo.path)
            let primaryCtx = resolvePrimaryRepoContext(for: currentRepo, worktrees: worktrees)
            if let wt = worktrees.first(where: { WorktreePathHelper.normalizePath($0.path) == normalizedTarget }) {
                let wtLocation: RepoLocation = currentRepo.sshHost.map { .ssh(host: $0, remotePath: wt.path) } ?? .local(path: wt.path)
                let wtItem = RepoItem(
                    name: wt.isMain ? primaryCtx.primaryName : "\(primaryCtx.primaryName) [\(wt.branch)]",
                    path: wt.path,
                    location: wtLocation,
                    branch: wt.branch,
                    dirtyCount: 0,
                    worktrees: [],
                    isWorktree: !wt.isMain,
                    parentRepoPath: wt.isMain ? nil : primaryCtx.mainRepoID,
                    isGitRepo: true,
                    workspaceRootPath: primaryCtx.workspaceRootPath
                )
                repos.append(wtItem)
                targetID = wtItem.id
            }
        }

        guard let resolvedID = targetID else {
            reportError(GitError.invalidInput("未找到目标 Worktree：\(path)"), title: "切换 Worktree 失败")
            return
        }

        if inNewWindow {
            if let coordinator {
                coordinator.requestNewWindow(initialRepoID: resolvedID)
            } else {
                onOpenRepoInNewWindowRequested?(resolvedID)
            }
        } else {
            await selectRepo(id: resolvedID)
        }
    }

    @discardableResult
    func createWorktree(
        destinationPath: String,
        newBranch: String? = nil,
        existingBranch: BranchInfo? = nil,
        startPoint: String? = nil,
        switchAfterCreate: Bool = true,
        openInNewWindow: Bool = false,
        coordinator: AppCoordinator? = nil
    ) async -> Bool {
        guard let repo = activeRepo, repo.isGitRepo, !isWorktreeOperating else { return false }
        isWorktreeOperating = true
        clearError()
        defer { isWorktreeOperating = false }

        let runner = gitRunner(for: repo)
        let worktrees = await runner.listWorktrees(at: repo.path)
        let primaryCtx = resolvePrimaryRepoContext(for: repo, worktrees: worktrees)

        do {
            try await runner.addWorktree(
                at: primaryCtx.mainPath,
                destinationPath: destinationPath,
                newBranch: newBranch,
                existingBranch: existingBranch,
                startPoint: startPoint
            )
            let trimmedCreatedBranch = newBranch?.trimmingCharacters(in: .whitespacesAndNewlines)
            let createdLabel = (trimmedCreatedBranch?.isEmpty == false ? trimmedCreatedBranch : nil)
                ?? existingBranch?.name
                ?? URL(fileURLWithPath: destinationPath).lastPathComponent
            statusBanner = "已创建 Worktree「\(createdLabel)」"
            await loadWorktreeStatuses()
            await loadBranches()

            if openInNewWindow {
                await switchToWorktree(path: destinationPath, inNewWindow: true, coordinator: coordinator)
            } else if switchAfterCreate {
                await switchToWorktree(path: destinationPath, inNewWindow: false, coordinator: coordinator)
            }
            return true
        } catch {
            reportError(error, title: "创建 Worktree 失败")
            return false
        }
    }

    @discardableResult
    func renameWorktree(
        _ worktree: WorktreeDetailedStatus,
        newBranchName: String?,
        newDirectoryPath: String?
    ) async -> Bool {
        guard let repo = activeRepo, repo.isGitRepo, !isWorktreeOperating else { return false }
        isWorktreeOperating = true
        clearError()
        defer { isWorktreeOperating = false }

        let runner = gitRunner(for: repo)
        let worktrees = await runner.listWorktrees(at: repo.path)
        let primaryCtx = resolvePrimaryRepoContext(for: repo, worktrees: worktrees)

        let oldPath = worktree.info.path
        let normOldPath = WorktreePathHelper.normalizePath(oldPath)
        let rawTargetBranch = newBranchName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let targetBranch = (rawTargetBranch?.isEmpty == false) ? rawTargetBranch : nil
        let rawTargetPath = newDirectoryPath?.trimmingCharacters(in: .whitespacesAndNewlines)
        let targetPath = (rawTargetPath?.isEmpty == false) ? rawTargetPath : nil

        let shouldRenameBranch = !worktree.info.isDetached && targetBranch != nil && targetBranch != worktree.info.branch
        let shouldMoveDir = !worktree.info.isMain && targetPath != nil && WorktreePathHelper.normalizePath(targetPath!) != normOldPath

        guard shouldRenameBranch || shouldMoveDir else {
            return true
        }

        let isMovingActive = shouldMoveDir && (WorktreePathHelper.normalizePath(repo.path) == normOldPath)
        if isMovingActive {
            fileWatcher.stop()
        }

        var didRenameBranch = false
        var didMoveDir = false
        var finalBranch = worktree.info.branch
        var finalPath = oldPath

        do {
            if shouldRenameBranch, let newName = targetBranch {
                try await runner.renameBranch(at: primaryCtx.mainPath, oldName: worktree.info.branch, newName: newName)
                didRenameBranch = true
                finalBranch = newName
            }

            if shouldMoveDir, let newPath = targetPath {
                try await runner.moveWorktree(at: primaryCtx.mainPath, from: oldPath, to: newPath)
                didMoveDir = true
                finalPath = newPath
            }
        } catch {
            if isMovingActive && !didMoveDir {
                startWatchingActiveRepo()
            } else if didRenameBranch || didMoveDir {
                await loadWorktreeStatuses()
                await loadBranches()
            }
            reportError(error, title: "重命名 Worktree 失败")
            return false
        }

        // Update RepoItem and migrate per-repo state dictionaries
        if let idx = repos.firstIndex(where: {
            $0.sshHost == repo.sshHost && WorktreePathHelper.normalizePath($0.path) == normOldPath
        }) {
            let oldItem = repos[idx]
            let oldID = oldItem.id
            let newLocation = didMoveDir ? oldItem.location.withPath(finalPath) : oldItem.location
            let newID = newLocation.storageID
            let displayName = oldItem.isWorktree ? "\(primaryCtx.primaryName) [\(finalBranch)]" : oldItem.name

            repos[idx] = RepoItem(
                name: displayName,
                path: finalPath,
                location: newLocation,
                branch: worktree.info.isDetached ? oldItem.branch : finalBranch,
                dirtyCount: oldItem.dirtyCount,
                worktrees: oldItem.worktrees,
                isWorktree: oldItem.isWorktree,
                parentRepoPath: oldItem.parentRepoPath,
                isGitRepo: oldItem.isGitRepo,
                aheadBehind: oldItem.aheadBehind,
                workspaceRootPath: oldItem.workspaceRootPath
            )

            if oldID != newID {
                projectKeyCacheByRepoID.removeValue(forKey: oldID)
                lastLoadedRunConfigSignatureByRepoID.removeValue(forKey: oldID)
                if let draft = commitDraftsByRepoID.removeValue(forKey: oldID) {
                    commitDraftsByRepoID[newID] = draft
                }
                if let configs = runConfigurationsByRepo.removeValue(forKey: oldID) {
                    runConfigurationsByRepo[newID] = configs
                }
                if let selectedConfigID = selectedRunConfigIDByRepo.removeValue(forKey: oldID) {
                    selectedRunConfigIDByRepo[newID] = selectedConfigID
                }
                if activeRepoID == oldID {
                    activeRepoID = newID
                }
            }
        }

        if isMovingActive {
            startWatchingActiveRepo()
        }

        await refreshActiveRepo(forceReloadLog: false)
        await loadWorktreeStatuses()
        await loadBranches()

        if didRenameBranch && didMoveDir {
            statusBanner = "已重命名分支为「\(finalBranch)」并移动 Worktree 目录"
        } else if didRenameBranch {
            statusBanner = "已将分支重命名为「\(finalBranch)」"
        } else if didMoveDir {
            statusBanner = "已移动 Worktree 目录至 \(URL(fileURLWithPath: finalPath).lastPathComponent)"
        }
        return true
    }

    func inspectWorktreeForDeletion(_ worktree: WorktreeDetailedStatus) async -> WorktreeDeleteInspection {
        let isRemote = activeRepo?.isRemote ?? false
        let sshHost = activeRepo?.sshHost
        let normWT = WorktreePathHelper.normalizePath(worktree.info.path)
        let matchingRepo = repos.first(where: {
            $0.sshHost == sshHost && WorktreePathHelper.normalizePath($0.path) == normWT
        })

        let activeTerminalCount: Int
        let hasRunningRunConfig: Bool
        if let matchingRepo {
            activeTerminalCount = terminalManager.tabs(for: matchingRepo.id).filter(\.isRunning).count
            hasRunningRunConfig = self.hasRunningRunConfiguration(for: matchingRepo.id)
        } else {
            activeTerminalCount = 0
            hasRunningRunConfig = false
        }

        var freshDirtyCount = worktree.dirtyCount
        var freshUnmergedCount = worktree.aheadBehindMain.ahead
        if let repo = activeRepo {
            let runner = gitRunner(for: repo)
            if worktree.directoryExists && !worktree.info.isPrunable {
                let excluded = matchingRepo.map { excludedVersionPaths(for: $0) } ?? excludedVersionPaths(for: repo)
                if let changes = try? await runner.status(at: worktree.info.path) {
                    freshDirtyCount = changes.filter { !($0.status == .untracked && excluded.contains($0.path)) }.count
                }
            }
            if !worktree.info.isMain, let mainBranch = worktree.mainBranchName, !mainBranch.isEmpty {
                let worktrees = await runner.listWorktrees(at: repo.path)
                let primaryCtx = resolvePrimaryRepoContext(for: repo, worktrees: worktrees)
                let targetRef = (!worktree.info.isDetached && worktree.info.branch != "detached" && !worktree.info.branch.isEmpty)
                    ? worktree.info.branch
                    : worktree.info.head
                if !targetRef.isEmpty {
                    freshUnmergedCount = await runner.aheadBehindRefs(
                        at: primaryCtx.mainPath,
                        baseRef: mainBranch,
                        targetRef: targetRef
                    ).ahead
                }
            }
        }

        let sessionSummary: AgentSessionStore.WorktreeSessionSummary
        if !isRemote && worktree.directoryExists {
            sessionSummary = await agentSessionStore.inspectSessions(forDirectory: worktree.info.path)
        } else {
            sessionSummary = AgentSessionStore.WorktreeSessionSummary(count: 0, latestTitle: nil, latestUpdatedAt: nil)
        }

        return WorktreeDeleteInspection(
            worktree: worktree,
            dirtyCount: freshDirtyCount,
            unmergedCommitCount: freshUnmergedCount,
            mainBranchName: worktree.mainBranchName,
            activeTerminalCount: activeTerminalCount,
            hasRunningRunConfig: hasRunningRunConfig,
            associatedSessionCount: sessionSummary.count,
            latestSessionTitle: sessionSummary.latestTitle,
            latestSessionUpdatedAt: sessionSummary.latestUpdatedAt
        )
    }

    @discardableResult
    func deleteWorktree(
        _ worktree: WorktreeDetailedStatus,
        force: Bool = false,
        deleteLocalBranch: Bool = false
    ) async -> Bool {
        guard !worktree.info.isMain else {
            reportError(GitError.invalidInput("不能删除主仓库 Worktree"), title: "删除 Worktree 失败")
            return false
        }
        guard let repo = activeRepo, repo.isGitRepo, !isWorktreeOperating else { return false }

        isWorktreeOperating = true
        clearError()
        defer { isWorktreeOperating = false }

        let runner = gitRunner(for: repo)
        let worktrees = await runner.listWorktrees(at: repo.path)
        let primaryCtx = resolvePrimaryRepoContext(for: repo, worktrees: worktrees)
        let normWT = WorktreePathHelper.normalizePath(worktree.info.path)
        let sshHost = repo.sshHost

        let matchedRepoID = repos.first(where: {
            $0.sshHost == sshHost && WorktreePathHelper.normalizePath($0.path) == normWT
        })?.id

        if let matchedRepoID {
            terminalManager.closeAllTabs(for: matchedRepoID)
            if activeRepoID == matchedRepoID {
                if repos.contains(where: { $0.id == primaryCtx.mainRepoID }) {
                    await selectRepo(id: primaryCtx.mainRepoID)
                } else {
                    fileWatcher.stop()
                }
            }
        }

        do {
            try await runner.removeWorktree(
                at: primaryCtx.mainPath,
                worktreePath: worktree.info.path,
                force: force
            )
        } catch {
            reportError(error, title: "删除 Worktree 失败")
            return false
        }

        var branchWarning: String?
        if deleteLocalBranch && !worktree.info.isDetached && worktree.info.branch != "detached" && !worktree.info.branch.isEmpty {
            do {
                let needsForceBranch = force || !worktree.isMergedIntoMain
                try await runner.deleteBranch(
                    at: primaryCtx.mainPath,
                    name: worktree.info.branch,
                    force: needsForceBranch
                )
            } catch {
                branchWarning = "Worktree 已删除，但分支「\(worktree.info.branch)」删除失败：\(error.localizedDescription)"
            }
        }

        if let matchedRepoID {
            let removedProjectKey = repos.first(where: { $0.id == matchedRepoID }).map { projectKey(for: $0) }
            commitDraftsByRepoID.removeValue(forKey: matchedRepoID)
            runConfigurationsByRepo.removeValue(forKey: matchedRepoID)
            selectedRunConfigIDByRepo.removeValue(forKey: matchedRepoID)
            projectKeyCacheByRepoID.removeValue(forKey: matchedRepoID)
            lastLoadedRunConfigSignatureByRepoID.removeValue(forKey: matchedRepoID)
            repos.removeAll { $0.id == matchedRepoID }
            if let pKey = removedProjectKey {
                let remainingProjectKeys = Set(repos.map { projectKey(for: $0) })
                if !remainingProjectKeys.contains(pKey) {
                    excludedVersionPathsByRepoID.removeValue(forKey: pKey)
                    persistExcludedVersionPaths()
                }
            }
            persistRepoPaths()
        }

        await refreshActiveRepo(forceReloadLog: false)
        await loadWorktreeStatuses()
        await loadBranches()

        if let branchWarning {
            statusBanner = branchWarning
        } else if deleteLocalBranch && !worktree.info.isDetached {
            statusBanner = "已删除 Worktree「\(worktree.displayName)」及本地分支「\(worktree.info.branch)」"
        } else {
            statusBanner = "已删除 Worktree「\(worktree.displayName)」"
        }
        return true
    }

    func pruneWorktrees() async {
        guard let repo = activeRepo, repo.isGitRepo, !isWorktreeOperating else { return }
        isWorktreeOperating = true
        clearError()
        defer { isWorktreeOperating = false }

        let runner = gitRunner(for: repo)
        let worktrees = await runner.listWorktrees(at: repo.path)
        let primaryCtx = resolvePrimaryRepoContext(for: repo, worktrees: worktrees)

        do {
            try await runner.pruneWorktrees(at: primaryCtx.mainPath)
            let survivingNorms = Set(await runner.listWorktrees(at: primaryCtx.mainPath).map { WorktreePathHelper.normalizePath($0.path) })
            let removedRepos = repos.filter {
                $0.isWorktree &&
                $0.sshHost == repo.sshHost &&
                $0.parentRepoPath == primaryCtx.mainRepoID &&
                !survivingNorms.contains(WorktreePathHelper.normalizePath($0.path))
            }
            let removedIDs = removedRepos.map(\.id)
            let removedProjectKeys = Set(removedRepos.map { projectKey(for: $0) })
            for id in removedIDs {
                terminalManager.closeAllTabs(for: id)
                commitDraftsByRepoID.removeValue(forKey: id)
                runConfigurationsByRepo.removeValue(forKey: id)
                selectedRunConfigIDByRepo.removeValue(forKey: id)
                projectKeyCacheByRepoID.removeValue(forKey: id)
                lastLoadedRunConfigSignatureByRepoID.removeValue(forKey: id)
            }
            if !removedIDs.isEmpty {
                let removedSet = Set(removedIDs)
                repos.removeAll { removedSet.contains($0.id) }
                let remainingProjectKeys = Set(repos.map { projectKey(for: $0) })
                var removedAnyExcluded = false
                for pKey in removedProjectKeys where !remainingProjectKeys.contains(pKey) {
                    if excludedVersionPathsByRepoID.removeValue(forKey: pKey) != nil {
                        removedAnyExcluded = true
                    }
                }
                if removedAnyExcluded {
                    persistExcludedVersionPaths()
                }
                persistRepoPaths()
            }
            await loadWorktreeStatuses()
            await loadBranches()
            statusBanner = "已清理失效的 Worktree 引用"
        } catch {
            reportError(error, title: "清理失效 Worktree 失败")
        }
    }

    func fetchActiveRepo() async {
        guard let repo = activeRepo, repo.isGitRepo, !isRemoteOperating else { return }
        isRemoteOperating = true
        clearError()
        statusBanner = "正在 Fetch..."
        defer { isRemoteOperating = false }
        do {
            try await gitRunner(for: repo).fetch(at: repo.path)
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
            try await gitRunner(for: repo).pull(at: repo.path)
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
            try await gitRunner(for: repo).push(at: repo.path)
            statusBanner = "Push 完成"
            await refreshActiveRepo(forceReloadLog: false)
        } catch {
            statusBanner = nil
            reportError(error, title: "Push 失败")
        }
    }

    // MARK: - Working Tree & Commit Actions

    private func persistExcludedVersionPaths() {
        let encodedDict = excludedVersionPathsByRepoID
            .filter { !$0.value.isEmpty }
            .mapValues { Array($0).sorted() }
        if encodedDict.isEmpty {
            repoDefaults.removeObject(forKey: excludedVersionPathsDefaultsKey)
        } else if let data = try? JSONEncoder().encode(encodedDict) {
            repoDefaults.set(data, forKey: excludedVersionPathsDefaultsKey)
        }
        onSharedPreferencesDidChange?(self)
    }

    private func isPureUnversioned(_ file: FileChange, excluded: Set<String>) -> Bool {
        file.status == .untracked && excluded.contains(file.path)
    }

    func toggleFileCheck(path: String) {
        guard let idx = workingChanges.firstIndex(where: { $0.path == path }) else { return }
        if isPureUnversioned(workingChanges[idx], excluded: excludedVersionPaths) {
            workingChanges[idx].isChecked = false
            return
        }
        workingChanges[idx].isChecked.toggle()
    }

    func setPathsChecked(_ paths: [String], checked: Bool) {
        let pathSet = Set(paths)
        let excluded = excludedVersionPaths
        for idx in workingChanges.indices where pathSet.contains(workingChanges[idx].path) {
            workingChanges[idx].isChecked = isPureUnversioned(workingChanges[idx], excluded: excluded) ? false : checked
        }
    }

    func setAllChecked(_ checked: Bool) {
        activeSessionFilterTitle = nil
        let excluded = excludedVersionPaths
        for idx in workingChanges.indices {
            workingChanges[idx].isChecked = isPureUnversioned(workingChanges[idx], excluded: excluded) ? false : checked
        }
    }

    func scheduleBackgroundSessionScanIfNeeded() {
        guard !isBatchCommittingBySession else { return }
        sessionFilterBackgroundTask?.cancel()
        sessionFilterBackgroundTask = nil

        guard let repo = activeRepo, repo.isGitRepo, !repo.isRemote else {
            sessionFilterMatches = []
            lastSessionScanSignature = nil
            lastSessionScanAt = nil
            return
        }

        let dirtyPaths = Set(committableWorkingChanges.map(\.path))
        guard !dirtyPaths.isEmpty else {
            sessionFilterMatches = []
            lastSessionScanSignature = nil
            lastSessionScanAt = nil
            return
        }

        let signature = SessionScanSignature(
            repoID: repo.id,
            headHash: lastKnownHeadHash ?? "",
            dirtyPaths: dirtyPaths
        )
        if lastSessionScanSignature == signature,
           !sessionFilterMatches.isEmpty,
           let lastScan = lastSessionScanAt,
           Date().timeIntervalSince(lastScan) < Self.backgroundSessionScanCooldownSeconds {
            return
        }

        sessionFilterBackgroundTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled, let self else { return }
            await self.scanSessionsForWorkingChanges(showLoadingIndicator: false)
        }
    }

    func scanSessionsForWorkingChanges(showLoadingIndicator: Bool = true) async {
        guard let repo = activeRepo, repo.isGitRepo, !repo.isRemote else {
            sessionFilterScanTask?.cancel()
            sessionFilterScanTask = nil
            inFlightSessionScanSignature = nil
            sessionFilterScanGeneration += 1
            sessionFilterMatches = []
            lastSessionScanSignature = nil
            lastSessionScanAt = nil
            isScanningSessionFilter = false
            return
        }

        let committable = committableWorkingChanges
        let dirtyPaths = Set(committable.map(\.path))
        guard !dirtyPaths.isEmpty else {
            sessionFilterScanTask?.cancel()
            sessionFilterScanTask = nil
            inFlightSessionScanSignature = nil
            sessionFilterScanGeneration += 1
            sessionFilterMatches = []
            lastSessionScanSignature = nil
            lastSessionScanAt = nil
            isScanningSessionFilter = false
            return
        }

        let repoID = repo.id
        let repoPath = repo.path
        let headHashSnapshot = lastKnownHeadHash ?? ""
        let signature = SessionScanSignature(
            repoID: repoID,
            headHash: headHashSnapshot,
            dirtyPaths: dirtyPaths
        )

        if let existingTask = sessionFilterScanTask,
           inFlightSessionScanSignature == signature,
           !existingTask.isCancelled {
            if showLoadingIndicator || sessionFilterMatches.isEmpty {
                isScanningSessionFilter = true
            }
            await existingTask.value
            return
        }

        sessionFilterScanTask?.cancel()
        sessionFilterScanTask = nil
        sessionFilterScanGeneration += 1
        let gen = sessionFilterScanGeneration
        inFlightSessionScanSignature = signature

        let trackedDirtyPaths = Set(committable.filter { $0.status != .untracked }.map(\.path))
        let runner = gitRunner(for: repo)
        let store = agentSessionStore
        isScanningSessionFilter = showLoadingIndicator || sessionFilterMatches.isEmpty

        let task = Task { [weak self] in
            let sinceByRelativePath = await runner.lastCommitDates(
                at: repoPath,
                forTrackedPaths: trackedDirtyPaths
            )
            guard !Task.isCancelled else { return }
            let result = await store.scanMatchingSessionsDetailed(
                directory: repoPath,
                dirtyRelativePaths: dirtyPaths,
                since: nil,
                sinceByRelativePath: sinceByRelativePath
            )
            guard !Task.isCancelled else { return }
            guard let self,
                  self.activeRepoID == repoID,
                  self.sessionFilterScanGeneration == gen else { return }

            let mergedMatches: [SessionFileMatch]
            if result.failedProviderIDs.isEmpty {
                mergedMatches = result.matches
            } else {
                var combined = result.matches
                var existingIDs = Set(combined.map(\.id))
                for cached in self.sessionFilterMatches {
                    let belongsToFailedProvider =
                        result.failedProviderIDs.contains(cached.session.source.rawValue) ||
                        result.failedProviderIDs.contains(where: { cached.session.id.hasPrefix("\($0):") })
                    guard belongsToFailedProvider, !existingIDs.contains(cached.id) else {
                        continue
                    }
                    let intersected = cached.matchedPaths.intersection(dirtyPaths)
                    guard !intersected.isEmpty else { continue }
                    combined.append(
                        SessionFileMatch(
                            session: cached.session,
                            providerDisplayName: cached.providerDisplayName,
                            matchedPaths: intersected,
                            overlappingPaths: []
                        )
                    )
                    existingIDs.insert(cached.id)
                }

                var pathFrequency: [String: Int] = [:]
                for match in combined {
                    for path in match.matchedPaths {
                        pathFrequency[path, default: 0] += 1
                    }
                }

                mergedMatches = combined.map { match in
                    let overlaps = match.matchedPaths.filter { (pathFrequency[$0] ?? 0) > 1 }
                    return SessionFileMatch(
                        session: match.session,
                        providerDisplayName: match.providerDisplayName,
                        matchedPaths: match.matchedPaths,
                        overlappingPaths: overlaps
                    )
                }.sorted { lhs, rhs in
                    if lhs.session.updatedAt != rhs.session.updatedAt {
                        return lhs.session.updatedAt > rhs.session.updatedAt
                    }
                    if lhs.matchedCount != rhs.matchedCount {
                        return lhs.matchedCount > rhs.matchedCount
                    }
                    return lhs.id < rhs.id
                }
            }

            self.sessionFilterMatches = mergedMatches
            if result.failedProviderIDs.isEmpty {
                self.lastSessionScanSignature = signature
                self.lastSessionScanAt = Date()
            }
            self.isScanningSessionFilter = false
            self.sessionFilterScanTask = nil
            self.inFlightSessionScanSignature = nil
        }
        sessionFilterScanTask = task
        await task.value
    }

    func applySessionFilter(_ match: SessionFileMatch) {
        let excluded = excludedVersionPaths
        var checkedCount = 0
        for idx in workingChanges.indices {
            let file = workingChanges[idx]
            if isPureUnversioned(file, excluded: excluded) {
                workingChanges[idx].isChecked = false
            } else {
                let shouldCheck = match.matchedPaths.contains(file.path)
                workingChanges[idx].isChecked = shouldCheck
                if shouldCheck {
                    checkedCount += 1
                }
            }
        }

        activeSessionFilterTitle = match.session.title
        if !match.overlappingPaths.isEmpty {
            statusBanner = "已按会话「\(match.session.title)」勾选 \(checkedCount) 个文件（含 \(match.overlappingCount) 个多会话重叠文件，请注意复核）"
        } else {
            statusBanner = "已按会话「\(match.session.title)」勾选 \(checkedCount) 个文件"
        }
    }

    func applyUnattributedFilesFilter() {
        let targetPaths = unattributedWorkingPaths
        let excluded = excludedVersionPaths
        var checkedCount = 0
        for idx in workingChanges.indices {
            let file = workingChanges[idx]
            if isPureUnversioned(file, excluded: excluded) {
                workingChanges[idx].isChecked = false
            } else {
                let shouldCheck = targetPaths.contains(file.path)
                workingChanges[idx].isChecked = shouldCheck
                if shouldCheck {
                    checkedCount += 1
                }
            }
        }
        activeSessionFilterTitle = nil
        statusBanner = "已勾选 \(checkedCount) 个未归属文件"
    }

    func startSequentialCommitBySessions() {
        guard !isBatchCommittingBySession else { return }
        batchCommitTask = Task { [weak self] in
            guard let self else { return 0 }
            return await self.performSequentialCommitBySessions()
        }
    }

    func cancelSequentialCommitBySessions() {
        isBatchCommitCancelRequested = true
        batchCommitTask?.cancel()
        if isGeneratingCommitMessage {
            cancelGenerateCommitMessage()
        }
    }

    /// Sequentially generates commit messages and commits uncommitted files grouped by each matched session
    /// (ordered chronologically from earliest session to latest).
    @discardableResult
    func performSequentialCommitBySessions() async -> Int {
        guard let repo = activeRepo,
              repo.isGitRepo,
              !repo.isRemote,
              !isCommitting,
              !isGeneratingCommitMessage,
              !isBatchCommittingBySession,
              !hasMergeConflicts else {
            return 0
        }

        if !agentConfig.isHeadlessConfigured {
            showSettingsSheet = true
            statusBanner = "请先在「设置 → Agent 集成」中配置无头 Agent CLI，才能按 Session 自动生成提交信息并依次提交"
            return 0
        }

        // Refresh once if no matches cached yet.
        if sessionFilterMatches.isEmpty {
            await scanSessionsForWorkingChanges(showLoadingIndicator: false)
        }
        let queue = sessionFilterMatches.sorted { lhs, rhs in
            if lhs.session.updatedAt != rhs.session.updatedAt {
                return lhs.session.updatedAt < rhs.session.updatedAt
            }
            return lhs.id < rhs.id
        }
        guard !queue.isEmpty else {
            statusBanner = "未检测到关联的 Session"
            return 0
        }

        let repoID = repo.id
        let repoPath = repo.path
        let total = queue.count
        var committedCount = 0
        var wasCancelled = false

        isBatchCommitCancelRequested = false
        isBatchCommittingBySession = true
        isCommitting = true
        defer {
            batchCommitProgress = nil
            isBatchCommitCancelRequested = false
            batchCommitTask = nil
            isCommitting = false
            isBatchCommittingBySession = false
        }

        clearError()

        for (index, match) in queue.enumerated() {
            guard activeRepoID == repoID else { break }
            if Task.isCancelled || isBatchCommitCancelRequested {
                wasCancelled = true
                statusBanner = committedCount > 0
                    ? "已取消按 Session 依次提交（已完成 \(committedCount)/\(total)）"
                    : "已取消按 Session 依次提交"
                break
            }

            let excluded = excludedVersionPaths
            let targetFiles = workingChanges.filter {
                !isPureUnversioned($0, excluded: excluded) && match.matchedPaths.contains($0.path)
            }
            guard !targetFiles.isEmpty else {
                continue
            }

            // Visually select the current session's files so progress is clear.
            let targetPathSet = Set(targetFiles.map(\.path))
            for idx in workingChanges.indices {
                let file = workingChanges[idx]
                workingChanges[idx].isChecked = !isPureUnversioned(file, excluded: excluded) && targetPathSet.contains(file.path)
            }
            activeSessionFilterTitle = match.session.title
            isAmend = false

            let stepLabel = "(\(index + 1)/\(total))"
            batchCommitProgress = BatchSessionCommitProgress(
                currentStep: index + 1,
                totalSteps: total,
                sessionTitle: match.session.title,
                sessionSource: match.session.source,
                fileCount: targetFiles.count,
                phase: .generatingMessage,
                completedCount: committedCount
            )
            let messageToCommit: String
            do {
                let generated = try await runCommitMessageGeneration(
                    repoID: repoID,
                    repoPath: repoPath,
                    checkedFiles: targetFiles,
                    amend: false,
                    config: agentConfig,
                    statusText: "正在按 Session 提交 \(stepLabel)：生成「\(match.session.title)」提交信息..."
                )
                let trimmed = generated.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else {
                    throw AgentBridgeError.emptyOutput
                }
                commitMessage = generated
                messageToCommit = generated
            } catch is CancellationError {
                wasCancelled = true
                statusBanner = committedCount > 0
                    ? "已取消按 Session 依次提交（已完成 \(committedCount)/\(total)）"
                    : "已取消按 Session 依次提交"
                break
            } catch {
                if case AgentBridgeError.cancelled = error {
                    wasCancelled = true
                    statusBanner = committedCount > 0
                        ? "已取消按 Session 依次提交（已完成 \(committedCount)/\(total)）"
                        : "已取消按 Session 依次提交"
                    break
                }
                if isBatchCommitCancelRequested || Task.isCancelled {
                    wasCancelled = true
                    statusBanner = committedCount > 0
                        ? "已取消按 Session 依次提交（已完成 \(committedCount)/\(total)）"
                        : "已取消按 Session 依次提交"
                    break
                }
                guard activeRepoID == repoID else { return committedCount }
                statusBanner = nil
                reportError(error, title: "按 Session 依次提交中断（已完成 \(committedCount)/\(total)）")
                if committedCount > 0 {
                    lastSessionScanSignature = nil
                    lastSessionScanAt = nil
                    await scanSessionsForWorkingChanges(showLoadingIndicator: false)
                }
                return committedCount
            }

            guard activeRepoID == repoID else { return committedCount }
            if Task.isCancelled || isBatchCommitCancelRequested {
                wasCancelled = true
                statusBanner = committedCount > 0
                    ? "已取消按 Session 依次提交（已完成 \(committedCount)/\(total)）"
                    : "已取消按 Session 依次提交"
                break
            }

            let filesToAdd = targetFiles.filter { !($0.status == .deleted && $0.hasUntrackedLocalCopy) }.map(\.path)
            let filesToRemoveCached = targetFiles.filter { $0.status == .deleted && $0.hasUntrackedLocalCopy }.map(\.path)
            let uncheckedCachedDeletions = workingChanges.filter {
                !$0.isChecked && $0.status == .deleted && $0.hasUntrackedLocalCopy
            }.map(\.path)

            batchCommitProgress = BatchSessionCommitProgress(
                currentStep: index + 1,
                totalSteps: total,
                sessionTitle: match.session.title,
                sessionSource: match.session.source,
                fileCount: targetFiles.count,
                phase: .committing,
                completedCount: committedCount
            )
            statusBanner = "正在按 Session 提交 \(stepLabel)：提交「\(match.session.title)」..."

            do {
                try await gitRunner(for: repo).commit(
                    at: repoPath,
                    files: filesToAdd,
                    removeCachedFiles: filesToRemoveCached,
                    uncheckedCachedDeletions: uncheckedCachedDeletions,
                    message: messageToCommit,
                    amend: false
                )
                commitMessage = ""
                isAmend = false
                commitDraftsByRepoID.removeValue(forKey: repoID)
                committedCount += 1
                await refreshActiveRepo(forceReloadLog: true)
            } catch {
                guard activeRepoID == repoID else { return committedCount }
                statusBanner = nil
                reportError(error, title: "按 Session 依次提交失败（已完成 \(committedCount)/\(total)）")
                if committedCount > 0 {
                    lastSessionScanSignature = nil
                    lastSessionScanAt = nil
                    await scanSessionsForWorkingChanges(showLoadingIndicator: false)
                }
                return committedCount
            }
        }

        guard activeRepoID == repoID else { return committedCount }

        activeSessionFilterTitle = nil
        lastSessionScanSignature = nil
        lastSessionScanAt = nil
        await scanSessionsForWorkingChanges(showLoadingIndicator: false)

        if wasCancelled {
            return committedCount
        }

        if committedCount > 0 {
            fireGitEventTriggers(isCommit: true)
            let remainingCount = committableWorkingChanges.count
            if remainingCount > 0 {
                statusBanner = "已按 Session 依次完成 \(committedCount) 次提交（工作区仍有 \(remainingCount) 个未归属文件待处理）"
            } else {
                statusBanner = "已按 Session 依次完成 \(committedCount) 次提交"
            }
        } else {
            statusBanner = "没有可按 Session 提交的未提交文件"
        }

        return committedCount
    }

    func moveWorkingFiles(
        _ paths: [String],
        from sourceZone: WorkingFileZone,
        to targetZone: WorkingFileZone
    ) async {
        guard let repo = activeRepo,
              repo.isGitRepo,
              sourceZone != targetZone,
              !paths.isEmpty else { return }

        let repoID = repo.id
        let pKey = projectKey(for: repo)
        let repoPath = repo.path
        let runner = gitRunner(for: repo)

        var seen = Set<String>()
        let uniquePaths = paths.filter { seen.insert($0).inserted }
        let changesByPath = Dictionary(uniqueKeysWithValues: workingChanges.map { ($0.path, $0) })
        let targetFiles = uniquePaths.compactMap { changesByPath[$0] }
        guard !targetFiles.isEmpty else { return }

        do {
            switch targetZone {
            case .unversioned:
                if sourceZone == .untracked {
                    var excluded = excludedVersionPathsByRepoID[pKey] ?? []
                    for file in targetFiles {
                        excluded.insert(file.path)
                    }
                    excludedVersionPathsByRepoID[pKey] = excluded
                    persistExcludedVersionPaths()
                    for idx in workingChanges.indices where seen.contains(workingChanges[idx].path) {
                        if workingChanges[idx].status == .untracked {
                            workingChanges[idx].isChecked = false
                        }
                    }
                    if let idx = repos.firstIndex(where: { $0.id == repoID }) {
                        repos[idx].dirtyCount = workingChanges.filter { !isPureUnversioned($0, excluded: excluded) }.count
                    }
                    statusBanner = targetFiles.count == 1
                        ? "已将 \(targetFiles[0].fileName) 移至「不进行版本管理的文件」"
                        : "已将 \(targetFiles.count) 个文件移至「不进行版本管理的文件」"
                    if case let .workingFile(activeFile) = diffTarget,
                       seen.contains(activeFile.path),
                       !hasUnsavedDiffEdits {
                        await openWorkingDiff(
                            for: activeFile,
                            preferredMode: nil,
                            openAsSourceTab: activeWorkspaceTab?.kind == .sourceFile,
                            autoScrollToDiff: false,
                            activateTab: false
                        )
                    }
                } else {
                    let addedPaths = targetFiles.filter { $0.status == .added }.map(\.path)
                    let trackedInHeadPaths = targetFiles.filter {
                        $0.status != .untracked &&
                        $0.status != .added &&
                        !($0.status == .deleted && $0.hasUntrackedLocalCopy)
                    }.map(\.path)

                    if !addedPaths.isEmpty {
                        try await runner.unstageFiles(at: repoPath, paths: addedPaths)
                    }
                    if !trackedInHeadPaths.isEmpty {
                        try await runner.removeFromIndexCached(at: repoPath, paths: trackedInHeadPaths)
                    }

                    var excluded = excludedVersionPathsByRepoID[pKey] ?? []
                    for file in targetFiles {
                        excluded.insert(file.path)
                    }
                    excludedVersionPathsByRepoID[pKey] = excluded
                    persistExcludedVersionPaths()

                    await refreshWorkingStatusOnly()
                    statusBanner = !trackedInHeadPaths.isEmpty
                        ? "已移至「不进行版本管理的文件」，下次提交将从版本库删除并保留本地文件"
                        : "已移至「不进行版本管理的文件」"
                }

            case .untracked:
                if sourceZone == .unversioned {
                    if var excluded = excludedVersionPathsByRepoID[pKey] {
                        for file in targetFiles {
                            excluded.remove(file.path)
                        }
                        if excluded.isEmpty {
                            excludedVersionPathsByRepoID.removeValue(forKey: pKey)
                        } else {
                            excludedVersionPathsByRepoID[pKey] = excluded
                        }
                        persistExcludedVersionPaths()
                        if let idx = repos.firstIndex(where: { $0.id == repoID }) {
                            repos[idx].dirtyCount = workingChanges.filter { !isPureUnversioned($0, excluded: excluded) }.count
                        }
                    }
                    statusBanner = targetFiles.count == 1
                        ? "已将 \(targetFiles[0].fileName) 移至「未进行版本管理的文件」"
                        : "已将 \(targetFiles.count) 个文件移至「未进行版本管理的文件」"
                    if case let .workingFile(activeFile) = diffTarget,
                       seen.contains(activeFile.path),
                       !hasUnsavedDiffEdits {
                        await openWorkingDiff(
                            for: activeFile,
                            preferredMode: nil,
                            openAsSourceTab: activeWorkspaceTab?.kind == .sourceFile,
                            autoScrollToDiff: false,
                            activateTab: false
                        )
                    }
                } else {
                    if var excluded = excludedVersionPathsByRepoID[pKey] {
                        for file in targetFiles {
                            excluded.remove(file.path)
                        }
                        if excluded.isEmpty {
                            excludedVersionPathsByRepoID.removeValue(forKey: pKey)
                        } else {
                            excludedVersionPathsByRepoID[pKey] = excluded
                        }
                        persistExcludedVersionPaths()
                    }
                    let addedPaths = targetFiles.filter { $0.status == .added }.map(\.path)
                    let trackedInHeadPaths = targetFiles.filter {
                        $0.status != .untracked &&
                        $0.status != .added &&
                        !($0.status == .deleted && $0.hasUntrackedLocalCopy)
                    }.map(\.path)

                    if !addedPaths.isEmpty {
                        try await runner.unstageFiles(at: repoPath, paths: addedPaths)
                    }
                    if !trackedInHeadPaths.isEmpty {
                        try await runner.removeFromIndexCached(at: repoPath, paths: trackedInHeadPaths)
                    }
                    await refreshWorkingStatusOnly()
                    statusBanner = !trackedInHeadPaths.isEmpty
                        ? "已移至「未进行版本管理的文件」，下次提交将从版本库删除并保留本地文件"
                        : "已移至「未进行版本管理的文件」"
                }

            case .tracked:
                if var excluded = excludedVersionPathsByRepoID[pKey] {
                    for file in targetFiles {
                        excluded.remove(file.path)
                    }
                    if excluded.isEmpty {
                        excludedVersionPathsByRepoID.removeValue(forKey: pKey)
                    } else {
                        excludedVersionPathsByRepoID[pKey] = excluded
                    }
                    persistExcludedVersionPaths()
                }
                let pathsToStage = targetFiles.map(\.path)
                try await runner.stageFiles(at: repoPath, paths: pathsToStage)
                await refreshWorkingStatusOnly()
                let stageSet = Set(pathsToStage)
                for idx in workingChanges.indices where stageSet.contains(workingChanges[idx].path) {
                    workingChanges[idx].isChecked = true
                }
                statusBanner = targetFiles.count == 1
                    ? "已将 \(targetFiles[0].fileName) 添加到「更改」"
                    : "已将 \(targetFiles.count) 个文件添加到「更改」"
            }
        } catch {
            reportError(error, title: "移动文件失败")
        }
    }

    func setAmend(_ enabled: Bool) {
        isAmend = enabled
        guard enabled,
              let repo = activeRepo,
              repo.isGitRepo,
              commitMessage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let repoID = repo.id
        let repoPath = repo.path
        let runner = gitRunner(for: repo)
        Task {
            if let latest = await runner.latestCommitMessage(at: repoPath),
               activeRepoID == repoID,
               isAmend,
               commitMessage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                commitMessage = latest
            }
        }
    }

    func saveAgentConfig(_ config: AgentConfig) {
        agentConfig = config
        config.save()
        statusBanner = "已保存 Agent 配置"
        onSharedPreferencesDidChange?(self)
    }

    func refreshAgentAvailability(autoSelectIfUnset: Bool = false) async {
        isDetectingAgents = true
        defer { isDetectingAgents = false }

        let detected = await AgentBridge.detectInstalledAgents()
        agentAvailability = detected

        if autoSelectIfUnset && !AgentConfig.hasSavedPreset() {
            let priority = AgentPreset.detectableCases
            if let first = priority.first(where: { detected[$0]?.isInstalled == true }) {
                var updated = agentConfig
                updated.preset = first
                agentConfig = updated
                updated.save()
            }
        }
    }

    func refreshAgentModels(for preset: AgentPreset, force: Bool = false) async {
        guard preset.supportsLiveModelDiscovery else {
            agentModelsByPreset[preset] = preset.staticSuggestedModels
            agentModelLoadErrors.removeValue(forKey: preset)
            return
        }
        if !force, let cached = agentModelsByPreset[preset], !cached.isEmpty {
            return
        }
        if loadingAgentModelsPresets.contains(preset) {
            return
        }

        loadingAgentModelsPresets.insert(preset)
        agentModelLoadErrors.removeValue(forKey: preset)
        defer { loadingAgentModelsPresets.remove(preset) }

        let commandPreview: String
        switch preset {
        case .antigravity: commandPreview = "agy models"
        case .opencode: commandPreview = "opencode models"
        default: commandPreview = preset.executableName ?? preset.title
        }
        let activityID = cliActivityStore.beginActivity(
            kind: .modelDiscovery,
            mode: .headless,
            title: "获取可用模型 · \(preset.title)",
            agentPreset: preset,
            command: commandPreview,
            workingDirectory: activeRepo?.path ?? NSHomeDirectory(),
            repoName: activeRepo?.name
        )

        let result = await AgentBridge.fetchAvailableModelsDetailed(for: preset)
        let outcome = result.outcome

        if let error = outcome.error {
            let status: CLIActivityStatus
            switch error {
            case .cancelled: status = .cancelled
            case .timeout: status = .timedOut
            default: status = .failed
            }
            cliActivityStore.finishActivity(
                id: activityID,
                status: status,
                command: outcome.command,
                summary: error.localizedDescription,
                exitCode: outcome.exitCode,
                stdout: outcome.stdout,
                stderr: outcome.stderr,
                errorMessage: error.localizedDescription
            )
            if case .cancelled = error { return }
            agentModelLoadErrors[preset] = error.localizedDescription
            return
        }

        cliActivityStore.finishActivity(
            id: activityID,
            status: .succeeded,
            command: outcome.command,
            summary: "获取到 \(result.models.count) 个模型",
            exitCode: outcome.exitCode,
            stdout: outcome.stdout,
            stderr: outcome.stderr
        )
        agentModelsByPreset[preset] = result.models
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

        let errorID = info.id
        let title = info.title
        let detail = info.detail
        let branch = activeRepo?.branch
        let repoPath = activeRepo?.path
        let hasRemotes = branches.contains { $0.isRemote }

        // Step 1: Deterministic offline rulebook first (instant, zero Agent invocation)
        if let matched = GitErrorRuleBook.match(
            title: title,
            detail: detail,
            currentBranch: branch,
            hasRemotes: hasRemotes
        ) {
            errorAnalysisFailure = nil
            errorAnalysisResult = matched.markdown + "\n\n---\n_由本地规则离线诊断_"
            return
        }

        // Step 2: Build prompt for Agent CLI
        let config = agentConfig
        let prompt = AgentPromptBuilder.buildErrorAnalysisPrompt(
            title: title,
            detail: detail,
            branch: branch,
            repoPath: repoPath,
            config: config
        )

        // Step 3: Copy-prompt fallback when no Agent CLI is configured
        guard config.isHeadlessConfigured else {
            copyTextToPasteboard(prompt)
            errorAnalysisFailure = nil
            errorAnalysisResult = "未配置 Agent CLI，已将报错分析 Prompt 复制到剪贴板，可直接粘贴给任意 Agent。也可在「设置 → Agent 集成」中配置本机 Agent CLI。"
            statusBanner = "已复制报错分析 Prompt"
            return
        }

        isAnalyzingError = true
        errorAnalysisResult = nil
        errorAnalysisFailure = nil
        let customHandler = self.customErrorAnalysisHandler
        let bridge = self.agentBridge
        let workDir = repoPath ?? NSHomeDirectory()
        let repoName = activeRepo?.name
        let extraEnv = makeAgentBridgeEnv(for: workDir)
        let commandPreview = Self.previewHeadlessCommand(for: config, taskKind: .errorAnalysis)
        let activityID = cliActivityStore.beginActivity(
            kind: .errorAnalysis,
            mode: .headless,
            title: "报错解释 · \(title)",
            agentPreset: config.preset,
            model: config.effectiveModel(for: .errorAnalysis),
            command: commandPreview,
            workingDirectory: workDir,
            repoName: repoName,
            prompt: prompt
        )

        analyzeErrorTask = Task { [weak self] in
            guard let self else { return }
            defer {
                self.isAnalyzingError = false
                self.analyzeErrorTask = nil
            }
            if let customHandler {
                do {
                    let analysis = try await customHandler(prompt, workDir, config)
                    try Task.checkCancellation()
                    let summary = Self.firstLineSummary(from: analysis)
                    self.cliActivityStore.finishActivity(
                        id: activityID,
                        status: .succeeded,
                        summary: summary,
                        exitCode: 0,
                        stdout: analysis
                    )
                    guard self.errorInfo?.id == errorID else { return }
                    self.errorAnalysisResult = analysis
                } catch is CancellationError {
                    self.cliActivityStore.finishActivity(
                        id: activityID,
                        status: .cancelled,
                        summary: "已取消报错分析"
                    )
                } catch let error as AgentBridgeError {
                    let status: CLIActivityStatus
                    switch error {
                    case .cancelled: status = .cancelled
                    case .timeout: status = .timedOut
                    default: status = .failed
                    }
                    self.cliActivityStore.finishActivity(
                        id: activityID,
                        status: status,
                        summary: error.localizedDescription,
                        errorMessage: error.localizedDescription
                    )
                    if case .cancelled = error { return }
                    guard self.errorInfo?.id == errorID else { return }
                    self.errorAnalysisFailure = error.localizedDescription
                } catch {
                    self.cliActivityStore.finishActivity(
                        id: activityID,
                        status: .failed,
                        summary: error.localizedDescription,
                        errorMessage: error.localizedDescription
                    )
                    guard self.errorInfo?.id == errorID else { return }
                    self.errorAnalysisFailure = error.localizedDescription
                }
                return
            }

            let outcome = await bridge.runHeadlessDetailed(
                prompt: prompt,
                workingDirectory: workDir,
                config: config,
                taskKind: .errorAnalysis,
                extraEnv: extraEnv
            )
            if let error = outcome.error {
                let status: CLIActivityStatus
                switch error {
                case .cancelled: status = .cancelled
                case .timeout: status = .timedOut
                default: status = .failed
                }
                self.cliActivityStore.finishActivity(
                    id: activityID,
                    status: status,
                    command: outcome.command,
                    summary: error.localizedDescription,
                    exitCode: outcome.exitCode,
                    stdout: outcome.stdout,
                    stderr: outcome.stderr,
                    errorMessage: error.localizedDescription
                )
                if case .cancelled = error { return }
                guard self.errorInfo?.id == errorID else { return }
                self.errorAnalysisFailure = error.localizedDescription
                return
            }

            let analysis = outcome.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
            self.cliActivityStore.finishActivity(
                id: activityID,
                status: .succeeded,
                command: outcome.command,
                summary: Self.firstLineSummary(from: analysis),
                exitCode: outcome.exitCode,
                stdout: outcome.stdout,
                stderr: outcome.stderr
            )
            guard !Task.isCancelled, self.errorInfo?.id == errorID else { return }
            self.errorAnalysisResult = analysis
        }
    }

    func cancelGenerateCommitMessage() {
        generateMessageTask?.cancel()
        generateMessageTask = nil
        isGeneratingCommitMessage = false
        statusBanner = "已取消生成"
    }

    private func runCommitMessageGeneration(
        repoID: String,
        repoPath: String,
        checkedFiles: [FileChange],
        amend: Bool,
        config: AgentConfig,
        statusText: String,
        streamToCommitBox: Bool = false
    ) async throws -> String {
        isGeneratingCommitMessage = true
        clearError()
        statusBanner = statusText

        let repoName = repos.first(where: { $0.id == repoID })?.name
        let sshHost = repos.first(where: { $0.id == repoID })?.sshHost
        let git = self.git.scoped(to: sshHost)
        let customHandler = self.customCommitMessageGenerateHandler
        let bridge = self.agentBridge
        let sessionTitleContext = self.activeSessionFilterTitle?.trimmingCharacters(in: .whitespacesAndNewlines)
        let task = Task<String, Error> { [weak self] in
            let context = try await git.commitDiffContext(
                at: repoPath,
                files: checkedFiles,
                amend: amend
            )
            try Task.checkCancellation()
            let diffWithContext: String
            if let sessionTitleContext, !sessionTitleContext.isEmpty {
                diffWithContext = "[Session Context] Changes filtered from agent session: \(sessionTitleContext)\n\n\(context.diffText)"
            } else {
                diffWithContext = context.diffText
            }
            let prompt = AgentPromptBuilder.buildCommitMessagePrompt(
                diffContext: diffWithContext,
                amendMessage: context.previousMessage,
                config: config
            )
            let commandPreview = Self.previewHeadlessCommand(for: config, taskKind: .commitMessage)
            let activityID = self?.cliActivityStore.beginActivity(
                kind: .commitMessage,
                mode: .headless,
                title: amend ? "生成提交信息（Amend）" : "生成提交信息",
                agentPreset: config.preset,
                model: config.effectiveModel(for: .commitMessage),
                command: commandPreview,
                workingDirectory: repoPath,
                repoName: repoName,
                prompt: prompt
            )

            if let customHandler {
                do {
                    let generated = try await customHandler(
                        diffWithContext,
                        repoPath,
                        config,
                        context.previousMessage
                    )
                    try Task.checkCancellation()
                    if let activityID {
                        self?.cliActivityStore.finishActivity(
                            id: activityID,
                            status: .succeeded,
                            summary: Self.firstLineSummary(from: generated),
                            exitCode: 0,
                            stdout: generated
                        )
                    }
                    return generated
                } catch is CancellationError {
                    if let activityID {
                        self?.cliActivityStore.finishActivity(
                            id: activityID,
                            status: .cancelled,
                            summary: "已取消生成提交信息"
                        )
                    }
                    throw CancellationError()
                } catch let error as AgentBridgeError {
                    if let activityID {
                        let status: CLIActivityStatus
                        switch error {
                        case .cancelled: status = .cancelled
                        case .timeout: status = .timedOut
                        default: status = .failed
                        }
                        self?.cliActivityStore.finishActivity(
                            id: activityID,
                            status: status,
                            summary: error.localizedDescription,
                            errorMessage: error.localizedDescription
                        )
                    }
                    if case .cancelled = error {
                        throw CancellationError()
                    }
                    throw error
                } catch {
                    if let activityID {
                        self?.cliActivityStore.finishActivity(
                            id: activityID,
                            status: .failed,
                            summary: error.localizedDescription,
                            errorMessage: error.localizedDescription
                        )
                    }
                    throw error
                }
            }

            let extraEnv = self?.makeAgentBridgeEnv(for: repoPath) ?? [
                IPCProtocol.envRepoKey: repoPath,
                IPCProtocol.envRequestIDKey: UUID().uuidString
            ]
            var streamCallback: (@Sendable (String) -> Void)?
            if streamToCommitBox {
                streamCallback = { [weak self] snapshot in
                    let cleaned = AgentPromptBuilder.sanitizeCommitMessage(snapshot)
                    guard !cleaned.isEmpty else { return }
                    Task { @MainActor [weak self] in
                        guard let self,
                              self.isGeneratingCommitMessage,
                              self.activeRepoID == repoID else { return }
                        self.commitMessage = cleaned
                    }
                }
            }
            let outcome = await bridge.runHeadlessDetailed(
                prompt: prompt,
                workingDirectory: repoPath,
                config: config,
                taskKind: .commitMessage,
                extraEnv: extraEnv,
                onOutputSnapshot: streamCallback
            )
            if let error = outcome.error {
                if let activityID {
                    let status: CLIActivityStatus
                    switch error {
                    case .cancelled: status = .cancelled
                    case .timeout: status = .timedOut
                    default: status = .failed
                    }
                    self?.cliActivityStore.finishActivity(
                        id: activityID,
                        status: status,
                        command: outcome.command,
                        summary: error.localizedDescription,
                        exitCode: outcome.exitCode,
                        stdout: outcome.stdout,
                        stderr: outcome.stderr,
                        errorMessage: error.localizedDescription
                    )
                }
                if case .cancelled = error {
                    throw CancellationError()
                }
                throw error
            }

            let sanitized = AgentPromptBuilder.sanitizeCommitMessage(
                outcome.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
            )
            if let activityID {
                self?.cliActivityStore.finishActivity(
                    id: activityID,
                    status: .succeeded,
                    command: outcome.command,
                    summary: Self.firstLineSummary(from: sanitized),
                    exitCode: outcome.exitCode,
                    stdout: outcome.stdout,
                    stderr: outcome.stderr
                )
            }
            try Task.checkCancellation()
            return sanitized
        }
        generateMessageTask = task

        defer {
            if generateMessageTask == task {
                generateMessageTask = nil
                isGeneratingCommitMessage = false
            }
        }

        let generated = try await task.value
        guard activeRepoID == repoID else {
            throw CancellationError()
        }
        return generated
    }

    func copyCommitMessagePrompt() {
        guard let repo = activeRepo else { return }
        let repoPath = repo.path
        let checkedFiles = workingChanges.filter(\.isChecked)
        let amend = isAmend
        let config = agentConfig
        let sessionTitle = activeSessionFilterTitle
        guard !checkedFiles.isEmpty || amend else {
            errorMessage = "请先勾选要提交的文件"
            return
        }
        let git = gitRunner(for: repo)
        Task { [weak self] in
            guard let self else { return }
            do {
                let context = try await git.commitDiffContext(
                    at: repoPath,
                    files: checkedFiles,
                    amend: amend
                )
                let prompt = AgentPromptBuilder.buildCommitMessagePrompt(
                    diffContext: context.diffText,
                    amendMessage: context.previousMessage,
                    sessionTitle: sessionTitle,
                    config: config
                )
                self.copyTextToPasteboard(prompt)
                self.statusBanner = "已复制提交信息 Prompt（可直接粘贴给任意 Agent）"
            } catch {
                self.reportError(error, title: "生成 Prompt 失败")
            }
        }
    }

    func generateCommitMessage() {
        if isGeneratingCommitMessage {
            cancelGenerateCommitMessage()
            return
        }
        guard let repo = activeRepo else { return }

        let repoID = repo.id
        let repoPath = repo.path
        let checkedFiles = workingChanges.filter(\.isChecked)
        let amend = isAmend
        let config = agentConfig
        let sessionTitle = activeSessionFilterTitle

        guard !checkedFiles.isEmpty || amend else {
            errorMessage = "请先勾选要提交的文件"
            return
        }

        if !config.isHeadlessConfigured {
            let git = gitRunner(for: repo)
            Task { [weak self] in
                guard let self else { return }
                do {
                    let context = try await git.commitDiffContext(
                        at: repoPath,
                        files: checkedFiles,
                        amend: amend
                    )
                    let prompt = AgentPromptBuilder.buildCommitMessagePrompt(
                        diffContext: context.diffText,
                        amendMessage: context.previousMessage,
                        sessionTitle: sessionTitle,
                        config: config
                    )
                    guard self.activeRepoID == repoID else { return }
                    self.copyTextToPasteboard(prompt)
                    self.statusBanner = "已复制提交信息 Prompt（可在设置 → Agent 集成中配置自动生成）"
                } catch {
                    guard self.activeRepoID == repoID else { return }
                    self.reportError(error, title: "生成 Prompt 失败")
                }
            }
            return
        }

        Task { [weak self] in
            guard let self else { return }
            do {
                let generated = try await self.runCommitMessageGeneration(
                    repoID: repoID,
                    repoPath: repoPath,
                    checkedFiles: checkedFiles,
                    amend: amend,
                    config: config,
                    statusText: "正在生成提交信息...",
                    streamToCommitBox: true
                )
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
        !isCommitting &&
        !isGeneratingCommitMessage &&
        !isBatchCommittingBySession &&
        (isAmend || workingChanges.contains(where: \.isChecked))
    }

    @discardableResult
    func performCommit() async -> Bool {
        guard let repo = activeRepo, canCommit else { return false }
        let repoID = repo.id
        let repoPath = repo.path
        let excluded = excludedVersionPaths
        let checkedFiles = workingChanges.filter { $0.isChecked && !isPureUnversioned($0, excluded: excluded) }
        let filesToAdd = checkedFiles.filter { !($0.status == .deleted && $0.hasUntrackedLocalCopy) }.map(\.path)
        let filesToRemoveCached = checkedFiles.filter { $0.status == .deleted && $0.hasUntrackedLocalCopy }.map(\.path)
        let uncheckedCachedDeletions = workingChanges.filter {
            !$0.isChecked && $0.status == .deleted && $0.hasUntrackedLocalCopy
        }.map(\.path)
        let amend = isAmend
        let messageToCommit: String

        isCommitting = true
        defer { isCommitting = false }

        if commitMessage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            if !agentConfig.isHeadlessConfigured {
                showSettingsSheet = true
                statusBanner = "请先输入提交信息，或在「设置 → Agent 集成」中配置自动生成"
                return false
            }

            do {
                let generated = try await runCommitMessageGeneration(
                    repoID: repoID,
                    repoPath: repoPath,
                    checkedFiles: checkedFiles,
                    amend: amend,
                    config: agentConfig,
                    statusText: "正在生成提交信息并提交...",
                    streamToCommitBox: true
                )
                let trimmed = generated.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else {
                    statusBanner = nil
                    reportError(AgentBridgeError.emptyOutput, title: "生成提交信息失败")
                    return false
                }
                commitMessage = generated
                messageToCommit = generated
            } catch is CancellationError {
                return false
            } catch {
                guard activeRepoID == repoID else { return false }
                statusBanner = nil
                reportError(error, title: "生成提交信息失败")
                return false
            }
        } else {
            messageToCommit = commitMessage
        }

        guard activeRepoID == repoID else { return false }

        do {
            try await gitRunner(for: repo).commit(
                at: repoPath,
                files: filesToAdd,
                removeCachedFiles: filesToRemoveCached,
                uncheckedCachedDeletions: uncheckedCachedDeletions,
                message: messageToCommit,
                amend: amend
            )
            commitMessage = ""
            isAmend = false
            activeSessionFilterTitle = nil
            sessionFilterMatches = []
            commitDraftsByRepoID.removeValue(forKey: repoID)
            statusBanner = "提交成功"
            await refreshActiveRepo(forceReloadLog: true)
            fireGitEventTriggers(isCommit: true)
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

    func confirmDiscardFile(_ file: FileChange? = nil) async {
        guard let targetFile = file ?? pendingDiscardFile else { return }
        pendingDiscardFile = nil
        await revertFile(targetFile)
    }

    func cancelDiscardFile() {
        pendingDiscardFile = nil
    }

    func requestUndoLastCommit(_ commit: CommitEntry) {
        pendingUndoLastCommit = commit
    }

    func confirmUndoLastCommit(_ commit: CommitEntry? = nil) async {
        guard let repo = activeRepo, (commit ?? pendingUndoLastCommit) != nil else { return }
        pendingUndoLastCommit = nil
        clearError()
        do {
            let restoredMessage = try await gitRunner(for: repo).undoLastCommitSoft(at: repo.path)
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

    // MARK: - Cherry-Pick

    func requestCherryPick(_ commit: CommitEntry, noCommit: Bool = false) {
        pendingCherryPick = PendingCherryPick(
            commitHash: commit.hash,
            shortHash: commit.shortHash,
            subject: commit.subject,
            isMergeCommit: commit.parents.count > 1,
            noCommit: noCommit
        )
    }

    func requestCherryPick(detail: CommitDetail, noCommit: Bool = false) {
        pendingCherryPick = PendingCherryPick(
            commitHash: detail.hash,
            shortHash: detail.shortHash,
            subject: detail.subject,
            isMergeCommit: detail.parents.count > 1,
            noCommit: noCommit
        )
    }

    func cancelCherryPick() {
        pendingCherryPick = nil
    }

    func confirmCherryPick(_ request: PendingCherryPick) async {
        pendingCherryPick = nil
        _ = await performCherryPick(
            commitHash: request.commitHash,
            shortHash: request.shortHash,
            subject: request.subject,
            noCommit: request.noCommit,
            isMergeCommit: request.isMergeCommit
        )
    }

    var hasMergeConflicts: Bool {
        isCherryPickInProgress || workingChanges.contains(where: { $0.status == .unmerged })
    }

    var unmergedConflictPaths: [String] {
        workingChanges.filter { $0.status == .unmerged }.map(\.path)
    }

    func performCherryPick(
        commitHash: String,
        shortHash: String? = nil,
        subject: String? = nil,
        noCommit: Bool = false,
        isMergeCommit: Bool = false
    ) async -> Bool {
        guard let repo = activeRepo, repo.isGitRepo else { return false }
        let trimmedHash = commitHash.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedHash.isEmpty else {
            reportError(GitError.invalidInput("提交 Hash 不能为空"), title: "Cherry-Pick 失败")
            return false
        }

        isCherryPicking = true
        defer { isCherryPicking = false }
        clearError()

        let displayHash = shortHash ?? String(trimmedHash.prefix(7))
        let displayLabel = subject.map { "「\($0)」（\(displayHash)）" } ?? displayHash

        do {
            let outcome = try await gitRunner(for: repo).cherryPick(
                at: repo.path,
                commitHash: trimmedHash,
                noCommit: noCommit,
                mainline: isMergeCommit ? 1 : nil
            )
            switch outcome {
            case .succeeded:
                statusBanner = noCommit
                    ? "已将 \(displayLabel) 的更改应用到工作区"
                    : "已 Cherry-Pick \(displayLabel) 到当前分支"
                await refreshActiveRepo(forceReloadLog: true)
                return true
            case .conflicts(let stderr):
                await refreshActiveRepo(forceReloadLog: true)
                let detailText = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
                let hint = "可点击「交给 Agent 解决」自动处理冲突，或在工作区手动解决。"
                let message = detailText.isEmpty ? hint : "\(detailText)\n\n\(hint)"
                reportError(
                    GitError.commandFailed(command: "git cherry-pick \(displayHash)", code: 1, stderr: message),
                    title: "Cherry-Pick 存在冲突"
                )
                return false
            }
        } catch {
            reportError(error, title: "Cherry-Pick 失败")
            await refreshActiveRepo(forceReloadLog: false)
            return false
        }
    }

    func continueCherryPick() async {
        guard let repo = activeRepo, repo.isGitRepo else { return }
        isCherryPicking = true
        defer { isCherryPicking = false }
        clearError()
        do {
            try await gitRunner(for: repo).cherryPickContinue(at: repo.path)
            statusBanner = "已完成 Cherry-Pick"
            await refreshActiveRepo(forceReloadLog: true)
        } catch {
            reportError(error, title: "继续 Cherry-Pick 失败")
            await refreshActiveRepo(forceReloadLog: false)
        }
    }

    func abortCherryPick() async {
        guard let repo = activeRepo, repo.isGitRepo else { return }
        isCherryPicking = true
        defer { isCherryPicking = false }
        clearError()
        do {
            try await gitRunner(for: repo).cherryPickAbort(at: repo.path)
            statusBanner = "已中止 Cherry-Pick"
            await refreshActiveRepo(forceReloadLog: true)
        } catch {
            reportError(error, title: "中止 Cherry-Pick 失败")
            await refreshActiveRepo(forceReloadLog: false)
        }
    }

    func revertFile(_ file: FileChange) async {
        guard let repo = activeRepo else { return }
        do {
            try await gitRunner(for: repo).revertFile(at: repo.path, file: file)
            if file.status == .deleted && file.hasUntrackedLocalCopy {
                let pKey = projectKey(for: repo)
                if var excluded = excludedVersionPathsByRepoID[pKey] {
                    excluded.remove(file.path)
                    if excluded.isEmpty {
                        excludedVersionPathsByRepoID.removeValue(forKey: pKey)
                    } else {
                        excludedVersionPathsByRepoID[pKey] = excluded
                    }
                    persistExcludedVersionPaths()
                }
            }
            if let previewTab = workspaceTabs.first(where: {
                $0.kind == .diffPreview && $0.target.filePath == file.path
            }) {
                forceCloseWorkspaceTab(id: previewTab.id)
            } else if case let .workingFile(openFile) = diffTarget, openFile.path == file.path {
                if let activeID = activeWorkspaceTabID, activeWorkspaceTab?.kind != .sourceFile {
                    forceCloseWorkspaceTab(id: activeID)
                }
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
            try await gitRunner(for: repo).applyReversePatch(at: repo.path, patch: hunk.rawPatch)
            statusBanner = "已回滚代码块 \(hunk.summary)"
            await refreshActiveRepo(forceReloadLog: false)
        } catch {
            reportError(error, title: "回滚代码块失败")
        }
    }

    // MARK: - Workspace Tabs

    private func syncActiveTabFromCurrentDiffState() {
        guard let activeID = activeWorkspaceTabID,
              let idx = workspaceTabs.firstIndex(where: { $0.id == activeID }) else { return }
        if let target = diffTarget {
            workspaceTabs[idx].target = target
        }
        workspaceTabs[idx].displayMode = diffDisplayMode
        workspaceTabs[idx].diffResult = diffResult
        workspaceTabs[idx].editedRightContent = editedRightContent
        workspaceTabs[idx].hasUnsavedEdits = hasUnsavedDiffEdits
    }

    private func applyActiveTabState(_ tab: WorkspaceTab, activateFileView: Bool = true) {
        if activeWorkspaceTabID != tab.id {
            isViewingExternalConflictDiff = false
            externalConflictDiffResult = nil
            preConflictDisplayMode = nil
        }
        activeWorkspaceTabID = tab.id
        diffTarget = tab.target
        diffDisplayMode = tab.displayMode
        diffResult = tab.diffResult
        editedRightContent = tab.editedRightContent
        hasUnsavedDiffEdits = tab.hasUnsavedEdits
        if activateFileView {
            showTerminalOverlay = false
            releaseAgentSessionCacheIfSidebarHidden()
        }
    }

    func selectWorkspaceTab(id: UUID) {
        guard let targetIdx = workspaceTabs.firstIndex(where: { $0.id == id }) else { return }
        if activeWorkspaceTabID == id {
            showTerminalOverlay = false
            releaseAgentSessionCacheIfSidebarHidden()
            return
        }
        let outgoingTabID = activeWorkspaceTabID
        let shouldAutoSaveOutgoing: Bool
        if let outgoingTabID,
           let outgoingIdx = workspaceTabs.firstIndex(where: { $0.id == outgoingTabID }),
           case let .workingFile(outgoingFile) = workspaceTabs[outgoingIdx].target,
           isMarkdownFile(outgoingFile.path),
           externalDiskConflictPath != outgoingFile.path,
           dismissedConflictDiskSHAByPath[outgoingFile.path] == nil,
           hasUnsavedDiffEdits {
            if diffDisplayMode == .rendered {
                markdownWebHost.commitActiveBlockIfEditing()
            }
            shouldAutoSaveOutgoing = true
        } else {
            shouldAutoSaveOutgoing = false
        }
        syncActiveTabFromCurrentDiffState()
        if shouldAutoSaveOutgoing, let outgoingTabID {
            Task { @MainActor [weak self] in
                _ = await self?.saveEditedRightContent(tabID: outgoingTabID)
            }
        }
        diffLoadTask?.cancel()
        let tab = workspaceTabs[targetIdx]
        applyActiveTabState(tab)
        if tab.diffResult == nil {
            switch tab.target {
            case let .workingFile(file):
                Task { [weak self] in
                    await self?.openWorkingDiff(
                        for: file,
                        preferredMode: tab.displayMode,
                        openAsSourceTab: tab.kind == .sourceFile,
                        autoScrollToDiff: tab.kind == .diffPreview
                    )
                }
            case let .commitFile(commitHash, file):
                Task { [weak self] in
                    await self?.openCommitDiff(commitHash: commitHash, file: file, autoScrollToDiff: true)
                }
            }
        }
    }

    func promotePreviewTabToSource(id: UUID) {
        syncActiveTabFromCurrentDiffState()
        guard let idx = workspaceTabs.firstIndex(where: { $0.id == id }),
              workspaceTabs[idx].kind == .diffPreview else { return }
        let tab = workspaceTabs[idx]
        guard case let .workingFile(file) = tab.target, file.status != .deleted else { return }

        if let existingIdx = workspaceTabs.firstIndex(where: {
            $0.kind == .sourceFile && $0.target.filePath == file.path
        }) {
            let existingID = workspaceTabs[existingIdx].id
            workspaceTabs.remove(at: idx)
            if let refreshedIdx = workspaceTabs.firstIndex(where: { $0.id == existingID }) {
                applyActiveTabState(workspaceTabs[refreshedIdx])
            }
            return
        }

        let mode: DiffDisplayMode = isMarkdownFile(file.path) ? .rendered : .sourceOnly
        workspaceTabs[idx].kind = .sourceFile
        workspaceTabs[idx].displayMode = mode
        if activeWorkspaceTabID == id {
            diffDisplayMode = mode
        }
    }

    func closeWorkspaceTab(id: UUID) {
        syncActiveTabFromCurrentDiffState()
        guard let idx = workspaceTabs.firstIndex(where: { $0.id == id }) else { return }
        let tab = workspaceTabs[idx]
        if tab.hasUnsavedEdits {
            if case let .workingFile(file) = tab.target,
               isMarkdownFile(file.path),
               externalDiskConflictPath != file.path,
               dismissedConflictDiskSHAByPath[file.path] == nil {
                let shouldFlushActive = (activeWorkspaceTabID == id && diffDisplayMode == .rendered)
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if shouldFlushActive {
                        await self.flushActiveMarkdownBlockIntoState()
                    }
                    let saved = await self.saveEditedRightContent(tabID: id)
                    if saved {
                        self.forceCloseWorkspaceTab(id: id)
                    }
                }
                return
            }
            if activeWorkspaceTabID != id {
                selectWorkspaceTab(id: id)
            }
            requestNavigationWithUnsavedGuard { [weak self] in
                self?.forceCloseWorkspaceTab(id: id)
            }
            return
        }
        forceCloseWorkspaceTab(id: id)
    }

    func forceCloseWorkspaceTab(id: UUID) {
        guard let idx = workspaceTabs.firstIndex(where: { $0.id == id }) else { return }
        let wasActive = (activeWorkspaceTabID == id)
        workspaceTabs.remove(at: idx)
        if wasActive {
            diffLoadTask?.cancel()
            diffLoadTask = nil
            if workspaceTabs.isEmpty {
                inFileFindState.close(restoreEditorFocus: false)
                activeWorkspaceTabID = nil
                diffTarget = nil
                diffResult = nil
                editedRightContent = ""
                hasUnsavedDiffEdits = false
                isViewingExternalConflictDiff = false
                externalConflictDiffResult = nil
                preConflictDisplayMode = nil
                diffClearToken += 1
            } else {
                let nextIdx = min(idx, workspaceTabs.count - 1)
                applyActiveTabState(workspaceTabs[nextIdx], activateFileView: !showTerminalOverlay)
            }
        }
        evaluateMarkdownWebHostIdleState()
        if isDetachedEditorWindow && workspaceTabs.isEmpty {
            onCloseWindowRequested?()
        }
    }

    func extractWorkspaceTab(id: UUID) -> WorkspaceTab? {
        syncActiveTabFromCurrentDiffState()
        guard let idx = workspaceTabs.firstIndex(where: { $0.id == id }) else { return nil }
        let extracted = workspaceTabs.remove(at: idx)
        let wasActive = (activeWorkspaceTabID == id)
        if wasActive {
            diffLoadTask?.cancel()
            diffLoadTask = nil
            if workspaceTabs.isEmpty {
                inFileFindState.close(restoreEditorFocus: false)
                activeWorkspaceTabID = nil
                diffTarget = nil
                diffResult = nil
                editedRightContent = ""
                hasUnsavedDiffEdits = false
                isViewingExternalConflictDiff = false
                externalConflictDiffResult = nil
                preConflictDisplayMode = nil
                diffClearToken += 1
            } else {
                let nextIdx = min(idx, workspaceTabs.count - 1)
                applyActiveTabState(workspaceTabs[nextIdx], activateFileView: !showTerminalOverlay)
            }
        }
        evaluateMarkdownWebHostIdleState()
        return extracted
    }

    func adoptWorkspaceTab(_ tab: WorkspaceTab) {
        syncActiveTabFromCurrentDiffState()
        let existingIdx: Int?
        switch tab.kind {
        case .sourceFile:
            existingIdx = workspaceTabs.firstIndex(where: {
                $0.kind == .sourceFile && $0.target.filePath == tab.target.filePath
            })
        case .diffPreview:
            existingIdx = workspaceTabs.firstIndex(where: {
                $0.kind == .diffPreview && $0.target == tab.target
            })
        }

        let targetTab: WorkspaceTab
        if let existingIdx {
            if tab.hasUnsavedEdits || (tab.diffResult != nil && workspaceTabs[existingIdx].diffResult == nil) {
                workspaceTabs[existingIdx] = tab
            } else if workspaceTabs[existingIdx].diffResult == nil && tab.diffResult != nil {
                workspaceTabs[existingIdx].diffResult = tab.diffResult
                workspaceTabs[existingIdx].editedRightContent = tab.editedRightContent
                workspaceTabs[existingIdx].hasUnsavedEdits = tab.hasUnsavedEdits
                workspaceTabs[existingIdx].displayMode = tab.displayMode
            }
            targetTab = workspaceTabs[existingIdx]
        } else {
            workspaceTabs.append(tab)
            targetTab = tab
        }

        applyActiveTabState(targetTab, activateFileView: true)
        if targetTab.diffResult == nil {
            switch targetTab.target {
            case let .workingFile(file):
                Task { [weak self] in
                    await self?.openWorkingDiff(
                        for: file,
                        preferredMode: targetTab.displayMode,
                        openAsSourceTab: targetTab.kind == .sourceFile,
                        autoScrollToDiff: targetTab.kind == .diffPreview
                    )
                }
            case let .commitFile(commitHash, file):
                Task { [weak self] in
                    await self?.openCommitDiff(commitHash: commitHash, file: file, autoScrollToDiff: true)
                }
            }
        }
    }

    func moveWorkspaceTab(id: UUID, toIndex destinationIndex: Int) {
        guard let fromIndex = workspaceTabs.firstIndex(where: { $0.id == id }) else { return }
        let clamped = min(max(destinationIndex, 0), workspaceTabs.count - 1)
        guard fromIndex != clamped else { return }
        let item = workspaceTabs.remove(at: fromIndex)
        workspaceTabs.insert(item, at: clamped)
    }

    func closeOtherWorkspaceTabs(keeping id: UUID) {
        syncActiveTabFromCurrentDiffState()
        guard workspaceTabs.contains(where: { $0.id == id }) else { return }
        workspaceTabs.removeAll { $0.id != id && !$0.hasUnsavedEdits }
        if activeWorkspaceTabID != id {
            selectWorkspaceTab(id: id)
        }
    }

    func closeAllWorkspaceTabs() {
        syncActiveTabFromCurrentDiffState()
        if let dirtyTab = workspaceTabs.first(where: { $0.hasUnsavedEdits }) {
            if activeWorkspaceTabID != dirtyTab.id {
                selectWorkspaceTab(id: dirtyTab.id)
            }
            requestNavigationWithUnsavedGuard { [weak self] in
                self?.closeAllWorkspaceTabs()
            }
            return
        }
        closeDiff()
    }

    // MARK: - Diff & Log Selection

    private func isSingleSideOnly(status: FileChangeStatus) -> Bool {
        status == .untracked || status == .added || status == .deleted
    }

    private func isSingleSideOnly(result: DiffSideResult) -> Bool {
        result.guardReason == nil && (result.leftContent.isEmpty || result.rightContent.isEmpty)
    }

    private func resolvedDisplayMode(
        for file: FileChange,
        isCommitFile: Bool,
        isUnversioned: Bool = false,
        explicitMode: DiffDisplayMode? = nil
    ) -> DiffDisplayMode {
        if isUnversioned && !isCommitFile {
            if let explicitMode {
                return (explicitMode == .rendered && isMarkdownFile(file.path)) ? .rendered : .sourceOnly
            }
            return isMarkdownFile(file.path) ? .rendered : .sourceOnly
        }
        if let explicitMode {
            return (file.status == .deleted && explicitMode == .sourceOnly) ? .unified : explicitMode
        }
        if !isCommitFile {
            return preferredDiffDisplayMode == .sourceOnly ? .sideBySide : preferredDiffDisplayMode
        }
        if isMarkdownFile(file.path) {
            return .rendered
        }
        let baseMode: DiffDisplayMode = (isCommitFile && preferredDiffDisplayMode == .sourceOnly)
            ? .sideBySide
            : preferredDiffDisplayMode
        if isSingleSideOnly(status: file.status) {
            if baseMode == .sideBySide || (baseMode == .sourceOnly && file.status == .deleted) {
                return .unified
            }
            return baseMode
        }
        return baseMode
    }

    func openWorkingDiff(
        for file: FileChange,
        preferredMode: DiffDisplayMode? = nil,
        openAsSourceTab: Bool? = nil,
        forcePreview: Bool = false,
        autoScrollToDiff: Bool = true,
        activateTab: Bool = true
    ) async {
        guard let repo = activeRepo else { return }
        if !activateTab && foregroundDiffLoadCount > 0 {
            return
        }
        if activateTab {
            foregroundDiffLoadCount += 1
        }
        defer {
            if activateTab {
                foregroundDiffLoadCount = max(0, foregroundDiffLoadCount - 1)
            }
        }
        let repoID = repo.id
        let repoPath = repo.path
        let runner = gitRunner(for: repo)
        if diffDisplayMode == .rendered && diffTarget?.filePath != file.path {
            markdownWebHost.commitActiveBlockIfEditing()
        }
        syncActiveTabFromCurrentDiffState()
        diffLoadTask?.cancel()
        if activateTab {
            showTerminalOverlay = false
            releaseAgentSessionCacheIfSidebarHidden()
        }

        let isUnversioned = isUnversionedWorkingFile(file)
        let isSourceTabRequest = (openAsSourceTab ?? (preferredMode == .sourceOnly)) && file.status != .deleted
        let initialMode = resolvedDisplayMode(
            for: file,
            isCommitFile: false,
            isUnversioned: isUnversioned,
            explicitMode: preferredMode
        )
        let target: DiffTarget = .workingFile(file)
        let tabID: UUID

        if isSourceTabRequest {
            let sourceMode: DiffDisplayMode = (preferredMode == .rendered || (preferredMode == nil && isMarkdownFile(file.path))) ? .rendered : .sourceOnly
            if let existingIdx = workspaceTabs.firstIndex(where: {
                $0.kind == .sourceFile && $0.target.filePath == file.path
            }) {
                let existingID = workspaceTabs[existingIdx].id
                // Clean up any transient diff preview tab for the same file (e.g., click 1 of a double-click)
                workspaceTabs.removeAll { $0.kind == .diffPreview && $0.target.filePath == file.path }
                if let refreshedIdx = workspaceTabs.firstIndex(where: { $0.id == existingID }) {
                    workspaceTabs[refreshedIdx].target = target
                    workspaceTabs[refreshedIdx].displayMode = sourceMode
                    applyActiveTabState(workspaceTabs[refreshedIdx], activateFileView: activateTab)
                    if workspaceTabs[refreshedIdx].hasUnsavedEdits && workspaceTabs[refreshedIdx].diffResult != nil {
                        return
                    }
                    tabID = existingID
                } else {
                    let newTab = WorkspaceTab(kind: .sourceFile, target: target, displayMode: sourceMode)
                    workspaceTabs.append(newTab)
                    applyActiveTabState(newTab, activateFileView: activateTab)
                    tabID = newTab.id
                }
            } else if let previewIdx = workspaceTabs.firstIndex(where: {
                $0.kind == .diffPreview && $0.target.filePath == file.path
            }) {
                // Promote the same-file diff preview tab directly into a pinned source tab
                let wasWorkingFile: Bool
                if case .workingFile = workspaceTabs[previewIdx].target {
                    wasWorkingFile = true
                } else {
                    wasWorkingFile = false
                }
                workspaceTabs[previewIdx].kind = .sourceFile
                workspaceTabs[previewIdx].target = target
                workspaceTabs[previewIdx].displayMode = sourceMode
                applyActiveTabState(workspaceTabs[previewIdx], activateFileView: activateTab)
                if wasWorkingFile && workspaceTabs[previewIdx].hasUnsavedEdits && workspaceTabs[previewIdx].diffResult != nil {
                    return
                }
                tabID = workspaceTabs[previewIdx].id
            } else {
                let newTab = WorkspaceTab(kind: .sourceFile, target: target, displayMode: sourceMode)
                workspaceTabs.append(newTab)
                applyActiveTabState(newTab, activateFileView: activateTab)
                tabID = newTab.id
            }
        } else {
            if let previewIdx = workspaceTabs.firstIndex(where: { $0.kind == .diffPreview }) {
                let isSameTarget = (workspaceTabs[previewIdx].target == target)
                workspaceTabs[previewIdx].target = target
                workspaceTabs[previewIdx].displayMode = initialMode
                if !isSameTarget {
                    workspaceTabs[previewIdx].diffResult = nil
                    workspaceTabs[previewIdx].editedRightContent = ""
                    workspaceTabs[previewIdx].hasUnsavedEdits = false
                }
                tabID = workspaceTabs[previewIdx].id
                applyActiveTabState(workspaceTabs[previewIdx], activateFileView: activateTab)
            } else {
                let newTab = WorkspaceTab(kind: .diffPreview, target: target, displayMode: initialMode)
                workspaceTabs.append(newTab)
                tabID = newTab.id
                applyActiveTabState(newTab, activateFileView: activateTab)
            }
        }

        let task = Task { [weak self] in
            guard let self else { return }
            do {
                let parsed = try await runner.workingDiff(
                    at: repoPath,
                    filePath: file.path,
                    status: file.status,
                    forcePreview: forcePreview,
                    suppressDiff: isUnversioned
                )
                guard !Task.isCancelled, self.activeRepoID == repoID else { return }
                if !activateTab {
                    let targetTabHasUnsaved = self.workspaceTabs.first(where: { $0.id == tabID })?.hasUnsavedEdits ?? false
                    if targetTabHasUnsaved || (self.activeWorkspaceTabID == tabID && self.hasUnsavedDiffEdits) {
                        return
                    }
                }
                var finalMode = initialMode
                var degradedForSize = false
                if finalMode == .rendered && self.shouldDegradeMarkdownToSource(filePath: file.path, fileSizeBytes: parsed.fileSizeBytes) {
                    finalMode = .sourceOnly
                    degradedForSize = true
                }
                if let idx = self.workspaceTabs.firstIndex(where: { $0.id == tabID }) {
                    self.workspaceTabs[idx].diffResult = parsed
                    self.workspaceTabs[idx].editedRightContent = parsed.rightContent
                    self.workspaceTabs[idx].hasUnsavedEdits = false
                    self.workspaceTabs[idx].displayMode = finalMode
                }
                if self.activeWorkspaceTabID == tabID {
                    self.diffResult = parsed
                    self.editedRightContent = parsed.rightContent
                    self.hasUnsavedDiffEdits = false
                    self.diffDisplayMode = finalMode
                    if degradedForSize {
                        self.statusBanner = "文档超过 512 KB，已自动切换至源码模式"
                    }
                    if autoScrollToDiff && !isUnversioned && finalMode != .sourceOnly && finalMode != .rendered,
                       let location = parsed.firstDiffLocation {
                        self.requestDiffAutoJump(leftLine: location.leftLine, rightLine: location.rightLine)
                    }
                }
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
        let repoID = repo.id
        let repoPath = repo.path
        let runner = gitRunner(for: repo)
        selectedCommitID = hash
        commitDetailTask?.cancel()
        isLoadingCommitDetail = true

        let task = Task { [weak self] in
            guard let self else { return }
            do {
                async let filesTask = runner.commitFiles(at: repoPath, commitHash: hash)
                async let detailTask = runner.commitDetail(at: repoPath, commitHash: hash)
                let (files, detail) = try await (filesTask, detailTask)
                guard !Task.isCancelled, self.activeRepoID == repoID, self.selectedCommitID == hash else { return }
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
        let repoID = repo.id
        let repoPath = repo.path
        let runner = gitRunner(for: repo)
        selectedCommitID = hash
        commitDetailTask?.cancel()
        isLoadingCommitDetail = true

        let task = Task { [weak self] in
            guard let self else { return }
            do {
                async let filesTask = runner.commitFiles(at: repoPath, commitHash: hash)
                async let detailTask = runner.commitDetail(at: repoPath, commitHash: hash)
                let (files, detail) = try await (filesTask, detailTask)
                guard !Task.isCancelled, self.activeRepoID == repoID, self.selectedCommitID == hash else { return }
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

    func openCommitDiff(
        commitHash: String,
        file: FileChange,
        forcePreview: Bool = false,
        autoScrollToDiff: Bool = true
    ) async {
        guard let repo = activeRepo else { return }
        let repoID = repo.id
        let repoPath = repo.path
        let runner = gitRunner(for: repo)
        syncActiveTabFromCurrentDiffState()
        diffLoadTask?.cancel()
        showTerminalOverlay = false
        releaseAgentSessionCacheIfSidebarHidden()

        let target: DiffTarget = .commitFile(commitHash: commitHash, file: file)
        let initialMode = resolvedDisplayMode(for: file, isCommitFile: true, isUnversioned: false)
        let tabID: UUID

        if let previewIdx = workspaceTabs.firstIndex(where: { $0.kind == .diffPreview }) {
            let isSameTarget = (workspaceTabs[previewIdx].target == target)
            workspaceTabs[previewIdx].target = target
            workspaceTabs[previewIdx].displayMode = initialMode
            if !isSameTarget {
                workspaceTabs[previewIdx].diffResult = nil
                workspaceTabs[previewIdx].editedRightContent = ""
                workspaceTabs[previewIdx].hasUnsavedEdits = false
            }
            tabID = workspaceTabs[previewIdx].id
            applyActiveTabState(workspaceTabs[previewIdx])
        } else {
            let newTab = WorkspaceTab(kind: .diffPreview, target: target, displayMode: initialMode)
            workspaceTabs.append(newTab)
            tabID = newTab.id
            applyActiveTabState(newTab)
        }

        let task = Task { [weak self] in
            guard let self else { return }
            do {
                let parsed = try await runner.commitFileDiff(
                    at: repoPath,
                    commitHash: commitHash,
                    filePath: file.path,
                    oldPath: file.oldPath,
                    forcePreview: forcePreview
                )
                guard !Task.isCancelled, self.activeRepoID == repoID else { return }
                var finalMode = initialMode
                var degradedForSize = false
                if finalMode == .sideBySide && self.isSingleSideOnly(result: parsed) {
                    finalMode = .unified
                }
                if finalMode == .rendered && self.shouldDegradeMarkdownToSource(filePath: file.path, fileSizeBytes: parsed.fileSizeBytes) {
                    finalMode = .sourceOnly
                    degradedForSize = true
                }
                if let idx = self.workspaceTabs.firstIndex(where: { $0.id == tabID }) {
                    self.workspaceTabs[idx].diffResult = parsed
                    self.workspaceTabs[idx].editedRightContent = parsed.rightContent
                    self.workspaceTabs[idx].hasUnsavedEdits = false
                    self.workspaceTabs[idx].displayMode = finalMode
                }
                if self.activeWorkspaceTabID == tabID {
                    self.diffResult = parsed
                    self.editedRightContent = parsed.rightContent
                    self.hasUnsavedDiffEdits = false
                    self.diffDisplayMode = finalMode
                    if degradedForSize {
                        self.statusBanner = "文档超过 512 KB，已自动切换至源码模式"
                    }
                    if autoScrollToDiff && finalMode != .sourceOnly && finalMode != .rendered,
                       let location = parsed.firstDiffLocation {
                        self.requestDiffAutoJump(leftLine: location.leftLine, rightLine: location.rightLine)
                    }
                }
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
            let isSourceTab = activeWorkspaceTab?.kind == .sourceFile
            await openWorkingDiff(
                for: file,
                preferredMode: isSourceTab ? diffDisplayMode : nil,
                openAsSourceTab: isSourceTab,
                forcePreview: true
            )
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
        if let activeID = activeWorkspaceTabID,
           let idx = workspaceTabs.firstIndex(where: { $0.id == activeID }) {
            workspaceTabs[idx].editedRightContent = editedRightContent
            workspaceTabs[idx].hasUnsavedEdits = hasUnsavedDiffEdits
        }
    }

    @discardableResult
    func saveEditedRightContent(forceOverwrite: Bool = false, tabID: UUID? = nil) async -> Bool {
        if (tabID == nil || tabID == activeWorkspaceTabID) && diffDisplayMode == .rendered {
            await flushActiveMarkdownBlockIntoState()
        }
        var lastWaitedResult: Bool?
        while let existing = activeSaveTask {
            lastWaitedResult = await existing.value.saved
        }
        if let lastWaitedResult, !forceOverwrite {
            let isStillDirty: Bool
            if let tabID, tabID != activeWorkspaceTabID {
                isStillDirty = workspaceTabs.first(where: { $0.id == tabID })?.hasUnsavedEdits ?? false
            } else {
                isStillDirty = hasUnsavedDiffEdits
            }
            if !isStillDirty {
                return lastWaitedResult
            }
        }

        let saveToken = UUID()
        let task = Task { @MainActor [weak self] () -> (saved: Bool, savedRepoID: String?) in
            guard let self else { return (false, nil) }
            defer {
                if self.activeSaveToken == saveToken {
                    self.activeSaveTask = nil
                    self.activeSaveToken = nil
                }
            }
            return await self.performSaveEditedRightContent(forceOverwrite: forceOverwrite, tabID: tabID)
        }
        activeSaveToken = saveToken
        activeSaveTask = task
        let outcome = await task.value
        if outcome.saved, let repoID = outcome.savedRepoID {
            if isDetachedEditorWindow {
                onDetachedFileSaved?(self, repoID)
            } else {
                await refreshWorkingStatusOnly()
            }
        }
        return outcome.saved
    }

    private func performSaveEditedRightContent(forceOverwrite: Bool = false, tabID: UUID? = nil) async -> (saved: Bool, savedRepoID: String?) {
        guard let repo = activeRepo else { return (false, nil) }
        let targetTabID = tabID ?? activeWorkspaceTabID
        let isTargetingActive = (targetTabID == nil || targetTabID == activeWorkspaceTabID)

        let target: DiffTarget
        let result: DiffSideResult
        let contentToSave: String
        if isTargetingActive {
            guard let activeTarget = diffTarget,
                  let activeResult = diffResult else { return (false, nil) }
            target = activeTarget
            result = activeResult
            contentToSave = editedRightContent
        } else {
            guard let targetTabID,
                  let idx = workspaceTabs.firstIndex(where: { $0.id == targetTabID }),
                  let tabResult = workspaceTabs[idx].diffResult else { return (false, nil) }
            target = workspaceTabs[idx].target
            result = tabResult
            contentToSave = workspaceTabs[idx].editedRightContent
        }

        guard case let .workingFile(file) = target,
              result.guardReason == nil,
              !result.isTruncatedPreview,
              !result.isNonUTF8 else { return (false, nil) }
        do {
            var updatedFaithful = result.workingFaithfulFile?.applyingNormalizedText(contentToSave)
            let payloadData: Data
            if let faithful = updatedFaithful {
                payloadData = faithful.serialize()
            } else {
                guard let utf8 = contentToSave.data(using: .utf8) else {
                    throw GitError.invalidInput("无效的 UTF-8 内容")
                }
                payloadData = utf8
            }

            let expectedSHA: String?
            if forceOverwrite {
                expectedSHA = nil
            } else if let dismissedSHA = dismissedConflictDiskSHAByPath[file.path], !dismissedSHA.isEmpty {
                expectedSHA = dismissedSHA
            } else if let baseSHA = result.workingFaithfulFile?.diskSHA256, !baseSHA.isEmpty {
                expectedSHA = baseSHA
            } else {
                expectedSHA = nil
            }

            let writtenHash = try await gitRunner(for: repo).writeWorkingFileData(
                in: repo.path,
                relativePath: file.path,
                data: payloadData,
                expectedSHA256: expectedSHA
            )
            lastSelfWriteHashByPath[file.path] = writtenHash
            dismissedConflictDiskSHAByPath.removeValue(forKey: file.path)
            externalConflictDiskFileByPath.removeValue(forKey: file.path)
            if externalDiskConflictPath == file.path {
                externalDiskConflictPath = nil
            }
            if isViewingExternalConflictDiff && diffTarget?.filePath == file.path {
                isViewingExternalConflictDiff = false
                externalConflictDiffResult = nil
                if let prevMode = preConflictDisplayMode {
                    diffDisplayMode = prevMode
                    if let activeID = activeWorkspaceTabID,
                       let idx = workspaceTabs.firstIndex(where: { $0.id == activeID }) {
                        workspaceTabs[idx].displayMode = prevMode
                    }
                }
                preConflictDisplayMode = nil
            }

            let currentlyActive = (targetTabID == nil || targetTabID == activeWorkspaceTabID)
            if var faithful = updatedFaithful {
                faithful.diskSHA256 = writtenHash
                updatedFaithful = faithful
                let refreshedResult = result.updatingWorkingFile(faithful)
                if currentlyActive {
                    diffResult = refreshedResult
                    if editedRightContent == contentToSave {
                        editedRightContent = refreshedResult.rightContent
                        hasUnsavedDiffEdits = false
                    } else {
                        hasUnsavedDiffEdits = (editedRightContent != refreshedResult.rightContent)
                    }
                    if let activeID = activeWorkspaceTabID,
                       let idx = workspaceTabs.firstIndex(where: { $0.id == activeID }) {
                        workspaceTabs[idx].diffResult = refreshedResult
                        workspaceTabs[idx].editedRightContent = editedRightContent
                        workspaceTabs[idx].hasUnsavedEdits = hasUnsavedDiffEdits
                    }
                } else if let targetTabID,
                          let idx = workspaceTabs.firstIndex(where: { $0.id == targetTabID }) {
                    workspaceTabs[idx].diffResult = refreshedResult
                    if workspaceTabs[idx].editedRightContent == contentToSave {
                        workspaceTabs[idx].editedRightContent = refreshedResult.rightContent
                        workspaceTabs[idx].hasUnsavedEdits = false
                    } else {
                        workspaceTabs[idx].hasUnsavedEdits = (workspaceTabs[idx].editedRightContent != refreshedResult.rightContent)
                    }
                }
            } else {
                if currentlyActive {
                    if editedRightContent == contentToSave {
                        hasUnsavedDiffEdits = false
                    }
                    if let activeID = activeWorkspaceTabID,
                       let idx = workspaceTabs.firstIndex(where: { $0.id == activeID }) {
                        workspaceTabs[idx].editedRightContent = editedRightContent
                        workspaceTabs[idx].hasUnsavedEdits = hasUnsavedDiffEdits
                    }
                } else if let targetTabID,
                          let idx = workspaceTabs.firstIndex(where: { $0.id == targetTabID }) {
                    if workspaceTabs[idx].editedRightContent == contentToSave {
                        workspaceTabs[idx].hasUnsavedEdits = false
                    }
                }
            }

            statusBanner = "已保存 \(file.path)"
            return (true, repo.id)
        } catch let writeError as FaithfulWriteError {
            if case .diskConflict = writeError {
                dismissedConflictDiskSHAByPath.removeValue(forKey: file.path)
                if let latestData = try? await gitRunner(for: repo).readWorkingFileRawData(in: repo.path, relativePath: file.path),
                   let latestFaithful = FaithfulTextFile.parseUTF8(data: latestData) {
                    externalConflictDiskFileByPath[file.path] = latestFaithful
                }
                externalDiskConflictPath = file.path
                statusBanner = "保存已暂停：\(file.path) 在磁盘上已被外部进程修改，请选择重新加载、双排对比或保留本地"
                return (false, nil)
            }
            reportError(writeError, title: "保存文件失败")
            return (false, nil)
        } catch {
            reportError(error, title: "保存文件失败")
            return (false, nil)
        }
    }

    /// Checks whether a local file write echo matches our own most recent SHA-256.
    func isSelfWriteEcho(relativePath: String, diskData: Data) -> Bool {
        guard let lastHash = lastSelfWriteHashByPath[relativePath] else { return false }
        return FaithfulTextFile.sha256Hex(of: diskData) == lastHash
    }

    /// Handles external file-system changes for currently open workspace tabs (clean hot-reload,
    /// non-overlapping rebase, or conflict flagging).
    func handleExternalFileChanges(
        relativePaths: [String],
        didOverflow: Bool,
        repoID: String
    ) async {
        guard let repo = activeRepo, repo.id == repoID, !repo.isRemote else { return }
        let candidatePaths: Set<String>
        if didOverflow {
            candidatePaths = Set(workspaceTabs.map { $0.target.filePath })
        } else {
            let changedSet = Set(relativePaths)
            candidatePaths = Set(workspaceTabs.map { $0.target.filePath }.filter { changedSet.contains($0) })
        }
        guard !candidatePaths.isEmpty else { return }

        for relPath in candidatePaths {
            guard let tabIdx = workspaceTabs.firstIndex(where: { $0.target.filePath == relPath }),
                  case .workingFile = workspaceTabs[tabIdx].target,
                  let currentResult = workspaceTabs[tabIdx].diffResult,
                  currentResult.guardReason == nil,
                  !currentResult.isTruncatedPreview,
                  !currentResult.isNonUTF8 else {
                continue
            }

            // Read disk bytes with brief retry against half-written non-atomic external writes.
            var diskData: Data?
            for attempt in 0..<3 {
                if let data = try? await gitRunner(for: repo).readWorkingFileRawData(in: repo.path, relativePath: relPath) {
                    if FaithfulTextFile.parseUTF8(data: data) != nil {
                        diskData = data
                        break
                    }
                }
                if attempt < 2 {
                    try? await Task.sleep(for: .milliseconds(100))
                }
            }
            guard let data = diskData,
                  let diskFaithful = FaithfulTextFile.parseUTF8(data: data) else {
                continue
            }

            // Ignore self-write echo or unchanged disk contents.
            if isSelfWriteEcho(relativePath: relPath, diskData: data) ||
               diskFaithful.diskSHA256 == currentResult.workingFaithfulFile?.diskSHA256 {
                continue
            }

            let isActive = (workspaceTabs[tabIdx].id == activeWorkspaceTabID)
            let tabHasUnsaved = isActive ? hasUnsavedDiffEdits : workspaceTabs[tabIdx].hasUnsavedEdits
            let isActivelyEditingThisFile = isActive && diffDisplayMode == .rendered && markdownWebHost.isEditingTextBlock

            if !tabHasUnsaved && !isActivelyEditingThisFile {
                let updatedResult = currentResult.updatingWorkingFile(diskFaithful)
                workspaceTabs[tabIdx].diffResult = updatedResult
                workspaceTabs[tabIdx].editedRightContent = updatedResult.rightContent
                workspaceTabs[tabIdx].hasUnsavedEdits = false
                externalConflictDiskFileByPath.removeValue(forKey: relPath)
                dismissedConflictDiskSHAByPath.removeValue(forKey: relPath)
                if isActive {
                    diffResult = updatedResult
                    editedRightContent = updatedResult.rightContent
                    hasUnsavedDiffEdits = false
                    if externalDiskConflictPath == relPath {
                        externalDiskConflictPath = nil
                    }
                    markdownDocumentSyncToken += 1
                }
            } else {
                // Never overwrite or silently rebase while user has unsaved edits or an active <textarea>.
                // Surface a non-blocking conflict banner with Reload / Side-by-Side Compare / Keep Local.
                externalConflictDiskFileByPath[relPath] = diskFaithful
                if dismissedConflictDiskSHAByPath[relPath] != diskFaithful.diskSHA256 && isActive {
                    externalDiskConflictPath = relPath
                }
                if isViewingExternalConflictDiff && isActive {
                    let localText = editedRightContent
                    externalConflictDiffResult = DiffParser.buildInMemorySideBySide(
                        leftContent: diskFaithful.normalizedText,
                        rightContent: localText,
                        fileSizeBytes: max(diskFaithful.serialize().count, localText.utf8.count),
                        workingFaithfulFile: diskFaithful
                    )
                }
            }
        }

        // Refresh repository images in rendered Markdown preview when image files change on disk.
        let imageExts: Set<String> = ["png", "jpg", "jpeg", "gif", "webp", "svg", "ico", "bmp", "avif", "heic"]
        let changedImages = relativePaths.filter {
            imageExts.contains(($0 as NSString).pathExtension.lowercased())
        }
        if !changedImages.isEmpty && diffDisplayMode == .rendered {
            markdownWebHost.refreshRepoImages(matching: changedImages)
        }
    }

    // MARK: - Markdown Render-First Hybrid Editor Actions

    func autoSaveMarkdownOnBlurIfNeeded(expectedFilePath: String? = nil) {
        guard hasUnsavedDiffEdits,
              case let .workingFile(file) = diffTarget,
              isMarkdownFile(file.path),
              expectedFilePath == nil || expectedFilePath!.isEmpty || expectedFilePath == file.path,
              let result = diffResult,
              result.guardReason == nil,
              !result.isTruncatedPreview,
              !result.isNonUTF8,
              externalDiskConflictPath != file.path,
              dismissedConflictDiskSHAByPath[file.path] == nil else {
            return
        }
        Task { @MainActor [weak self] in
            _ = await self?.saveEditedRightContent()
        }
    }

    private func flushActiveMarkdownBlockIntoState() async {
        guard diffDisplayMode == .rendered,
              let flushed = await markdownWebHost.flushActiveBlockEditIfEditing() else {
            return
        }
        if flushed.changed {
            commitMarkdownBlockEdit(
                filePath: flushed.filePath,
                startLine: flushed.startLine,
                endLine: flushed.endLine,
                newText: flushed.text,
                autoSave: false
            )
        } else if flushed.hadDraft {
            updateMarkdownBlockDraft(
                filePath: flushed.filePath,
                startLine: flushed.startLine,
                endLine: flushed.endLine,
                draftText: flushed.text
            )
        }
    }

    func flushAndAutoSaveActiveMarkdownIfNeeded() async {
        await flushActiveMarkdownBlockIntoState()
        guard hasUnsavedDiffEdits,
              case let .workingFile(file) = diffTarget,
              isMarkdownFile(file.path),
              let result = diffResult,
              result.guardReason == nil,
              !result.isTruncatedPreview,
              !result.isNonUTF8,
              externalDiskConflictPath != file.path,
              dismissedConflictDiskSHAByPath[file.path] == nil else {
            return
        }
        _ = await saveEditedRightContent()
    }

    func updateMarkdownBlockDraft(filePath: String = "", startLine: Int, endLine: Int, draftText: String) {
        guard filePath.isEmpty || diffTarget?.filePath == filePath else { return }
        let previewText = markdownSession.previewNormalizedText(
            startLine: startLine,
            endLine: endLine,
            draftText: draftText
        )
        updateEditedRightContent(previewText)
    }

    func commitMarkdownBlockEdit(
        filePath: String = "",
        startLine: Int,
        endLine: Int,
        newText: String,
        autoSave: Bool = false
    ) {
        guard filePath.isEmpty || diffTarget?.filePath == filePath else { return }
        let (updatedFaithful, doc) = markdownSession.commitBlockPatch(
            startLine: startLine,
            endLine: endLine,
            newText: newText
        )
        markdownHeadings = doc.headings
        updateEditedRightContent(updatedFaithful.normalizedText)
        markdownDocumentSyncToken += 1
        if autoSave {
            autoSaveMarkdownOnBlurIfNeeded(expectedFilePath: filePath)
        }
    }

    func deleteMarkdownBlocks(filePath: String = "", startLine: Int, endLine: Int, blockCount: Int) {
        guard filePath.isEmpty || diffTarget?.filePath == filePath else { return }
        let (updatedFaithful, doc) = markdownSession.deleteBlocks(startLine: startLine, endLine: endLine)
        markdownHeadings = doc.headings
        updateEditedRightContent(updatedFaithful.normalizedText)
        markdownDocumentSyncToken += 1
        statusBanner = "已删除 \(max(1, blockCount)) 个段落 · ⌘Z 可撤销"
    }

    func copyMarkdownBlocks(startLine: Int, endLine: Int, blockCount: Int) {
        let raw = markdownSession.rawBlockPayload(startLine: startLine, endLine: endLine).rawText
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(raw, forType: .string)
        statusBanner = "已复制 \(max(1, blockCount)) 个段落源码"
    }

    func handleMarkdownReplaceImage(
        filePath: String,
        startLine: Int,
        endLine: Int,
        rawSrc: String,
        occurrenceIndex: Int,
        blockImageIndex: Int
    ) {
        guard filePath.isEmpty || diffTarget?.filePath == filePath,
              let repo = activeRepo,
              let target = diffTarget else {
            return
        }

        let panel = NSOpenPanel()
        panel.title = "选择替换图片"
        panel.prompt = "替换"
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowedContentTypes = [
            .png, .jpeg, .gif, .webP, .svg, .bmp, .heic, .tiff
        ]
        if let avifType = UTType(filenameExtension: "avif") {
            panel.allowedContentTypes.append(avifType)
        }
        if !repo.isRemote {
            let mdDir = (target.filePath as NSString).deletingLastPathComponent
            let initialDir = mdDir.isEmpty || mdDir == "."
                ? URL(fileURLWithPath: repo.path)
                : URL(fileURLWithPath: repo.path).appendingPathComponent(mdDir)
            if FileManager.default.fileExists(atPath: initialDir.path) {
                panel.directoryURL = initialDir
            }
        }

        guard panel.runModal() == .OK, let pickedURL = panel.url else {
            return
        }

        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let (markdownLinkPath, repoAssetPath) = try await MarkdownDocumentSession.resolveReplacementImageLink(
                    pickedFileURL: pickedURL,
                    repo: repo,
                    markdownRelativePath: target.filePath,
                    gitRunner: self.gitRunner(for: repo)
                )
                guard let (updatedFaithful, doc) = self.markdownSession.replaceImage(
                    startLine: startLine,
                    endLine: endLine,
                    oldRawSrc: rawSrc,
                    occurrenceIndex: occurrenceIndex,
                    blockImageIndex: blockImageIndex,
                    newLinkPath: markdownLinkPath
                ) else {
                    self.setUserDiffDisplayMode(.sourceOnly)
                    self.requestLineJump(line: startLine, endLine: endLine)
                    self.statusBanner = "未能自动定位图片语法，已跳转源码区间供手动修改"
                    return
                }
                self.markdownHeadings = doc.headings
                self.updateEditedRightContent(updatedFaithful.normalizedText)
                self.markdownDocumentSyncToken += 1
                self.markdownWebHost.refreshRepoImages(matching: [repoAssetPath])
                self.statusBanner = "已替换图片 · ⌘Z 可撤销"
            } catch {
                self.reportError(error, title: "替换图片失败")
            }
        }
    }

    func toggleMarkdownTaskCheckbox(atLine line: Int) {
        guard let (updatedFaithful, doc) = markdownSession.toggleTaskCheckbox(atLine: line) else { return }
        markdownHeadings = doc.headings
        updateEditedRightContent(updatedFaithful.normalizedText)
        markdownDocumentSyncToken += 1
    }

    func performMarkdownUndo() {
        guard let (restored, doc) = markdownSession.undo() else { return }
        markdownHeadings = doc.headings
        updateEditedRightContent(restored.normalizedText)
        markdownDocumentSyncToken += 1
    }

    func performMarkdownRedo() {
        guard let (restored, doc) = markdownSession.redo() else { return }
        markdownHeadings = doc.headings
        updateEditedRightContent(restored.normalizedText)
        markdownDocumentSyncToken += 1
    }

    func scrollMarkdownToHeading(_ heading: MarkdownHeadingItem) {
        markdownWebHost.scrollToAnchor(heading.anchorID)
    }

    func openMarkdownRepoLink(relativePath: String, anchor: String?) {
        openProjectFile(relativePath: relativePath, anchor: anchor)
    }

    func consumePendingMarkdownAnchor() -> String? {
        defer { pendingMarkdownAnchorID = nil }
        return pendingMarkdownAnchorID
    }

    func consumeMarkdownExternalChangedBlockIDs() -> [String]? {
        defer { pendingMarkdownExternalChangedBlockIDs = nil }
        return pendingMarkdownExternalChangedBlockIDs
    }

    func handleMarkdownPastedImage(requestID: String, base64Data: String, mimeType: String) async {
        guard let repo = activeRepo,
              let target = diffTarget else {
            markdownWebHost.respondPasteImage(requestID: requestID, markdownPath: nil, error: "无活动仓库")
            return
        }
        do {
            let linkPath = try await MarkdownDocumentSession.savePastedImage(
                base64Data: base64Data,
                mimeType: mimeType,
                repo: repo,
                markdownRelativePath: target.filePath,
                gitRunner: gitRunner(for: repo)
            )
            markdownWebHost.respondPasteImage(requestID: requestID, markdownPath: linkPath, error: nil)
            statusBanner = "已保存粘贴图片至 \(linkPath)"
            await refreshWorkingStatusOnly()
        } catch {
            markdownWebHost.respondPasteImage(
                requestID: requestID,
                markdownPath: nil,
                error: error.localizedDescription
            )
            reportError(error, title: "保存剪贴板图片失败")
        }
    }

    func openExternalConflictSideBySide() async {
        guard case let .workingFile(file) = diffTarget,
              let repo = activeRepo else { return }
        if diffDisplayMode == .rendered {
            await flushActiveMarkdownBlockIntoState()
        }
        if externalConflictDiskFileByPath[file.path] == nil {
            if let data = try? await gitRunner(for: repo).readWorkingFileRawData(in: repo.path, relativePath: file.path),
               let parsed = FaithfulTextFile.parseUTF8(data: data) {
                externalConflictDiskFileByPath[file.path] = parsed
            }
        }
        guard let diskFaithful = externalConflictDiskFileByPath[file.path] else { return }
        if !isViewingExternalConflictDiff {
            preConflictDisplayMode = diffDisplayMode
        }
        externalConflictDiffResult = DiffParser.buildInMemorySideBySide(
            leftContent: diskFaithful.normalizedText,
            rightContent: editedRightContent,
            fileSizeBytes: max(diskFaithful.serialize().count, editedRightContent.utf8.count),
            workingFaithfulFile: diskFaithful
        )
        isViewingExternalConflictDiff = true
        diffDisplayMode = .sideBySide
    }

    func exitExternalConflictSideBySide() {
        guard isViewingExternalConflictDiff else { return }
        isViewingExternalConflictDiff = false
        externalConflictDiffResult = nil
        if let prev = preConflictDisplayMode {
            diffDisplayMode = prev
            if let activeID = activeWorkspaceTabID,
               let idx = workspaceTabs.firstIndex(where: { $0.id == activeID }) {
                workspaceTabs[idx].displayMode = prev
            }
        }
        preConflictDisplayMode = nil
    }

    func keepLocalChangesForExternalConflict() {
        guard let path = diffTarget?.filePath else { return }
        if let diskSHA = externalConflictDiskFileByPath[path]?.diskSHA256, !diskSHA.isEmpty {
            dismissedConflictDiskSHAByPath[path] = diskSHA
        }
        externalDiskConflictPath = nil
        exitExternalConflictSideBySide()
        statusBanner = "已保留本地版本，按 ⌘S 保存时将覆盖磁盘"
    }

    func reloadCurrentFileFromDisk() async {
        guard case let .workingFile(file) = diffTarget else { return }
        let targetMode = preConflictDisplayMode ?? diffDisplayMode
        externalDiskConflictPath = nil
        externalConflictDiskFileByPath.removeValue(forKey: file.path)
        dismissedConflictDiskSHAByPath.removeValue(forKey: file.path)
        isViewingExternalConflictDiff = false
        externalConflictDiffResult = nil
        preConflictDisplayMode = nil
        hasUnsavedDiffEdits = false
        if let activeID = activeWorkspaceTabID,
           let idx = workspaceTabs.firstIndex(where: { $0.id == activeID }) {
            workspaceTabs[idx].hasUnsavedEdits = false
        }
        await openWorkingDiff(
            for: file,
            preferredMode: targetMode,
            openAsSourceTab: activeWorkspaceTab?.kind == .sourceFile,
            autoScrollToDiff: false
        )
        markdownDocumentSyncToken += 1
        statusBanner = "已重新加载 \(file.path)"
    }

    private func evaluateMarkdownWebHostIdleState() {
        let hasRenderedMarkdownTab = workspaceTabs.contains { tab in
            tab.displayMode == .rendered &&
                FileTypeIcon.descriptor(for: tab.target.filePath).language == .markdown
        }
        if hasRenderedMarkdownTab {
            markdownWebHost.cancelIdleTeardown()
        } else {
            markdownWebHost.scheduleIdleTeardown()
        }
    }

    // MARK: - Local Agent CLI Interactive Actions

    func copyConflictResolutionPrompt() {
        guard let repo = activeRepo else { return }
        let prompt = AgentPromptBuilder.buildConflictResolutionPrompt(
            conflictPaths: unmergedConflictPaths,
            branch: repo.branch,
            repoPath: repo.path,
            config: agentConfig
        )
        copyTextToPasteboard(prompt)
        statusBanner = "已复制冲突解决 Prompt（可直接粘贴给任意 Agent）"
    }

    func resolveConflictsWithAgent() {
        guard let repo = activeRepo else { return }
        let prompt = AgentPromptBuilder.buildConflictResolutionPrompt(
            conflictPaths: unmergedConflictPaths,
            branch: repo.branch,
            repoPath: repo.path,
            config: agentConfig
        )
        launchInteractiveAgentOrCopy(
            prompt: prompt,
            title: "Agent · 解决冲突",
            kind: .conflictResolution,
            copyFallbackBanner: "已复制冲突解决 Prompt（请粘贴给 Agent）"
        )
    }

    func copyErrorFixPrompt() {
        guard let repo = activeRepo, let info = errorInfo else { return }
        let prompt = AgentPromptBuilder.buildErrorFixPrompt(
            title: info.title,
            detail: info.detail,
            branch: repo.branch,
            repoPath: repo.path,
            config: agentConfig
        )
        copyTextToPasteboard(prompt)
        statusBanner = "已复制报错修复 Prompt（可直接粘贴给任意 Agent）"
    }

    func fixCurrentErrorWithAgent() {
        guard let repo = activeRepo, let info = errorInfo else { return }
        let prompt = AgentPromptBuilder.buildErrorFixPrompt(
            title: info.title,
            detail: info.detail,
            branch: repo.branch,
            repoPath: repo.path,
            config: agentConfig
        )
        launchInteractiveAgentOrCopy(
            prompt: prompt,
            title: "Agent · 修复报错",
            kind: .errorFix,
            copyFallbackBanner: "已复制报错修复 Prompt（请粘贴给 Agent）"
        )
    }

    func discoverRunConfigurationsWithAgent() {
        guard let repo = activeRepo else { return }
        ensureRunConfigurationsLoaded(for: repo.path)
        let existingNames = (runConfigurationsByRepo[repo.path] ?? []).map(\.displayName)
        let prompt = AgentPromptBuilder.buildRunConfigDiscoveryPrompt(
            repoPath: repo.path,
            existingConfigNames: existingNames
        )
        launchInteractiveAgentOrCopy(
            prompt: prompt,
            title: "Agent · 扫描运行配置",
            kind: .runConfigDiscovery,
            copyFallbackBanner: "已复制运行配置扫描 Prompt（请粘贴给 Agent）"
        )
    }

    func freezeTerminalToRunConfig(tab: TerminalTab) {
        guard activeRepo != nil else { return }
        let output = terminalManager.recentTerminalOutput(for: tab, maxLines: 140, maxChars: 7500)
        let prompt = AgentPromptBuilder.buildFreezeTerminalPrompt(terminalOutput: output)
        launchInteractiveAgentOrCopy(
            prompt: prompt,
            title: "Agent · 固化运行配置",
            kind: .freezeTerminal,
            copyFallbackBanner: "已复制固化运行配置 Prompt（请粘贴给 Agent）"
        )
    }

    func diagnoseFailedRunTab(_ tab: TerminalTab) {
        guard activeRepo != nil else { return }
        let output = terminalManager.recentTerminalOutput(for: tab, maxLines: 140, maxChars: 7500)
        let prompt = AgentPromptBuilder.buildDiagnoseRunFailurePrompt(
            configName: tab.title,
            exitCode: tab.exitCode,
            terminalOutput: output
        )
        launchInteractiveAgentOrCopy(
            prompt: prompt,
            title: "Agent · 诊断运行失败",
            kind: .diagnoseRunFailure,
            copyFallbackBanner: "已复制运行失败诊断 Prompt（请粘贴给 Agent）"
        )
    }

    func launchInteractiveAgentOrCopy(
        prompt: String,
        title: String,
        kind: CLIActivityKind = .interactiveAgent,
        copyFallbackBanner: String
    ) {
        guard let repo = activeRepo else { return }
        if repo.isRemote {
            copyTextToPasteboard(prompt)
            statusBanner = "SSH 仓库暂不支持直接启动本地交互式 Agent，\(copyFallbackBanner)"
            return
        }
        guard agentConfig.isInteractiveConfigured else {
            copyTextToPasteboard(prompt)
            statusBanner = "\(copyFallbackBanner)（可在设置 → Agent 集成中配置）"
            return
        }
        let taskKind: AgentTaskKind = switch kind {
        case .commitMessage: .commitMessage
        case .errorAnalysis, .errorFix, .diagnoseRunFailure: .errorAnalysis
        case .conflictResolution, .modelDiscovery, .runConfigDiscovery, .freezeTerminal, .interactiveAgent: .conflictResolution
        }
        do {
            let cmd = try AgentBridge.buildInteractiveShellCommand(prompt: prompt, config: agentConfig, taskKind: taskKind)
            showTerminalOverlay = true
            terminalManager.launchAgentTab(
                for: activeTerminalRepoKey,
                workingDirectory: repo.path,
                title: title,
                shellCommand: cmd,
                extraEnv: makeAgentBridgeEnv(for: repo.path),
                fontSize: editorFontSize
            )
            cliActivityStore.recordImmediate(
                kind: kind,
                mode: .interactive,
                title: title,
                summary: "已在终端中启动「\(title)」",
                agentPreset: agentConfig.preset,
                model: agentConfig.effectiveModel(for: taskKind),
                command: cmd,
                workingDirectory: repo.path,
                repoName: repo.name,
                status: .launched,
                prompt: prompt
            )
            if activeSidebarTab == .agentSessions {
                refreshAgentSessions(force: false)
            }
            statusBanner = "已在终端中启动「\(title)」"
        } catch {
            cliActivityStore.recordImmediate(
                kind: kind,
                mode: .interactive,
                title: title,
                summary: error.localizedDescription,
                agentPreset: agentConfig.preset,
                model: agentConfig.effectiveModel(for: taskKind),
                command: agentConfig.preset.interactivePreview ?? agentConfig.customInteractiveCommand,
                workingDirectory: repo.path,
                repoName: repo.name,
                status: .failed,
                prompt: prompt,
                errorMessage: error.localizedDescription
            )
            copyTextToPasteboard(prompt)
            statusBanner = "启动 Agent 终端失败，已改为复制 Prompt：\(error.localizedDescription)"
        }
    }

    private static func previewHeadlessCommand(for config: AgentConfig, taskKind: AgentTaskKind = .commitMessage) -> String {
        if let built = try? AgentBridge.buildHeadlessCommand(config: config, taskKind: taskKind) {
            return built.command
        }
        return config.preset.headlessPreview ?? config.preset.title
    }

    private static func firstLineSummary(from text: String, maxLength: Int = 120) -> String {
        let first = text
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first(where: { !$0.isEmpty }) ?? ""
        if first.count <= maxLength {
            return first
        }
        return String(first.prefix(maxLength)) + "…"
    }

    private func copyTextToPasteboard(_ text: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    // MARK: - CLI Installer & Agent Guide

    func refreshCLIInstallStatus() async {
        cliInstallStatus = await CLIInstaller.checkStatus()
    }

    func installCLITool() async {
        isInstallingCLI = true
        cliInstallMessage = nil
        defer { isInstallingCLI = false }

        do {
            let installedURL = try CLIInstaller.install()
            await refreshCLIInstallStatus()
            if cliInstallStatus?.isInstallDirInShellPATH == false {
                cliInstallMessage = "已安装到 \(installedURL.path)，但 ~/.local/bin 不在当前 shell PATH 中"
            } else {
                cliInstallMessage = "已安装到 \(installedURL.path)"
            }
            statusBanner = "已安装 gitwish CLI"
        } catch {
            cliInstallMessage = "安装失败：\(error.localizedDescription)"
        }
    }

    func copyAgentGuideToPasteboard() {
        copyTextToPasteboard(AgentPromptBuilder.agentGuideMarkdown)
        statusBanner = "已复制 gitwish Agent 使用指南"
    }

    func copyCLIPathExportLine() {
        copyTextToPasteboard(CLIInstaller.pathExportLine)
        statusBanner = "已复制 PATH 配置命令"
    }

    // MARK: - IPC Server (Unix Domain Socket for gitwish CLI)

    func makeAgentBridgeEnv(for repoPath: String) -> [String: String] {
        var env: [String: String] = [
            IPCProtocol.envRepoKey: repoPath,
            IPCProtocol.envRequestIDKey: UUID().uuidString
        ]
        if let socketPath = ipcSocketPathProvider?() ?? ipcSocketPathBox.get() {
            env[IPCProtocol.envSocketKey] = socketPath
        }
        return env
    }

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

    func confirmPendingRunConfigProposal(selectedIDs: Set<UUID>) {
        guard let proposal = pendingRunConfigProposal else { return }
        let selected = proposal.configurations.filter { selectedIDs.contains($0.id) }
        guard !selected.isEmpty else {
            pendingRunConfigProposal = nil
            return
        }

        ensureRunConfigurationsLoaded(for: proposal.repoPath)
        var configs = runConfigStore.loadSharedProjectConfigurations(for: proposal.repoPath)
            ?? (runConfigurationsByRepo[proposal.repoPath] ?? []).filter { !$0.isLocalOnly }
        for var incoming in selected {
            incoming.source = .agent
            let lowerName = incoming.displayName.lowercased()
            if let existingIdx = configs.firstIndex(where: { $0.displayName.lowercased() == lowerName }) {
                configs[existingIdx] = incoming
            } else {
                configs.append(incoming)
            }
        }
        saveRunConfigurations(configs, selectedID: selected.first?.id, for: proposal.repoPath)
        pendingRunConfigProposal = nil
        statusBanner = "已保存 \(selected.count) 个运行配置"
    }

    func dismissPendingRunConfigProposal() {
        pendingRunConfigProposal = nil
    }

    private func normalizedRepoPath(_ path: String) -> String {
        URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
    }

    private func resolveIPCTargetRepo(requestedPath: String?) -> (repo: RepoItem?, resolvedPath: String)? {
        if let requestedPath, !requestedPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let normReq = normalizedRepoPath(requestedPath)
            if let matched = repos.first(where: { !$0.isRemote && normalizedRepoPath($0.path) == normReq }) {
                return (matched, matched.path)
            }
            if let root = try? StandaloneGitHelper.resolveRepoRoot(from: normReq) {
                if let matched = repos.first(where: { !$0.isRemote && normalizedRepoPath($0.path) == root }) {
                    return (matched, matched.path)
                }
                return (nil, root)
            }
            return (nil, normReq)
        }
        if let active = activeRepo, !active.isRemote {
            return (active, active.path)
        }
        return nil
    }

    private func isSameActiveRepo(_ repoPath: String) -> Bool {
        guard let active = activeRepo, !active.isRemote else { return false }
        return normalizedRepoPath(active.path) == normalizedRepoPath(repoPath)
    }

    func handleIPCRequest(_ request: IPCRequest) async -> IPCResponse {
        do {
            switch request.command {
            case .ping:
                return .success(id: request.id, payload: .message(IPCMessageResult(message: "pong")))

            case let .status(repoPath):
                guard let target = resolveIPCTargetRepo(requestedPath: repoPath) else {
                    return .failure(id: request.id, error: "当前没有打开本地 Git 仓库，请传入 --repo <path>")
                }
                if isSameActiveRepo(target.resolvedPath), let active = target.repo {
                    let flags = StandaloneGitHelper.operationFlags(at: active.path)
                    let changes = workingChanges.map { change in
                        IPCFileChange(
                            path: change.path,
                            status: change.status.label,
                            checked: change.isChecked,
                            isConflicted: change.status == .unmerged
                        )
                    }
                    let result = IPCStatusResult(
                        repoPath: active.path,
                        repoName: active.name,
                        branch: active.branch,
                        isMerging: flags.isMerging,
                        isRebasing: flags.isRebasing,
                        isCherryPicking: flags.isCherryPicking || isCherryPickInProgress,
                        hasConflicts: hasMergeConflicts,
                        changes: changes,
                        source: "gui"
                    )
                    return .success(id: request.id, payload: .status(result))
                } else {
                    let result = try StandaloneGitHelper.status(at: target.resolvedPath)
                    return .success(id: request.id, payload: .status(result))
                }

            case let .commitContext(repoPath, amend, paths):
                guard let target = resolveIPCTargetRepo(requestedPath: repoPath) else {
                    return .failure(id: request.id, error: "当前没有打开本地 Git 仓库，请传入 --repo <path>")
                }
                if isSameActiveRepo(target.resolvedPath), let active = target.repo {
                    let useAmend = amend ?? isAmend
                    let selectedFiles: [FileChange]
                    if let paths, !paths.isEmpty {
                        let pathSet = Set(paths)
                        selectedFiles = workingChanges.filter { pathSet.contains($0.path) }
                    } else {
                        selectedFiles = workingChanges.filter(\.isChecked)
                    }
                    let context = try await gitRunner(for: active).commitDiffContext(
                        at: active.path,
                        files: selectedFiles,
                        amend: useAmend
                    )
                    let result = IPCCommitContextResult(
                        repoPath: active.path,
                        branch: active.branch,
                        amend: useAmend,
                        checkedPaths: selectedFiles.map(\.path),
                        diffText: context.diffText,
                        previousMessage: context.previousMessage,
                        language: agentConfig.language,
                        useConventionalCommits: agentConfig.useConventionalCommits,
                        source: "gui"
                    )
                    return .success(id: request.id, payload: .commitContext(result))
                } else {
                    let result = try StandaloneGitHelper.commitContext(
                        at: target.resolvedPath,
                        amend: amend ?? false,
                        paths: paths,
                        config: agentConfig
                    )
                    return .success(id: request.id, payload: .commitContext(result))
                }

            case let .setCommitMessage(repoPath, message):
                let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else {
                    return .failure(id: request.id, error: "提交信息不能为空")
                }
                guard let target = resolveIPCTargetRepo(requestedPath: repoPath) else {
                    return .failure(id: request.id, error: "当前没有打开本地 Git 仓库，请传入 --repo <path>")
                }
                if isSameActiveRepo(target.resolvedPath) {
                    commitMessage = trimmed
                    statusBanner = "Agent 已填入提交信息"
                } else if let repo = target.repo {
                    var draft = commitDraftsByRepoID[repo.id] ?? RepoCommitDraft(message: "", isAmend: false)
                    draft.message = trimmed
                    commitDraftsByRepoID[repo.id] = draft
                } else {
                    return .failure(id: request.id, error: "仓库未在 GitWish GUI 中打开：\(target.resolvedPath)")
                }
                return .success(id: request.id, payload: .message(IPCMessageResult(message: "已填入提交信息（未自动提交）")))

            case let .conflictsList(repoPath):
                guard let target = resolveIPCTargetRepo(requestedPath: repoPath) else {
                    return .failure(id: request.id, error: "当前没有打开本地 Git 仓库，请传入 --repo <path>")
                }
                let result = try StandaloneGitHelper.listConflicts(at: target.resolvedPath)
                return .success(id: request.id, payload: .conflictsList(result))

            case let .conflictsShow(repoPath, filePath):
                guard let target = resolveIPCTargetRepo(requestedPath: repoPath) else {
                    return .failure(id: request.id, error: "当前没有打开本地 Git 仓库，请传入 --repo <path>")
                }
                let result = try StandaloneGitHelper.showConflict(at: target.resolvedPath, relativePath: filePath)
                return .success(id: request.id, payload: .conflictShow(result))

            case let .conflictsMarkResolved(repoPath, filePath):
                guard let target = resolveIPCTargetRepo(requestedPath: repoPath) else {
                    return .failure(id: request.id, error: "当前没有打开本地 Git 仓库，请传入 --repo <path>")
                }
                let result = try StandaloneGitHelper.markResolved(at: target.resolvedPath, relativePath: filePath)
                if isSameActiveRepo(target.resolvedPath) {
                    await refreshWorkingStatusOnly()
                    if result.remainingConflicts == 0 {
                        statusBanner = "所有冲突已解决，请检查后继续合并/变基"
                    } else {
                        statusBanner = "已标记解决 \(filePath)（剩余 \(result.remainingConflicts) 个冲突）"
                    }
                }
                return .success(id: request.id, payload: .conflictMarkResolved(result))

            case .errorLast:
                let result = IPCErrorLastResult(
                    repoPath: activeRepo?.path,
                    hasError: errorInfo != nil,
                    title: errorInfo?.title,
                    detail: errorInfo?.detail,
                    branch: activeRepo?.branch,
                    hasRemotes: branches.contains { $0.isRemote }
                )
                return .success(id: request.id, payload: .errorLast(result))

            case let .setErrorExplanation(_, markdown):
                let trimmed = markdown.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else {
                    return .failure(id: request.id, error: "报错解释内容不能为空")
                }
                errorAnalysisFailure = nil
                errorAnalysisResult = trimmed
                statusBanner = "Agent 已写入报错解释"
                if errorInfo != nil {
                    showErrorDetailSheet = true
                }
                return .success(id: request.id, payload: .message(IPCMessageResult(message: "已写入报错解释")))

            case let .runConfigList(repoPath):
                guard let target = resolveIPCTargetRepo(requestedPath: repoPath) else {
                    return .failure(id: request.id, error: "当前没有打开本地 Git 仓库，请传入 --repo <path>")
                }
                ensureRunConfigurationsLoaded(for: target.resolvedPath)
                let configs = runConfigurationsByRepo[target.resolvedPath] ?? []
                return .success(id: request.id, payload: .runConfigList(IPCRunConfigListResult(repoPath: target.resolvedPath, configurations: configs)))

            case let .runConfigPropose(repoPath, proposal):
                guard let target = resolveIPCTargetRepo(requestedPath: repoPath) else {
                    return .failure(id: request.id, error: "当前没有打开本地 Git 仓库，请传入 --repo <path>")
                }
                let configs = proposal.configurations.map { $0.toRunConfiguration() }.filter(\.hasExecutableSteps)
                guard !configs.isEmpty else {
                    return .failure(id: request.id, error: "提案中没有有效的运行配置命令")
                }
                var warningsByID: [UUID: [RunCommandRiskWarning]] = [:]
                var flatWarnings: [String] = []
                for cfg in configs {
                    let warnings = RunCommandSafetyChecker.inspect(cfg, workspaceRoot: target.resolvedPath)
                    if !warnings.isEmpty {
                        warningsByID[cfg.id] = warnings
                        flatWarnings.append(contentsOf: warnings.map { "[\(cfg.displayName)] \($0.reason)" })
                    }
                }
                pendingRunConfigProposal = PendingRunConfigProposal(
                    id: UUID(),
                    repoPath: target.resolvedPath,
                    repoName: (target.resolvedPath as NSString).lastPathComponent,
                    summary: proposal.summary,
                    configurations: configs,
                    warningsByConfigID: warningsByID
                )
                statusBanner = "收到 Agent 提交的 \(configs.count) 个运行配置提案，请确认"
                (NSApp as NSApplication?)?.activate(ignoringOtherApps: true)
                return .success(id: request.id, payload: .runConfigAction(IPCRunConfigActionResult(
                    repoPath: target.resolvedPath,
                    status: "proposed",
                    count: configs.count,
                    names: configs.map(\.displayName),
                    warnings: flatWarnings
                )))

            case let .runConfigAdd(repoPath, input, replaceExisting):
                guard let target = resolveIPCTargetRepo(requestedPath: repoPath) else {
                    return .failure(id: request.id, error: "当前没有打开本地 Git 仓库，请传入 --repo <path>")
                }
                var cfg = input.toRunConfiguration()
                cfg.source = .agent
                guard cfg.hasExecutableSteps else {
                    return .failure(id: request.id, error: "运行配置缺少有效命令")
                }
                let warnings = RunCommandSafetyChecker.inspect(cfg, workspaceRoot: target.resolvedPath)
                ensureRunConfigurationsLoaded(for: target.resolvedPath)
                var configs = runConfigStore.loadSharedProjectConfigurations(for: target.resolvedPath)
                    ?? (runConfigurationsByRepo[target.resolvedPath] ?? []).filter { !$0.isLocalOnly }
                let lowerName = cfg.displayName.lowercased()
                let status: String
                if replaceExisting, let idx = configs.firstIndex(where: { $0.displayName.lowercased() == lowerName }) {
                    configs[idx] = cfg
                    status = "updated"
                } else {
                    configs.append(cfg)
                    status = "added"
                }
                saveRunConfigurations(configs, selectedID: cfg.id, for: target.resolvedPath)
                statusBanner = "Agent 已\(status == "updated" ? "更新" : "添加")运行配置「\(cfg.displayName)」"
                return .success(id: request.id, payload: .runConfigAction(IPCRunConfigActionResult(
                    repoPath: target.resolvedPath,
                    status: status,
                    count: 1,
                    names: [cfg.displayName],
                    warnings: warnings.map(\.reason)
                )))
            }
        } catch {
            return .failure(id: request.id, error: error.localizedDescription)
        }
    }

    // MARK: - Lightweight Run Configuration Triggers

    private func handleWatchPathsChanged(_ relativePaths: [String], for repoID: String) {
        let configs = runConfigurationsByRepo[repoID] ?? []
        guard !configs.isEmpty else { return }
        let now = Date()

        for config in configs {
            guard let triggers = config.triggers,
                  triggers.matchesWatchPaths(relativePaths),
                  config.hasExecutableSteps else {
                continue
            }
            if let lastAt = lastAutoTriggerAtByConfigID[config.id],
               now.timeIntervalSince(lastAt) < 5.0 {
                continue
            }
            if terminalManager.isRunConfigurationRunning(configID: config.id, for: repoID) && config.mode == .oneshot {
                continue
            }
            lastAutoTriggerAtByConfigID[config.id] = now

            switch triggers.watchAction {
            case .autoRun:
                statusBanner = "文件变更触发自动运行「\(config.displayName)」"
                runConfiguration(config)
            case .prompt:
                pendingTriggeredRunConfig = config
                statusBanner = "相关文件已变更，可重新运行「\(config.displayName)」"
            }
            break
        }
    }

    private func fireGitEventTriggers(isCommit: Bool) {
        guard let repoID = activeRepoID else { return }
        let configs = runConfigurationsByRepo[repoID] ?? []
        for config in configs {
            guard let triggers = config.triggers, config.hasExecutableSteps else { continue }
            let matched = isCommit ? triggers.onGitCommit : triggers.onBranchSwitch
            guard matched else { continue }
            if triggers.watchAction == .autoRun {
                statusBanner = isCommit
                    ? "提交后自动触发「\(config.displayName)」"
                    : "切换分支后自动触发「\(config.displayName)」"
                runConfiguration(config)
            } else {
                pendingTriggeredRunConfig = config
                statusBanner = isCommit
                    ? "提交完成，可运行「\(config.displayName)」"
                    : "分支已切换，可运行「\(config.displayName)」"
            }
            break
        }
    }
}
