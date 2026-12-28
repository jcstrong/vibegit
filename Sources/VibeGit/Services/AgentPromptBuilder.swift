import Foundation

enum AgentPromptBuilder {
    static let commitOutputConstraint =
        "Output ONLY the commit message text. Do not include markdown code fences, backticks, quotes, or any explanation."

    static func buildCommitMessagePrompt(
        diffContext: String,
        amendMessage: String? = nil,
        config: AgentConfig
    ) -> String {
        var sections: [String] = [
            config.effectivePrompt(for: .commitMessage),
            commitOutputConstraint
        ]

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

    static func buildErrorAnalysisPrompt(
        title: String,
        detail: String,
        branch: String?,
        repoPath: String?,
        config: AgentConfig
    ) -> String {
        var sections: [String] = [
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

    static func buildConflictResolutionPrompt(
        conflictPaths: [String],
        branch: String?,
        repoPath: String?,
        config: AgentConfig
    ) -> String {
        var sections: [String] = [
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
        3. Run `git add <file>` for each resolved file.
        4. DO NOT run `git commit`, `git merge --continue`, `git rebase --continue`, or `git cherry-pick --continue`. Leave the final review and continuation to the user.
        """)

        return sections.joined(separator: "\n\n")
    }

    static func buildErrorFixPrompt(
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

    static func buildRunConfigDiscoveryPrompt(
        repoPath: String,
        existingConfigNames: [String]
    ) -> String {
        let existingBlock = existingConfigNames.isEmpty
            ? "目前还没有运行配置。"
            : "已存在的运行配置名称：\(existingConfigNames.joined(separator: ", "))。"
        return """
        请扫描当前项目（\(repoPath)）的目录结构和构建配置文件（package.json / Package.swift / Makefile / go.mod / Cargo.toml / Dockerfile / README 等），推荐 2–4 个最常用的开发、构建、测试或重启运行命令。
        \(existingBlock)

        请清晰列出每条配置的名称、命令、任务类型（oneshot 或 service）以及目标端口（如有），以便我添加到 VibeGit 运行配置中。
        """
    }

    static func buildFreezeTerminalPrompt(terminalOutput: String) -> String {
        let snippet = terminalOutput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "（当前终端缓冲区为空）"
            : terminalOutput
        return """
        请从下面这段近期终端输出中提炼并固化一条可复用的运行配置：
        - 剔除 `ls`、`pwd`、`cd` 试探和失败重试等噪音命令
        - 合并整理为清晰的可执行命令或步骤，必要时标注环境变量（如 `PORT`）
        - 说明任务类型（`oneshot` 或 `service`）以及目标端口

        [终端输出摘录]
        \(snippet)
        """
    }

    static func buildDiagnoseRunFailurePrompt(
        configName: String,
        exitCode: Int32?,
        terminalOutput: String
    ) -> String {
        let exitText = exitCode.map { "\($0)" } ?? "未知"
        let snippet = terminalOutput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "（终端输出为空）"
            : terminalOutput
        return """
        运行配置「\(configName)」执行失败（退出码：\(exitText)）。请根据下面的终端输出定位失败原因，并给出修复后的命令或排查建议。

        [终端输出摘录]
        \(snippet)
        """
    }

    /// Cleans up stdout returned by headless Agent CLIs: removes conversational preambles,
    /// outer markdown code fences, and wrapping quotes.
    static func sanitizeCommitMessage(_ raw: String) -> String {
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
