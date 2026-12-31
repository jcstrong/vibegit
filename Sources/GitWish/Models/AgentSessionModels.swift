import Foundation
import GitWishCore

// MARK: - Source Enum

enum AgentSessionSource: String, CaseIterable, Identifiable, Hashable, Codable, Sendable {
    case claude
    case antigravityCLI
    case opencode
    case codex
    case custom

    var id: String { rawValue }

    static var builtInCases: [AgentSessionSource] {
        [.claude, .antigravityCLI, .opencode, .codex]
    }

    var displayName: String {
        switch self {
        case .claude: return "Claude Code"
        case .antigravityCLI: return "Antigravity CLI"
        case .opencode: return "OpenCode"
        case .codex: return "Codex"
        case .custom: return "自定义"
        }
    }

    var defaultExecutableName: String? {
        switch self {
        case .claude: return "claude"
        case .antigravityCLI: return "agy"
        case .opencode: return "opencode"
        case .codex: return "codex"
        case .custom: return nil
        }
    }

    var systemImage: String {
        switch self {
        case .claude: return "sparkles"
        case .antigravityCLI: return "terminal.fill"
        case .opencode: return "chevron.left.forwardslash.chevron.right"
        case .codex: return "cpu"
        case .custom: return "wrench.and.screwdriver"
        }
    }
}

// MARK: - Session Item

struct AgentSessionItem: Identifiable, Hashable, Codable, Sendable {
    let id: String
    let source: AgentSessionSource
    let sessionID: String
    let title: String
    let directory: String
    let updatedAt: Date
    let messageCount: Int?
    let extra: [String: String]

    init(
        id: String? = nil,
        source: AgentSessionSource,
        sessionID: String,
        title: String,
        directory: String,
        updatedAt: Date,
        messageCount: Int? = nil,
        extra: [String: String] = [:]
    ) {
        self.source = source
        self.sessionID = sessionID
        self.id = id ?? "\(source.rawValue):\(sessionID)"
        self.title = title
        self.directory = directory
        self.updatedAt = updatedAt
        self.messageCount = messageCount
        self.extra = extra
    }

    var revealPath: String {
        extra["filePath"] ?? extra["dbPath"] ?? directory
    }

    var runtimeKey: String {
        "\(source.rawValue):\(sessionID)"
    }

    var utilitySessionKind: AgentUtilitySessionKind? {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix(GitWishSessionTag.commit) { return .commit }
        if trimmed.hasPrefix(GitWishSessionTag.conflict) { return .conflict }
        if trimmed.hasPrefix(GitWishSessionTag.errorExplain) || trimmed.hasPrefix(GitWishSessionTag.errorFix) { return .error }
        if trimmed.hasPrefix(GitWishSessionTag.runConfig) { return .runConfig }

        // Legacy fallback matching before tags were added.
        if trimmed.contains("Write a commit message for the following Git changes") { return .commit }
        if trimmed.contains("You are helping resolve Git merge/rebase") { return .conflict }
        if trimmed.contains("A Git operation failed in this repository") { return .error }
        if trimmed.contains("请扫描当前项目") || trimmed.contains("请从下面这段近期终端输出中提炼") { return .runConfig }
        return nil
    }

    var isGitWishUtilitySession: Bool {
        utilitySessionKind != nil
    }

    var displayTitleWithoutUtilityTag: String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        for tag in [
            GitWishSessionTag.commit,
            GitWishSessionTag.conflict,
            GitWishSessionTag.errorExplain,
            GitWishSessionTag.errorFix,
            GitWishSessionTag.runConfig
        ] where trimmed.hasPrefix(tag) {
            let rest = String(trimmed.dropFirst(tag.count)).trimmingCharacters(in: .whitespacesAndNewlines)
            return rest.isEmpty ? (utilitySessionKind?.badgeTitle ?? trimmed) : rest
        }
        return trimmed
    }
}

enum AgentUtilitySessionKind: String, Sendable, Equatable {
    case commit
    case conflict
    case error
    case runConfig

    var badgeTitle: String {
        switch self {
        case .commit: return "提交"
        case .conflict: return "冲突"
        case .error: return "报错"
        case .runConfig: return "运行配置"
        }
    }
}

// MARK: - Errors

enum AgentSessionProviderError: Error, LocalizedError, Equatable, Sendable {
    case notInstalled(executable: String)
    case dataNotFound(path: String)
    case formatChanged(reason: String)
    case io(message: String)

    var shortBadge: String {
        switch self {
        case .notInstalled: return "未安装"
        case .dataNotFound: return "无数据"
        case .formatChanged: return "格式变化"
        case .io: return "读取失败"
        }
    }

    var errorDescription: String? {
        switch self {
        case let .notInstalled(executable):
            return "未检测到可执行文件「\(executable)」"
        case let .dataNotFound(path):
            return "未找到会话数据路径：\(path)"
        case let .formatChanged(reason):
            return "数据格式变化：\(reason)"
        case let .io(message):
            return "读取失败：\(message)"
        }
    }
}

// MARK: - Session File Attribution Match

struct SessionFileMatch: Identifiable, Equatable, Sendable {
    var id: String { session.id }
    let session: AgentSessionItem
    let providerDisplayName: String
    let matchedPaths: Set<String>
    let overlappingPaths: Set<String>

    var matchedCount: Int { matchedPaths.count }
    var overlappingCount: Int { overlappingPaths.count }
}

// MARK: - Query & Provider Protocol

struct AgentSessionQuery: Equatable, Sendable {
    let directory: String
    let includeSubdirectories: Bool
    let limit: Int
    let onlyResumableInCLI: Bool

    init(
        directory: String,
        includeSubdirectories: Bool = false,
        limit: Int = 200,
        onlyResumableInCLI: Bool = false
    ) {
        self.directory = directory
        self.includeSubdirectories = includeSubdirectories
        self.limit = limit
        self.onlyResumableInCLI = onlyResumableInCLI
    }
}

protocol AgentSessionProvider: Sendable {
    var id: String { get }
    var source: AgentSessionSource { get }
    var displayName: String { get }
    var homeDirectory: URL { get }
    var executableOverride: String? { get }
    var dataDirectoryOverride: URL? { get }

    func fetchSessions(query: AgentSessionQuery) async throws -> [AgentSessionItem]
    func resumeCommand(for item: AgentSessionItem) -> String
    func newSessionCommand(in directory: String) -> String

    /// Returns repo-relative file paths edited by `item` (optionally after `since` and intersected with
    /// `candidateRelativePaths` when non-empty).
    func editedFilePaths(
        for item: AgentSessionItem,
        since: Date?,
        directory: String,
        candidateRelativePaths: Set<String>
    ) async -> Set<String>

    /// Returns repo-relative file paths edited by `item` using optional per-file commit cutoffs
    /// (`sinceByRelativePath`), falling back to global `since` for paths without a per-file cutoff.
    func editedFilePaths(
        for item: AgentSessionItem,
        since: Date?,
        sinceByRelativePath: [String: Date],
        directory: String,
        candidateRelativePaths: Set<String>
    ) async -> Set<String>
}

extension AgentSessionProvider {
    func editedFilePaths(
        for item: AgentSessionItem,
        since: Date?,
        directory: String,
        candidateRelativePaths: Set<String>
    ) async -> Set<String> {
        []
    }

    func editedFilePaths(
        for item: AgentSessionItem,
        since: Date?,
        sinceByRelativePath: [String: Date],
        directory: String,
        candidateRelativePaths: Set<String>
    ) async -> Set<String> {
        await editedFilePaths(
            for: item,
            since: since,
            directory: directory,
            candidateRelativePaths: candidateRelativePaths
        )
    }
}

// MARK: - Settings

struct BuiltInAgentSessionSourceConfig: Equatable, Codable, Sendable {
    var isEnabled: Bool
    var executableOverride: String
    var dataDirectoryOverride: String

    init(
        isEnabled: Bool = true,
        executableOverride: String = "",
        dataDirectoryOverride: String = ""
    ) {
        self.isEnabled = isEnabled
        self.executableOverride = executableOverride
        self.dataDirectoryOverride = dataDirectoryOverride
    }

    var normalizedExecutableOverride: String? {
        let trimmed = executableOverride.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    func normalizedDataDirectoryOverride(homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL? {
        let trimmed = dataDirectoryOverride.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let expanded = AgentSessionPathMatcher.expandTilde(trimmed, homeDirectory: homeDirectory)
        return URL(fileURLWithPath: expanded)
    }
}

struct CustomAgentSessionSourceConfig: Identifiable, Equatable, Codable, Sendable {
    var id: UUID
    var name: String
    var isEnabled: Bool
    var listCommand: String
    var resumeCommandTemplate: String
    var newCommand: String

    init(
        id: UUID = UUID(),
        name: String = "",
        isEnabled: Bool = true,
        listCommand: String = "",
        resumeCommandTemplate: String = "",
        newCommand: String = ""
    ) {
        self.id = id
        self.name = name
        self.isEnabled = isEnabled
        self.listCommand = listCommand
        self.resumeCommandTemplate = resumeCommandTemplate
        self.newCommand = newCommand
    }

    var effectiveName: String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "自定义来源" : trimmed
    }
}

struct AgentSessionSettings: Equatable, Codable, Sendable {
    static let defaultsKey = "gitwish.agentSessions.settings"

    var builtInConfigs: [AgentSessionSource: BuiltInAgentSessionSourceConfig]
    var customSources: [CustomAgentSessionSourceConfig]
    var includeSubdirectories: Bool

    init(
        builtInConfigs: [AgentSessionSource: BuiltInAgentSessionSourceConfig] = Self.defaultBuiltInConfigs(),
        customSources: [CustomAgentSessionSourceConfig] = [],
        includeSubdirectories: Bool = false
    ) {
        var normalized = Self.defaultBuiltInConfigs()
        for (source, config) in builtInConfigs where source != .custom {
            normalized[source] = config
        }
        self.builtInConfigs = normalized
        self.customSources = customSources
        self.includeSubdirectories = includeSubdirectories
    }

    static func defaultBuiltInConfigs() -> [AgentSessionSource: BuiltInAgentSessionSourceConfig] {
        var map: [AgentSessionSource: BuiltInAgentSessionSourceConfig] = [:]
        for source in AgentSessionSource.builtInCases {
            map[source] = BuiltInAgentSessionSourceConfig()
        }
        return map
    }

    func config(for source: AgentSessionSource) -> BuiltInAgentSessionSourceConfig {
        builtInConfigs[source] ?? BuiltInAgentSessionSourceConfig()
    }

    mutating func setConfig(_ config: BuiltInAgentSessionSourceConfig, for source: AgentSessionSource) {
        guard source != .custom else { return }
        builtInConfigs[source] = config
    }

    static func load(from defaults: UserDefaults = .standard) -> AgentSessionSettings {
        guard let data = defaults.data(forKey: defaultsKey),
              let decoded = try? JSONDecoder().decode(AgentSessionSettings.self, from: data) else {
            return AgentSessionSettings()
        }
        var merged = Self.defaultBuiltInConfigs()
        for (source, config) in decoded.builtInConfigs where source != .custom {
            merged[source] = config
        }
        return AgentSessionSettings(
            builtInConfigs: merged,
            customSources: decoded.customSources,
            includeSubdirectories: decoded.includeSubdirectories
        )
    }

    func save(to defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(self) {
            defaults.set(data, forKey: Self.defaultsKey)
        }
    }
}
