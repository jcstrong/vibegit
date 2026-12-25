import SwiftUI

struct ProjectFileExplorerView: View {
    @Environment(AppState.self) private var appState
    @State private var expandedDirs: Set<String> = []
    @State private var childrenByDir: [String: [ExplorerEntry]] = [:]
    @State private var hoveredPath: String?
    @State private var reloadToken: Int = 0

    private static let ignoredNames: Set<String> = [
        ".git", ".build", ".swiftpm", "node_modules", ".DS_Store", "DerivedData"
    ]

    private var rootEntries: [ExplorerEntry] {
        childrenByDir[""] ?? []
    }

    private var statusByPath: [String: FileChangeStatus] {
        var map: [String: FileChangeStatus] = [:]
        for change in appState.workingChanges {
            map[change.path] = change.status
        }
        return map
    }

    private var selectedFilePath: String? {
        appState.diffTarget?.filePath
    }

    var body: some View {
        VStack(spacing: 0) {
            // Header
            HStack(spacing: 6) {
                Text("文件浏览器")
                    .font(XcodeTheme.panelHeader)
                    .lineLimit(1)

                Spacer()

                if let repo = appState.activeRepo {
                    Text(repo.name)
                        .font(XcodeTheme.sidebarSecondary)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }

                IslandIconButton(
                    systemImage: "arrow.clockwise",
                    helpText: "刷新文件目录"
                ) {
                    reloadRoot()
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(XcodeTheme.islandHeaderSurface)

            IslandDivider()

            if appState.activeRepo == nil {
                VStack(spacing: 8) {
                    Spacer()
                    Image(systemName: "folder")
                        .font(.system(size: 20, weight: .light))
                        .foregroundStyle(.tertiary)
                    Text("请先选择或添加仓库")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(XcodeTheme.islandSurface)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 1) {
                        ForEach(rootEntries) { entry in
                            explorerNodeView(entry: entry, depth: 0)
                        }
                    }
                    .padding(.vertical, 6)
                    .padding(.horizontal, 6)
                }
                .background(XcodeTheme.islandSurface)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            reloadRoot()
        }
        .onChange(of: appState.activeRepoID) { _, _ in
            expandedDirs.removeAll()
            childrenByDir.removeAll()
            reloadRoot()
        }
        .onChange(of: reloadToken) { _, _ in
            loadChildren(for: "")
            for dir in expandedDirs {
                loadChildren(for: dir)
            }
        }
    }

    private func explorerNodeView(entry: ExplorerEntry, depth: Int) -> AnyView {
        if entry.isDirectory {
            let isExpanded = expandedDirs.contains(entry.relativePath)
            return AnyView(
                VStack(alignment: .leading, spacing: 1) {
                    Button {
                        toggleDir(entry.relativePath)
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundStyle(.secondary)
                                .frame(width: 10)
                            Image(systemName: isExpanded ? "folder.fill" : "folder")
                                .font(.system(size: 11.5))
                                .foregroundStyle(XcodeTheme.brandAccent.opacity(0.85))
                            Text(entry.name)
                                .font(XcodeTheme.sidebarFolder)
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Spacer()
                        }
                        .padding(.leading, CGFloat(8 + depth * 12))
                        .padding(.trailing, 8)
                        .padding(.vertical, 3.5)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    if isExpanded {
                        ForEach(childrenByDir[entry.relativePath] ?? []) { child in
                            explorerNodeView(entry: child, depth: depth + 1)
                        }
                    }
                }
            )
        } else {
            return AnyView(fileRow(entry: entry, depth: depth))
        }
    }

    @ViewBuilder
    private func fileRow(entry: ExplorerEntry, depth: Int) -> some View {
        let isSelected = selectedFilePath == entry.relativePath
        let isHovered = hoveredPath == entry.relativePath
        let gitStatus = statusByPath[entry.relativePath]

        Button {
            appState.openProjectFile(relativePath: entry.relativePath)
        } label: {
            HStack(spacing: 6) {
                FileIconView(path: entry.relativePath)

                Text(entry.name)
                    .font(XcodeTheme.sidebarPrimary)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.middle)

                Spacer(minLength: 4)

                if let gitStatus {
                    Text(gitStatus.label)
                        .font(XcodeTheme.monoBadgeBold)
                        .foregroundStyle(statusColor(gitStatus))
                }
            }
            .padding(.leading, CGFloat(14 + depth * 12))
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
            .contentShape(RoundedRectangle(cornerRadius: XcodeTheme.rowCornerRadius, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            if hovering {
                hoveredPath = entry.relativePath
            } else if hoveredPath == entry.relativePath {
                hoveredPath = nil
            }
        }
        .contextMenu {
            Button("在内置编辑器打开") {
                appState.openProjectFile(relativePath: entry.relativePath)
            }

            if !appState.installedEditors.isEmpty {
                Menu("在外部编辑器打开") {
                    ForEach(appState.installedEditors) { editor in
                        Button(editor.name) {
                            appState.openInExternalEditor(relativePath: entry.relativePath, editor: editor)
                        }
                    }
                }
            }

            Button("在 Finder 中显示") {
                appState.revealInFinder(relativePath: entry.relativePath)
            }
        }
    }

    private func statusColor(_ status: FileChangeStatus) -> Color {
        switch status {
        case .modified: return .orange
        case .added, .untracked: return .green
        case .deleted: return .red
        case .renamed, .copied: return .blue
        case .unmerged: return .purple
        }
    }

    private func reloadRoot() {
        reloadToken += 1
    }

    private func toggleDir(_ relativePath: String) {
        if expandedDirs.contains(relativePath) {
            expandedDirs.remove(relativePath)
        } else {
            expandedDirs.insert(relativePath)
            if childrenByDir[relativePath] == nil {
                loadChildren(for: relativePath)
            }
        }
    }

    private func loadChildren(for relativeDir: String) {
        guard let repoPath = appState.activeRepo?.path else {
            childrenByDir[relativeDir] = []
            return
        }
        let targetURL = relativeDir.isEmpty
            ? URL(fileURLWithPath: repoPath)
            : URL(fileURLWithPath: repoPath).appendingPathComponent(relativeDir)

        guard let contents = try? FileManager.default.contentsOfDirectory(
            at: targetURL,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: []
        ) else {
            childrenByDir[relativeDir] = []
            return
        }

        let entries: [ExplorerEntry] = contents.compactMap { url in
            let name = url.lastPathComponent
            if Self.ignoredNames.contains(name) {
                return nil
            }
            let isDir = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            let relPath = relativeDir.isEmpty ? name : "\(relativeDir)/\(name)"
            return ExplorerEntry(name: name, relativePath: relPath, isDirectory: isDir)
        }.sorted { lhs, rhs in
            if lhs.isDirectory != rhs.isDirectory {
                return lhs.isDirectory && !rhs.isDirectory
            }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }

        childrenByDir[relativeDir] = entries
    }
}

private struct ExplorerEntry: Identifiable, Hashable {
    var id: String { relativePath }
    let name: String
    let relativePath: String
    let isDirectory: Bool
}
