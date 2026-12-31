import Foundation

struct IndexedRepo: Identifiable, Hashable, Sendable {
    let globalIndex: Int
    let repo: RepoItem
    var id: String { repo.id }
}

struct RepoLeafNode: Identifiable, Hashable, Sendable {
    let indexedRepo: IndexedRepo
    let worktrees: [IndexedRepo]

    var id: String { indexedRepo.id }
}

struct RepoFolderNode: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let path: String
    let isWorkspaceRoot: Bool
    let children: [RepoTreeNode]
    let repoCount: Int
    let totalDirtyCount: Int

    func containsRepo(id repoID: String) -> Bool {
        for child in children {
            switch child {
            case .folder(let subfolder):
                if subfolder.containsRepo(id: repoID) { return true }
            case .repo(let leaf):
                if leaf.indexedRepo.id == repoID || leaf.worktrees.contains(where: { $0.id == repoID }) {
                    return true
                }
            }
        }
        return false
    }
}

enum RepoTreeNode: Identifiable, Hashable, Sendable {
    case folder(RepoFolderNode)
    case repo(RepoLeafNode)

    var id: String {
        switch self {
        case .folder(let folder): return folder.id
        case .repo(let leaf): return leaf.id
        }
    }
}

enum RepoHierarchyRow: Identifiable, Hashable, Sendable {
    case folder(node: RepoFolderNode, depth: Int, isExpanded: Bool)
    case repo(item: IndexedRepo, depth: Int, visibleRepoIndex: Int)

    var id: String {
        switch self {
        case .folder(let node, _, _): return node.id
        case .repo(let item, _, _): return item.id
        }
    }
}

enum RepoHierarchyBuilder {
    private final class MutableFolder {
        let name: String
        let path: String
        let isWorkspaceRoot: Bool
        var subfolders: [String: MutableFolder] = [:]
        var repos: [RepoLeafNode] = []

        init(name: String, path: String, isWorkspaceRoot: Bool) {
            self.name = name
            self.path = path
            self.isWorkspaceRoot = isWorkspaceRoot
        }

        func freeze() -> RepoFolderNode {
            let sortedSubfolders = subfolders.values
                .map { $0.freeze() }
                .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }

            let sortedRepos = repos.sorted {
                $0.indexedRepo.repo.name.localizedStandardCompare($1.indexedRepo.repo.name) == .orderedAscending
            }

            let children: [RepoTreeNode] =
                sortedSubfolders.map { .folder($0) } +
                sortedRepos.map { .repo($0) }

            let repoCount =
                sortedSubfolders.reduce(0) { $0 + $1.repoCount } +
                sortedRepos.count

            let totalDirtyCount =
                sortedSubfolders.reduce(0) { $0 + $1.totalDirtyCount } +
                sortedRepos.reduce(0) { sum, leaf in
                    sum + leaf.indexedRepo.repo.dirtyCount + leaf.worktrees.reduce(0) { $0 + $1.repo.dirtyCount }
                }

            return RepoFolderNode(
                id: "folder:\(path)",
                name: name,
                path: path,
                isWorkspaceRoot: isWorkspaceRoot,
                children: children,
                repoCount: repoCount,
                totalDirtyCount: totalDirtyCount
            )
        }
    }

    static func buildTree(from repos: [RepoItem], searchQuery: String = "") -> [RepoTreeNode] {
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let isSearching = !q.isEmpty

        let allIndexed = repos.enumerated().map { IndexedRepo(globalIndex: $0.offset, repo: $0.element) }

        var worktreesByParent: [String: [IndexedRepo]] = [:]
        var primaryIDs = Set<String>()
        for item in allIndexed where !item.repo.isWorktree {
            primaryIDs.insert(item.id)
        }
        for item in allIndexed where item.repo.isWorktree {
            if let parentPath = item.repo.parentRepoPath, primaryIDs.contains(parentPath) {
                worktreesByParent[parentPath, default: []].append(item)
            }
        }

        func matches(_ repo: RepoItem) -> Bool {
            guard isSearching else { return true }
            if repo.name.lowercased().contains(q) { return true }
            if repo.branch.lowercased().contains(q) { return true }
            if repo.path.lowercased().contains(q) { return true }
            if repo.displayPath.lowercased().contains(q) { return true }
            if let sshHost = repo.sshHost, sshHost.displayLabel.lowercased().contains(q) { return true }
            if repo.isRemote && "ssh".contains(q) { return true }
            if let ws = repo.workspaceRootPath, ws.lowercased().contains(q) { return true }
            return false
        }

        // Collect surviving leaf nodes in original appearance order
        var orderedLeaves: [RepoLeafNode] = []
        for item in allIndexed {
            if item.repo.isWorktree {
                // Only handle orphan worktrees here; attached worktrees are handled under their parent
                if let parentPath = item.repo.parentRepoPath, primaryIDs.contains(parentPath) {
                    continue
                }
                if matches(item.repo) {
                    orderedLeaves.append(RepoLeafNode(indexedRepo: item, worktrees: []))
                }
                continue
            }

            let attachedWorktrees = worktreesByParent[item.id] ?? []
            if !isSearching {
                orderedLeaves.append(RepoLeafNode(indexedRepo: item, worktrees: attachedWorktrees))
            } else {
                let primaryMatches = matches(item.repo)
                let matchingWorktrees = attachedWorktrees.filter { matches($0.repo) }
                if primaryMatches {
                    orderedLeaves.append(
                        RepoLeafNode(
                            indexedRepo: item,
                            worktrees: matchingWorktrees.isEmpty ? attachedWorktrees : matchingWorktrees
                        )
                    )
                } else if !matchingWorktrees.isEmpty {
                    // Only worktrees matched: surface each matching worktree directly
                    for wt in matchingWorktrees {
                        orderedLeaves.append(RepoLeafNode(indexedRepo: wt, worktrees: []))
                    }
                }
            }
        }

        // Group workspace repos while preserving first-seen top-level order
        enum TopLevelSlot {
            case standalone(RepoLeafNode)
            case workspace(String)
        }

        var slots: [TopLevelSlot] = []
        var workspaceFolders: [String: MutableFolder] = [:]

        for leaf in orderedLeaves {
            guard let rawWSRoot = leaf.indexedRepo.repo.workspaceRootPath, !rawWSRoot.isEmpty else {
                slots.append(.standalone(leaf))
                continue
            }

            let wsRoot = normalizePath(rawWSRoot)
            let rootFolder: MutableFolder
            if let existing = workspaceFolders[wsRoot] {
                rootFolder = existing
            } else {
                let created = MutableFolder(
                    name: URL(fileURLWithPath: wsRoot).lastPathComponent,
                    path: wsRoot,
                    isWorkspaceRoot: true
                )
                workspaceFolders[wsRoot] = created
                slots.append(.workspace(wsRoot))
                rootFolder = created
            }

            let intermediateDirs = relativeParentDirectories(of: leaf.indexedRepo.repo.path, under: wsRoot)
            var current = rootFolder
            var runningPath = wsRoot
            for dirName in intermediateDirs {
                runningPath = (runningPath as NSString).appendingPathComponent(dirName)
                if let next = current.subfolders[dirName] {
                    current = next
                } else {
                    let next = MutableFolder(name: dirName, path: runningPath, isWorkspaceRoot: false)
                    current.subfolders[dirName] = next
                    current = next
                }
            }
            current.repos.append(leaf)
        }

        return slots.compactMap { slot in
            switch slot {
            case .standalone(let leaf):
                return .repo(leaf)
            case .workspace(let wsRoot):
                guard let folder = workspaceFolders[wsRoot] else { return nil }
                return .folder(folder.freeze())
            }
        }
    }

    static func flatten(
        nodes: [RepoTreeNode],
        collapsedFolderIDs: Set<String>,
        isSearching: Bool
    ) -> [RepoHierarchyRow] {
        var rows: [RepoHierarchyRow] = []
        var nextRepoIndex = 0

        func walk(_ list: [RepoTreeNode], depth: Int) {
            for node in list {
                switch node {
                case .folder(let folder):
                    let isExpanded = isSearching || !collapsedFolderIDs.contains(folder.id)
                    rows.append(.folder(node: folder, depth: depth, isExpanded: isExpanded))
                    if isExpanded {
                        walk(folder.children, depth: depth + 1)
                    }
                case .repo(let leaf):
                    rows.append(.repo(item: leaf.indexedRepo, depth: depth, visibleRepoIndex: nextRepoIndex))
                    nextRepoIndex += 1
                    for wt in leaf.worktrees {
                        rows.append(.repo(item: wt, depth: depth + 1, visibleRepoIndex: nextRepoIndex))
                        nextRepoIndex += 1
                    }
                }
            }
        }

        walk(nodes, depth: 0)
        return rows
    }

    private static func normalizePath(_ path: String) -> String {
        URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
    }

    /// Returns intermediate folder components between `workspaceRoot` and `repoPath`.
    /// For example, `repoPath = "/a/Hearth/services/auth"` under `workspaceRoot = "/a/Hearth"`
    /// returns `["services"]`.
    private static func relativeParentDirectories(of repoPath: String, under workspaceRoot: String) -> [String] {
        let normalizedRepo = normalizePath(repoPath)
        let prefix = workspaceRoot.hasSuffix("/") ? workspaceRoot : workspaceRoot + "/"
        guard normalizedRepo.hasPrefix(prefix) else { return [] }
        let relative = String(normalizedRepo.dropFirst(prefix.count))
        let components = relative.split(separator: "/").map(String.init)
        guard components.count > 1 else { return [] }
        return Array(components.dropLast())
    }
}
