import Foundation

public enum GitWishSessionTag {
    public static let commit = "[GitWish:commit]"
    public static let conflict = "[GitWish:conflict]"
    public static let errorExplain = "[GitWish:error-explain]"
    public static let errorFix = "[GitWish:error-fix]"
    public static let runConfig = "[GitWish:run-config]"
}

public enum AgentPromptBuilder {
    public static let commitOutputConstraint =
        "Output ONLY the commit message text. Do not include markdown code fences, backticks, quotes, or any explanation."

    public static func buildCommitMessagePrompt(
        diffContext: String,
        amendMessage: String? = nil,
        sessionTitle: String? = nil,
        config: AgentConfig
    ) -> String {
        var sections: [String] = [
            GitWishSessionTag.commit,
            config.effectivePrompt(for: .commitMessage),
            commitOutputConstraint
        ]

        if let sessionTitle {
            let trimmedTitle = sessionTitle.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedTitle.isEmpty {
                sections.append("""
                Optional session context (changes were filtered from this coding session):
                \(trimmedTitle)
                """)
            }
        }

        if let amendMessage {
            let trimmedPrev = amendMessage.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedPrev.isEmpty {
                sections.append("""
                This is an amend commit. Previous commit message for reference:
                \(trimmedPrev)
                """)
            }
        }

        sections.append("""
        Write a commit message for the following Git changes:
        \(diffContext.trimmingCharacters(in: .whitespacesAndNewlines))
        """)

        return sections.joined(separator: "\n\n")
    }

    public static func buildErrorAnalysisPrompt(
        title: String,
        detail: String,
        branch: String?,
        repoPath: String?,
        config: AgentConfig
    ) -> String {
        var sections: [String] = [
            GitWishSessionTag.errorExplain,
            config.effectivePrompt(for: .errorAnalysis)
        ]

        var contextLines: [String] = []
        if let repoPath, !repoPath.isEmpty {
            contextLines.append("- Repository: \(repoPath)")
        }
        if let branch, !branch.isEmpty {
            contextLines.append("- Current branch: \(branch)")
        }
        if !contextLines.isEmpty {
            sections.append("Context:\n" + contextLines.joined(separator: "\n"))
        }

        sections.append("""
        Error title: \(title)

        Error detail:
        \(detail.trimmingCharacters(in: .whitespacesAndNewlines))
        """)

        return sections.joined(separator: "\n\n")
    }

    public static func buildConflictResolutionPrompt(
        conflictPaths: [String],
        branch: String?,
        repoPath: String?,
        config: AgentConfig
    ) -> String {
        var sections: [String] = [
            GitWishSessionTag.conflict,
            config.effectivePrompt(for: .conflictResolution)
        ]

        var contextLines: [String] = []
        if let repoPath, !repoPath.isEmpty {
            contextLines.append("- Repository: \(repoPath)")
        }
        if let branch, !branch.isEmpty {
            contextLines.append("- Current branch: \(branch)")
        }
        if !contextLines.isEmpty {
            sections.append("Context:\n" + contextLines.joined(separator: "\n"))
        }

        if conflictPaths.isEmpty {
            sections.append("Run `git status` to identify all unmerged/conflicted files.")
        } else {
            let fileList = conflictPaths.map { "- \($0)" }.joined(separator: "\n")
            sections.append("Conflicted files:\n\(fileList)")
        }

        sections.append("""
        Strict rules:
        1. Resolve all conflict markers (`<<<<<<<`, `=======`, `>>>>>>>`) in each conflicted file.
        2. Verify no conflict markers remain before marking a file resolved.
        3. If `gitwish` CLI is available, you can inspect conflicts with `gitwish conflicts list` / `gitwish conflicts show <path>` and stage resolved files with `gitwish conflicts mark-resolved <path>`; otherwise run `git add <file>`.
        4. DO NOT run `git commit`, `git merge --continue`, `git rebase --continue`, or `git cherry-pick --continue`. Leave the final review and continuation to the user.
        """)

        return sections.joined(separator: "\n\n")
    }

    public static func buildErrorFixPrompt(
        title: String,
        detail: String,
        branch: String?,
        repoPath: String?,
        config: AgentConfig
    ) -> String {
        var contextLines: [String] = []
        if let repoPath, !repoPath.isEmpty {
            contextLines.append("- Repository: \(repoPath)")
        }
        if let branch, !branch.isEmpty {
            contextLines.append("- Current branch: \(branch)")
        }
        let contextBlock = contextLines.isEmpty ? "" : "\n\nContext:\n" + contextLines.joined(separator: "\n")

        let langNote = config.language == .zh
            ? "Please communicate in Simplified Chinese (keep Git commands, branch names, and file paths in English)."
            : "Please communicate in English."

        return """
        \(GitWishSessionTag.errorFix)

        A Git operation failed in this repository. Diagnose the error, briefly explain the cause, and propose or apply a safe fix.
        \(langNote)

        Safety rules:
        - Safe/reversible fixes (e.g. setting upstream, `git fetch`, etc.) may be applied after explaining briefly.
        - Never run destructive commands (`git push --force`, `git reset --hard`, `git clean -fd`, `git branch -D`) or commit/push without explicitly asking me first.\(contextBlock)

        Error title: \(title)

        Error detail:
        \(detail.trimmingCharacters(in: .whitespacesAndNewlines))
        """
    }

    public static func buildRunConfigDiscoveryPrompt(
        repoPath: String,
        existingConfigNames: [String]
    ) -> String {
        let existingBlock = existingConfigNames.isEmpty
            ? "目前还没有运行配置。"
            : "已存在的运行配置名称：\(existingConfigNames.joined(separator: ", "))。"
        return """
        \(GitWishSessionTag.runConfig)

        请扫描当前项目（\(repoPath)）的目录结构和构建配置文件（package.json / Package.swift / Makefile / go.mod / Cargo.toml / Dockerfile / README 等），推荐 2–4 个最常用的开发、构建、测试或重启运行命令。
        \(existingBlock)

        请清晰列出每条配置的名称、命令、任务类型（oneshot 或 service）以及目标端口（如有）。
        如果当前环境已安装 `gitwish` CLI，你可以直接提交提案到 GitWish GUI 供用户确认：
        ```bash
        gitwish run-config propose --stdin <<'EOF'
        {"summary":"推荐运行配置","configurations":[{"name":"Dev","command":"npm run dev","mode":"service","port":3000}]}
        EOF
        ```
        """
    }

    public static func buildFreezeTerminalPrompt(terminalOutput: String) -> String {
        let snippet = terminalOutput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "（当前终端缓冲区为空）"
            : terminalOutput
        return """
        \(GitWishSessionTag.runConfig)

        请从下面这段近期终端输出中提炼并固化一条可复用的运行配置：
        - 剔除 `ls`、`pwd`、`cd` 试探和失败重试等噪音命令
        - 合并整理为清晰的可执行命令或步骤，必要时标注环境变量（如 `PORT`）
        - 说明任务类型（`oneshot` 或 `service`）以及目标端口
        - 如果已安装 `gitwish` CLI，可直接执行 `gitwish run-config propose --stdin` 或 `gitwish run-config add --name "<名称>" --command "<命令>" [--mode service] [--port <端口>]` 固化到 GitWish

        [终端输出摘录]
        \(snippet)
        """
    }

    public static func buildDiagnoseRunFailurePrompt(
        configName: String,
        exitCode: Int32?,
        terminalOutput: String
    ) -> String {
        let exitText = exitCode.map { "\($0)" } ?? "未知"
        let snippet = terminalOutput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "（终端输出为空）"
            : terminalOutput
        return """
        \(GitWishSessionTag.runConfig)

        运行配置「\(configName)」执行失败（退出码：\(exitText)）。请根据下面的终端输出定位失败原因，并给出修复后的命令或排查建议。
        如果已安装 `gitwish` CLI，修复确认后可通过 `gitwish run-config propose --stdin` 或 `gitwish run-config add --name "\(configName)" --command "<修复后的命令>" --replace` 更新配置。

        [终端输出摘录]
        \(snippet)
        """
    }

    public static let agentGuideMarkdown = """
    # GitWish CLI (`gitwish`) Agent 使用指南

    `gitwish` 是外部 Agent 与 GitWish GUI 之间的本地桥梁（通过 Unix Socket IPC 通信；GUI 未启动时自动降级为独立模式）。
    GitWish 不保存任何 API Key 或 Token，也不提供 `commit` / `push` / `reset` / `checkout` 等写操作——需要时请直接调用标准 `git`。

    ## 常用命令（默认输出 JSON，加 `--format text` 输出易读文本）

    - `gitwish status`：获取当前仓库、分支、变更列表（含 GUI 勾选状态 `checked`）、merge/rebase/cherry-pick 状态。
    - `gitwish commit context [--amend] [--paths a,b]`：读取已勾选变更的 diff、上一条提交信息及语言偏好。
    - `gitwish commit message set "<msg>"` 或 `--stdin`：把提交信息填入 GUI 提交输入框（**仅填入，不提交**）。
    - `gitwish conflicts list`：列出当前所有冲突文件及冲突类型（UU/AA/DU…）。
    - `gitwish conflicts show <path>`：查看指定冲突文件的 base / ours / theirs 与解析后的冲突块。
    - `gitwish conflicts mark-resolved <path>`：校验文件已无冲突标记后执行 `git add`（**不 commit、不 continue**）。
    - `gitwish error last`：获取 GUI 最近一次 Git 报错详情。
    - `gitwish error explain set --stdin`：把 Markdown 报错解释写回 GUI 报错详情面板。
    - `gitwish run-config list`：列出当前仓库的运行配置。
    - `gitwish run-config propose --stdin`：向 GUI 提交运行配置提案并弹出确认框（JSON 格式：`{"summary":"...","configurations":[{"name":"Dev","command":"npm run dev","mode":"service","port":3000}]}`）。
    - `gitwish run-config add --name <名称> --command <命令> [--mode oneshot|service] [--port <端口>] [--replace]`：直接固化运行配置（GUI 未启动时写入 `.gitwish/run-configs.json`）。
    - `gitwish prompt <commit|conflict|error>`：输出对应任务的标准 Prompt。

    ## 通用参数

    - `--repo <path>`：指定仓库路径（默认读取 `$GITWISH_REPO` 或当前目录）。
    - `--format json|text`：切换输出格式。
    - `--standalone`：跳过 IPC，直接独立读取本地 Git 仓库。
    """

    /// Cleans up stdout returned by headless Agent CLIs: removes conversational preambles,
    /// outer markdown code fences, and wrapping quotes.
    public static func sanitizeCommitMessage(_ raw: String) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return "" }

        // Strip common single-line conversational preambles before the actual message.
        let preamblePrefixes = [
            "here is the commit message",
            "here's the commit message",
            "here is a commit message",
            "here's a commit message",
            "suggested commit message",
            "commit message:",
            "提交信息：",
            "提交信息:",
            "提交信息如下"
        ]
        var lines = text.components(separatedBy: .newlines)
        while let first = lines.first {
            let trimmedFirst = first.trimmingCharacters(in: .whitespaces)
            let lowerFirst = trimmedFirst.lowercased()
            if trimmedFirst.isEmpty {
                lines.removeFirst()
                continue
            }
            if let matchedPrefix = preamblePrefixes.first(where: { lowerFirst.hasPrefix($0) }) {
                let remainder = String(trimmedFirst.dropFirst(matchedPrefix.count))
                    .trimmingCharacters(in: CharacterSet(charactersIn: ":：").union(.whitespaces))
                if !remainder.isEmpty && lines.count == 1 {
                    lines[0] = remainder
                    break
                }
                lines.removeFirst()
                continue
            }
            break
        }
        text = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)

        // Strip outer markdown code fence (```...```).
        if text.hasPrefix("```") {
            var fenceLines = text.components(separatedBy: .newlines)
            if !fenceLines.isEmpty {
                fenceLines.removeFirst()
            }
            if fenceLines.last?.trimmingCharacters(in: .whitespaces) == "```" {
                fenceLines.removeLast()
            }
            text = fenceLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        }

        // Strip wrapping single or double quotes when wrapping the entire text.
        if (text.hasPrefix("\"") && text.hasSuffix("\"") && text.count >= 2) ||
           (text.hasPrefix("'") && text.hasSuffix("'") && text.count >= 2) {
            text.removeFirst()
            text.removeLast()
            text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        return text
    }
}
