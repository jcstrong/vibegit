import Foundation

enum FileChangeStatus: String, Sendable, Equatable {
    case modified = "M"
    case added = "A"
    case deleted = "D"
    case untracked = "?"
    case renamed = "R"
    case copied = "C"
    case unmerged = "U"

    var label: String {
        switch self {
        case .modified: return "M"
        case .added: return "A"
        case .deleted: return "D"
        case .untracked: return "?"
        case .renamed: return "R"
        case .copied: return "C"
        case .unmerged: return "U"
        }
    }
}

struct WorktreeInfo: Identifiable, Hashable, Sendable {
    var id: String { path }
    let path: String
    let branch: String
    let head: String
    let isMain: Bool
}

struct RepoItem: Identifiable, Hashable, Sendable {
    var id: String { path }
    let name: String
    let path: String
    var branch: String
    var dirtyCount: Int
    var worktrees: [WorktreeInfo]
    var isWorktree: Bool
    var parentRepoPath: String?
    var isGitRepo: Bool = true
}

struct FileChange: Identifiable, Hashable, Sendable {
    var id: String { path }
    let path: String
    let status: FileChangeStatus
    var isChecked: Bool
    var oldPath: String?

    init(
        path: String,
        status: FileChangeStatus,
        isChecked: Bool = true,
        oldPath: String? = nil
    ) {
        self.path = path
        self.status = status
        self.isChecked = isChecked
        self.oldPath = oldPath
    }
}

struct CommitEntry: Identifiable, Hashable, Sendable {
    var id: String { hash }
    let hash: String
    let shortHash: String
    let parents: [String]
    let author: String
    let relativeDate: String
    let subject: String
}

enum DiffLineKind: Sendable, Equatable {
    case context
    case added
    case deleted
}

struct DiffLine: Identifiable, Hashable, Sendable {
    let id: Int
    let kind: DiffLineKind
    let oldLineNumber: Int?
    let newLineNumber: Int?
    let text: String
}

struct DiffHunk: Identifiable, Hashable, Sendable {
    let id: Int
    let header: String
    let oldStart: Int
    let oldCount: Int
    let newStart: Int
    let newCount: Int
    /// Complete patch text (file header + hunk) usable with `git apply -R --unidiff-zero -`
    let rawPatch: String
    let lines: [DiffLine]

    var summary: String {
        "@@ -\(oldStart),\(oldCount) +\(newStart),\(newCount) @@"
    }
}

enum SideLineHighlight: Sendable, Equatable {
    case unchanged
    case added
    case deleted
    case modified
}

struct DiffSideLine: Identifiable, Hashable, Sendable {
    let id: Int
    let leftLineNumber: Int?
    let leftText: String
    let rightLineNumber: Int?
    let rightText: String
    let kind: SideLineHighlight
}

struct DiffSideResult: Sendable, Equatable {
    let leftContent: String
    let rightContent: String
    /// 1-based line indices in `leftContent` to highlight
    let leftHighlights: [Int: SideLineHighlight]
    /// 1-based line indices in `rightContent` to highlight
    let rightHighlights: [Int: SideLineHighlight]
    let sideLines: [DiffSideLine]
    let hunks: [DiffHunk]
}

struct PerfMetrics: Sendable, Equatable {
    var memoryMB: Double = 0
    var statusDurationMs: Double = 0
    var logDurationMs: Double = 0
    var logCount: Int = 0
}
