import Foundation

enum CommitMessageLanguage: String, CaseIterable, Identifiable, Sendable, Codable {
    case zh = "zh"
    case en = "en"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .zh: return "中文"
        case .en: return "English"
        }
    }
}

enum AgentTaskKind: String, CaseIterable, Identifiable, Codable, Sendable {
    case commitMessage
    case conflictResolution
    case errorAnalysis

    var id: String { rawValue }

    var title: String {
        switch self {
        case .commitMessage: return "生成提交信息"
        case .conflictResolution: return "冲突解决"
        case .errorAnalysis: return "报错解释"
        }
    }

    var systemImage: String {
        switch self {
        case .commitMessage: return "text.badge.plus"
        case .conflictResolution: return "arrow.triangle.merge"
        case .errorAnalysis: return "exclamationmark.triangle"
        }
    }

    var subtitle: String {
        switch self {
        case .commitMessage:
            return "根据已勾选的变更生成 Git 提交信息"
        case .conflictResolution:
            return "在终端中调用 Agent 协助解决合并冲突"
        case .errorAnalysis:
            return "解释 Git 报错原因并给出可执行的处理建议"
        }
    }

    func defaultPrompt(language: CommitMessageLanguage, useConventionalCommits: Bool) -> String {
        switch self {
        case .commitMessage:
            var parts: [String] = [
                "You are an expert software engineer writing concise, accurate Git commit messages.",
                "Keep the subject line clear and within 72 characters. Add brief bullet points in the body only when there are multiple distinct changes."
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

enum AgentPreset: String, CaseIterable, Identifiable, Codable, Sendable {
    case none = "none"
    case claudeCode = "claudeCode"
    case codex = "codex"
    case gemini = "gemini"
    case custom = "custom"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .none: return "未配置（仅复制 Prompt）"
        case .claudeCode: return "Claude Code"
        case .codex: return "Codex CLI"
        case .gemini: return "Gemini CLI"
        case .custom: return "自定义命令"
        }
    }

    var executableName: String? {
        switch self {
        case .claudeCode: return "claude"
        case .codex: return "codex"
        case .gemini: return "gemini"
        case .none, .custom: return nil
        }
    }

    var headlessPreview: String? {
        switch self {
        case .claudeCode: return "claude -p --output-format text"
        case .codex: return "codex exec -"
        case .gemini: return "gemini -p"
        case .none, .custom: return nil
        }
    }

    var interactivePreview: String? {
        switch self {
        case .claudeCode: return "claude \"$PROMPT\""
        case .codex: return "codex \"$PROMPT\""
        case .gemini: return "gemini -i \"$PROMPT\""
        case .none, .custom: return nil
        }
    }
}

struct AgentAvailability: Equatable, Sendable {
    let preset: AgentPreset
    let executablePath: String?

    var isInstalled: Bool {
        executablePath != nil
    }
}

/// Local Agent CLI integration settings.
/// VibeGit intentionally stores NO API keys, NO tokens, and NO LLM endpoint URLs.
struct AgentConfig: Equatable, Codable, Sendable {
    private enum Keys {
        static let preset = "vibegit.agent.preset"
        static let customHeadlessCommand = "vibegit.agent.customHeadlessCommand"
        static let customInteractiveCommand = "vibegit.agent.customInteractiveCommand"
        static let language = "vibegit.agent.language"
        static let useConventionalCommits = "vibegit.agent.useConventionalCommits"
        static let promptOverrides = "vibegit.agent.promptOverrides"
    }

    var preset: AgentPreset
    var customHeadlessCommand: String
    var customInteractiveCommand: String
    var language: CommitMessageLanguage
    var useConventionalCommits: Bool
    var promptOverrides: [AgentTaskKind: String]

    init(
        preset: AgentPreset = .none,
        customHeadlessCommand: String = "",
        customInteractiveCommand: String = "",
        language: CommitMessageLanguage = .zh,
        useConventionalCommits: Bool = true,
        promptOverrides: [AgentTaskKind: String] = [:]
    ) {
        self.preset = preset
        self.customHeadlessCommand = customHeadlessCommand
        self.customInteractiveCommand = customInteractiveCommand
        self.language = language
        self.useConventionalCommits = useConventionalCommits
        self.promptOverrides = promptOverrides
    }

    var isHeadlessConfigured: Bool {
        switch preset {
        case .none:
            return false
        case .claudeCode, .codex, .gemini:
            return true
        case .custom:
            return !customHeadlessCommand.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    var isInteractiveConfigured: Bool {
        switch preset {
        case .none:
            return false
        case .claudeCode, .codex, .gemini:
            return true
        case .custom:
            return !customInteractiveCommand.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    func isPromptCustomized(for kind: AgentTaskKind) -> Bool {
        guard let raw = promptOverrides[kind] else { return false }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return !trimmed.isEmpty && trimmed != kind.defaultPrompt(
            language: language,
            useConventionalCommits: useConventionalCommits
        )
    }

    func effectivePrompt(for kind: AgentTaskKind) -> String {
        if let raw = promptOverrides[kind] {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                return trimmed
            }
        }
        return kind.defaultPrompt(language: language, useConventionalCommits: useConventionalCommits)
    }

    static func hasSavedPreset(in defaults: UserDefaults = .standard) -> Bool {
        defaults.string(forKey: Keys.preset) != nil
    }

    static func load(from defaults: UserDefaults = .standard) -> AgentConfig {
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

        return AgentConfig(
            preset: preset,
            customHeadlessCommand: customHeadless,
            customInteractiveCommand: customInteractive,
            language: language,
            useConventionalCommits: useConventionalCommits,
            promptOverrides: promptOverrides
        )
    }

    func save(to defaults: UserDefaults = .standard) {
        defaults.set(preset.rawValue, forKey: Keys.preset)
        defaults.set(customHeadlessCommand, forKey: Keys.customHeadlessCommand)
        defaults.set(customInteractiveCommand, forKey: Keys.customInteractiveCommand)
        defaults.set(language.rawValue, forKey: Keys.language)
        defaults.set(useConventionalCommits, forKey: Keys.useConventionalCommits)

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
