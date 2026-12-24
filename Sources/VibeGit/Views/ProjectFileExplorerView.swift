import SwiftUI

struct ProjectFileExplorerView: View {
    @Environment(AppState.self) private var appState
    @State private var searchText: String = ""
    @State private var expandedDirs: Set<String> = []
    @State private var childrenByDir: [String: [ExplorerEntry]] = [:]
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

                Button {
                    reloadRoot()
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 11))
                }
                .buttonStyle(.borderless)
                .help("刷新文件目录")
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Color(nsColor: .controlBackgroundColor))

            Divider()

            // Search filter
            HStack(spacing: 5) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                TextField("搜索文件...", text: $searchText)
                    .textFieldStyle(.plain)
                    .font(XcodeTheme.toolbarControl)
                if !searchText.isEmpty {
                    Button {
                        searchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(Color(nsColor: .textBackgroundColor))

            Divider()

            if appState.activeRepo == nil {
                VStack(spacing: 6) {
                    Spacer()
                    Text("请先选择或添加仓库")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(nsColor: .textBackgroundColor))
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 1) {
                        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                        if q.isEmpty {
                            ForEach(rootEntries) { entry in
                                explorerNodeView(entry: entry, depth: 0)
                            }
                        } else {
                            let matches = filteredEntries(query: q)
                            if matches.isEmpty {
                                Text("无匹配文件")
                                    .font(XcodeTheme.sidebarSecondary)
                                    .foregroundStyle(.tertiary)
                                    .padding(.vertical, 16)
                                    .frame(maxWidth: .infinity)
                            } else {
                                ForEach(matches) { entry in
                                    fileRow(entry: entry, depth: 0, showRelativePath: true)
                                }
                            }
                        }
                    }
                    .padding(.vertical, 4)
                }
                .background(Color(nsColor: .textBackgroundColor))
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
                                .foregroundStyle(Color.accentColor.opacity(0.85))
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
            return AnyView(fileRow(entry: entry, depth: depth, showRelativePath: false))
        }
    }

    @ViewBuilder
    private func fileRow(entry: ExplorerEntry, depth: Int, showRelativePath: Bool) -> some View {
        let isSelected = selectedFilePath == entry.relativePath
        let gitStatus = statusByPath[entry.relativePath]

        Button {
            appState.openProjectFile(relativePath: entry.relativePath)
        } label: {
            HStack(spacing: 6) {
                FileIconView(path: entry.relativePath)

                VStack(alignment: .leading, spacing: 0) {
                    Text(entry.name)
                        .font(XcodeTheme.sidebarPrimary)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .truncationMode(.middle)

                    if showRelativePath {
                        Text(entry.relativePath)
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                            .truncationMode(.head)
                    }
                }

                Spacer(minLength: 4)

                if let gitStatus {
                    Text(gitStatus.label)
                        .font(XcodeTheme.monoBadgeBold)
                        .foregroundStyle(statusColor(gitStatus))
                }
            }
            .padding(.leading, CGFloat(showRelativePath ? 10 : (18 + depth * 12)))
            .padding(.trailing, 8)
            .padding(.vertical, 3.5)
            .background(isSelected ? Color.accentColor.opacity(0.18) : Color.clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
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

    private func filteredEntries(query: String) -> [ExplorerEntry] {
        guard let repoPath = appState.activeRepo?.path else { return [] }
        let rootURL = URL(fileURLWithPath: repoPath)
        var results: [ExplorerEntry] = []
        guard let enumerator = FileManager.default.enumerator(
            at: rootURL,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: []
        ) else { return [] }

        for case let fileURL as URL in enumerator {
            let name = fileURL.lastPathComponent
            if Self.ignoredNames.contains(name) {
                enumerator.skipDescendants()
                continue
            }
            let isDir = (try? fileURL.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            if isDir { continue }

            let relPath = fileURL.path.replacingOccurrences(of: repoPath + "/", with: "")
            if relPath.lowercased().contains(query) {
                results.append(ExplorerEntry(name: name, relativePath: relPath, isDirectory: false))
                if results.count >= 120 { break }
            }
        }
        return results.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}

private struct ExplorerEntry: Identifiable, Hashable {
    var id: String { relativePath }
    let name: String
    let relativePath: String
    let isDirectory: Bool
}
