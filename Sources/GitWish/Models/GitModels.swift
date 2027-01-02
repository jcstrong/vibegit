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
        rawValue
    }
}

enum WorkingFileZone: String, CaseIterable, Hashable, Sendable, Codable {
    case tracked      // 更改
    case untracked    // 未进行版本管理的文件
    case unversioned  // 不进行版本管理的文件
}

struct WorkingFileDragPayload: Codable, Equatable, Sendable {
    static let prefix = "gitwish.working-file-drag:"

    let sourceZone: WorkingFileZone
    let paths: [String]

    func encodedString() -> String? {
        guard let data = try? JSONEncoder().encode(self),
              let json = String(data: data, encoding: .utf8) else {
            return nil
        }
        return Self.prefix + json
    }

    static func decode(from string: String) -> WorkingFileDragPayload? {
        guard string.hasPrefix(Self.prefix) else { return nil }
        let json = String(string.dropFirst(Self.prefix.count))
        guard let data = json.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(WorkingFileDragPayload.self, from: data)
    }
}

struct WorktreeInfo: Identifiable, Hashable, Sendable {
    var id: String { path }
    let path: String
    let branch: String
    let head: String
    let isMain: Bool
    let isDetached: Bool
    let isLocked: Bool
    let lockReason: String?
    let isPrunable: Bool
    let prunableReason: String?

    init(
        path: String,
        branch: String,
        head: String,
        isMain: Bool,
        isDetached: Bool = false,
        isLocked: Bool = false,
        lockReason: String? = nil,
        isPrunable: Bool = false,
        prunableReason: String? = nil
    ) {
        self.path = path
        self.branch = branch
        self.head = head
        self.isMain = isMain
        self.isDetached = isDetached
        self.isLocked = isLocked
        self.lockReason = lockReason
        self.isPrunable = isPrunable
        self.prunableReason = prunableReason
    }
}

struct AheadBehind: Equatable, Hashable, Sendable {
    let ahead: Int
    let behind: Int

    static let zero = AheadBehind(ahead: 0, behind: 0)
}

struct BranchInfo: Identifiable, Hashable, Sendable {
    var id: String { (isRemote ? "remote:" : "local:") + name }
    let name: String
    let isCurrent: Bool
    let isRemote: Bool
    let upstream: String?
    let worktreePath: String?

    init(
        name: String,
        isCurrent: Bool,
        isRemote: Bool,
        upstream: String?,
        worktreePath: String? = nil
    ) {
        self.name = name
        self.isCurrent = isCurrent
        self.isRemote = isRemote
        self.upstream = upstream
        self.worktreePath = worktreePath
    }
}

struct SSHHostConfig: Codable, Hashable, Sendable {
    var host: String
    var user: String?
    var port: Int?
    var identityFile: String?

    init(
        host: String,
        user: String? = nil,
        port: Int? = nil,
        identityFile: String? = nil
    ) {
        self.host = host.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedUser = user?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.user = (trimmedUser?.isEmpty == false) ? trimmedUser : nil
        if let port, port > 0, port <= 65535 {
            self.port = port
        } else {
            self.port = nil
        }
        let trimmedKey = identityFile?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.identityFile = (trimmedKey?.isEmpty == false) ? trimmedKey : nil
    }

    var destination: String {
        if let user, !user.isEmpty {
            return "\(user)@\(host)"
        }
        return host
    }

    var displayLabel: String {
        var result = destination
        if let port, port != 22 {
            result += ":\(port)"
        }
        return result
    }

    var authority: String {
        displayLabel
    }
}

enum RepoLocation: Codable, Hashable, Sendable {
    case local(path: String)
    case ssh(host: SSHHostConfig, remotePath: String)

    var isRemote: Bool {
        if case .ssh = self { return true }
        return false
    }

    var path: String {
        switch self {
        case let .local(path):
            return path
        case let .ssh(_, remotePath):
            return remotePath
        }
    }

    var sshHost: SSHHostConfig? {
        switch self {
        case .local:
            return nil
        case let .ssh(host, _):
            return host
        }
    }

    var storageID: String {
        switch self {
        case let .local(path):
            return path
        case let .ssh(host, remotePath):
            let cleanPath = remotePath.hasPrefix("/") ? remotePath : "/\(remotePath)"
            return "ssh://\(host.authority)\(cleanPath)"
        }
    }

    var displayPath: String {
        switch self {
        case let .local(path):
            return path
        case let .ssh(host, remotePath):
            return "\(host.displayLabel):\(remotePath)"
        }
    }

    var lastPathComponent: String {
        let trimmed = path.hasSuffix("/") && path.count > 1 ? String(path.dropLast()) : path
        return (trimmed as NSString).lastPathComponent
    }

    func withPath(_ newPath: String) -> RepoLocation {
        switch self {
        case .local:
            return .local(path: newPath)
        case let .ssh(host, _):
            return .ssh(host: host, remotePath: newPath)
        }
    }

    func appendingRelativePath(_ relativePath: String) -> String {
        let base = path.hasSuffix("/") && path.count > 1 ? String(path.dropLast()) : path
        let rel = relativePath.hasPrefix("/") ? String(relativePath.dropFirst()) : relativePath
        return "\(base)/\(rel)"
    }
}

struct SavedSSHRepoRecord: Codable, Hashable, Sendable {
    let host: SSHHostConfig
    let remotePath: String
    let workspaceRootPath: String?

    var location: RepoLocation {
        .ssh(host: host, remotePath: remotePath)
    }
}

struct RepoItem: Identifiable, Hashable, Sendable {
    var id: String { location.storageID }
    let name: String
    let path: String
    var location: RepoLocation
    var branch: String
    var dirtyCount: Int
    var worktrees: [WorktreeInfo]
    var isWorktree: Bool
    var parentRepoPath: String?
    var isGitRepo: Bool = true
    var aheadBehind: AheadBehind = .zero
    var workspaceRootPath: String? = nil

    var isRemote: Bool { location.isRemote }
    var sshHost: SSHHostConfig? { location.sshHost }
    var displayPath: String { location.displayPath }

    init(
        name: String,
        path: String,
        location: RepoLocation? = nil,
        branch: String,
        dirtyCount: Int,
        worktrees: [WorktreeInfo],
        isWorktree: Bool,
        parentRepoPath: String? = nil,
        isGitRepo: Bool = true,
        aheadBehind: AheadBehind = .zero,
        workspaceRootPath: String? = nil
    ) {
        self.name = name
        self.path = path
        self.location = location ?? .local(path: path)
        self.branch = branch
        self.dirtyCount = dirtyCount
        self.worktrees = worktrees
        self.isWorktree = isWorktree
        self.parentRepoPath = parentRepoPath
        self.isGitRepo = isGitRepo
        self.aheadBehind = aheadBehind
        self.workspaceRootPath = workspaceRootPath
    }

    var workspaceGroupName: String? {
        guard let workspaceRootPath, !workspaceRootPath.isEmpty else { return nil }
        return URL(fileURLWithPath: workspaceRootPath).lastPathComponent
    }
}

struct FileChange: Identifiable, Hashable, Sendable {
    var id: String { path }
    let path: String
    let status: FileChangeStatus
    var isChecked: Bool
    var oldPath: String?
    /// True when a tracked file was removed from the index (`git rm --cached`) while its local file remains on disk.
    var hasUntrackedLocalCopy: Bool

    init(
        path: String,
        status: FileChangeStatus,
        isChecked: Bool = true,
        oldPath: String? = nil,
        hasUntrackedLocalCopy: Bool = false
    ) {
        self.path = path
        self.status = status
        self.isChecked = isChecked
        self.oldPath = oldPath
        self.hasUntrackedLocalCopy = hasUntrackedLocalCopy
    }

    var fileName: String {
        (path as NSString).lastPathComponent
    }

    var directoryPath: String {
        let dir = (path as NSString).deletingLastPathComponent
        return dir == "." ? "" : dir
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
    let hasBody: Bool

    init(
        hash: String,
        shortHash: String,
        parents: [String],
        author: String,
        relativeDate: String,
        subject: String,
        hasBody: Bool = false
    ) {
        self.hash = hash
        self.shortHash = shortHash
        self.parents = parents
        self.author = author
        self.relativeDate = relativeDate
        self.subject = subject
        self.hasBody = hasBody
    }
}

struct CommitDetail: Identifiable, Hashable, Sendable {
    var id: String { hash }
    let hash: String
    let shortHash: String
    let parents: [String]
    let author: String
    let authorEmail: String
    let dateISO: String
    let fullMessage: String

    var subject: String {
        let trimmed = fullMessage.trimmingCharacters(in: .newlines)
        if let range = trimmed.range(of: "\n") {
            return String(trimmed[..<range.lowerBound])
        }
        return trimmed
    }

    var body: String {
        let trimmed = fullMessage.trimmingCharacters(in: .newlines)
        guard let range = trimmed.range(of: "\n") else { return "" }
        return String(trimmed[range.upperBound...]).trimmingCharacters(in: .newlines)
    }
}

enum DiffDisplayMode: String, CaseIterable, Identifiable, Sendable {
    case rendered
    case sideBySide
    case unified
    case sourceOnly

    var id: String { rawValue }

    var title: String {
        switch self {
        case .rendered: return "预览"
        case .sideBySide: return "双排"
        case .unified: return "单栏"
        case .sourceOnly: return "源码"
        }
    }

    var systemImage: String {
        switch self {
        case .rendered: return "doc.richtext"
        case .sideBySide: return "rectangle.split.2x1"
        case .unified: return "text.alignleft"
        case .sourceOnly: return "doc.plaintext"
        }
    }

    static var standardModes: [DiffDisplayMode] {
        [.sideBySide, .unified, .sourceOnly]
    }

    static func availableModes(for filePath: String, supportsDiff: Bool) -> [DiffDisplayMode] {
        let isMarkdown = FileTypeIcon.descriptor(for: filePath).language == .markdown
        if !supportsDiff {
            return isMarkdown ? [.rendered, .sourceOnly] : [.sourceOnly]
        }
        return isMarkdown ? [.rendered, .sideBySide, .unified, .sourceOnly] : standardModes
    }
}

enum DiffGuardReason: Equatable, Sendable {
    case binary
    case tooLarge(bytes: Int)
    case longLine(maxLineLength: Int)
    case unreadable(String)

    var title: String {
        switch self {
        case .binary:
            return "二进制文件"
        case .tooLarge:
            return "文件体积过大，已触发低内存保护"
        case .longLine:
            return "检测到超长单行（如压缩/混淆代码），已触发性能保护"
        case .unreadable:
            return "无法以文本形式安全读取该文件"
        }
    }

    var detailDescription: String {
        switch self {
        case .binary:
            return "检测到 NUL 字节，为防止破坏原文件已禁用内置文本编辑。可使用外部编辑器或系统默认应用打开。"
        case let .tooLarge(bytes):
            return "文件大小 \(ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)) 超过 1 MB 阈值，已跳过全量加载以保持低内存。"
        case let .longLine(maxLen):
            return "单行长度达 \(maxLen) 字符（超过 4,000 字符上限），跳过全量排版与语法高亮以防界面卡顿。"
        case let .unreadable(reason):
            return reason
        }
    }

    var canForcePreview: Bool {
        switch self {
        case .tooLarge, .longLine:
            return true
        case .binary, .unreadable:
            return false
        }
    }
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

struct DiffScrollAnchor: Equatable, Hashable, Sendable {
    let leftLine: Int
    let rightLine: Int
}

struct DiffJumpLocation: Equatable, Hashable, Sendable {
    let leftLine: Int
    let rightLine: Int
}

struct DiffSideResult: Sendable, Equatable {
    let leftContent: String
    let rightContent: String
    /// 1-based line indices in `leftContent` to highlight
    let leftHighlights: [Int: SideLineHighlight]
    /// 1-based line indices in `rightContent` to highlight
    let rightHighlights: [Int: SideLineHighlight]
    /// 1-based line index -> UTF-16 ranges (relative to that line) for word-level diff highlights
    let leftInlineRanges: [Int: [NSRange]]
    let rightInlineRanges: [Int: [NSRange]]
    let sideLines: [DiffSideLine]
    let hunks: [DiffHunk]
    let unifiedDiff: String
    let guardReason: DiffGuardReason?
    let isTruncatedPreview: Bool
    let fileSizeBytes: Int
    let detectedEncodingName: String?
    /// Byte-faithful UTF-8 snapshot of the working tree file (BOM + per-line EOLs + disk SHA-256).
    let workingFaithfulFile: FaithfulTextFile?

    var isNonUTF8: Bool {
        detectedEncodingName != nil
    }

    /// Returns the 1-based (leftLine, rightLine) of the first diff change, or nil when there are no diffs.
    var firstDiffLocation: DiffJumpLocation? {
        guard guardReason == nil else { return nil }
        if let firstHunk = hunks.first {
            let firstChangedLeft = firstHunk.lines.first(where: { $0.kind == .deleted })?.oldLineNumber
            let firstChangedRight = firstHunk.lines.first(where: { $0.kind == .added })?.newLineNumber
            let leftLine = max(1, firstChangedLeft ?? firstHunk.oldStart)
            let rightLine = max(1, firstChangedRight ?? firstHunk.newStart)
            return DiffJumpLocation(leftLine: leftLine, rightLine: rightLine)
        }
        let minLeft = leftHighlights.keys.min()
        let minRight = rightHighlights.keys.min()
        if minLeft != nil || minRight != nil {
            return DiffJumpLocation(
                leftLine: max(1, minLeft ?? minRight ?? 1),
                rightLine: max(1, minRight ?? minLeft ?? 1)
            )
        }
        return nil
    }

    init(
        leftContent: String,
        rightContent: String,
        leftHighlights: [Int: SideLineHighlight],
        rightHighlights: [Int: SideLineHighlight],
        leftInlineRanges: [Int: [NSRange]] = [:],
        rightInlineRanges: [Int: [NSRange]] = [:],
        sideLines: [DiffSideLine],
        hunks: [DiffHunk],
        unifiedDiff: String = "",
        guardReason: DiffGuardReason? = nil,
        isTruncatedPreview: Bool = false,
        fileSizeBytes: Int = 0,
        detectedEncodingName: String? = nil,
        workingFaithfulFile: FaithfulTextFile? = nil
    ) {
        self.leftContent = leftContent
        self.rightContent = rightContent
        self.leftHighlights = leftHighlights
        self.rightHighlights = rightHighlights
        self.leftInlineRanges = leftInlineRanges
        self.rightInlineRanges = rightInlineRanges
        self.sideLines = sideLines
        self.hunks = hunks
        self.unifiedDiff = unifiedDiff
        self.guardReason = guardReason
        self.isTruncatedPreview = isTruncatedPreview
        self.fileSizeBytes = fileSizeBytes
        self.detectedEncodingName = detectedEncodingName
        self.workingFaithfulFile = workingFaithfulFile
    }

    func updatingWorkingFile(_ faithful: FaithfulTextFile) -> DiffSideResult {
        DiffSideResult(
            leftContent: leftContent,
            rightContent: faithful.normalizedText,
            leftHighlights: leftHighlights,
            rightHighlights: rightHighlights,
            leftInlineRanges: leftInlineRanges,
            rightInlineRanges: rightInlineRanges,
            sideLines: sideLines,
            hunks: hunks,
            unifiedDiff: unifiedDiff,
            guardReason: guardReason,
            isTruncatedPreview: isTruncatedPreview,
            fileSizeBytes: faithful.serialize().count,
            detectedEncodingName: detectedEncodingName,
            workingFaithfulFile: faithful
        )
    }

    static func largeOrBinary(reason: DiffGuardReason, fileSizeBytes: Int) -> DiffSideResult {
        DiffSideResult(
            leftContent: "",
            rightContent: "",
            leftHighlights: [:],
            rightHighlights: [:],
            leftInlineRanges: [:],
            rightInlineRanges: [:],
            sideLines: [],
            hunks: [],
            unifiedDiff: "",
            guardReason: reason,
            isTruncatedPreview: false,
            fileSizeBytes: fileSizeBytes,
            detectedEncodingName: nil
        )
    }
}

struct RepoErrorInfo: Identifiable, Equatable, Sendable {
    let id = UUID()
    let title: String
    let detail: String
}

struct PerfMetrics: Sendable, Equatable {
    var memoryMB: Double = 0
    var statusDurationMs: Double = 0
    var logDurationMs: Double = 0
    var logCount: Int = 0
}

enum LogBranchScope: Hashable, Sendable {
    case currentBranch
    case allBranches
    case branch(String)
}

enum CherryPickOutcome: Equatable, Sendable {
    case succeeded
    case conflicts(String)
}
