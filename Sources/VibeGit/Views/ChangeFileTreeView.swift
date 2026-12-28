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
    var excludedPaths: Set<String> = []

    var onSelectFile: (FileChange) -> Void
    var onDoubleClickFile: (FileChange) -> Void
    var onOpenInBuiltInEditor: (FileChange) -> Void
    var onOpenInExternalEditor: (FileChange, ExternalEditor?) -> Void
    var onRevealInFinder: (FileChange) -> Void
    var onToggleFileCheck: ((String) -> Void)?
    var onSetPathsChecked: (([String], Bool) -> Void)?
    var onDiscardFile: ((FileChange) -> Void)?
    var onOpenWorkingCopy: ((FileChange) -> Void)?
    var onMoveFilesToZone: (([String], WorkingFileZone, WorkingFileZone) -> Void)? = nil

    @State private var collapsedDirectoryIDs: Set<String> = []
    @State private var collapsedGroupIDs: Set<String> = []
    @State private var hoveredFilePath: String?
    @State private var lastTappedPath: String?
    @State private var lastTapTimestamp: TimeInterval = 0
    @State private var cachedTreeNodes: [ChangeTreeNode] = []
    @State private var cachedSortedFlatFiles: [FileChange] = []
    @State private var cachedTrackedTreeNodes: [ChangeTreeNode] = []
    @State private var cachedUntrackedTreeNodes: [ChangeTreeNode] = []
    @State private var cachedUnversionedTreeNodes: [ChangeTreeNode] = []
    @State private var cachedTrackedFlatFiles: [FileChange] = []
    @State private var cachedUntrackedFlatFiles: [FileChange] = []
    @State private var cachedUnversionedFlatFiles: [FileChange] = []
    @State private var targetedDropZone: WorkingFileZone?

    private var trackedFiles: [FileChange] {
        files.filter { $0.status != .untracked }
    }

    private var untrackedFiles: [FileChange] {
        files
            .filter { ($0.status == .untracked || $0.hasUntrackedLocalCopy) && !excludedPaths.contains($0.path) }
            .map {
                FileChange(
                    path: $0.path,
                    status: .untracked,
                    isChecked: $0.status == .untracked ? $0.isChecked : false,
                    oldPath: nil,
                    hasUntrackedLocalCopy: $0.hasUntrackedLocalCopy
                )
            }
    }

    private var unversionedFiles: [FileChange] {
        files
            .filter { excludedPaths.contains($0.path) && ($0.status == .untracked || $0.hasUntrackedLocalCopy) }
            .map {
                FileChange(
                    path: $0.path,
                    status: .untracked,
                    isChecked: false,
                    oldPath: nil,
                    hasUntrackedLocalCopy: $0.hasUntrackedLocalCopy
                )
            }
    }

    private func sortFlatFiles(_ list: [FileChange]) -> [FileChange] {
        list.sorted { lhs, rhs in
            let cmp = lhs.fileName.localizedStandardCompare(rhs.fileName)
            if cmp != .orderedSame { return cmp == .orderedAscending }
            return lhs.path.localizedStandardCompare(rhs.path) == .orderedAscending
        }
    }

    private func rebuildCaches() {
        if isWorkingTree {
            let tracked = trackedFiles
            let untracked = untrackedFiles
            let unversioned = unversionedFiles
            cachedTrackedTreeNodes = ChangeFileTree.build(from: tracked, compactFolders: true)
            cachedUntrackedTreeNodes = ChangeFileTree.build(from: untracked, compactFolders: true)
            cachedUnversionedTreeNodes = ChangeFileTree.build(from: unversioned, compactFolders: true)
            cachedTrackedFlatFiles = sortFlatFiles(tracked)
            cachedUntrackedFlatFiles = sortFlatFiles(untracked)
            cachedUnversionedFlatFiles = sortFlatFiles(unversioned)
        } else {
            cachedTreeNodes = ChangeFileTree.build(from: files, compactFolders: true)
            cachedSortedFlatFiles = sortFlatFiles(files)
        }
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 4) {
                if isWorkingTree {
                    changeGroupSection(
                        id: "group:tracked",
                        zone: .tracked,
                        title: "更改",
                        showCheckbox: true,
                        emptyHint: "拖拽文件到此处以添加到更改",
                        groupFiles: trackedFiles,
                        treeNodes: cachedTrackedTreeNodes,
                        flatFiles: cachedTrackedFlatFiles
                    )
                    changeGroupSection(
                        id: "group:untracked",
                        zone: .untracked,
                        title: "未进行版本管理的文件",
                        showCheckbox: true,
                        emptyHint: "拖拽文件到此处",
                        groupFiles: untrackedFiles,
                        treeNodes: cachedUntrackedTreeNodes,
                        flatFiles: cachedUntrackedFlatFiles
                    )
                    changeGroupSection(
                        id: "group:unversioned",
                        zone: .unversioned,
                        title: "不进行版本管理的文件",
                        showCheckbox: false,
                        emptyHint: "拖拽文件到此处，提交时自动排除",
                        groupFiles: unversionedFiles,
                        treeNodes: cachedUnversionedTreeNodes,
                        flatFiles: cachedUnversionedFlatFiles
                    )
                } else if viewMode == .tree {
                    ForEach(flattenedVisibleNodes(from: cachedTreeNodes, groupID: nil, baseDepth: 0), id: \.id) { item in
                        if item.node.isDirectory {
                            directoryRow(
                                node: item.node,
                                depth: item.depth,
                                collapseKey: item.collapseKey,
                                zone: nil,
                                showCheckbox: false,
                                zoneCheckedPaths: []
                            )
                        } else if let file = item.node.file {
                            fileRow(
                                file: file,
                                depth: item.depth,
                                showDirectorySuffix: false,
                                zone: nil,
                                showCheckbox: false
                            )
                        }
                    }
                } else {
                    ForEach(cachedSortedFlatFiles) { file in
                        fileRow(
                            file: file,
                            depth: 0,
                            showDirectorySuffix: true,
                            zone: nil,
                            showCheckbox: false
                        )
                    }
                }
            }
            .padding(.vertical, 6)
            .padding(.horizontal, 6)
        }
        .background(XcodeTheme.islandSurface)
        .onAppear {
            rebuildCaches()
        }
        .onChange(of: files) { _, _ in
            rebuildCaches()
        }
        .onChange(of: excludedPaths) { _, _ in
            rebuildCaches()
        }
    }

    private struct VisibleRow: Identifiable {
        let id: String
        let node: ChangeTreeNode
        let depth: Int
        let collapseKey: String
    }

    private func flattenedVisibleNodes(
        from nodes: [ChangeTreeNode],
        groupID: String?,
        baseDepth: Int
    ) -> [VisibleRow] {
        var rows: [VisibleRow] = []
        func walk(_ list: [ChangeTreeNode], depth: Int) {
            for node in list {
                let collapseKey = groupID.map { "\($0)::\(node.id)" } ?? node.id
                rows.append(VisibleRow(id: collapseKey, node: node, depth: depth, collapseKey: collapseKey))
                if node.isDirectory && !collapsedDirectoryIDs.contains(collapseKey) {
                    walk(node.children, depth: depth + 1)
                }
            }
        }
        walk(nodes, depth: baseDepth)
        return rows
    }

    private func groupCheckState(for groupFiles: [FileChange]) -> CheckboxState {
        let checkedCount = groupFiles.reduce(0) { $0 + ($1.isChecked ? 1 : 0) }
        if checkedCount == 0 { return .unchecked }
        if checkedCount == groupFiles.count { return .checked }
        return .mixed
    }

    @ViewBuilder
    private func changeGroupSection(
        id: String,
        zone: WorkingFileZone,
        title: String,
        showCheckbox: Bool,
        emptyHint: String,
        groupFiles: [FileChange],
        treeNodes: [ChangeTreeNode],
        flatFiles: [FileChange]
    ) -> some View {
        let isCollapsed = collapsedGroupIDs.contains(id)
        let isDropTargeted = (targetedDropZone == zone)
        let zoneCheckedPaths = Set(groupFiles.filter(\.isChecked).map(\.path))
        let state = groupCheckState(for: groupFiles)

        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 5) {
                Button {
                    toggleGroupCollapse(id)
                } label: {
                    Image(systemName: isCollapsed ? "chevron.right" : "chevron.down")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 12, height: 14)
                }
                .buttonStyle(.plain)

                if showCheckbox && !groupFiles.isEmpty {
                    TriStateCheckbox(state: state) {
                        let targetChecked = (state != .checked)
                        onSetPathsChecked?(groupFiles.map(\.path), targetChecked)
                    }
                }

                Text(title)
                    .font(XcodeTheme.sidebarFolder)
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                Text("\(groupFiles.count)")
                    .font(XcodeTheme.sidebarSecondary)
                    .foregroundStyle(.tertiary)

                Spacer(minLength: 4)
            }
            .padding(.horizontal, 4)
            .padding(.vertical, 4)
            .contentShape(Rectangle())
            .onTapGesture {
                toggleGroupCollapse(id)
            }

            if !isCollapsed {
                if groupFiles.isEmpty {
                    Text(emptyHint)
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
                        .padding(.leading, 24)
                        .padding(.trailing, 8)
                        .padding(.vertical, 6)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else if viewMode == .tree {
                    ForEach(flattenedVisibleNodes(from: treeNodes, groupID: id, baseDepth: 1)) { item in
                        if item.node.isDirectory {
                            directoryRow(
                                node: item.node,
                                depth: item.depth,
                                collapseKey: item.collapseKey,
                                zone: zone,
                                showCheckbox: showCheckbox,
                                zoneCheckedPaths: zoneCheckedPaths
                            )
                        } else if let file = item.node.file {
                            fileRow(
                                file: file,
                                depth: item.depth,
                                showDirectorySuffix: false,
                                zone: zone,
                                showCheckbox: showCheckbox
                            )
                        }
                    }
                } else {
                    ForEach(flatFiles) { file in
                        fileRow(
                            file: file,
                            depth: 1,
                            showDirectorySuffix: true,
                            zone: zone,
                            showCheckbox: showCheckbox
                        )
                    }
                }
            }
        }
        .padding(.vertical, 2)
        .background(
            RoundedRectangle(cornerRadius: XcodeTheme.rowCornerRadius + 2, style: .continuous)
                .fill(isDropTargeted ? XcodeTheme.brandAccent.opacity(0.08) : Color.clear)
        )
        .overlay(
            RoundedRectangle(cornerRadius: XcodeTheme.rowCornerRadius + 2, style: .continuous)
                .strokeBorder(
                    isDropTargeted ? XcodeTheme.brandAccent : Color.clear,
                    lineWidth: 1.5
                )
        )
        .contentShape(RoundedRectangle(cornerRadius: XcodeTheme.rowCornerRadius + 2, style: .continuous))
        .dropDestination(for: String.self) { items, _ in
            handleDrop(items, to: zone)
        } isTargeted: { isTargeted in
            if isTargeted {
                targetedDropZone = zone
            } else if targetedDropZone == zone {
                targetedDropZone = nil
            }
        }
    }

    private func handleDrop(_ items: [String], to targetZone: WorkingFileZone) -> Bool {
        targetedDropZone = nil
        var movedAny = false
        var pathsBySource: [WorkingFileZone: [String]] = [:]

        for item in items {
            guard let payload = WorkingFileDragPayload.decode(from: item),
                  payload.sourceZone != targetZone,
                  !payload.paths.isEmpty else {
                continue
            }
            pathsBySource[payload.sourceZone, default: []].append(contentsOf: payload.paths)
        }

        for (sourceZone, paths) in pathsBySource {
            movedAny = true
            onMoveFilesToZone?(paths, sourceZone, targetZone)
        }
        return movedAny
    }

    private func dragPayloadString(zone: WorkingFileZone, paths: [String]) -> String {
        WorkingFileDragPayload(sourceZone: zone, paths: paths).encodedString() ?? ""
    }

    @ViewBuilder
    private func dragPreviewPill(icon: String, label: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
                .font(.system(size: 11))
                .foregroundStyle(XcodeTheme.brandAccent)
            Text(label)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.primary)
                .lineLimit(1)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(XcodeTheme.islandHeaderSurface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(XcodeTheme.brandAccent.opacity(0.6), lineWidth: 1)
        )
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
    private func directoryRow(
        node: ChangeTreeNode,
        depth: Int,
        collapseKey: String,
        zone: WorkingFileZone?,
        showCheckbox: Bool,
        zoneCheckedPaths: Set<String>
    ) -> some View {
        let isCollapsed = collapsedDirectoryIDs.contains(collapseKey)
        let rowContent = HStack(spacing: 5) {
            Button {
                toggleCollapse(collapseKey)
            } label: {
                Image(systemName: isCollapsed ? "chevron.right" : "chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 12, height: 14)
            }
            .buttonStyle(.plain)

            if isWorkingTree && showCheckbox {
                let state = node.checkState(checkedPaths: zoneCheckedPaths)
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
            toggleCollapse(collapseKey)
        }
        .help(node.fullPath)

        if isWorkingTree, let zone, !node.leafPaths.isEmpty {
            rowContent
                .draggable(dragPayloadString(zone: zone, paths: node.leafPaths)) {
                    dragPreviewPill(icon: "folder.fill", label: "\(node.name) (\(node.fileCount))")
                }
        } else {
            rowContent
        }
    }

    @ViewBuilder
    private func fileRow(
        file: FileChange,
        depth: Int,
        showDirectorySuffix: Bool,
        zone: WorkingFileZone?,
        showCheckbox: Bool
    ) -> some View {
        let isSelected = (selectedFilePath == file.path)
        let isHovered = (hoveredFilePath == file.path)
        let isUnversioned = (zone == .unversioned)
        let rowContent = HStack(spacing: 5) {
            if viewMode == .tree {
                Color.clear.frame(width: 12, height: 14)
            }

            if isWorkingTree && showCheckbox {
                TriStateCheckbox(state: file.isChecked ? .checked : .unchecked) {
                    onToggleFileCheck?(file.path)
                }
            }

            FileIconView(path: file.path)

            Text(file.fileName)
                .font(XcodeTheme.sidebarPrimary)
                .foregroundStyle(isUnversioned || file.status == .deleted ? .secondary : .primary)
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
                    onOpenInExternalEditor(file, .systemDefault)
                } label: {
                    Image(systemName: "arrow.up.forward.app")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
                .instantTooltip("在外部编辑器打开 (系统默认应用)")
            }

            if isWorkingTree && !isUnversioned, let onDiscardFile {
                Button {
                    onDiscardFile(file)
                } label: {
                    Image(systemName: "arrow.uturn.backward")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
                .instantTooltip("回滚更改 (Discard)")
            }

            Text(isUnversioned ? "—" : file.status.label)
                .font(XcodeTheme.monoBadgeBold)
                .foregroundStyle(isUnversioned ? Color.secondary : statusColor(file.status))
                .frame(width: 16, alignment: .trailing)
        }
        .padding(.leading, CGFloat(depth) * indentStep + 6)
        .padding(.trailing, 8)
        .padding(.vertical, 4.5)
        .background(
            RoundedRectangle(cornerRadius: XcodeTheme.rowCornerRadius, style: .continuous)
                .fill(isSelected ? XcodeTheme.selectionFill : (isHovered ? XcodeTheme.rowHoverFill : Color.clear))
        )
        .overlay(
            RoundedRectangle(cornerRadius: XcodeTheme.rowCornerRadius, style: .continuous)
                .strokeBorder(isSelected ? XcodeTheme.selectionBorder : Color.clear, lineWidth: 1)
        )
        .overlay(alignment: .leading) {
            indentGuides(depth: depth)
        }
        .contentShape(RoundedRectangle(cornerRadius: XcodeTheme.rowCornerRadius, style: .continuous))
        .onHover { hovering in
            if hovering {
                hoveredFilePath = file.path
            } else if hoveredFilePath == file.path {
                hoveredFilePath = nil
            }
        }
        .onTapGesture {
            handleFileTap(file)
        }
        .contextMenu {
            fileContextMenu(for: file, zone: zone)
        }
        .help(fileHelpText(for: file, zone: zone))

        if isWorkingTree, let zone {
            rowContent
                .draggable(dragPayloadString(zone: zone, paths: [file.path])) {
                    dragPreviewPill(icon: "doc.text", label: file.fileName)
                }
        } else {
            rowContent
        }
    }

    private func fileHelpText(for file: FileChange, zone: WorkingFileZone?) -> String {
        if zone == .unversioned {
            return "不进行版本管理（提交时自动排除）· \(file.path)"
        }
        if zone == .tracked && file.status == .deleted && file.hasUntrackedLocalCopy {
            return "下次提交将从版本库删除，本地文件保留 · \(file.path)"
        }
        if let oldPath = file.oldPath {
            return "\(oldPath) → \(file.path)"
        }
        if file.status == .untracked {
            return "未进行版本管理 · \(file.path)"
        }
        return file.path
    }

    @ViewBuilder
    private func fileContextMenu(for file: FileChange, zone: WorkingFileZone?) -> some View {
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

            if let zone, let onMoveFilesToZone {
                Divider()

                if zone != .tracked {
                    Button {
                        onMoveFilesToZone([file.path], zone, .tracked)
                    } label: {
                        Label("添加到更改 (git add)", systemImage: "plus.circle")
                    }
                }

                if zone != .untracked {
                    Button {
                        onMoveFilesToZone([file.path], zone, .untracked)
                    } label: {
                        Label("移至未进行版本管理的文件", systemImage: "questionmark.folder")
                    }
                }

                if zone != .unversioned {
                    Button {
                        onMoveFilesToZone([file.path], zone, .unversioned)
                    } label: {
                        Label("移至不进行版本管理的文件", systemImage: "eye.slash")
                    }
                }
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

            if zone != .unversioned, let onDiscardFile {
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

    private func toggleGroupCollapse(_ id: String) {
        if collapsedGroupIDs.contains(id) {
            collapsedGroupIDs.remove(id)
        } else {
            collapsedGroupIDs.insert(id)
        }
    }

    private func statusColor(_ status: FileChangeStatus) -> Color {
        switch status {
        case .modified: return .blue
        case .added: return .green
        case .untracked: return .brown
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
                .foregroundStyle(state == .unchecked ? Color.secondary : XcodeTheme.brandAccent)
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
