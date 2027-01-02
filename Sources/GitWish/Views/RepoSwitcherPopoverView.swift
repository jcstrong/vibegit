import SwiftUI
import AppKit

struct RepoSwitcherPopoverView: View {
    @Environment(AppState.self) private var appState
    @Environment(AppCoordinator.self) private var coordinator: AppCoordinator?
    @Binding var isPresented: Bool

    @State private var searchText: String = ""
    @State private var highlightedIndex: Int = 0
    @State private var hoveredRowID: String?
    @State private var collapsedFolderIDs: Set<String> = []
    @State private var isDropTargeted: Bool = false
    @State private var isHoveringAddButton: Bool = false
    @FocusState private var isSearchFocused: Bool

    private var isSearching: Bool {
        !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var hierarchyRows: [RepoHierarchyRow] {
        let tree = RepoHierarchyBuilder.buildTree(from: appState.repos, searchQuery: searchText)
        return RepoHierarchyBuilder.flatten(
            nodes: tree,
            collapsedFolderIDs: collapsedFolderIDs,
            isSearching: isSearching
        )
    }

    private var visibleRepos: [IndexedRepo] {
        hierarchyRows.compactMap { row in
            if case .repo(let item, _, _) = row {
                return item
            }
            return nil
        }
    }

    var body: some View {
        let rows = hierarchyRows

        VStack(alignment: .leading, spacing: 0) {
            // Header
            HStack {
                Text("切换仓库 & Worktrees")
                    .font(XcodeTheme.panelHeader)
                Spacer()
                if appState.isRefreshingWorktrees {
                    ProgressView()
                        .controlSize(.small)
                }
                Text("\(appState.repos.count) 个仓库")
                    .font(XcodeTheme.monoBadge)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(XcodeTheme.controlFill)
                    .clipShape(Capsule())
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(XcodeTheme.islandHeaderSurface)

            IslandDivider()

            // Search Field
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(XcodeTheme.sidebarSecondary)
                    .foregroundStyle(.secondary)
                TextField("搜索仓库、文件夹、Worktree 或分支...", text: $searchText)
                    .textFieldStyle(.plain)
                    .font(XcodeTheme.toolbarControl)
                    .focused($isSearchFocused)
                    .onSubmit {
                        confirmHighlightedSelection()
                    }
                if !searchText.isEmpty {
                    Button {
                        searchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(XcodeTheme.sidebarSecondary)
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(XcodeTheme.controlFill)
            .clipShape(RoundedRectangle(cornerRadius: XcodeTheme.controlCornerRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: XcodeTheme.controlCornerRadius, style: .continuous)
                    .strokeBorder(
                        isSearchFocused ? XcodeTheme.brandAccent.opacity(0.55) : XcodeTheme.controlBorder,
                        lineWidth: 1
                    )
            )
            .padding(.horizontal, 10)
            .padding(.top, 8)
            .padding(.bottom, 6)

            // Repo & Folder List
            if rows.isEmpty {
                VStack(spacing: 6) {
                    Spacer()
                    Image(systemName: "folder.badge.questionmark")
                        .font(.title3)
                        .foregroundStyle(.tertiary)
                    Text(appState.repos.isEmpty ? "尚未添加仓库，点击下方添加或拖入文件夹" : "无匹配仓库")
                        .font(XcodeTheme.sidebarSecondary)
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .frame(maxWidth: .infinity)
                .frame(height: 120)
                .padding(.horizontal, 8)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 2) {
                            ForEach(rows) { row in
                                switch row {
                                case .folder(let node, let depth, let isExpanded):
                                    folderRow(node: node, depth: depth, isExpanded: isExpanded)
                                        .id(row.id)
                                case .repo(let item, let depth, let visibleIdx):
                                    repoRow(item: item, depth: depth, visibleIndex: visibleIdx)
                                        .id(row.id)
                                }
                            }
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                    }
                    .frame(height: listHeight(for: rows))
                    .onChange(of: highlightedIndex) { _, newIdx in
                        let list = visibleRepos
                        if newIdx >= 0 && newIdx < list.count {
                            withAnimation(.easeOut(duration: 0.12)) {
                                proxy.scrollTo(list[newIdx].id, anchor: .center)
                            }
                        }
                    }
                }
            }

            IslandDivider()

            // Footer
            HStack {
                Menu {
                    Button {
                        isPresented = false
                        DispatchQueue.main.async {
                            appState.openRepoPicker()
                        }
                    } label: {
                        Label("添加本地仓库...", systemImage: "folder.badge.plus")
                    }

                    Button {
                        isPresented = false
                        DispatchQueue.main.async {
                            appState.showSSHConnectSheet = true
                        }
                    } label: {
                        Label("SSH 通道...", systemImage: "network")
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "plus")
                            .font(.system(size: 11, weight: .semibold))
                        Text("添加仓库")
                            .font(XcodeTheme.toolbarControl)
                        Image(systemName: "chevron.down")
                            .font(.system(size: 8.5, weight: .semibold))
                            .foregroundStyle(.secondary)
                    }
                    .foregroundStyle(.primary)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4.5)
                    .background(
                        RoundedRectangle(cornerRadius: XcodeTheme.controlCornerRadius, style: .continuous)
                            .fill(isHoveringAddButton ? XcodeTheme.controlHoverFill : XcodeTheme.controlFill)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: XcodeTheme.controlCornerRadius, style: .continuous)
                            .strokeBorder(XcodeTheme.controlBorder, lineWidth: 1)
                    )
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .onHover { hovering in
                    isHoveringAddButton = hovering
                }

                Spacer()

                Text("支持拖入文件夹 · ⌘1-9 · ⌘N 新窗口")
                    .font(XcodeTheme.sidebarSecondary)
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(XcodeTheme.islandHeaderSurface)
        }
        .frame(width: 360)
        .overlay(
            RoundedRectangle(cornerRadius: XcodeTheme.islandCornerRadius, style: .continuous)
                .stroke(XcodeTheme.brandAccent, lineWidth: isDropTargeted ? 2 : 0)
                .padding(2)
        )
        .dropDestination(for: URL.self) { items, _ in
            let dirs = items.filter { url in
                var isDir: ObjCBool = false
                return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) && isDir.boolValue
            }
            guard !dirs.isEmpty else { return false }
            Task {
                await appState.addRepos(urls: dirs)
            }
            return true
        } isTargeted: { targeted in
            isDropTargeted = targeted
        }
        .onAppear {
            syncInitialHighlight()
            DispatchQueue.main.async {
                isSearchFocused = true
            }
        }
        .task {
            await appState.refreshWorktreesForAllRepos()
        }
        .onChange(of: appState.repos.count) { _, _ in
            clampHighlight()
        }
        .onChange(of: searchText) { _, _ in
            highlightedIndex = 0
        }
        .onChange(of: collapsedFolderIDs) { _, _ in
            clampHighlight()
        }
        .onKeyPress(.upArrow) {
            moveHighlight(by: -1)
            return .handled
        }
        .onKeyPress(.downArrow) {
            moveHighlight(by: 1)
            return .handled
        }
        .onKeyPress(.return) {
            confirmHighlightedSelection()
            return .handled
        }
        .onKeyPress(.escape) {
            isPresented = false
            return .handled
        }
    }

    @ViewBuilder
    private func folderRow(node: RepoFolderNode, depth: Int, isExpanded: Bool) -> some View {
        let isHovered = (hoveredRowID == node.id)
        let containsActive = appState.activeRepoID.map { node.containsRepo(id: $0) } ?? false

        HStack(spacing: 5) {
            Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 10)

            Image(systemName: isExpanded ? "folder.fill" : "folder")
                .font(.system(size: 12))
                .foregroundStyle((!isExpanded && containsActive) ? XcodeTheme.brandAccent : Color.secondary)
                .frame(width: 15)

            Text(node.name)
                .font(node.isWorkspaceRoot ? XcodeTheme.sidebarPrimary.weight(.semibold) : XcodeTheme.sidebarPrimary)
                .foregroundStyle(node.isWorkspaceRoot ? .primary : .secondary)
                .lineLimit(1)
                .truncationMode(.middle)

            if !isExpanded && containsActive {
                Circle()
                    .fill(XcodeTheme.brandAccent)
                    .frame(width: 5, height: 5)
            }

            Spacer(minLength: 4)

            if isHovered {
                Button {
                    NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: node.path)
                } label: {
                    Image(systemName: "folder")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
                .help("在 Finder 中显示")

                if node.isWorkspaceRoot {
                    Button {
                        Task { await appState.rescanWorkspaceGroup(rootPath: node.path) }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.borderless)
                    .help("重新扫描子仓库")

                    Button {
                        Task { await appState.removeWorkspaceGroup(rootPath: node.path) }
                    } label: {
                        Image(systemName: "trash")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.borderless)
                    .help("移除文件夹分组")
                }
            }

            if !isExpanded && node.totalDirtyCount > 0 {
                Text("\(node.totalDirtyCount)")
                    .font(XcodeTheme.monoBadgeBold)
                    .foregroundStyle(XcodeTheme.brandAccent)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(XcodeTheme.selectionFill)
                    .clipShape(Capsule())
            }

            Text("\(node.repoCount)")
                .font(XcodeTheme.monoBadge)
                .foregroundStyle(.tertiary)
                .padding(.horizontal, 5)
                .padding(.vertical, 1)
                .background(XcodeTheme.controlFill)
                .clipShape(Capsule())
        }
        .padding(.leading, 8 + CGFloat(depth) * 16)
        .padding(.trailing, 8)
        .padding(.vertical, 5)
        .background(
            RoundedRectangle(cornerRadius: XcodeTheme.rowCornerRadius, style: .continuous)
                .fill(isHovered ? XcodeTheme.rowHoverFill : (node.isWorkspaceRoot ? XcodeTheme.controlFill : Color.clear))
        )
        .contentShape(Rectangle())
        .onHover { hovering in
            if hovering {
                hoveredRowID = node.id
            } else if hoveredRowID == node.id {
                hoveredRowID = nil
            }
        }
        .onTapGesture {
            guard !isSearching else { return }
            withAnimation(.easeOut(duration: 0.12)) {
                if collapsedFolderIDs.contains(node.id) {
                    collapsedFolderIDs.remove(node.id)
                } else {
                    collapsedFolderIDs.insert(node.id)
                }
            }
        }
        .contextMenu {
            Button("在 Finder 中显示") {
                NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: node.path)
            }
            if node.isWorkspaceRoot {
                Button("重新扫描子仓库") {
                    Task { await appState.rescanWorkspaceGroup(rootPath: node.path) }
                }
                Divider()
                Button("移除文件夹分组", role: .destructive) {
                    Task { await appState.removeWorkspaceGroup(rootPath: node.path) }
                }
            }
        }
        .help(node.path)
    }

    @ViewBuilder
    private func repoRow(item: IndexedRepo, depth: Int, visibleIndex: Int) -> some View {
        let repo = item.repo
        let isActive = (repo.id == appState.activeRepoID)
        let isOpenInOtherWindow = coordinator?.otherWindowActiveRepoIDs(excluding: appState.windowID).contains(repo.id) ?? false
        let isHighlighted = (visibleIndex == highlightedIndex)
        let isHovered = (hoveredRowID == repo.id)

        HStack(spacing: 7) {
            Image(systemName: repo.isRemote ? "network" : (!repo.isGitRepo ? "folder.badge.questionmark" : (repo.isWorktree ? "arrow.branch" : "folder.fill")))
                .font(.system(size: 12))
                .foregroundStyle(repo.isRemote ? Color.teal : (!repo.isGitRepo ? Color.orange : (repo.isWorktree ? Color.orange : XcodeTheme.brandAccent)))
                .frame(width: 16)

            VStack(alignment: .leading, spacing: 1.5) {
                HStack(spacing: 4) {
                    Text(repo.name)
                        .font(XcodeTheme.sidebarPrimary)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .truncationMode(.middle)

                    if let sshHost = repo.sshHost {
                        Text("SSH · \(sshHost.host)")
                            .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                            .foregroundStyle(Color.teal)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Color.teal.opacity(0.14))
                            .clipShape(Capsule())
                            .lineLimit(1)
                    }

                    if isActive {
                        Image(systemName: "checkmark")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(XcodeTheme.brandAccent)
                    }

                    if isOpenInOtherWindow {
                        Image(systemName: "macwindow")
                            .font(.system(size: 9.5, weight: .medium))
                            .foregroundStyle(.secondary)
                            .help("已在其他窗口打开")
                    }

                    if appState.hasRunningRunConfiguration(for: repo.id) {
                        Circle()
                            .fill(Color.green)
                            .frame(width: 7, height: 7)
                            .help("正在运行项目")
                    }
                }

                Text(repo.branch)
                    .font(XcodeTheme.sidebarBranchMono)
                    .foregroundStyle(repo.isGitRepo ? Color.secondary : Color.orange)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }

            Spacer(minLength: 4)

            if isHovered {
                Button {
                    openRepoInNewWindow(repo)
                } label: {
                    Image(systemName: "macwindow.badge.plus")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
                .help("在新窗口中打开")

                if !repo.isRemote {
                    Button {
                        NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: repo.path)
                    } label: {
                        Image(systemName: "folder")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.borderless)
                    .help("在 Finder 中显示")
                }

                if !repo.isWorktree {
                    Button {
                        Task { await appState.removeRepo(id: repo.id) }
                    } label: {
                        Image(systemName: "trash")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.borderless)
                    .help("移除仓库")
                }
            }

            if repo.dirtyCount > 0 {
                Text("\(repo.dirtyCount)")
                    .font(XcodeTheme.monoBadgeBold)
                    .foregroundStyle(XcodeTheme.brandAccent)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1)
                    .background(XcodeTheme.selectionFill)
                    .clipShape(Capsule())
            }

            if item.globalIndex < 9 {
                Text("⌘\(item.globalIndex + 1)")
                    .font(XcodeTheme.monoBadge)
                    .foregroundStyle(.tertiary)
                    .frame(minWidth: 22, alignment: .trailing)
            }
        }
        .padding(.leading, 8 + CGFloat(depth) * 16)
        .padding(.trailing, 8)
        .padding(.vertical, 5)
        .background(
            RoundedRectangle(cornerRadius: XcodeTheme.rowCornerRadius, style: .continuous)
                .fill(
                    isHighlighted
                        ? XcodeTheme.selectionFill
                        : (isHovered ? XcodeTheme.rowHoverFill : Color.clear)
                )
        )
        .overlay(
            RoundedRectangle(cornerRadius: XcodeTheme.rowCornerRadius, style: .continuous)
                .strokeBorder(isHighlighted ? XcodeTheme.selectionBorder : Color.clear, lineWidth: 1)
        )
        .contentShape(Rectangle())
        .onHover { hovering in
            if hovering {
                hoveredRowID = repo.id
                highlightedIndex = visibleIndex
            } else if hoveredRowID == repo.id {
                hoveredRowID = nil
            }
        }
        .onTapGesture {
            selectRepo(repo)
        }
        .contextMenu {
            Button("在新窗口中打开") {
                openRepoInNewWindow(repo)
            }
            if isOpenInOtherWindow {
                Button("切换到已打开窗口") {
                    isPresented = false
                    DispatchQueue.main.async {
                        _ = coordinator?.focusWindow(showingRepoID: repo.id, excluding: appState.windowID)
                    }
                }
            }
            if !repo.isRemote {
                Divider()
                Button("在 Finder 中显示") {
                    NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: repo.path)
                }
            }
            if !repo.isWorktree {
                Divider()
                Button("移除仓库", role: .destructive) {
                    Task { await appState.removeRepo(id: repo.id) }
                }
            }
        }
        .help(repo.displayPath)
    }

    private func listHeight(for rows: [RepoHierarchyRow]) -> CGFloat {
        let contentHeight = rows.reduce(CGFloat(0)) { partial, row in
            switch row {
            case .folder:
                return partial + 30
            case .repo:
                return partial + 42
            }
        }
        let spacing = CGFloat(max(0, rows.count - 1)) * 2
        let verticalPadding: CGFloat = 8
        return min(380, max(52, contentHeight + spacing + verticalPadding))
    }

    private func syncInitialHighlight() {
        let list = visibleRepos
        if let activeID = appState.activeRepoID,
           let idx = list.firstIndex(where: { $0.id == activeID }) {
            highlightedIndex = idx
        } else {
            highlightedIndex = 0
        }
    }

    private func clampHighlight() {
        let count = visibleRepos.count
        if count == 0 {
            highlightedIndex = 0
        } else if highlightedIndex >= count {
            highlightedIndex = count - 1
        }
    }

    private func moveHighlight(by delta: Int) {
        let count = visibleRepos.count
        guard count > 0 else { return }
        highlightedIndex = (highlightedIndex + delta + count) % count
    }

    private func confirmHighlightedSelection() {
        let list = visibleRepos
        guard highlightedIndex >= 0 && highlightedIndex < list.count else { return }
        selectRepo(list[highlightedIndex].repo)
    }

    private func selectRepo(_ repo: RepoItem) {
        isPresented = false
        guard repo.id != appState.activeRepoID else { return }
        appState.requestNavigationWithUnsavedGuard {
            await appState.selectRepo(id: repo.id)
        }
    }

    private func openRepoInNewWindow(_ repo: RepoItem) {
        isPresented = false
        let repoID = repo.id
        DispatchQueue.main.async {
            if let coordinator {
                coordinator.requestNewWindow(initialRepoID: repoID)
            } else {
                appState.onOpenRepoInNewWindowRequested?(repoID)
            }
        }
    }
}
