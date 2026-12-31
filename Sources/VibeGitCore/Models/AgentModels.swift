import Foundation

public enum CommitMessageLanguage: String, CaseIterable, Identifiable, Sendable, Codable {
    case zh = "zh"
    case en = "en"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .zh: return "中文"
        case .en: return "English"
        }
    }
}

public enum AgentTaskKind: String, CaseIterable, Identifiable, Codable, Sendable {
    case commitMessage
    case conflictResolution
    case errorAnalysis

    public var id: String { rawValue }

    public var defaultEffortForTask: AgentThinkingEffort {
        switch self {
        case .commitMessage: return .low
        case .conflictResolution: return .medium
        case .errorAnalysis: return .medium
        }
    }

    public var settingsTitle: String {
        switch self {
        case .commitMessage: return "生成提交信息"
        case .conflictResolution: return "解决冲突任务"
        case .errorAnalysis: return "处理报错任务"
        }
    }

    public var title: String {
        switch self {
        case .commitMessage: return "生成提交信息"
        case .conflictResolution: return "冲突解决"
        case .errorAnalysis: return "报错解释"
        }
    }

    public var systemImage: String {
        switch self {
        case .commitMessage: return "text.badge.plus"
        case .conflictResolution: return "arrow.triangle.merge"
        case .errorAnalysis: return "exclamationmark.triangle"
        }
    }

    public var subtitle: String {
        switch self {
        case .commitMessage:
            return "根据已勾选的变更生成 Git 提交信息"
        case .conflictResolution:
            return "在终端中调用 Agent 协助解决合并冲突"
        case .errorAnalysis:
            return "解释 Git 报错原因并给出可执行的处理建议"
        }
    }

    public func defaultPrompt(language: CommitMessageLanguage, useConventionalCommits: Bool) -> String {
        switch self {
        case .commitMessage:
            var parts: [String] = [
                "You are an expert software engineer writing ultra-concise, high-signal Git commit messages.",
                "Output a single crisp subject line (within 72 characters) summarizing the core intent of the change. Do NOT add bullet points, per-file listings, class/function names, or filler phrases like 'add unit tests' or 'update styles'. Only add a 1-2 line body if truly essential to explain why."
            ]
            switch language {
            case .zh:
                parts.append("Write the commit message in Simplified Chinese (keep technical identifiers/types in English if appropriate).")
            case .en:
                parts.append("Write the commit message in English.")
            }
            if useConventionalCommits {
                parts.append("Use Conventional Commits format for the subject line: <type>(<optional-scope>): <description>, where type is one of feat, fix, refactor, docs, chore, test, style, perf.")
            }
            return parts.joined(separator: "\n")

        case .conflictResolution:
            var parts: [String] = [
                "You are helping resolve Git merge/rebase/cherry-pick conflicts in the current repository.",
                "Inspect each conflicted file, resolve the conflict markers carefully preserving the intent of both sides, verify no conflict markers remain, and run `git add <file>` for resolved files."
            ]
            switch language {
            case .zh:
                parts.append("Communicate in Simplified Chinese (keep Git commands, branch names, and file paths in English).")
            case .en:
                parts.append("Communicate in English.")
            }
            return parts.joined(separator: "\n")

        case .errorAnalysis:
            var parts: [String] = [
                "You are an expert software engineer and Git specialist diagnosing a Git operation failure.",
                "Concisely explain the likely root cause of the error and provide concrete, actionable resolution steps or Git commands."
            ]
            switch language {
            case .zh:
                parts.append("Respond in Simplified Chinese (keep Git commands, file paths, and technical identifiers in English).")
            case .en:
                parts.append("Respond in English.")
            }
            return parts.joined(separator: "\n")
        }
    }
}

public enum AgentThinkingEffort: String, CaseIterable, Identifiable, Codable, Sendable {
    case cliDefault = "default"
    case none = "none"
    case low = "low"
    case medium = "medium"
    case high = "high"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .cliDefault: return "跟随 CLI 默认"
        case .none: return "最低 (none)"
        case .low: return "低 (low，推荐)"
        case .medium: return "中 (medium)"
        case .high: return "高 (high)"
        }
    }
}

public struct AgentModelOption: Identifiable, Equatable, Hashable, Sendable {
    public let id: String
    public let displayName: String

    public init(id: String, displayName: String? = nil) {
        let trimmedID = id.trimmingCharacters(in: .whitespacesAndNewlines)
        self.id = trimmedID
        if let displayName {
            let trimmedName = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
            self.displayName = trimmedName.isEmpty ? trimmedID : trimmedName
        } else {
            self.displayName = trimmedID
        }
    }

    public var pickerLabel: String {
        displayName == id ? id : "\(displayName) (\(id))"
    }
}

public enum AgentPreset: String, CaseIterable, Identifiable, Codable, Sendable {
    case none = "none"
    case claudeCode = "claudeCode"
    case antigravity = "antigravity"
    case opencode = "opencode"
    case codex = "codex"
    case gemini = "gemini"
    case custom = "custom"

    public static let detectableCases: [AgentPreset] = [
        .claudeCode, .antigravity, .opencode, .codex, .gemini
    ]

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .none: return "未配置（仅复制 Prompt）"
        case .claudeCode: return "Claude Code"
        case .antigravity: return "Antigravity CLI (agy)"
        case .opencode: return "OpenCode"
        case .codex: return "Codex CLI"
        case .gemini: return "Gemini CLI"
        case .custom: return "自定义命令"
        }
    }

    public var executableName: String? {
        switch self {
        case .claudeCode: return "claude"
        case .antigravity: return "agy"
        case .opencode: return "opencode"
        case .codex: return "codex"
        case .gemini: return "gemini"
        case .none, .custom: return nil
        }
    }

    public var defaultUtilityModel: String {
        switch self {
        case .claudeCode: return ""
        case .antigravity: return ""
        case .opencode: return ""
        case .codex: return "gpt-5.1-codex-mini"
        case .gemini: return "gemini-2.5-flash"
        case .none, .custom: return ""
        }
    }

    public var supportsLiveModelDiscovery: Bool {
        switch self {
        case .antigravity, .opencode:
            return true
        case .none, .claudeCode, .codex, .gemini, .custom:
            return false
        }
    }

    public var staticSuggestedModels: [AgentModelOption] {
        switch self {
        case .claudeCode:
            return [
                AgentModelOption(id: "haiku", displayName: "Haiku"),
                AgentModelOption(id: "sonnet", displayName: "Sonnet"),
                AgentModelOption(id: "opus", displayName: "Opus")
            ]
        case .codex:
            return [
                AgentModelOption(id: "gpt-5.1-codex-mini", displayName: "GPT-5.1 Codex Mini"),
                AgentModelOption(id: "gpt-5.1-codex", displayName: "GPT-5.1 Codex")
            ]
        case .gemini:
            return [
                AgentModelOption(id: "gemini-2.5-flash", displayName: "Gemini 2.5 Flash"),
                AgentModelOption(id: "gemini-2.5-pro", displayName: "Gemini 2.5 Pro")
            ]
        case .none, .antigravity, .opencode, .custom:
            return []
        }
    }

    public var headlessPreview: String? {
        switch self {
        case .claudeCode: return "claude -p --output-format text --no-session-persistence"
        case .antigravity: return "agy --output-format text --disable-slash-commands -p=\"$(cat)\""
        case .opencode: return "opencode run --archived"
        case .codex: return "codex exec -"
        case .gemini: return "gemini -p"
        case .none, .custom: return nil
        }
    }

    public var interactivePreview: String? {
        switch self {
        case .claudeCode: return "claude \"$PROMPT\""
        case .antigravity: return "agy -i \"$PROMPT\""
        case .opencode: return "opencode --prompt \"$PROMPT\""
        case .codex: return "codex \"$PROMPT\""
        case .gemini: return "gemini -i \"$PROMPT\""
        case .none, .custom: return nil
        }
    }
}

public struct AgentAvailability: Equatable, Sendable {
    public let preset: AgentPreset
    public let executablePath: String?

    public init(preset: AgentPreset, executablePath: String?) {
        self.preset = preset
        self.executablePath = executablePath
    }

    public var isInstalled: Bool {
        executablePath != nil
    }
}

public struct AgentTaskModelConfig: Equatable, Codable, Sendable {
    public var model: String
    public var effort: AgentThinkingEffort

    public init(model: String = "", effort: AgentThinkingEffort = .low) {
        self.model = model
        self.effort = effort
    }
}

/// Local Agent CLI integration settings.
/// VibeGit intentionally stores NO API keys, NO tokens, and NO LLM endpoint URLs.
public struct AgentConfig: Equatable, Codable, Sendable {
    private enum Keys {
        static let preset = "vibegit.agent.preset"
        static let customHeadlessCommand = "vibegit.agent.customHeadlessCommand"
        static let customInteractiveCommand = "vibegit.agent.customInteractiveCommand"
        static let language = "vibegit.agent.language"
        static let useConventionalCommits = "vibegit.agent.useConventionalCommits"
        static let promptOverrides = "vibegit.agent.promptOverrides"
        static let utilityModel = "vibegit.agent.utilityModel"
        static let utilityEffort = "vibegit.agent.utilityEffort"
        static let taskConfigs = "vibegit.agent.taskConfigs"
    }

    public var preset: AgentPreset
    public var customHeadlessCommand: String
    public var customInteractiveCommand: String
    public var language: CommitMessageLanguage
    public var useConventionalCommits: Bool
    public var promptOverrides: [AgentTaskKind: String]
    public var taskConfigs: [AgentTaskKind: AgentTaskModelConfig]

    public var utilityModel: String {
        get { taskConfig(for: .commitMessage).model }
        set {
            var cfg = taskConfig(for: .commitMessage)
            cfg.model = newValue
            taskConfigs[.commitMessage] = cfg
        }
    }

    public var utilityEffort: AgentThinkingEffort {
        get { taskConfig(for: .commitMessage).effort }
        set {
            var cfg = taskConfig(for: .commitMessage)
            cfg.effort = newValue
            taskConfigs[.commitMessage] = cfg
        }
    }

    public init(
        preset: AgentPreset = .none,
        customHeadlessCommand: String = "",
        customInteractiveCommand: String = "",
        language: CommitMessageLanguage = .zh,
        useConventionalCommits: Bool = true,
        promptOverrides: [AgentTaskKind: String] = [:],
        utilityModel: String = "",
        utilityEffort: AgentThinkingEffort = .low,
        taskConfigs: [AgentTaskKind: AgentTaskModelConfig]? = nil
    ) {
        self.preset = preset
        self.customHeadlessCommand = customHeadlessCommand
        self.customInteractiveCommand = customInteractiveCommand
        self.language = language
        self.useConventionalCommits = useConventionalCommits
        self.promptOverrides = promptOverrides

        if let taskConfigs {
            var merged: [AgentTaskKind: AgentTaskModelConfig] = [:]
            for kind in AgentTaskKind.allCases {
                merged[kind] = taskConfigs[kind] ?? AgentTaskModelConfig(
                    model: "",
                    effort: kind.defaultEffortForTask
                )
            }
            self.taskConfigs = merged
        } else {
            self.taskConfigs = [
                .commitMessage: AgentTaskModelConfig(model: utilityModel, effort: utilityEffort),
                .conflictResolution: AgentTaskModelConfig(model: utilityModel, effort: AgentTaskKind.conflictResolution.defaultEffortForTask),
                .errorAnalysis: AgentTaskModelConfig(model: utilityModel, effort: AgentTaskKind.errorAnalysis.defaultEffortForTask)
            ]
        }
    }

    public func taskConfig(for kind: AgentTaskKind) -> AgentTaskModelConfig {
        taskConfigs[kind] ?? AgentTaskModelConfig(model: "", effort: kind.defaultEffortForTask)
    }

    public mutating func setTaskConfig(_ config: AgentTaskModelConfig, for kind: AgentTaskKind) {
        taskConfigs[kind] = config
    }

    public func effectiveModel(for kind: AgentTaskKind) -> String {
        let trimmed = taskConfig(for: kind).model.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? preset.defaultUtilityModel : trimmed
    }

    public func effectiveEffort(for kind: AgentTaskKind) -> AgentThinkingEffort {
        taskConfig(for: kind).effort
    }

    public var effectiveUtilityModel: String {
        effectiveModel(for: .commitMessage)
    }

    public var isHeadlessConfigured: Bool {
        switch preset {
        case .none:
            return false
        case .claudeCode, .antigravity, .opencode, .codex, .gemini:
            return true
        case .custom:
            return !customHeadlessCommand.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    public var isInteractiveConfigured: Bool {
        switch preset {
        case .none:
            return false
        case .claudeCode, .antigravity, .opencode, .codex, .gemini:
            return true
        case .custom:
            return !customInteractiveCommand.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    public func isPromptCustomized(for kind: AgentTaskKind) -> Bool {
        guard let raw = promptOverrides[kind] else { return false }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return !trimmed.isEmpty && trimmed != kind.defaultPrompt(
            language: language,
            useConventionalCommits: useConventionalCommits
        )
    }

    public func effectivePrompt(for kind: AgentTaskKind) -> String {
        if let raw = promptOverrides[kind] {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                return trimmed
            }
        }
        return kind.defaultPrompt(language: language, useConventionalCommits: useConventionalCommits)
    }

    public static func hasSavedPreset(in defaults: UserDefaults = .standard) -> Bool {
        defaults.string(forKey: Keys.preset) != nil
    }

    public static func load(from defaults: UserDefaults = .standard) -> AgentConfig {
        let preset = defaults.string(forKey: Keys.preset)
            .flatMap(AgentPreset.init(rawValue:)) ?? .none
        let customHeadless = defaults.string(forKey: Keys.customHeadlessCommand) ?? ""
        let customInteractive = defaults.string(forKey: Keys.customInteractiveCommand) ?? ""
        let language = defaults.string(forKey: Keys.language)
            .flatMap(CommitMessageLanguage.init(rawValue:)) ?? .zh
        let useConventionalCommits: Bool
        if defaults.object(forKey: Keys.useConventionalCommits) != nil {
            useConventionalCommits = defaults.bool(forKey: Keys.useConventionalCommits)
        } else {
            useConventionalCommits = true
        }

        var promptOverrides: [AgentTaskKind: String] = [:]
        if let data = defaults.data(forKey: Keys.promptOverrides),
           let decoded = try? JSONDecoder().decode([String: String].self, from: data) {
            for (rawKey, value) in decoded {
                if let kind = AgentTaskKind(rawValue: rawKey) {
                    let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty {
                        promptOverrides[kind] = value
                    }
                }
            }
        }

        let utilityModel = defaults.string(forKey: Keys.utilityModel) ?? ""
        let utilityEffort = defaults.string(forKey: Keys.utilityEffort)
            .flatMap(AgentThinkingEffort.init(rawValue:)) ?? .low

        var decodedTaskConfigs: [AgentTaskKind: AgentTaskModelConfig]? = nil
        if let data = defaults.data(forKey: Keys.taskConfigs),
           let rawMap = try? JSONDecoder().decode([String: AgentTaskModelConfig].self, from: data) {
            var map: [AgentTaskKind: AgentTaskModelConfig] = [:]
            for (rawKey, value) in rawMap {
                if let kind = AgentTaskKind(rawValue: rawKey) {
                    map[kind] = value
                }
            }
            decodedTaskConfigs = map
        }

        return AgentConfig(
            preset: preset,
            customHeadlessCommand: customHeadless,
            customInteractiveCommand: customInteractive,
            language: language,
            useConventionalCommits: useConventionalCommits,
            promptOverrides: promptOverrides,
            utilityModel: utilityModel,
            utilityEffort: utilityEffort,
            taskConfigs: decodedTaskConfigs
        )
    }

    public func save(to defaults: UserDefaults = .standard) {
        defaults.set(preset.rawValue, forKey: Keys.preset)
        defaults.set(customHeadlessCommand, forKey: Keys.customHeadlessCommand)
        defaults.set(customInteractiveCommand, forKey: Keys.customInteractiveCommand)
        defaults.set(language.rawValue, forKey: Keys.language)
        defaults.set(useConventionalCommits, forKey: Keys.useConventionalCommits)
        defaults.set(utilityModel, forKey: Keys.utilityModel)
        defaults.set(utilityEffort.rawValue, forKey: Keys.utilityEffort)

        var encodedTaskConfigs: [String: AgentTaskModelConfig] = [:]
        for kind in AgentTaskKind.allCases {
            encodedTaskConfigs[kind.rawValue] = taskConfig(for: kind)
        }
        if let data = try? JSONEncoder().encode(encodedTaskConfigs) {
            defaults.set(data, forKey: Keys.taskConfigs)
        } else {
            defaults.removeObject(forKey: Keys.taskConfigs)
        }

        var encodedOverrides: [String: String] = [:]
        for (kind, value) in promptOverrides {
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                encodedOverrides[kind.rawValue] = value
            }
        }
        if let data = try? JSONEncoder().encode(encodedOverrides) {
            defaults.set(data, forKey: Keys.promptOverrides)
        } else {
            defaults.removeObject(forKey: Keys.promptOverrides)
        }
    }
}
