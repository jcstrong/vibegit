import Foundation

enum WorktreeOwnerKind: String, Equatable, Hashable, Sendable {
    case antigravity
    case orca
    case gitwish
    case local

    static func detect(path: String) -> WorktreeOwnerKind {
        let normalized = path.replacingOccurrences(of: "\\", with: "/")
        if normalized.contains("/.gemini/antigravity/worktrees/") ||
            normalized.contains("/.antigravity/worktrees/") {
            return .antigravity
        }
        if normalized.contains("/orca/workspaces/") {
            return .orca
        }
        if normalized.contains("/.gitwish/worktrees/") {
            return .gitwish
        }
        return .local
    }

    var badgeTitle: String? {
        switch self {
        case .antigravity: return "Antigravity"
        case .orca: return "Orca"
        case .gitwish: return "GitWish"
        case .local: return nil
        }
    }

    var isExternalTool: Bool {
        switch self {
        case .antigravity, .orca:
            return true
        case .gitwish, .local:
            return false
        }
    }
}

enum WorktreeHealthStatus: Equatable, Hashable, Sendable {
    case missing
    case dirty(count: Int)
    case ahead(count: Int)
    case merged
    case clean
}

struct WorktreeDetailedStatus: Identifiable, Equatable, Hashable, Sendable {
    var id: String { info.path }
    let info: WorktreeInfo
    let isCurrentActive: Bool
    let directoryExists: Bool
    let dirtyCount: Int
    let aheadBehindMain: AheadBehind
    let mainBranchName: String?
    let isMergedIntoMain: Bool
    let ownerKind: WorktreeOwnerKind
    let hasRunningTerminal: Bool
    let hasRunningRunConfig: Bool

    var displayName: String {
        let trimmed = info.path.hasSuffix("/") && info.path.count > 1
            ? String(info.path.dropLast())
            : info.path
        return (trimmed as NSString).lastPathComponent
    }

    var shortDisplayPath: String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        if info.path == home {
            return "~"
        }
        if info.path.hasPrefix(home + "/") {
            return "~" + info.path.dropFirst(home.count)
        }
        let components = info.path.split(separator: "/").map(String.init)
        if components.count > 3 {
            return "…/" + components.suffix(3).joined(separator: "/")
        }
        return info.path
    }

    var isExternalManaged: Bool {
        ownerKind.isExternalTool
    }

    var branchDisplayTitle: String {
        if info.isDetached {
            return info.head.isEmpty ? "HEAD (detached)" : "HEAD (\(info.head))"
        }
        return info.branch
    }

    var healthStatus: WorktreeHealthStatus {
        if !directoryExists || info.isPrunable {
            return .missing
        }
        if dirtyCount > 0 {
            return .dirty(count: dirtyCount)
        }
        if !info.isMain && aheadBehindMain.ahead > 0 {
            return .ahead(count: aheadBehindMain.ahead)
        }
        if isMergedIntoMain {
            return .merged
        }
        return .clean
    }
}

struct WorktreeDeleteInspection: Equatable, Sendable {
    let worktree: WorktreeDetailedStatus
    let dirtyCount: Int
    let unmergedCommitCount: Int
    let mainBranchName: String?
    let activeTerminalCount: Int
    let hasRunningRunConfig: Bool
    let associatedSessionCount: Int
    let latestSessionTitle: String?
    let latestSessionUpdatedAt: Date?

    var canDeleteBranchSafely: Bool {
        !worktree.info.isMain && !worktree.info.isDetached && unmergedCommitCount == 0
    }

    var requiresForceDelete: Bool {
        dirtyCount > 0 || worktree.info.isLocked
    }

    var hasAnyRisk: Bool {
        dirtyCount > 0 ||
            unmergedCommitCount > 0 ||
            activeTerminalCount > 0 ||
            hasRunningRunConfig ||
            worktree.isExternalManaged ||
            associatedSessionCount > 0
    }
}

struct WorktreeCreateRequest: Identifiable, Equatable, Sendable {
    let id = UUID()
    let initialBaseBranch: String?
    let initialExistingBranch: BranchInfo?

    init(initialBaseBranch: String? = nil, initialExistingBranch: BranchInfo? = nil) {
        self.initialBaseBranch = initialBaseBranch
        self.initialExistingBranch = initialExistingBranch
    }
}

struct WorktreeRenameRequest: Identifiable, Equatable, Sendable {
    let id = UUID()
    let worktree: WorktreeDetailedStatus
}

struct WorktreeDeleteRequest: Identifiable, Equatable, Sendable {
    let id = UUID()
    let worktree: WorktreeDetailedStatus
}

enum WorktreePathHelper {
    static func normalizePath(_ path: String) -> String {
        guard !path.isEmpty else { return path }
        var url = URL(fileURLWithPath: path).standardizedFileURL
        let fm = FileManager.default
        if fm.fileExists(atPath: url.path) {
            return url.resolvingSymlinksInPath().standardizedFileURL.path
        }
        // Walk up to the deepest existing ancestor so macOS symlinks like /var -> /private/var
        // still resolve accurately even when the leaf directory has been deleted.
        var trailingComponents: [String] = []
        while url.path != "/" && !fm.fileExists(atPath: url.path) {
            trailingComponents.append(url.lastPathComponent)
            let parent = url.deletingLastPathComponent()
            if parent.path == url.path { break }
            url = parent
        }
        var resolved = url.resolvingSymlinksInPath().standardizedFileURL
        for component in trailingComponents.reversed() {
            resolved.appendPathComponent(component)
        }
        return resolved.standardizedFileURL.path
    }

    static func sanitizeBranchForDirectory(_ branch: String) -> String {
        let trimmed = branch.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "worktree" }

        var result = ""
        result.reserveCapacity(trimmed.count)
        var lastWasDash = false

        for scalar in trimmed.unicodeScalars {
            let isSeparator =
                scalar == "/" ||
                scalar == "\\" ||
                scalar == ":" ||
                CharacterSet.whitespacesAndNewlines.contains(scalar)
            if isSeparator {
                if !lastWasDash && !result.isEmpty {
                    result.append("-")
                    lastWasDash = true
                }
            } else {
                result.unicodeScalars.append(scalar)
                lastWasDash = (scalar == "-")
            }
        }

        let trimSet = CharacterSet(charactersIn: ".-")
        let cleaned = result.trimmingCharacters(in: trimSet)
        return cleaned.isEmpty ? "worktree" : cleaned
    }

    static func suggestedDirectoryPath(
        mainRepoPath: String,
        branchName: String,
        fileManager: FileManager = .default
    ) -> String {
        let mainURL = URL(fileURLWithPath: mainRepoPath).standardizedFileURL
        let mainRepoName = mainURL.lastPathComponent.isEmpty ? "repo" : mainURL.lastPathComponent
        let parentURL = mainURL.deletingLastPathComponent()
        let containerURL = parentURL.appendingPathComponent("\(mainRepoName)-worktrees", isDirectory: true)
        let sanitized = sanitizeBranchForDirectory(branchName)

        let baseCandidate = containerURL.appendingPathComponent(sanitized, isDirectory: false).path
        if !fileManager.fileExists(atPath: baseCandidate) {
            return baseCandidate
        }

        for index in 2...999 {
            let candidate = containerURL.appendingPathComponent("\(sanitized)-\(index)", isDirectory: false).path
            if !fileManager.fileExists(atPath: candidate) {
                return candidate
            }
        }
        return containerURL.appendingPathComponent("\(sanitized)-\(UUID().uuidString.prefix(6))", isDirectory: false).path
    }
}
