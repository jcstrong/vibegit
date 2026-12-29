import Foundation

public enum RunCommandRiskLevel: String, Codable, Sendable, Comparable, Hashable {
    case medium
    case high

    private var rank: Int {
        switch self {
        case .medium: return 1
        case .high: return 2
        }
    }

    public static func < (lhs: RunCommandRiskLevel, rhs: RunCommandRiskLevel) -> Bool {
        lhs.rank < rhs.rank
    }
}

public struct RunCommandRiskWarning: Identifiable, Codable, Equatable, Hashable, Sendable {
    public var id: UUID
    public var level: RunCommandRiskLevel
    public var stepIndex: Int
    public var stepName: String
    public var reason: String
    public var matchedPattern: String

    public init(
        id: UUID = UUID(),
        level: RunCommandRiskLevel,
        stepIndex: Int,
        stepName: String,
        reason: String,
        matchedPattern: String
    ) {
        self.id = id
        self.level = level
        self.stepIndex = stepIndex
        self.stepName = stepName
        self.reason = reason
        self.matchedPattern = matchedPattern
    }
}

public enum RunCommandSafetyChecker {
    private struct Rule {
        let level: RunCommandRiskLevel
        let pattern: String
        let reason: String
        let caseInsensitive: Bool
    }

    private static let commandRules: [Rule] = [
        Rule(
            level: .high,
            pattern: #"\brm\s+-[^\s]*(r[^\s]*f|f[^\s]*r)[^\s]*\s+(/|~|\$HOME|\.\.|\*)"#,
            reason: "包含高危递归删除命令，可能误删系统或上级目录文件",
            caseInsensitive: false
        ),
        Rule(
            level: .high,
            pattern: #"\brm\s+-[^\s]*(r[^\s]*f|f[^\s]*r)\b"#,
            reason: "包含强制递归删除（rm -rf），请确认目标路径安全",
            caseInsensitive: false
        ),
        Rule(
            level: .high,
            pattern: #"(?:^|[;&|]\s*)sudo\s+"#,
            reason: "需要管理员提权（sudo）执行，可能修改系统状态",
            caseInsensitive: false
        ),
        Rule(
            level: .high,
            pattern: #"\bmkfs(\.[a-z0-9]+)?\b"#,
            reason: "包含磁盘格式化命令（mkfs）",
            caseInsensitive: true
        ),
        Rule(
            level: .high,
            pattern: #"\bdd\s+if="#,
            reason: "包含底层块设备写入命令（dd）",
            caseInsensitive: true
        ),
        Rule(
            level: .high,
            pattern: #"\b(curl|wget)\b[^|\n]*\|\s*(sudo\s+)?(sh|zsh|bash)\b"#,
            reason: "直接从网络下载并管道执行脚本，存在供应链安全风险",
            caseInsensitive: true
        ),
        Rule(
            level: .high,
            pattern: #"\bchmod\s+-R\s+777\b"#,
            reason: "递归赋予 777 全开权限存在安全风险",
            caseInsensitive: false
        ),
        Rule(
            level: .high,
            pattern: #"(>>?|tee\s+(-a\s+)?)\s*(/etc/|/usr/|/System/|~/)"#,
            reason: "尝试写入项目根目录之外的系统或用户目录路径",
            caseInsensitive: false
        ),
        Rule(
            level: .medium,
            pattern: #"\b(kill|pkill)\s+-9\b"#,
            reason: "使用 SIGKILL (-9) 强制终止进程，可能导致数据未落盘",
            caseInsensitive: false
        ),
        Rule(
            level: .medium,
            pattern: #"\bdocker\s+system\s+prune\b"#,
            reason: "将清理 Docker 镜像/容器/缓存资源",
            caseInsensitive: true
        ),
        Rule(
            level: .medium,
            pattern: #"\bgit\s+reset\s+--hard\b"#,
            reason: "将丢弃未提交的工作区改动",
            caseInsensitive: false
        ),
        Rule(
            level: .medium,
            pattern: #"\bgit\s+clean\s+-[^\s]*f"#,
            reason: "将删除未跟踪文件",
            caseInsensitive: false
        ),
        Rule(
            level: .medium,
            pattern: #"\b(DROP\s+TABLE|DROP\s+DATABASE|TRUNCATE\s+TABLE)\b"#,
            reason: "包含破坏性数据库操作（DROP/TRUNCATE）",
            caseInsensitive: true
        )
    ]

    public static func inspect(_ config: RunConfiguration, workspaceRoot: String? = nil) -> [RunCommandRiskWarning] {
        var warnings: [RunCommandRiskWarning] = []
        var seen = Set<String>()

        func appendWarning(level: RunCommandRiskLevel, stepIndex: Int, stepName: String, reason: String, matched: String) {
            let key = "\(stepIndex)|\(level.rawValue)|\(reason)"
            guard seen.insert(key).inserted else { return }
            warnings.append(
                RunCommandRiskWarning(
                    level: level,
                    stepIndex: stepIndex,
                    stepName: stepName,
                    reason: reason,
                    matchedPattern: matched
                )
            )
        }

        if isUnsafeWorkingDirectory(config.workingDirectory, workspaceRoot: workspaceRoot) {
            appendWarning(
                level: .high,
                stepIndex: -1,
                stepName: "默认工作目录",
                reason: "工作目录指向项目外部或敏感系统路径",
                matched: config.workingDirectory
            )
        }

        for (idx, step) in config.steps.enumerated() {
            let cmd = step.command.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cmd.isEmpty else { continue }
            let stepName = step.displayName

            if isUnsafeWorkingDirectory(step.workingDirectory, workspaceRoot: workspaceRoot) {
                appendWarning(
                    level: .high,
                    stepIndex: idx,
                    stepName: stepName,
                    reason: "步骤工作目录指向项目外部或敏感系统路径",
                    matched: step.workingDirectory
                )
            }

            let nsCmd = cmd as NSString
            let range = NSRange(location: 0, length: nsCmd.length)
            for rule in commandRules {
                let options: NSRegularExpression.Options = rule.caseInsensitive ? [.caseInsensitive] : []
                guard let regex = try? NSRegularExpression(pattern: rule.pattern, options: options),
                      let match = regex.firstMatch(in: cmd, range: range) else {
                    continue
                }
                let matched = nsCmd.substring(with: match.range)
                appendWarning(
                    level: rule.level,
                    stepIndex: idx,
                    stepName: stepName,
                    reason: rule.reason,
                    matched: matched
                )
            }
        }

        return warnings.sorted { lhs, rhs in
            if lhs.level != rhs.level {
                return lhs.level > rhs.level
            }
            return lhs.stepIndex < rhs.stepIndex
        }
    }

    private static func isUnsafeWorkingDirectory(_ raw: String, workspaceRoot: String?) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != "." else { return false }

        if trimmed.hasPrefix("/etc") || trimmed.hasPrefix("/usr") || trimmed.hasPrefix("/System") || trimmed.hasPrefix("~") {
            return true
        }
        if trimmed == ".." || trimmed.hasPrefix("../") || trimmed.contains("/../") {
            return true
        }
        if let root = workspaceRoot, !root.isEmpty, trimmed.hasPrefix("/") {
            let stdRoot = (root as NSString).standardizingPath
            let stdTarget = (trimmed as NSString).standardizingPath
            if stdTarget != stdRoot && !stdTarget.hasPrefix(stdRoot + "/") {
                return true
            }
        }
        return false
    }
}
