import Foundation

/// Deterministic offline diagnosis for common Git errors.
/// Matched errors return immediately with zero Agent CLI invocation.
public enum GitErrorRuleBook {
    public struct OfflineErrorExplanation: Equatable, Sendable {
        public let summary: String
        public let markdown: String

        public init(summary: String, markdown: String) {
            self.summary = summary
            self.markdown = markdown
        }
    }

    public static func match(
        title: String,
        detail: String,
        currentBranch: String?,
        hasRemotes: Bool
    ) -> OfflineErrorExplanation? {
        let combined = "\(title)\n\(detail)".lowercased()
        let branchDisplay: String = {
            if let branch = currentBranch,
               !branch.isEmpty,
               branch != "unborn",
               !branch.hasPrefix("HEAD (") {
                return branch
            }
            return "<branch>"
        }()

        // 1. Missing remote
        let isMissingRemote =
            (combined.contains("does not appear to be a git repository") && !hasRemotes) ||
            combined.contains("no configured push destination") ||
            combined.contains("no such remote") ||
            (combined.contains("'origin'") && combined.contains("could not read from remote repository") && !hasRemotes)
        if isMissingRemote {
            return OfflineErrorExplanation(
                summary: "尚未配置远端仓库",
                markdown: """
                ### 原因
                当前本地仓库还没有配置可用的远端仓库（例如 `origin`），因此无法拉取或推送。

                ### 解决步骤
                - 绑定已有远端仓库：
                  ```bash
                  git remote add origin <repo-url>
                  git push -u origin \(branchDisplay)
                  ```
                - 或者使用 `gh` CLI 直接创建 GitHub 远端仓库并推送：
                  ```bash
                  gh repo create --source=. --remote=origin --push
                  ```
                """
            )
        }

        // 2. No upstream branch
        if combined.contains("has no upstream branch") || combined.contains("set-upstream") {
            return OfflineErrorExplanation(
                summary: "当前分支未设置上游分支",
                markdown: """
                ### 原因
                当前分支 `\(branchDisplay)` 还没有关联远程上游追踪分支。

                ### 解决步骤
                ```bash
                git push -u origin \(branchDisplay)
                ```
                """
            )
        }

        // 3. Non-fast-forward / rejected push
        if combined.contains("non-fast-forward") ||
           (combined.contains("[rejected]") && (combined.contains("fetch first") || combined.contains("updates were rejected"))) {
            return OfflineErrorExplanation(
                summary: "远端存在新提交（non-fast-forward）",
                markdown: """
                ### 原因
                远端分支包含了本地尚未拉取的新提交，Git 拒绝直接推送以避免覆盖他人历史。

                ### 解决步骤
                - 推荐：先变基拉取再推送
                  ```bash
                  git pull --rebase
                  git push
                  ```
                - 或使用普通合并拉取：
                  ```bash
                  git pull
                  git push
                  ```
                - 如确认是自己改写历史（如 amend / rebase 后），请谨慎使用：
                  ```bash
                  git push --force-with-lease
                  ```
                """
            )
        }

        // 4. index.lock exists
        if combined.contains("index.lock") && combined.contains("file exists") {
            return OfflineErrorExplanation(
                summary: "Git 锁文件 index.lock 已存在",
                markdown: """
                ### 原因
                `.git/index.lock` 文件已存在，通常是因为另一个 Git 进程正在运行，或上次 Git 操作异常中断留下了残留锁文件。

                ### 解决步骤
                1. 确认没有其他正在执行的 Git 命令或编辑器后台任务。
                2. 删除残留锁文件后重试：
                   ```bash
                   rm -f .git/index.lock
                   ```
                """
            )
        }

        // 5. Authentication failed
        if combined.contains("authentication failed") ||
           combined.contains("permission denied (publickey)") ||
           combined.contains("could not read username") {
            return OfflineErrorExplanation(
                summary: "远端鉴权失败",
                markdown: """
                ### 原因
                访问远端仓库时凭据验证失败（SSH 密钥未加载/无权限，或 HTTPS 凭据过期/缺失）。

                ### 解决步骤
                - 如果使用 SSH：检查密钥与连通性
                  ```bash
                  ssh-add -l
                  ssh -T git@github.com
                  ```
                - 如果使用 HTTPS / GitHub：重新登录或配置凭据助手
                  ```bash
                  gh auth login
                  gh auth setup-git
                  ```
                """
            )
        }

        // 6. Detached HEAD
        if combined.contains("detached head") || combined.contains("not currently on a branch") {
            return OfflineErrorExplanation(
                summary: "当前处于游离 HEAD 状态",
                markdown: """
                ### 原因
                HEAD 直接指向某个提交而不是分支，部分操作（如推送或切换分支）需要基于具名分支进行。

                ### 解决步骤
                - 保留当前提交并创建新分支：
                  ```bash
                  git switch -c <new-branch>
                  ```
                - 或切回已有分支：
                  ```bash
                  git switch <branch>
                  ```
                """
            )
        }

        // 7. Dirty working tree
        if combined.contains("would be overwritten by") ||
           combined.contains("please commit your changes or stash them") {
            return OfflineErrorExplanation(
                summary: "工作区存在未提交改动",
                markdown: """
                ### 原因
                当前工作区有未提交的本地修改，即将执行的操作会覆盖这些改动，因此 Git 主动中止了操作。

                ### 解决步骤
                - 方案一：先提交当前更改后重试。
                - 方案二：临时储藏改动，操作完成后再恢复：
                  ```bash
                  git stash push -u -m "temp"
                  # 执行原来的操作
                  git stash pop
                  ```
                """
            )
        }

        // 8. Merge/Rebase conflict
        if combined.contains("conflict") &&
           (combined.contains("unmerged") ||
            combined.contains("fix conflicts") ||
            combined.contains("merge conflict") ||
            combined.contains("automatic merge failed")) {
            return OfflineErrorExplanation(
                summary: "存在合并冲突",
                markdown: """
                ### 原因
                合并、变基或 Cherry-Pick 过程中，本地与目标分支修改了同一文件的相同区域，需要解决冲突。

                ### 解决步骤
                1. 可点击「交给 Agent 解决」在终端中协助逐文件处理冲突。
                2. 或手动编辑含 `<<<<<<<` / `=======` / `>>>>>>>` 标记的文件。
                3. 全部解决并 `git add` 后，按需执行 `git merge --continue` / `git rebase --continue` / `git cherry-pick --continue`。
                """
            )
        }

        // 9. Git LFS
        if combined.contains("git-lfs") || combined.contains("smudge filter lfs failed") {
            return OfflineErrorExplanation(
                summary: "Git LFS 未安装或过滤器失败",
                markdown: """
                ### 原因
                仓库使用了 Git LFS 管理大文件，但本机未正确安装或初始化 `git-lfs`。

                ### 解决步骤
                ```bash
                brew install git-lfs
                git lfs install
                git lfs pull
                ```
                """
            )
        }

        return nil
    }
}
