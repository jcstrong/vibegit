import Foundation

/// Extensible trigger contexts so AI buttons can be placed anywhere across VibeGit.
enum AIActionSource: Codable, Equatable, Hashable, Sendable {
    case commandError(title: String, detail: String)
    case manualChat
    case conflictFile(path: String)
    case branchAction(branch: String)
    case commitEntry(hash: String, subject: String)
    case diffHunk(path: String, summary: String)
    case runConfigDiscovery
    case runConfigFreeze
    case runConfigDiagnose(configName: String)

    var badgeTitle: String {
        switch self {
        case let .commandError(title, _):
            return title.isEmpty ? "操作报错" : title
        case .manualChat:
            return "Git 对话"
        case .conflictFile:
            return "冲突处理"
        case .branchAction:
            return "分支操作"
        case .commitEntry:
            return "提交分析"
        case .diffHunk:
            return "变更块处理"
        case .runConfigDiscovery:
            return "扫描运行配置"
        case .runConfigFreeze:
            return "固化终端流程"
        case .runConfigDiagnose:
            return "诊断运行失败"
        }
    }

    var systemImage: String {
        switch self {
        case .commandError:
            return "exclamationmark.triangle.fill"
        case .manualChat:
            return "sparkles"
        case .conflictFile:
            return "arrow.triangle.merge"
        case .branchAction:
            return "arrow.triangle.branch"
        case .commitEntry:
            return "clock.arrow.circlepath"
        case .diffHunk:
            return "doc.text.magnifyingglass"
        case .runConfigDiscovery:
            return "wand.and.stars"
        case .runConfigFreeze:
            return "pin.square"
        case .runConfigDiagnose:
            return "stethoscope"
        }
    }

    var initialPromptSummary: String {
        switch self {
        case let .commandError(title, detail):
            let firstLine = detail
                .components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .first { !$0.isEmpty && !$0.hasPrefix("$ ") && !$0.hasPrefix("Exit code:") }
            return firstLine.map { "\(title): \($0)" } ?? title
        case .manualChat:
            return "新的 Git 助手对话"
        case let .conflictFile(path):
            return "解决文件冲突: \(path)"
        case let .branchAction(branch):
            return "处理分支: \(branch)"
        case let .commitEntry(hash, subject):
            return "提交 \(String(hash.prefix(7))): \(subject)"
        case let .diffHunk(path, summary):
            return "\(path) (\(summary))"
        case .runConfigDiscovery:
            return "扫描项目并推荐常用运行配置"
        case .runConfigFreeze:
            return "将近期终端命令固化为运行配置"
        case let .runConfigDiagnose(configName):
            return "诊断运行配置失败: \(configName)"
        }
    }
}

enum AISessionStatus: String, Codable, Equatable, Sendable {
    case running
    case awaitingChoice
    case resolved
    case chat
    case failed

    var displayLabel: String {
        switch self {
        case .running: return "处理中"
        case .awaitingChoice: return "待确认"
        case .resolved: return "已解决"
        case .chat: return "对话中"
        case .failed: return "失败"
        }
    }
}

enum RemoteHostingProvider: String, Codable, CaseIterable, Identifiable, Sendable {
    case github = "github"
    case gitlab = "gitlab"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .github: return "GitHub"
        case .gitlab: return "GitLab"
        }
    }

    var cliExecutableName: String {
        switch self {
        case .github: return "gh"
        case .gitlab: return "glab"
        }
    }
}

enum RemoteRepoVisibility: String, Codable, CaseIterable, Identifiable, Sendable {
    case `private` = "private"
    case `public` = "public"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .private: return "私有 (Private)"
        case .public: return "公开 (Public)"
        }
    }
}

/// Structured executable actions that AI or quick-option cards can run.
enum AIGitOperation: Codable, Equatable, Sendable {
    /// Standard git CLI arguments (e.g. `["pull", "--rebase"]`, `["push", "-u", "origin", "main"]`)
    case git(arguments: [String])
    /// Create a remote repository via local CLI (`gh` / `glab`) or Personal Access Token API, bind remote, and push
    case createRemoteAndPush(
        provider: RemoteHostingProvider,
        repoName: String,
        visibility: RemoteRepoVisibility,
        remoteName: String
    )
    /// Bind an existing remote URL (`git remote add` or `set-url`) and push current branch with `-u`
    case setRemoteAndPush(remoteName: String, remoteURL: String)

    var displayCommandPreview: String {
        switch self {
        case let .git(arguments):
            return "git " + arguments.joined(separator: " ")
        case let .createRemoteAndPush(provider, repoName, visibility, remoteName):
            return "在 \(provider.displayName) 新建\(visibility == .private ? "私有" : "公开")仓库 \(repoName) 并推送至 \(remoteName)"
        case let .setRemoteAndPush(remoteName, remoteURL):
            let urlDisplay = remoteURL.isEmpty ? "<仓库地址>" : remoteURL
            return "关联远端 \(remoteName) -> \(urlDisplay) 并推送当前分支"
        }
    }
}

enum AIChoiceInputKind: Codable, Equatable, Sendable {
    case none
    case createRemoteRepo(
        defaultName: String,
        defaultVisibility: RemoteRepoVisibility,
        defaultProvider: RemoteHostingProvider
    )
    case existingRemoteURL(
        placeholder: String,
        defaultRemoteName: String
    )
}

struct AIChoiceOption: Identifiable, Codable, Equatable, Sendable {
    var id: String
    var title: String
    var subtitle: String
    var isDestructive: Bool
    var inputKind: AIChoiceInputKind
    var operations: [AIGitOperation]

    init(
        id: String = UUID().uuidString,
        title: String,
        subtitle: String = "",
        isDestructive: Bool = false,
        inputKind: AIChoiceInputKind = .none,
        operations: [AIGitOperation] = []
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.isDestructive = isDestructive
        self.inputKind = inputKind
        self.operations = operations
    }
}

struct AIChoicePrompt: Codable, Equatable, Sendable {
    var question: String
    var options: [AIChoiceOption]
    var selectedOptionID: String?
    var resolvedSummary: String?

    var isPending: Bool {
        selectedOptionID == nil
    }
}

struct AICommandExecutionRecord: Identifiable, Codable, Equatable, Sendable {
    var id: UUID
    var commandDisplay: String
    var exitCode: Int32
    var output: String
    var succeeded: Bool
    var timestamp: Date

    init(
        id: UUID = UUID(),
        commandDisplay: String,
        exitCode: Int32,
        output: String,
        succeeded: Bool,
        timestamp: Date = Date()
    ) {
        self.id = id
        self.commandDisplay = commandDisplay
        self.exitCode = exitCode
        self.output = output
        self.succeeded = succeeded
        self.timestamp = timestamp
    }
}

enum AIMessageRole: String, Codable, Equatable, Sendable {
    case user
    case assistant
    case system
}

// MARK: - AI Run Configuration Proposals

enum AIRunConfigProposalAction: String, Codable, Equatable, Sendable {
    case create
    case update

    var displayLabel: String {
        switch self {
        case .create: return "新增"
        case .update: return "更新"
        }
    }
}

struct AIRunConfigProposalItem: Identifiable, Codable, Equatable, Sendable {
    var id: UUID
    var action: AIRunConfigProposalAction
    var targetConfigID: UUID?
    var configuration: RunConfiguration
    var previousConfiguration: RunConfiguration?
    var warnings: [RunCommandRiskWarning]
    var appliedAt: Date?

    init(
        id: UUID = UUID(),
        action: AIRunConfigProposalAction,
        targetConfigID: UUID? = nil,
        configuration: RunConfiguration,
        previousConfiguration: RunConfiguration? = nil,
        warnings: [RunCommandRiskWarning] = [],
        appliedAt: Date? = nil
    ) {
        self.id = id
        self.action = action
        self.targetConfigID = targetConfigID
        self.configuration = configuration
        self.previousConfiguration = previousConfiguration
        self.warnings = warnings
        self.appliedAt = appliedAt
    }
}

struct AIRunConfigProposal: Codable, Equatable, Sendable {
    var summary: String
    var items: [AIRunConfigProposalItem]
    var warnings: [String]

    init(
        summary: String,
        items: [AIRunConfigProposalItem],
        warnings: [String] = []
    ) {
        self.summary = summary
        self.items = items
        self.warnings = warnings
    }
}

struct AISessionMessage: Identifiable, Codable, Equatable, Sendable {
    var id: UUID
    var role: AIMessageRole
    var content: String
    var createdAt: Date
    var executions: [AICommandExecutionRecord]
    var choicePrompt: AIChoicePrompt?
    var runConfigProposal: AIRunConfigProposal?

    init(
        id: UUID = UUID(),
        role: AIMessageRole,
        content: String,
        createdAt: Date = Date(),
        executions: [AICommandExecutionRecord] = [],
        choicePrompt: AIChoicePrompt? = nil,
        runConfigProposal: AIRunConfigProposal? = nil
    ) {
        self.id = id
        self.role = role
        self.content = content
        self.createdAt = createdAt
        self.executions = executions
        self.choicePrompt = choicePrompt
        self.runConfigProposal = runConfigProposal
    }

    private enum CodingKeys: String, CodingKey {
        case id, role, content, createdAt, executions, choicePrompt, runConfigProposal
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(UUID.self, forKey: .id)
        self.role = try container.decode(AIMessageRole.self, forKey: .role)
        self.content = try container.decode(String.self, forKey: .content)
        self.createdAt = try container.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
        self.executions = try container.decodeIfPresent([AICommandExecutionRecord].self, forKey: .executions) ?? []
        self.choicePrompt = try container.decodeIfPresent(AIChoicePrompt.self, forKey: .choicePrompt)
        self.runConfigProposal = try container.decodeIfPresent(AIRunConfigProposal.self, forKey: .runConfigProposal)
    }
}

/// Lightweight metadata kept in memory for the history list (< 200 bytes per entry).
struct AISessionSummary: Identifiable, Codable, Equatable, Sendable {
    var id: UUID
    var repoPath: String
    var repoName: String
    var source: AIActionSource
    var title: String
    var lastOutcomeSummary: String
    var status: AISessionStatus
    var createdAt: Date
    var updatedAt: Date
}

/// Full conversation detail loaded on-demand from disk only for the currently viewed session.
struct AISessionDetail: Identifiable, Codable, Equatable, Sendable {
    var id: UUID
    var repoPath: String
    var repoName: String
    var source: AIActionSource
    var title: String
    var status: AISessionStatus
    var createdAt: Date
    var updatedAt: Date
    var initialRepoSnapshot: String
    var messages: [AISessionMessage]

    func toSummary() -> AISessionSummary {
        let latestText: String = {
            if let lastMsg = messages.last(where: { !$0.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) {
                let firstLine = lastMsg.content
                    .components(separatedBy: .newlines)
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                    .first { !$0.isEmpty } ?? ""
                return String(firstLine.prefix(100))
            }
            return source.initialPromptSummary
        }()

        return AISessionSummary(
            id: id,
            repoPath: repoPath,
            repoName: repoName,
            source: source,
            title: title,
            lastOutcomeSummary: latestText,
            status: status,
            createdAt: createdAt,
            updatedAt: updatedAt
        )
    }
}
