import SwiftUI
import AppKit

enum FileListViewMode: String, CaseIterable {
    case tree
    case flat

    var systemImage: String {
        switch self {
        case .tree: return "list.bullet.indent"
        case .flat: return "list.bullet"
        }
    }

    var helpText: String {
        switch self {
        case .tree: return "树形视图（紧凑目录折叠）"
        case .flat: return "平铺视图（文件名优先）"
        }
    }
}

struct ChangeFileTreeView: View {
    let files: [FileChange]
    let viewMode: FileListViewMode
    let isWorkingTree: Bool
    let selectedFilePath: String?
    let installedEditors: [ExternalEditor]
    let defaultEditorName: String

    var onSelectFile: (FileChange) -> Void
    var onDoubleClickFile: (FileChange) -> Void
    var onOpenInBuiltInEditor: (FileChange) -> Void
    var onOpenInExternalEditor: (FileChange, ExternalEditor?) -> Void
    var onRevealInFinder: (FileChange) -> Void
    var onToggleFileCheck: ((String) -> Void)?
    var onSetPathsChecked: (([String], Bool) -> Void)?
    var onDiscardFile: ((FileChange) -> Void)?
    var onOpenWorkingCopy: ((FileChange) -> Void)?

    @State private var collapsedDirectoryIDs: Set<String> = []
    @State private var lastTappedPath: String?
    @State private var lastTapTimestamp: TimeInterval = 0
    @State private var cachedTreeNodes: [ChangeTreeNode] = []
    @State private var cachedSortedFlatFiles: [FileChange] = []

    private var checkedPathSet: Set<String> {
        Set(files.filter(\.isChecked).map(\.path))
    }

    private func rebuildCaches() {
        cachedTreeNodes = ChangeFileTree.build(from: files, compactFolders: true)
        cachedSortedFlatFiles = files.sorted { lhs, rhs in
            let cmp = lhs.fileName.localizedStandardCompare(rhs.fileName)
            if cmp != .orderedSame { return cmp == .orderedAscending }
            return lhs.path.localizedStandardCompare(rhs.path) == .orderedAscending
        }
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 1) {
                if viewMode == .tree {
                    ForEach(flattenedVisibleNodes(), id: \.node.id) { item in
                        if item.node.isDirectory {
                            directoryRow(node: item.node, depth: item.depth)
                        } else if let file = item.node.file {
                            fileRow(file: file, depth: item.depth, showDirectorySuffix: false)
                        }
                    }
                } else {
                    ForEach(cachedSortedFlatFiles) { file in
                        fileRow(file: file, depth: 0, showDirectorySuffix: true)
                    }
                }
            }
            .padding(.vertical, 4)
            .padding(.horizontal, 4)
        }
        .background(Color(nsColor: .textBackgroundColor))
        .onAppear {
            rebuildCaches()
        }
        .onChange(of: files) { _, _ in
            rebuildCaches()
        }
    }

    private struct VisibleRow {
        let node: ChangeTreeNode
        let depth: Int
    }

    private func flattenedVisibleNodes() -> [VisibleRow] {
        var rows: [VisibleRow] = []
        func walk(_ nodes: [ChangeTreeNode], depth: Int) {
            for node in nodes {
                rows.append(VisibleRow(node: node, depth: depth))
                if node.isDirectory && !collapsedDirectoryIDs.contains(node.id) {
                    walk(node.children, depth: depth + 1)
                }
            }
        }
        walk(cachedTreeNodes, depth: 0)
        return rows
    }

    private let indentStep: CGFloat = 14

    @ViewBuilder
    private func indentGuides(depth: Int) -> some View {
        if viewMode == .tree && depth > 0 {
            ZStack(alignment: .leading) {
                ForEach(0..<depth, id: \.self) { level in
                    Rectangle()
                        .fill(Color.secondary.opacity(0.18))
                        .frame(width: 1)
                        .offset(x: CGFloat(level) * indentStep + 10)
                }
            }
            .allowsHitTesting(false)
        }
    }

    @ViewBuilder
    private func directoryRow(node: ChangeTreeNode, depth: Int) -> some View {
        let isCollapsed = collapsedDirectoryIDs.contains(node.id)
        HStack(spacing: 5) {
            Button {
                toggleCollapse(node.id)
            } label: {
                Image(systemName: isCollapsed ? "chevron.right" : "chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 12, height: 14)
            }
            .buttonStyle(.plain)

            if isWorkingTree {
                let state = node.checkState(checkedPaths: checkedPathSet)
                TriStateCheckbox(state: state) {
                    let targetChecked = (state != .checked)
                    onSetPathsChecked?(node.leafPaths, targetChecked)
                }
            }

            Image(systemName: "folder.fill")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)

            Text(node.name)
                .font(XcodeTheme.sidebarFolder)
                .foregroundStyle(.primary)
                .lineLimit(1)
                .truncationMode(.middle)

            Text("\(node.fileCount)")
                .font(XcodeTheme.sidebarSecondary)
                .foregroundStyle(.tertiary)

            Spacer(minLength: 4)
        }
        .padding(.leading, CGFloat(depth) * indentStep + 4)
        .padding(.trailing, 6)
        .padding(.vertical, 4)
        .overlay(alignment: .leading) {
            indentGuides(depth: depth)
        }
        .contentShape(Rectangle())
        .onTapGesture {
            toggleCollapse(node.id)
        }
        .help(node.fullPath)
    }

    @ViewBuilder
    private func fileRow(file: FileChange, depth: Int, showDirectorySuffix: Bool) -> some View {
        let isSelected = (selectedFilePath == file.path)
        HStack(spacing: 5) {
            if viewMode == .tree {
                Color.clear.frame(width: 12, height: 14)
            }

            if isWorkingTree {
                TriStateCheckbox(state: file.isChecked ? .checked : .unchecked) {
                    onToggleFileCheck?(file.path)
                }
            }

            FileIconView(path: file.path)

            Text(file.fileName)
                .font(XcodeTheme.sidebarPrimary)
                .foregroundStyle(file.status == .deleted ? .secondary : .primary)
                .strikethrough(file.status == .deleted, color: .secondary)
                .lineLimit(1)
                .layoutPriority(2)

            if showDirectorySuffix && !file.directoryPath.isEmpty {
                Text(file.directoryPath)
                    .font(XcodeTheme.sidebarSecondary)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .truncationMode(.head)
                    .layoutPriority(0)
            }

            Spacer(minLength: 4)

            if isWorkingTree && file.status != .deleted {
                Button {
                    onDoubleClickFile(file)
                } label: {
                    Image(systemName: "square.and.pencil")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
                .help("在编辑器中打开")
            }

            if isWorkingTree, let onDiscardFile {
                Button {
                    onDiscardFile(file)
                } label: {
                    Image(systemName: "arrow.uturn.backward")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
                .help("回滚更改 (Discard)")
            }

            Text(file.status.label)
                .font(XcodeTheme.monoBadgeBold)
                .foregroundStyle(statusColor(file.status))
                .frame(width: 16, alignment: .trailing)
        }
        .padding(.leading, CGFloat(depth) * indentStep + 4)
        .padding(.trailing, 6)
        .padding(.vertical, 4)
        .background(
            RoundedRectangle(cornerRadius: 4)
                .fill(isSelected ? Color.accentColor.opacity(0.18) : Color.clear)
        )
        .overlay(alignment: .leading) {
            indentGuides(depth: depth)
        }
        .contentShape(Rectangle())
        .onTapGesture {
            handleFileTap(file)
        }
        .contextMenu {
            fileContextMenu(for: file)
        }
        .help(file.oldPath != nil ? "\(file.oldPath!) → \(file.path)" : file.path)
    }

    @ViewBuilder
    private func fileContextMenu(for file: FileChange) -> some View {
        if isWorkingTree {
            Button {
                onOpenInBuiltInEditor(file)
            } label: {
                Label("在内置编辑器打开", systemImage: "doc.plaintext")
            }
            .disabled(file.status == .deleted)

            Button {
                onOpenInExternalEditor(file, nil)
            } label: {
                Label("在外部编辑器打开 (\(defaultEditorName))", systemImage: "arrow.up.forward.app")
            }
            .disabled(file.status == .deleted)

            if installedEditors.count > 1 {
                Menu("选择外部编辑器") {
                    ForEach(installedEditors) { editor in
                        Button {
                            onOpenInExternalEditor(file, editor)
                        } label: {
                            Label(editor.name, systemImage: editor.systemImage)
                        }
                    }
                }
                .disabled(file.status == .deleted)
            }

            Divider()

            Button {
                onRevealInFinder(file)
            } label: {
                Label("在 Finder 中显示", systemImage: "folder")
            }
            .disabled(file.status == .deleted)

            Button {
                ExternalEditorService.copyRelativePath(file.path)
            } label: {
                Label("复制相对路径", systemImage: "doc.on.doc")
            }

            if let onDiscardFile {
                Divider()
                Button(role: .destructive) {
                    onDiscardFile(file)
                } label: {
                    Label("回滚更改 (Discard)", systemImage: "arrow.uturn.backward")
                }
            }
        } else {
            if let onOpenWorkingCopy {
                Button {
                    onOpenWorkingCopy(file)
                } label: {
                    Label("打开当前工作区版本", systemImage: "doc.plaintext")
                }
            }

            Button {
                onOpenInExternalEditor(file, nil)
            } label: {
                Label("在外部编辑器中打开工作区文件 (\(defaultEditorName))", systemImage: "arrow.up.forward.app")
            }

            if installedEditors.count > 1 {
                Menu("选择外部编辑器打开") {
                    ForEach(installedEditors) { editor in
                        Button {
                            onOpenInExternalEditor(file, editor)
                        } label: {
                            Label(editor.name, systemImage: editor.systemImage)
                        }
                    }
                }
            }

            Divider()

            Button {
                onRevealInFinder(file)
            } label: {
                Label("在 Finder 中显示", systemImage: "folder")
            }

            Button {
                ExternalEditorService.copyRelativePath(file.path)
            } label: {
                Label("复制相对路径", systemImage: "doc.on.doc")
            }
        }
    }

    private func handleFileTap(_ file: FileChange) {
        let now = ProcessInfo.processInfo.systemUptime
        let threshold = min(max(NSEvent.doubleClickInterval, 0.2), 0.45)
        if lastTappedPath == file.path && (now - lastTapTimestamp) <= threshold {
            lastTappedPath = nil
            lastTapTimestamp = 0
            onDoubleClickFile(file)
        } else {
            lastTappedPath = file.path
            lastTapTimestamp = now
            onSelectFile(file)
        }
    }

    private func toggleCollapse(_ id: String) {
        if collapsedDirectoryIDs.contains(id) {
            collapsedDirectoryIDs.remove(id)
        } else {
            collapsedDirectoryIDs.insert(id)
        }
    }

    private func statusColor(_ status: FileChangeStatus) -> Color {
        switch status {
        case .modified: return .blue
        case .added, .untracked: return .green
        case .deleted: return .red
        case .renamed, .copied: return .orange
        case .unmerged: return .purple
        }
    }
}

private struct TriStateCheckbox: View {
    let state: CheckboxState
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbolName)
                .font(.system(size: 13))
                .foregroundStyle(state == .unchecked ? Color.secondary : Color.accentColor)
                .frame(width: 15, height: 15)
        }
        .buttonStyle(.plain)
    }

    private var symbolName: String {
        switch state {
        case .checked: return "checkmark.square.fill"
        case .mixed: return "minus.square.fill"
        case .unchecked: return "square"
        }
    }
}
