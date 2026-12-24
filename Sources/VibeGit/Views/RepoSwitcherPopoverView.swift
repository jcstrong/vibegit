import SwiftUI
import AppKit

struct RepoSwitcherPopoverView: View {
    @Environment(AppState.self) private var appState
    @Binding var isPresented: Bool

    @State private var searchText: String = ""
    @State private var highlightedIndex: Int = 0
    @State private var hoveredRepoID: String?
    @State private var isDropTargeted: Bool = false
    @FocusState private var isSearchFocused: Bool

    private struct IndexedRepo: Identifiable {
        let globalIndex: Int
        let repo: RepoItem
        var id: String { repo.id }
    }

    private var filteredRepos: [IndexedRepo] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let indexed = appState.repos.enumerated().map { IndexedRepo(globalIndex: $0.offset, repo: $0.element) }
        guard !q.isEmpty else { return indexed }
        return indexed.filter {
            $0.repo.name.lowercased().contains(q) ||
            $0.repo.branch.lowercased().contains(q) ||
            $0.repo.path.lowercased().contains(q)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("切换仓库 & Worktrees")
                    .font(XcodeTheme.panelHeader)
                Spacer()
                Text("\(appState.repos.count) 个仓库")
                    .font(XcodeTheme.sidebarSecondary)
                    .foregroundStyle(.secondary)
            }

            // Auto-focused search field
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(XcodeTheme.sidebarSecondary)
                    .foregroundStyle(.secondary)
                TextField("搜索仓库、Worktree 或分支...", text: $searchText)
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
            .background(Color(nsColor: .textBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay(
                RoundedRectangle(cornerRadius: 6)
                    .stroke(Color.secondary.opacity(0.28), lineWidth: 1)
            )

            Divider()

            if filteredRepos.isEmpty {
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
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 2) {
                            ForEach(Array(filteredRepos.enumerated()), id: \.element.id) { visibleIdx, item in
                                repoRow(item: item, visibleIndex: visibleIdx)
                                    .id(item.id)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                    .frame(maxHeight: 360)
                    .onChange(of: highlightedIndex) { _, newIdx in
                        let list = filteredRepos
                        if newIdx >= 0 && newIdx < list.count {
                            withAnimation(.easeOut(duration: 0.12)) {
                                proxy.scrollTo(list[newIdx].id, anchor: .center)
                            }
                        }
                    }
                }
            }

            Divider()

            HStack {
                Button {
                    isPresented = false
                    DispatchQueue.main.async {
                        appState.openRepoPicker()
                    }
                } label: {
                    Label("添加仓库...", systemImage: "plus")
                        .font(XcodeTheme.toolbarControl)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Spacer()

                Text("支持拖入文件夹 · ⌘1-9")
                    .font(XcodeTheme.sidebarSecondary)
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(12)
        .frame(width: 340)
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(Color.accentColor, lineWidth: isDropTargeted ? 2 : 0)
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
        .onChange(of: searchText) { _, _ in
            highlightedIndex = 0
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
    private func repoRow(item: IndexedRepo, visibleIndex: Int) -> some View {
        let repo = item.repo
        let isActive = (repo.id == appState.activeRepoID)
        let isHighlighted = (visibleIndex == highlightedIndex)
        let isHovered = (hoveredRepoID == repo.id)

        HStack(spacing: 7) {
            Image(systemName: !repo.isGitRepo ? "folder.badge.questionmark" : (repo.isWorktree ? "arrow.branch" : "folder.fill"))
                .font(.system(size: 12))
                .foregroundStyle(!repo.isGitRepo ? Color.orange : (repo.isWorktree ? Color.orange : Color.accentColor))
                .frame(width: 16)
                .padding(.leading, repo.isWorktree ? 14 : 0)

            VStack(alignment: .leading, spacing: 1.5) {
                HStack(spacing: 4) {
                    Text(repo.name)
                        .font(XcodeTheme.sidebarPrimary)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .truncationMode(.middle)

                    if isActive {
                        Image(systemName: "checkmark")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(Color.accentColor)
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
                    NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: repo.path)
                } label: {
                    Image(systemName: "folder")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
                .help("在 Finder 中显示")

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
                    .foregroundStyle(Color.accentColor)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1)
                    .background(Color.accentColor.opacity(0.16))
                    .clipShape(Capsule())
            }

            if item.globalIndex < 9 {
                Text("⌘\(item.globalIndex + 1)")
                    .font(XcodeTheme.monoBadge)
                    .foregroundStyle(.tertiary)
                    .frame(minWidth: 22, alignment: .trailing)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(
            RoundedRectangle(cornerRadius: 5)
                .fill(
                    isHighlighted
                        ? Color.accentColor.opacity(0.18)
                        : (isHovered ? Color.secondary.opacity(0.12) : Color.clear)
                )
        )
        .contentShape(Rectangle())
        .onHover { hovering in
            if hovering {
                hoveredRepoID = repo.id
                highlightedIndex = visibleIndex
            } else if hoveredRepoID == repo.id {
                hoveredRepoID = nil
            }
        }
        .onTapGesture {
            selectRepo(repo)
        }
        .contextMenu {
            Button("在 Finder 中显示") {
                NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: repo.path)
            }
            if !repo.isWorktree {
                Divider()
                Button("移除仓库", role: .destructive) {
                    Task { await appState.removeRepo(id: repo.id) }
                }
            }
        }
        .help(repo.path)
    }

    private func syncInitialHighlight() {
        if let activeID = appState.activeRepoID,
           let idx = filteredRepos.firstIndex(where: { $0.id == activeID }) {
            highlightedIndex = idx
        } else {
            highlightedIndex = 0
        }
    }

    private func moveHighlight(by delta: Int) {
        let count = filteredRepos.count
        guard count > 0 else { return }
        highlightedIndex = (highlightedIndex + delta + count) % count
    }

    private func confirmHighlightedSelection() {
        let list = filteredRepos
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
}
