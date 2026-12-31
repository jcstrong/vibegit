import Foundation
import Darwin

public enum IPCProtocol {
    public static let envSocketKey = "GITWISH_IPC_SOCKET"
    public static let envRepoKey = "GITWISH_REPO"
    public static let envRequestIDKey = "GITWISH_REQUEST_ID"
    public static let maxMessageBytes = 8 * 1024 * 1024

    public static func defaultSocketURL() -> URL {
        if let override = ProcessInfo.processInfo.environment[envSocketKey]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !override.isEmpty {
            return URL(fileURLWithPath: override)
        }
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
        let candidate = appSupport
            .appendingPathComponent("GitWish", isDirectory: true)
            .appendingPathComponent("ipc.sock")
        // macOS sockaddr_un.sun_path limit is 104 bytes including null terminator.
        if candidate.path.utf8.count >= 100 {
            return URL(fileURLWithPath: "/tmp/gitwish-\(getuid()).sock")
        }
        return candidate
    }
}

public struct IPCRequest: Codable, Equatable, Sendable {
    public let id: String
    public let command: IPCCommand

    public init(id: String = UUID().uuidString, command: IPCCommand) {
        self.id = id
        self.command = command
    }
}

public enum IPCCommand: Codable, Equatable, Sendable {
    case ping
    case status(repoPath: String?)
    case commitContext(repoPath: String?, amend: Bool?, paths: [String]?)
    case setCommitMessage(repoPath: String?, message: String)
    case conflictsList(repoPath: String?)
    case conflictsShow(repoPath: String?, path: String)
    case conflictsMarkResolved(repoPath: String?, path: String)
    case errorLast(repoPath: String?)
    case setErrorExplanation(repoPath: String?, markdown: String)
    case runConfigList(repoPath: String?)
    case runConfigPropose(repoPath: String?, proposal: RunConfigCLIProposal)
    case runConfigAdd(repoPath: String?, config: RunConfigCLIInput, replaceExisting: Bool)
}

public struct IPCResponse: Codable, Equatable, Sendable {
    public let id: String
    public let ok: Bool
    public let payload: IPCPayload?
    public let error: String?

    public init(id: String, ok: Bool, payload: IPCPayload? = nil, error: String? = nil) {
        self.id = id
        self.ok = ok
        self.payload = payload
        self.error = error
    }

    public static func success(id: String, payload: IPCPayload) -> IPCResponse {
        IPCResponse(id: id, ok: true, payload: payload, error: nil)
    }

    public static func failure(id: String, error: String) -> IPCResponse {
        IPCResponse(id: id, ok: false, payload: nil, error: error)
    }
}

public enum IPCPayload: Codable, Equatable, Sendable {
    case message(IPCMessageResult)
    case status(IPCStatusResult)
    case commitContext(IPCCommitContextResult)
    case conflictsList(IPCConflictsListResult)
    case conflictShow(IPCConflictShowResult)
    case conflictMarkResolved(IPCConflictMarkResolvedResult)
    case errorLast(IPCErrorLastResult)
    case runConfigList(IPCRunConfigListResult)
    case runConfigAction(IPCRunConfigActionResult)
}

// MARK: - DTOs

public struct IPCMessageResult: Codable, Equatable, Sendable {
    public let message: String

    public init(message: String) {
        self.message = message
    }
}

public struct IPCFileChange: Codable, Equatable, Sendable {
    public let path: String
    public let status: String
    public let checked: Bool
    public let isConflicted: Bool

    public init(path: String, status: String, checked: Bool, isConflicted: Bool) {
        self.path = path
        self.status = status
        self.checked = checked
        self.isConflicted = isConflicted
    }
}

public struct IPCStatusResult: Codable, Equatable, Sendable {
    public let repoPath: String
    public let repoName: String
    public let branch: String
    public let isMerging: Bool
    public let isRebasing: Bool
    public let isCherryPicking: Bool
    public let hasConflicts: Bool
    public let changes: [IPCFileChange]
    public let source: String

    public init(
        repoPath: String,
        repoName: String,
        branch: String,
        isMerging: Bool,
        isRebasing: Bool,
        isCherryPicking: Bool,
        hasConflicts: Bool,
        changes: [IPCFileChange],
        source: String
    ) {
        self.repoPath = repoPath
        self.repoName = repoName
        self.branch = branch
        self.isMerging = isMerging
        self.isRebasing = isRebasing
        self.isCherryPicking = isCherryPicking
        self.hasConflicts = hasConflicts
        self.changes = changes
        self.source = source
    }
}

public struct IPCCommitContextResult: Codable, Equatable, Sendable {
    public let repoPath: String
    public let branch: String
    public let amend: Bool
    public let checkedPaths: [String]
    public let diffText: String
    public let previousMessage: String?
    public let language: CommitMessageLanguage
    public let useConventionalCommits: Bool
    public let source: String

    public init(
        repoPath: String,
        branch: String,
        amend: Bool,
        checkedPaths: [String],
        diffText: String,
        previousMessage: String?,
        language: CommitMessageLanguage,
        useConventionalCommits: Bool,
        source: String
    ) {
        self.repoPath = repoPath
        self.branch = branch
        self.amend = amend
        self.checkedPaths = checkedPaths
        self.diffText = diffText
        self.previousMessage = previousMessage
        self.language = language
        self.useConventionalCommits = useConventionalCommits
        self.source = source
    }
}

public struct IPCConflictFileItem: Codable, Equatable, Sendable {
    public let path: String
    public let code: String
    public let description: String

    public init(path: String, code: String, description: String) {
        self.path = path
        self.code = code
        self.description = description
    }
}

public struct IPCConflictsListResult: Codable, Equatable, Sendable {
    public let repoPath: String
    public let branch: String
    public let conflicts: [IPCConflictFileItem]

    public init(repoPath: String, branch: String, conflicts: [IPCConflictFileItem]) {
        self.repoPath = repoPath
        self.branch = branch
        self.conflicts = conflicts
    }
}

public struct IPCConflictHunk: Codable, Equatable, Sendable {
    public let startLine: Int
    public let endLine: Int
    public let ours: String
    public let base: String?
    public let theirs: String
    public let raw: String

    public init(startLine: Int, endLine: Int, ours: String, base: String?, theirs: String, raw: String) {
        self.startLine = startLine
        self.endLine = endLine
        self.ours = ours
        self.base = base
        self.theirs = theirs
        self.raw = raw
    }
}

public struct IPCConflictShowResult: Codable, Equatable, Sendable {
    public let repoPath: String
    public let path: String
    public let ours: String?
    public let theirs: String?
    public let base: String?
    public let workingContent: String
    public let hunks: [IPCConflictHunk]

    public init(
        repoPath: String,
        path: String,
        ours: String?,
        theirs: String?,
        base: String?,
        workingContent: String,
        hunks: [IPCConflictHunk]
    ) {
        self.repoPath = repoPath
        self.path = path
        self.ours = ours
        self.theirs = theirs
        self.base = base
        self.workingContent = workingContent
        self.hunks = hunks
    }
}

public struct IPCConflictMarkResolvedResult: Codable, Equatable, Sendable {
    public let repoPath: String
    public let path: String
    public let staged: Bool
    public let remainingConflicts: Int

    public init(repoPath: String, path: String, staged: Bool, remainingConflicts: Int) {
        self.repoPath = repoPath
        self.path = path
        self.staged = staged
        self.remainingConflicts = remainingConflicts
    }
}

public struct IPCErrorLastResult: Codable, Equatable, Sendable {
    public let repoPath: String?
    public let hasError: Bool
    public let title: String?
    public let detail: String?
    public let branch: String?
    public let hasRemotes: Bool

    public init(
        repoPath: String?,
        hasError: Bool,
        title: String?,
        detail: String?,
        branch: String?,
        hasRemotes: Bool
    ) {
        self.repoPath = repoPath
        self.hasError = hasError
        self.title = title
        self.detail = detail
        self.branch = branch
        self.hasRemotes = hasRemotes
    }
}

public struct RunConfigCLIStepInput: Codable, Equatable, Sendable {
    public let name: String?
    public let command: String
    public let workingDirectory: String?

    public init(name: String? = nil, command: String, workingDirectory: String? = nil) {
        self.name = name
        self.command = command
        self.workingDirectory = workingDirectory
    }
}

public struct RunConfigCLIInput: Codable, Equatable, Sendable {
    public let name: String
    public let command: String?
    public let steps: [RunConfigCLIStepInput]?
    public let mode: RunTaskMode?
    public let port: Int?
    public let workingDirectory: String?
    public let env: [String: String]?

    public init(
        name: String,
        command: String? = nil,
        steps: [RunConfigCLIStepInput]? = nil,
        mode: RunTaskMode? = nil,
        port: Int? = nil,
        workingDirectory: String? = nil,
        env: [String: String]? = nil
    ) {
        self.name = name
        self.command = command
        self.steps = steps
        self.mode = mode
        self.port = port
        self.workingDirectory = workingDirectory
        self.env = env
    }

    public func toRunConfiguration() -> RunConfiguration {
        let resolvedSteps: [RunStep]
        if let steps, !steps.isEmpty {
            resolvedSteps = steps.map {
                RunStep(
                    name: $0.name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
                    command: $0.command,
                    workingDirectory: $0.workingDirectory ?? ""
                )
            }
        } else if let command, !command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            resolvedSteps = [RunStep(name: name.isEmpty ? "运行" : name, command: command)]
        } else {
            resolvedSteps = []
        }

        let resolvedEnv: [RunEnvVar] = (env ?? [:])
            .sorted { $0.key < $1.key }
            .map { RunEnvVar(key: $0.key, value: $0.value, isEnabled: true) }

        let lifecycle: RunLifecycleConfig? = port.map { RunLifecycleConfig(port: $0) }
        let resolvedMode: RunTaskMode = mode ?? (port != nil ? .service : .oneshot)

        return RunConfiguration(
            name: name.trimmingCharacters(in: .whitespacesAndNewlines),
            mode: resolvedMode,
            steps: resolvedSteps,
            workingDirectory: workingDirectory ?? "",
            environmentVariables: resolvedEnv,
            lifecycle: lifecycle,
            source: .agent
        )
    }
}

public struct RunConfigCLIProposal: Codable, Equatable, Sendable {
    public let summary: String?
    public let configurations: [RunConfigCLIInput]

    public init(summary: String? = nil, configurations: [RunConfigCLIInput]) {
        self.summary = summary
        self.configurations = configurations
    }
}

public struct IPCRunConfigListResult: Codable, Equatable, Sendable {
    public let repoPath: String
    public let configurations: [RunConfiguration]

    public init(repoPath: String, configurations: [RunConfiguration]) {
        self.repoPath = repoPath
        self.configurations = configurations
    }
}

public struct IPCRunConfigActionResult: Codable, Equatable, Sendable {
    public let repoPath: String
    public let status: String
    public let count: Int
    public let names: [String]
    public let warnings: [String]

    public init(repoPath: String, status: String, count: Int, names: [String], warnings: [String]) {
        self.repoPath = repoPath
        self.status = status
        self.count = count
        self.names = names
        self.warnings = warnings
    }
}
