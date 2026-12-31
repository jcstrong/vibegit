import Foundation

public enum RunConfigurationSource: String, Codable, Sendable, Hashable {
    case detected
    case manual
    case agent

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        switch raw {
        case "detected":
            self = .detected
        case "manual":
            self = .manual
        case "agent", "ai":
            self = .agent
        default:
            self = .manual
        }
    }
}

public enum RunTaskMode: String, Codable, Sendable, Hashable, CaseIterable {
    case oneshot
    case service

    public var displayName: String {
        switch self {
        case .oneshot: return "一次性流程"
        case .service: return "常驻服务"
        }
    }
}

public enum RunStepFailurePolicy: String, Codable, Sendable, Hashable, CaseIterable {
    case abort
    case `continue`

    public var displayName: String {
        switch self {
        case .abort: return "失败即中止"
        case .continue: return "忽略并继续"
        }
    }
}

public struct RunEnvVar: Identifiable, Codable, Hashable, Sendable {
    public let id: UUID
    public var key: String
    public var value: String
    public var isEnabled: Bool

    public init(
        id: UUID = UUID(),
        key: String = "",
        value: String = "",
        isEnabled: Bool = true
    ) {
        self.id = id
        self.key = key
        self.value = value
        self.isEnabled = isEnabled
    }

    private enum CodingKeys: String, CodingKey {
        case id, key, value, isEnabled
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        self.key = try container.decodeIfPresent(String.self, forKey: .key) ?? ""
        self.value = try container.decodeIfPresent(String.self, forKey: .value) ?? ""
        self.isEnabled = try container.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
    }
}

public struct RunStep: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    public var command: String
    public var workingDirectory: String
    public var environmentVariables: [RunEnvVar]
    public var onFailure: RunStepFailurePolicy
    public var timeoutSeconds: Int?

    public init(
        id: UUID = UUID(),
        name: String = "",
        command: String,
        workingDirectory: String = "",
        environmentVariables: [RunEnvVar] = [],
        onFailure: RunStepFailurePolicy = .abort,
        timeoutSeconds: Int? = nil
    ) {
        self.id = id
        self.name = name
        self.command = command
        self.workingDirectory = workingDirectory
        self.environmentVariables = environmentVariables
        self.onFailure = onFailure
        self.timeoutSeconds = timeoutSeconds
    }

    public var displayName: String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            return trimmed
        }
        let cmd = command.trimmingCharacters(in: .whitespacesAndNewlines)
        return cmd.isEmpty ? "未命名步骤" : cmd
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, command, workingDirectory, environmentVariables, onFailure, timeoutSeconds
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        self.name = try container.decodeIfPresent(String.self, forKey: .name) ?? ""
        self.command = try container.decodeIfPresent(String.self, forKey: .command) ?? ""
        self.workingDirectory = try container.decodeIfPresent(String.self, forKey: .workingDirectory) ?? ""
        self.environmentVariables = try container.decodeIfPresent([RunEnvVar].self, forKey: .environmentVariables) ?? []
        self.onFailure = try container.decodeIfPresent(RunStepFailurePolicy.self, forKey: .onFailure) ?? .abort
        self.timeoutSeconds = try container.decodeIfPresent(Int.self, forKey: .timeoutSeconds)
    }
}

public enum RunRestartPolicy: String, Codable, Sendable, Hashable, CaseIterable {
    case gracefulPortKill
    case processNameKill
    case none

    public var displayName: String {
        switch self {
        case .gracefulPortKill: return "释放端口后重启"
        case .processNameKill: return "终止同名进程后重启"
        case .none: return "仅停止旧标签页"
        }
    }
}

public struct RunPostStartAction: Codable, Hashable, Sendable {
    public var healthCheckURL: String?
    public var healthCheckTimeoutSeconds: Int
    public var openURLOnReady: String?
    public var notifyOnComplete: Bool

    public init(
        healthCheckURL: String? = nil,
        healthCheckTimeoutSeconds: Int = 30,
        openURLOnReady: String? = nil,
        notifyOnComplete: Bool = false
    ) {
        self.healthCheckURL = healthCheckURL
        self.healthCheckTimeoutSeconds = healthCheckTimeoutSeconds
        self.openURLOnReady = openURLOnReady
        self.notifyOnComplete = notifyOnComplete
    }

    private enum CodingKeys: String, CodingKey {
        case healthCheckURL, healthCheckTimeoutSeconds, openURLOnReady, notifyOnComplete
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.healthCheckURL = try container.decodeIfPresent(String.self, forKey: .healthCheckURL)
        self.healthCheckTimeoutSeconds = try container.decodeIfPresent(Int.self, forKey: .healthCheckTimeoutSeconds) ?? 30
        self.openURLOnReady = try container.decodeIfPresent(String.self, forKey: .openURLOnReady)
        self.notifyOnComplete = try container.decodeIfPresent(Bool.self, forKey: .notifyOnComplete) ?? false
    }
}

public struct RunLifecycleConfig: Codable, Hashable, Sendable {
    public var port: Int?
    public var processName: String?
    public var restartPolicy: RunRestartPolicy
    public var gracefulTimeoutSeconds: Int
    public var postStart: RunPostStartAction?

    public init(
        port: Int? = nil,
        processName: String? = nil,
        restartPolicy: RunRestartPolicy = .gracefulPortKill,
        gracefulTimeoutSeconds: Int = 3,
        postStart: RunPostStartAction? = nil
    ) {
        self.port = port
        self.processName = processName
        self.restartPolicy = restartPolicy
        self.gracefulTimeoutSeconds = gracefulTimeoutSeconds
        self.postStart = postStart
    }

    private enum CodingKeys: String, CodingKey {
        case port, processName, restartPolicy, gracefulTimeoutSeconds, postStart
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.port = try container.decodeIfPresent(Int.self, forKey: .port)
        self.processName = try container.decodeIfPresent(String.self, forKey: .processName)
        self.restartPolicy = try container.decodeIfPresent(RunRestartPolicy.self, forKey: .restartPolicy) ?? .gracefulPortKill
        self.gracefulTimeoutSeconds = try container.decodeIfPresent(Int.self, forKey: .gracefulTimeoutSeconds) ?? 3
        self.postStart = try container.decodeIfPresent(RunPostStartAction.self, forKey: .postStart)
    }
}

public enum RunWatchAction: String, Codable, Sendable, Hashable, CaseIterable {
    case prompt
    case autoRun

    public var displayName: String {
        switch self {
        case .prompt: return "提示重新运行"
        case .autoRun: return "自动执行"
        }
    }
}

public struct RunTriggerConfig: Codable, Hashable, Sendable {
    public var watchPaths: [String]
    public var watchAction: RunWatchAction
    public var onGitCommit: Bool
    public var onBranchSwitch: Bool

    public init(
        watchPaths: [String] = [],
        watchAction: RunWatchAction = .prompt,
        onGitCommit: Bool = false,
        onBranchSwitch: Bool = false
    ) {
        self.watchPaths = watchPaths
        self.watchAction = watchAction
        self.onGitCommit = onGitCommit
        self.onBranchSwitch = onBranchSwitch
    }

    private enum CodingKeys: String, CodingKey {
        case watchPaths, watchAction, onGitCommit, onBranchSwitch
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.watchPaths = try container.decodeIfPresent([String].self, forKey: .watchPaths) ?? []
        self.watchAction = try container.decodeIfPresent(RunWatchAction.self, forKey: .watchAction) ?? .prompt
        self.onGitCommit = try container.decodeIfPresent(Bool.self, forKey: .onGitCommit) ?? false
        self.onBranchSwitch = try container.decodeIfPresent(Bool.self, forKey: .onBranchSwitch) ?? false
    }

    /// Returns `true` if any changed relative path matches one of `watchPaths` (prefix, exact match, or `*` glob).
    public func matchesWatchPaths(_ relativePaths: [String]) -> Bool {
        let patterns = watchPaths
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty }
        guard !patterns.isEmpty, !relativePaths.isEmpty else { return false }

        for rawPath in relativePaths {
            let path = rawPath.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !path.isEmpty else { continue }
            for pattern in patterns {
                if pattern == "*" || pattern == "." || pattern == "./" {
                    return true
                }
                let normalizedPattern = pattern.hasPrefix("./") ? String(pattern.dropFirst(2)) : pattern
                if normalizedPattern.contains("*") || normalizedPattern.contains("?") {
                    let regexBody = NSRegularExpression.escapedPattern(for: normalizedPattern)
                        .replacingOccurrences(of: "\\*\\*", with: ".*")
                        .replacingOccurrences(of: "\\*", with: "[^/]*")
                        .replacingOccurrences(of: "\\?", with: ".")
                    if let regex = try? NSRegularExpression(pattern: "^\(regexBody)$"),
                       regex.firstMatch(in: path, range: NSRange(location: 0, length: (path as NSString).length)) != nil {
                        return true
                    }
                } else if normalizedPattern.hasSuffix("/") {
                    if path.hasPrefix(normalizedPattern) {
                        return true
                    }
                } else if path == normalizedPattern || path.hasPrefix(normalizedPattern + "/") {
                    return true
                }
            }
        }
        return false
    }
}

// MARK: - Runtime Execution State

public enum RunStepStatus: Equatable, Sendable {
    case pending
    case running(startedAt: Date)
    case succeeded(durationMs: Int)
    case failed(exitCode: Int32, durationMs: Int)
    case skipped

    public var isFinished: Bool {
        switch self {
        case .succeeded, .failed, .skipped:
            return true
        case .pending, .running:
            return false
        }
    }
}

public struct RunStepExecutionState: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let stepIndex: Int
    public var name: String
    public var status: RunStepStatus

    public init(
        id: UUID = UUID(),
        stepIndex: Int,
        name: String,
        status: RunStepStatus = .pending
    ) {
        self.id = id
        self.stepIndex = stepIndex
        self.name = name
        self.status = status
    }
}

public enum RunPortStatus: Equatable, Sendable {
    case idle
    case starting
    case listening(port: Int)
    case stopped
    case failed
}

// MARK: - RunConfiguration

public struct RunConfiguration: Identifiable, Codable, Hashable, Sendable {
    public let id: UUID
    public var name: String
    public var description: String
    public var mode: RunTaskMode
    public var steps: [RunStep]
    public var workingDirectory: String
    public var environmentVariables: [RunEnvVar]
    public var lifecycle: RunLifecycleConfig?
    public var triggers: RunTriggerConfig?
    public var source: RunConfigurationSource
    /// Runtime-only marker for entries originating from `.gitwish/run-configs.local.json`.
    public var isLocalOverride: Bool
    /// Runtime-only marker for extra configurations that exist solely in `.gitwish/run-configs.local.json`.
    public var isLocalOnly: Bool

    /// Backward-compatible single-command accessor mapped to the first step.
    public var command: String {
        get { steps.first?.command ?? "" }
        set {
            if steps.isEmpty {
                steps = [RunStep(name: name.isEmpty ? "运行" : name, command: newValue)]
            } else {
                steps[0].command = newValue
            }
        }
    }

    public init(
        id: UUID = UUID(),
        name: String,
        description: String = "",
        mode: RunTaskMode = .oneshot,
        steps: [RunStep],
        workingDirectory: String = "",
        environmentVariables: [RunEnvVar] = [],
        lifecycle: RunLifecycleConfig? = nil,
        triggers: RunTriggerConfig? = nil,
        source: RunConfigurationSource = .manual,
        isLocalOverride: Bool = false,
        isLocalOnly: Bool = false
    ) {
        self.id = id
        self.name = name
        self.description = description
        self.mode = mode
        self.steps = steps
        self.workingDirectory = workingDirectory
        self.environmentVariables = environmentVariables
        self.lifecycle = lifecycle
        self.triggers = triggers
        self.source = source
        self.isLocalOverride = isLocalOverride
        self.isLocalOnly = isLocalOnly
    }

    /// Backward-compatible initializer for single-command configurations.
    public init(
        id: UUID = UUID(),
        name: String,
        command: String,
        workingDirectory: String = "",
        environmentVariables: [RunEnvVar] = [],
        source: RunConfigurationSource = .manual
    ) {
        self.id = id
        self.name = name
        self.description = ""
        self.mode = .oneshot
        self.steps = [RunStep(name: name.isEmpty ? "运行" : name, command: command)]
        self.workingDirectory = workingDirectory
        self.environmentVariables = environmentVariables
        self.lifecycle = nil
        self.triggers = nil
        self.source = source
        self.isLocalOverride = false
        self.isLocalOnly = false
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case name
        case description
        case mode
        case steps
        case command // legacy v1 decoding only
        case workingDirectory
        case environmentVariables
        case lifecycle
        case triggers
        case source
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        let decodedName = try container.decodeIfPresent(String.self, forKey: .name) ?? ""
        self.name = decodedName
        self.description = try container.decodeIfPresent(String.self, forKey: .description) ?? ""
        self.mode = try container.decodeIfPresent(RunTaskMode.self, forKey: .mode) ?? .oneshot
        self.workingDirectory = try container.decodeIfPresent(String.self, forKey: .workingDirectory) ?? ""
        self.environmentVariables = try container.decodeIfPresent([RunEnvVar].self, forKey: .environmentVariables) ?? []
        self.lifecycle = try container.decodeIfPresent(RunLifecycleConfig.self, forKey: .lifecycle)
        self.triggers = try container.decodeIfPresent(RunTriggerConfig.self, forKey: .triggers)
        self.source = try container.decodeIfPresent(RunConfigurationSource.self, forKey: .source) ?? .manual
        self.isLocalOverride = false
        self.isLocalOnly = false

        if let decodedSteps = try container.decodeIfPresent([RunStep].self, forKey: .steps), !decodedSteps.isEmpty {
            self.steps = decodedSteps
        } else if let legacyCommand = try container.decodeIfPresent(String.self, forKey: .command) {
            self.steps = [RunStep(name: decodedName.isEmpty ? "运行" : decodedName, command: legacyCommand)]
        } else {
            self.steps = []
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        if !description.isEmpty {
            try container.encode(description, forKey: .description)
        }
        try container.encode(mode, forKey: .mode)
        try container.encode(steps, forKey: .steps)
        try container.encode(workingDirectory, forKey: .workingDirectory)
        try container.encode(environmentVariables, forKey: .environmentVariables)
        try container.encodeIfPresent(lifecycle, forKey: .lifecycle)
        try container.encodeIfPresent(triggers, forKey: .triggers)
        try container.encode(source, forKey: .source)
    }

    /// Steps with non-empty commands ready to execute.
    public var effectiveSteps: [RunStep] {
        steps.filter { !$0.command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    public var hasExecutableSteps: Bool {
        !effectiveSteps.isEmpty
    }

    public var targetPort: Int? {
        guard let port = lifecycle?.port, port > 0, port <= 65535 else { return nil }
        return port
    }

    public var displayName: String {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedName.isEmpty {
            return trimmedName
        }
        let trimmedCommand = command.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmedCommand.isEmpty ? "未命名配置" : trimmedCommand
    }

    public var commandSummary: String {
        let active = effectiveSteps
        guard !active.isEmpty else { return "" }
        if active.count == 1 {
            return active[0].command.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return "\(active.count) 步: \(active.map(\.displayName).joined(separator: " → "))"
    }

    public func resolvedWorkingDirectory(repoPath: String) -> String {
        let trimmed = workingDirectory.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed == "." {
            return repoPath
        }
        if trimmed.hasPrefix("/") {
            return (trimmed as NSString).standardizingPath
        }
        return ((repoPath as NSString).appendingPathComponent(trimmed) as NSString).standardizingPath
    }
}

// MARK: - Project & Local Override Documents

public struct RunConfigFileDocument: Codable, Equatable, Sendable {
    public var schemaVersion: Int
    public var configurations: [RunConfiguration]

    public init(schemaVersion: Int = 2, configurations: [RunConfiguration] = []) {
        self.schemaVersion = schemaVersion
        self.configurations = configurations
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, configurations
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.schemaVersion = try container.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 2
        self.configurations = try container.decodeIfPresent([RunConfiguration].self, forKey: .configurations) ?? []
    }
}

public struct RunLocalOverrideEntry: Codable, Equatable, Sendable {
    public var id: UUID?
    public var name: String?
    public var port: Int?
    public var workingDirectory: String?
    public var environmentVariables: [RunEnvVar]?
    public var disabled: Bool?

    public init(
        id: UUID? = nil,
        name: String? = nil,
        port: Int? = nil,
        workingDirectory: String? = nil,
        environmentVariables: [RunEnvVar]? = nil,
        disabled: Bool? = nil
    ) {
        self.id = id
        self.name = name
        self.port = port
        self.workingDirectory = workingDirectory
        self.environmentVariables = environmentVariables
        self.disabled = disabled
    }
}

public struct RunLocalOverrideDocument: Codable, Equatable, Sendable {
    public var schemaVersion: Int
    public var overrides: [RunLocalOverrideEntry]
    public var extraConfigurations: [RunConfiguration]

    public init(
        schemaVersion: Int = 2,
        overrides: [RunLocalOverrideEntry] = [],
        extraConfigurations: [RunConfiguration] = []
    ) {
        self.schemaVersion = schemaVersion
        self.overrides = overrides
        self.extraConfigurations = extraConfigurations
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, overrides, extraConfigurations
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.schemaVersion = try container.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 2
        self.overrides = try container.decodeIfPresent([RunLocalOverrideEntry].self, forKey: .overrides) ?? []
        self.extraConfigurations = try container.decodeIfPresent([RunConfiguration].self, forKey: .extraConfigurations) ?? []
    }
}

public struct RepoRunConfigurationState: Codable, Equatable, Sendable {
    public var configurations: [RunConfiguration]
    public var selectedConfigurationID: UUID?

    public init(
        configurations: [RunConfiguration] = [],
        selectedConfigurationID: UUID? = nil
    ) {
        self.configurations = configurations
        self.selectedConfigurationID = selectedConfigurationID
    }
}
