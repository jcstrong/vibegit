import Foundation

enum CLIExecutionMode: String, Codable, Sendable {
    case headless
    case interactive

    var displayName: String {
        switch self {
        case .headless: return "后台执行"
        case .interactive: return "终端交互"
        }
    }
}

enum CLIActivityKind: String, Codable, Sendable {
    case commitMessage
    case errorAnalysis
    case modelDiscovery
    case conflictResolution
    case errorFix
    case runConfigDiscovery
    case freezeTerminal
    case diagnoseRunFailure
    case interactiveAgent

    var systemImage: String {
        switch self {
        case .commitMessage: return "text.badge.plus"
        case .errorAnalysis: return "exclamationmark.triangle"
        case .modelDiscovery: return "square.stack.3d.up"
        case .conflictResolution: return "arrow.triangle.merge"
        case .errorFix: return "wrench.and.screwdriver"
        case .runConfigDiscovery: return "sparkle.magnifyingglass"
        case .freezeTerminal: return "pin.square"
        case .diagnoseRunFailure: return "stethoscope"
        case .interactiveAgent: return "terminal"
        }
    }

    var displayName: String {
        switch self {
        case .commitMessage: return "生成提交信息"
        case .errorAnalysis: return "报错解释"
        case .modelDiscovery: return "获取可用模型"
        case .conflictResolution: return "解决冲突"
        case .errorFix: return "修复报错"
        case .runConfigDiscovery: return "扫描运行配置"
        case .freezeTerminal: return "固化运行配置"
        case .diagnoseRunFailure: return "诊断运行失败"
        case .interactiveAgent: return "终端 Agent"
        }
    }
}

enum CLIActivityStatus: String, Codable, Sendable {
    case running
    case succeeded
    case launched
    case failed
    case cancelled
    case timedOut

    var displayName: String {
        switch self {
        case .running: return "执行中"
        case .succeeded: return "成功"
        case .launched: return "已启动终端"
        case .failed: return "失败"
        case .cancelled: return "已取消"
        case .timedOut: return "超时"
        }
    }

    var isTerminalFailure: Bool {
        self == .failed || self == .timedOut
    }
}

struct CLIActivityRecord: Identifiable, Codable, Equatable, Sendable {
    let id: UUID
    let kind: CLIActivityKind
    let mode: CLIExecutionMode
    let title: String
    var summary: String
    let agentPreset: AgentPreset
    let model: String
    var command: String
    let workingDirectory: String
    let repoName: String?
    let startedAt: Date
    var finishedAt: Date?
    var status: CLIActivityStatus
    var exitCode: Int32?
    var prompt: String?
    var stdout: String?
    var stderr: String?
    var errorMessage: String?

    init(
        id: UUID = UUID(),
        kind: CLIActivityKind,
        mode: CLIExecutionMode,
        title: String,
        summary: String = "",
        agentPreset: AgentPreset,
        model: String = "",
        command: String = "",
        workingDirectory: String = "",
        repoName: String? = nil,
        startedAt: Date = Date(),
        finishedAt: Date? = nil,
        status: CLIActivityStatus,
        exitCode: Int32? = nil,
        prompt: String? = nil,
        stdout: String? = nil,
        stderr: String? = nil,
        errorMessage: String? = nil
    ) {
        self.id = id
        self.kind = kind
        self.mode = mode
        self.title = title
        self.summary = summary
        self.agentPreset = agentPreset
        self.model = model
        self.command = command
        self.workingDirectory = workingDirectory
        self.repoName = repoName
        self.startedAt = startedAt
        self.finishedAt = finishedAt
        self.status = status
        self.exitCode = exitCode
        self.prompt = prompt
        self.stdout = stdout
        self.stderr = stderr
        self.errorMessage = errorMessage
    }

    var durationMs: Int? {
        guard let finishedAt else { return nil }
        return max(0, Int((finishedAt.timeIntervalSince(startedAt) * 1000.0).rounded()))
    }

    var formattedDuration: String? {
        guard let ms = durationMs else { return nil }
        if ms < 1000 {
            return "\(ms)ms"
        }
        return String(format: "%.1fs", Double(ms) / 1000.0)
    }

    var cliBadgeLabel: String {
        agentPreset.executableName ?? agentPreset.title
    }

    var formattedFullDetail: String {
        var lines: [String] = []
        lines.append("标题: \(title)")
        lines.append("类型: \(kind.displayName)")
        lines.append("模式: \(mode.displayName)")
        lines.append("状态: \(status.displayName)")
        lines.append("CLI: \(agentPreset.title) (\(cliBadgeLabel))")
        if !model.isEmpty {
            lines.append("模型: \(model)")
        }
        if let repoName, !repoName.isEmpty {
            lines.append("仓库: \(repoName)")
        }
        if !workingDirectory.isEmpty {
            lines.append("工作目录: \(workingDirectory)")
        }
        let formatter = ISO8601DateFormatter()
        lines.append("开始时间: \(formatter.string(from: startedAt))")
        if let finishedAt {
            lines.append("结束时间: \(formatter.string(from: finishedAt))")
        }
        if let formattedDuration {
            lines.append("耗时: \(formattedDuration)")
        }
        if let exitCode {
            lines.append("退出码: \(exitCode)")
        }
        if !command.isEmpty {
            lines.append("")
            lines.append("## 执行命令")
            lines.append(command)
        }
        if let errorMessage, !errorMessage.isEmpty {
            lines.append("")
            lines.append("## 错误信息")
            lines.append(errorMessage)
        }
        if let stdout, !stdout.isEmpty {
            lines.append("")
            lines.append("## 输出结果 (stdout)")
            lines.append(stdout)
        }
        if let stderr, !stderr.isEmpty {
            lines.append("")
            lines.append("## 标准错误 (stderr)")
            lines.append(stderr)
        }
        if let prompt, !prompt.isEmpty {
            lines.append("")
            lines.append("## 发送的 Prompt")
            lines.append(prompt)
        }
        return lines.joined(separator: "\n")
    }
}
