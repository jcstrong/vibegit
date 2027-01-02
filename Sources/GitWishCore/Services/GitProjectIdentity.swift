import Foundation

public struct GitProjectIdentity: Equatable, Hashable, Sendable {
    /// Normalized path of this working directory or worktree.
    public let worktreePath: String
    /// Canonical shared project key across all worktrees of the same Git repository.
    public let projectKey: String
    /// Main checkout root directory when available; `nil` for bare repositories.
    public let primaryWorktreePath: String?
    /// Worktree-specific gitdir (e.g. `<main>/.git/worktrees/<name>` or `<main>/.git`).
    public let gitDirURL: URL?
    /// Shared common gitdir (e.g. `<main>/.git` or `/path/repo.git`).
    public let commonGitDirURL: URL?
    /// `true` when this directory is a linked worktree sharing a common gitdir with another checkout.
    public let isLinkedWorktree: Bool

    public init(
        worktreePath: String,
        projectKey: String,
        primaryWorktreePath: String?,
        gitDirURL: URL?,
        commonGitDirURL: URL?,
        isLinkedWorktree: Bool
    ) {
        self.worktreePath = worktreePath
        self.projectKey = projectKey
        self.primaryWorktreePath = primaryWorktreePath
        self.gitDirURL = gitDirURL
        self.commonGitDirURL = commonGitDirURL
        self.isLinkedWorktree = isLinkedWorktree
    }

    public static func resolveLocal(
        repoPath: String,
        fileManager: FileManager = .default
    ) -> GitProjectIdentity {
        let normalized = normalizePath(repoPath, fileManager: fileManager)
        let dotGitURL = URL(fileURLWithPath: normalized, isDirectory: true)
            .appendingPathComponent(".git")

        var isDir: ObjCBool = false
        guard fileManager.fileExists(atPath: dotGitURL.path, isDirectory: &isDir) else {
            return GitProjectIdentity(
                worktreePath: normalized,
                projectKey: normalized,
                primaryWorktreePath: normalized,
                gitDirURL: nil,
                commonGitDirURL: nil,
                isLinkedWorktree: false
            )
        }

        if isDir.boolValue {
            let resolvedDotGit = normalizeURL(dotGitURL, isDirectory: true, fileManager: fileManager)
            return GitProjectIdentity(
                worktreePath: normalized,
                projectKey: normalized,
                primaryWorktreePath: normalized,
                gitDirURL: resolvedDotGit,
                commonGitDirURL: resolvedDotGit,
                isLinkedWorktree: false
            )
        }

        // `.git` is a file (linked worktree or submodule) containing `gitdir: <path>`.
        guard let content = try? String(contentsOf: dotGitURL, encoding: .utf8),
              let firstLine = content
                  .components(separatedBy: .newlines)
                  .map({ $0.trimmingCharacters(in: .whitespacesAndNewlines) })
                  .first(where: { $0.hasPrefix("gitdir:") }) else {
            return GitProjectIdentity(
                worktreePath: normalized,
                projectKey: normalized,
                primaryWorktreePath: normalized,
                gitDirURL: nil,
                commonGitDirURL: nil,
                isLinkedWorktree: false
            )
        }

        let rawGitDir = String(firstLine.dropFirst("gitdir:".count))
            .trimmingCharacters(in: .whitespaces)
        guard !rawGitDir.isEmpty else {
            return GitProjectIdentity(
                worktreePath: normalized,
                projectKey: normalized,
                primaryWorktreePath: normalized,
                gitDirURL: nil,
                commonGitDirURL: nil,
                isLinkedWorktree: false
            )
        }

        let rawGitDirURL: URL
        if rawGitDir.hasPrefix("/") {
            rawGitDirURL = URL(fileURLWithPath: rawGitDir, isDirectory: true)
        } else {
            rawGitDirURL = URL(fileURLWithPath: normalized, isDirectory: true)
                .appendingPathComponent(rawGitDir, isDirectory: true)
        }
        let gitDirURL = normalizeURL(rawGitDirURL, isDirectory: true, fileManager: fileManager)

        // Linked worktrees have `<gitdir>/commondir`; submodules generally do not.
        let commonDirFile = gitDirURL.appendingPathComponent("commondir")
        if fileManager.fileExists(atPath: commonDirFile.path),
           let rawCommon = try? String(contentsOf: commonDirFile, encoding: .utf8)
               .components(separatedBy: .newlines)
               .first?
               .trimmingCharacters(in: .whitespacesAndNewlines),
           !rawCommon.isEmpty {
            let rawCommonURL: URL
            if rawCommon.hasPrefix("/") {
                rawCommonURL = URL(fileURLWithPath: rawCommon, isDirectory: true)
            } else {
                rawCommonURL = gitDirURL.appendingPathComponent(rawCommon, isDirectory: true)
            }
            let commonGitDirURL = normalizeURL(rawCommonURL, isDirectory: true, fileManager: fileManager)
            let isLinked = (commonGitDirURL != gitDirURL)

            if commonGitDirURL.lastPathComponent == ".git" {
                let candidatePrimaryURL = commonGitDirURL.deletingLastPathComponent()
                let candidatePrimaryPath = normalizePath(candidatePrimaryURL.path, fileManager: fileManager)
                var primaryIsDir: ObjCBool = false
                if fileManager.fileExists(atPath: candidatePrimaryPath, isDirectory: &primaryIsDir),
                   primaryIsDir.boolValue {
                    return GitProjectIdentity(
                        worktreePath: normalized,
                        projectKey: candidatePrimaryPath,
                        primaryWorktreePath: candidatePrimaryPath,
                        gitDirURL: gitDirURL,
                        commonGitDirURL: commonGitDirURL,
                        isLinkedWorktree: isLinked
                    )
                }
                return GitProjectIdentity(
                    worktreePath: normalized,
                    projectKey: commonGitDirURL.path,
                    primaryWorktreePath: nil,
                    gitDirURL: gitDirURL,
                    commonGitDirURL: commonGitDirURL,
                    isLinkedWorktree: isLinked
                )
            }

            // Bare repository parent
            return GitProjectIdentity(
                worktreePath: normalized,
                projectKey: commonGitDirURL.path,
                primaryWorktreePath: nil,
                gitDirURL: gitDirURL,
                commonGitDirURL: commonGitDirURL,
                isLinkedWorktree: isLinked
            )
        }

        // Submodule-like `.git` file without `commondir`: treat as its own project root.
        return GitProjectIdentity(
            worktreePath: normalized,
            projectKey: normalized,
            primaryWorktreePath: normalized,
            gitDirURL: gitDirURL,
            commonGitDirURL: gitDirURL,
            isLinkedWorktree: false
        )
    }

    public static func projectKey(
        forRepoID repoID: String,
        parentRepoPath: String? = nil,
        isRemote: Bool = false,
        fileManager: FileManager = .default
    ) -> String {
        if isRemote || repoID.hasPrefix("ssh://") {
            if let parentRepoPath, !parentRepoPath.isEmpty {
                return parentRepoPath
            }
            return repoID
        }
        if fileManager.fileExists(atPath: repoID) {
            return resolveLocal(repoPath: repoID, fileManager: fileManager).projectKey
        }
        if let parentRepoPath, !parentRepoPath.isEmpty {
            if fileManager.fileExists(atPath: parentRepoPath) {
                return resolveLocal(repoPath: parentRepoPath, fileManager: fileManager).projectKey
            }
            return URL(fileURLWithPath: parentRepoPath).standardizedFileURL.path
        }
        return URL(fileURLWithPath: repoID).standardizedFileURL.path
    }

    private static func normalizePath(_ path: String, fileManager: FileManager) -> String {
        if fileManager.fileExists(atPath: path),
           let cResolved = realpath(path, nil) {
            defer { free(cResolved) }
            return String(cString: cResolved)
        }
        return URL(fileURLWithPath: path).standardizedFileURL.path
    }

    private static func normalizeURL(_ url: URL, isDirectory: Bool, fileManager: FileManager) -> URL {
        let standardized = url.standardizedFileURL
        if fileManager.fileExists(atPath: standardized.path),
           let cResolved = realpath(standardized.path, nil) {
            defer { free(cResolved) }
            return URL(fileURLWithPath: String(cString: cResolved), isDirectory: isDirectory)
        }
        return URL(fileURLWithPath: standardized.path, isDirectory: isDirectory)
    }
}
