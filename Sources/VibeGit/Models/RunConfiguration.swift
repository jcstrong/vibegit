import Foundation

enum RunConfigurationSource: String, Codable, Sendable, Hashable {
    case detected
    case manual
    case agent

    init(from decoder: Decoder) throws {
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

enum RunTaskMode: String, Codable, Sendable, Hashable, CaseIterable {
    case oneshot
    case service

    var displayName: String {
        switch self {
        case .oneshot: return "一次性流程"
        case .service: return "常驻服务"
        }
    }
}

enum RunStepFailurePolicy: String, Codable, Sendable, Hashable, CaseIterable {
    case abort
    case `continue`

    var displayName: String {
        switch self {
        case .abort: return "失败即中止"
        case .continue: return "忽略并继续"
        }
    }
}

struct RunEnvVar: Identifiable, Codable, Hashable, Sendable {
    let id: UUID
    var key: String
    var value: String
    var isEnabled: Bool

    init(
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

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        self.key = try container.decodeIfPresent(String.self, forKey: .key) ?? ""
        self.value = try container.decodeIfPresent(String.self, forKey: .value) ?? ""
        self.isEnabled = try container.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
    }
}

struct RunStep: Identifiable, Codable, Hashable, Sendable {
    var id: UUID
    var name: String
    var command: String
    var workingDirectory: String
    var environmentVariables: [RunEnvVar]
    var onFailure: RunStepFailurePolicy
    var timeoutSeconds: Int?

    init(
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

    var displayName: String {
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

    init(from decoder: Decoder) throws {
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

enum RunRestartPolicy: String, Codable, Sendable, Hashable, CaseIterable {
    case gracefulPortKill
    case processNameKill
    case none

    var displayName: String {
        switch self {
        case .gracefulPortKill: return "释放端口后重启"
        case .processNameKill: return "终止同名进程后重启"
        case .none: return "仅停止旧标签页"
        }
    }
}

struct RunPostStartAction: Codable, Hashable, Sendable {
    var healthCheckURL: String?
    var healthCheckTimeoutSeconds: Int
    var openURLOnReady: String?
    var notifyOnComplete: Bool

    init(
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

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.healthCheckURL = try container.decodeIfPresent(String.self, forKey: .healthCheckURL)
        self.healthCheckTimeoutSeconds = try container.decodeIfPresent(Int.self, forKey: .healthCheckTimeoutSeconds) ?? 30
        self.openURLOnReady = try container.decodeIfPresent(String.self, forKey: .openURLOnReady)
        self.notifyOnComplete = try container.decodeIfPresent(Bool.self, forKey: .notifyOnComplete) ?? false
    }
}

struct RunLifecycleConfig: Codable, Hashable, Sendable {
    var port: Int?
    var processName: String?
    var restartPolicy: RunRestartPolicy
    var gracefulTimeoutSeconds: Int
    var postStart: RunPostStartAction?

    init(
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

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.port = try container.decodeIfPresent(Int.self, forKey: .port)
        self.processName = try container.decodeIfPresent(String.self, forKey: .processName)
        self.restartPolicy = try container.decodeIfPresent(RunRestartPolicy.self, forKey: .restartPolicy) ?? .gracefulPortKill
        self.gracefulTimeoutSeconds = try container.decodeIfPresent(Int.self, forKey: .gracefulTimeoutSeconds) ?? 3
        self.postStart = try container.decodeIfPresent(RunPostStartAction.self, forKey: .postStart)
    }
}

enum RunWatchAction: String, Codable, Sendable, Hashable, CaseIterable {
    case prompt
    case autoRun

    var displayName: String {
        switch self {
        case .prompt: return "提示重新运行"
        case .autoRun: return "自动执行"
        }
    }
}

struct RunTriggerConfig: Codable, Hashable, Sendable {
    var watchPaths: [String]
    var watchAction: RunWatchAction
    var onGitCommit: Bool
    var onBranchSwitch: Bool

    init(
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

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.watchPaths = try container.decodeIfPresent([String].self, forKey: .watchPaths) ?? []
        self.watchAction = try container.decodeIfPresent(RunWatchAction.self, forKey: .watchAction) ?? .prompt
        self.onGitCommit = try container.decodeIfPresent(Bool.self, forKey: .onGitCommit) ?? false
        self.onBranchSwitch = try container.decodeIfPresent(Bool.self, forKey: .onBranchSwitch) ?? false
    }

    /// Returns `true` if any changed relative path matches one of `watchPaths` (prefix, exact match, or `*` glob).
    func matchesWatchPaths(_ relativePaths: [String]) -> Bool {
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

enum RunStepStatus: Equatable, Sendable {
    case pending
    case running(startedAt: Date)
    case succeeded(durationMs: Int)
    case failed(exitCode: Int32, durationMs: Int)
    case skipped

    var isFinished: Bool {
        switch self {
        case .succeeded, .failed, .skipped:
            return true
        case .pending, .running:
            return false
        }
    }
}

struct RunStepExecutionState: Identifiable, Equatable, Sendable {
    let id: UUID
    let stepIndex: Int
    var name: String
    var status: RunStepStatus

    init(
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

enum RunPortStatus: Equatable, Sendable {
    case idle
    case starting
    case listening(port: Int)
    case stopped
    case failed
}

// MARK: - RunConfiguration

struct RunConfiguration: Identifiable, Codable, Hashable, Sendable {
    let id: UUID
    var name: String
    var description: String
    var mode: RunTaskMode
    var steps: [RunStep]
    var workingDirectory: String
    var environmentVariables: [RunEnvVar]
    var lifecycle: RunLifecycleConfig?
    var triggers: RunTriggerConfig?
    var source: RunConfigurationSource
    /// Runtime-only marker for entries originating from `.vibegit/run-configs.local.json`.
    var isLocalOverride: Bool
    /// Runtime-only marker for extra configurations that exist solely in `.vibegit/run-configs.local.json`.
    var isLocalOnly: Bool

    /// Backward-compatible single-command accessor mapped to the first step.
    var command: String {
        get { steps.first?.command ?? "" }
        set {
            if steps.isEmpty {
                steps = [RunStep(name: name.isEmpty ? "运行" : name, command: newValue)]
            } else {
                steps[0].command = newValue
            }
        }
    }

    init(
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
    init(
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

    init(from decoder: Decoder) throws {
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

    func encode(to encoder: Encoder) throws {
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
    var effectiveSteps: [RunStep] {
        steps.filter { !$0.command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    var hasExecutableSteps: Bool {
        !effectiveSteps.isEmpty
    }

    var targetPort: Int? {
        guard let port = lifecycle?.port, port > 0, port <= 65535 else { return nil }
        return port
    }

    var displayName: String {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedName.isEmpty {
            return trimmedName
        }
        let trimmedCommand = command.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmedCommand.isEmpty ? "未命名配置" : trimmedCommand
    }

    var commandSummary: String {
        let active = effectiveSteps
        guard !active.isEmpty else { return "" }
        if active.count == 1 {
            return active[0].command.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return "\(active.count) 步: \(active.map(\.displayName).joined(separator: " → "))"
    }

    func resolvedWorkingDirectory(repoPath: String) -> String {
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

struct RunConfigFileDocument: Codable, Equatable, Sendable {
    var schemaVersion: Int
    var configurations: [RunConfiguration]

    init(schemaVersion: Int = 2, configurations: [RunConfiguration] = []) {
        self.schemaVersion = schemaVersion
        self.configurations = configurations
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, configurations
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.schemaVersion = try container.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 2
        self.configurations = try container.decodeIfPresent([RunConfiguration].self, forKey: .configurations) ?? []
    }
}

struct RunLocalOverrideEntry: Codable, Equatable, Sendable {
    var id: UUID?
    var name: String?
    var port: Int?
    var workingDirectory: String?
    var environmentVariables: [RunEnvVar]?
    var disabled: Bool?

    init(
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

struct RunLocalOverrideDocument: Codable, Equatable, Sendable {
    var schemaVersion: Int
    var overrides: [RunLocalOverrideEntry]
    var extraConfigurations: [RunConfiguration]

    init(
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

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.schemaVersion = try container.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 2
        self.overrides = try container.decodeIfPresent([RunLocalOverrideEntry].self, forKey: .overrides) ?? []
        self.extraConfigurations = try container.decodeIfPresent([RunConfiguration].self, forKey: .extraConfigurations) ?? []
    }
}

struct RepoRunConfigurationState: Codable, Equatable, Sendable {
    var configurations: [RunConfiguration]
    var selectedConfigurationID: UUID?

    init(
        configurations: [RunConfiguration] = [],
        selectedConfigurationID: UUID? = nil
    ) {
        self.configurations = configurations
        self.selectedConfigurationID = selectedConfigurationID
    }
}
