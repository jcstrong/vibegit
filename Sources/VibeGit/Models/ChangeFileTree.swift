import Foundation

enum CheckboxState: Equatable, Sendable {
    case checked
    case unchecked
    case mixed
}

struct ChangeTreeNode: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let fullPath: String
    let isDirectory: Bool
    let file: FileChange?
    let children: [ChangeTreeNode]
    let leafPaths: [String]

    var fileCount: Int { leafPaths.count }

    func checkState(checkedPaths: Set<String>) -> CheckboxState {
        guard !leafPaths.isEmpty else { return .unchecked }
        var checkedCount = 0
        for path in leafPaths where checkedPaths.contains(path) {
            checkedCount += 1
        }
        if checkedCount == 0 {
            return .unchecked
        } else if checkedCount == leafPaths.count {
            return .checked
        } else {
            return .mixed
        }
    }
}

enum ChangeFileTree {
    private final class MutableNode {
        var name: String
        var fullPath: String
        var isDirectory: Bool
        var file: FileChange?
        var childrenByName: [String: MutableNode] = [:]

        init(name: String, fullPath: String, isDirectory: Bool, file: FileChange? = nil) {
            self.name = name
            self.fullPath = fullPath
            self.isDirectory = isDirectory
            self.file = file
        }
    }

    static func build(from changes: [FileChange], compactFolders: Bool = true) -> [ChangeTreeNode] {
        let root = MutableNode(name: "", fullPath: "", isDirectory: true)

        for change in changes {
            let components = change.path.split(separator: "/").map(String.init)
            guard !components.isEmpty else { continue }

            var current = root
            for (index, part) in components.enumerated() {
                let isLast = (index == components.count - 1)
                let subPath = current.fullPath.isEmpty ? part : "\(current.fullPath)/\(part)"

                if isLast {
                    let fileKey = "file:\(part)"
                    current.childrenByName[fileKey] = MutableNode(
                        name: part,
                        fullPath: change.path,
                        isDirectory: false,
                        file: change
                    )
                } else {
                    let dirKey = "dir:\(part)"
                    if let existing = current.childrenByName[dirKey] {
                        current = existing
                    } else {
                        let created = MutableNode(name: part, fullPath: subPath, isDirectory: true)
                        current.childrenByName[dirKey] = created
                        current = created
                    }
                }
            }
        }

        return root.childrenByName.values
            .map { freeze($0, compactFolders: compactFolders) }
            .sorted(by: sortNodes)
    }

    static func allDirectoryIDs(in nodes: [ChangeTreeNode]) -> Set<String> {
        var result = Set<String>()
        func walk(_ list: [ChangeTreeNode]) {
            for node in list where node.isDirectory {
                result.insert(node.id)
                walk(node.children)
            }
        }
        walk(nodes)
        return result
    }

    private static func freeze(_ node: MutableNode, compactFolders: Bool) -> ChangeTreeNode {
        if !node.isDirectory {
            let path = node.file?.path ?? node.fullPath
            return ChangeTreeNode(
                id: "file:\(path)",
                name: node.name,
                fullPath: path,
                isDirectory: false,
                file: node.file,
                children: [],
                leafPaths: [path]
            )
        }

        // Compact single-child directory chains (e.g. Sources/VibeGit/Views)
        var compactedName = node.name
        var current = node
        if compactFolders {
            while current.childrenByName.count == 1,
                  let onlyChild = current.childrenByName.values.first,
                  onlyChild.isDirectory {
                compactedName += "/\(onlyChild.name)"
                current = onlyChild
            }
        }

        let frozenChildren = current.childrenByName.values
            .map { freeze($0, compactFolders: compactFolders) }
            .sorted(by: sortNodes)

        let leafPaths = frozenChildren.flatMap(\.leafPaths)
        return ChangeTreeNode(
            id: "dir:\(current.fullPath)",
            name: compactedName,
            fullPath: current.fullPath,
            isDirectory: true,
            file: nil,
            children: frozenChildren,
            leafPaths: leafPaths
        )
    }

    private static func sortNodes(_ lhs: ChangeTreeNode, _ rhs: ChangeTreeNode) -> Bool {
        if lhs.isDirectory != rhs.isDirectory {
            return lhs.isDirectory && !rhs.isDirectory
        }
        return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
    }
}
