import SwiftUI
import AppKit

struct BranchPopoverView: View {
    enum Tab: String, CaseIterable, Identifiable {
        case branches
        case worktrees

        var id: String { rawValue }
    }

    @Environment(AppState.self) private var appState
    @Environment(AppCoordinator.self) private var coordinator: AppCoordinator?
    @Binding var isPresented: Bool

    @State private var activeTab: Tab = .branches
    @State private var searchText: String = ""
    @State private var showCreateBranchDrawer: Bool = false
    @State private var newBranchName: String = ""
    @State private var isCreatingBranch: Bool = false
    @State private var hoveredRowID: String?
    @State private var highlightedIndex: Int = 0
    @FocusState private var isSearchFocused: Bool
    @FocusState private var isNewBranchFocused: Bool

    private var trimmedSearch: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var localBranches: [BranchInfo] {
        filterBranches(appState.branches.filter { !$0.isRemote })
    }

    private var remoteBranches: [BranchInfo] {
        filterBranches(appState.branches.filter(\.isRemote))
    }

    private var worktreeByBranchName: [String: WorktreeDetailedStatus] {
        var map: [String: WorktreeDetailedStatus] = [:]
        for status in appState.worktreeStatuses where !status.info.isDetached && !status.info.branch.isEmpty {
            map[status.info.branch] = status
        }
        return map
    }

    private var filteredWorktrees: [WorktreeDetailedStatus] {
        let q = trimmedSearch.lowercased()
        guard !q.isEmpty else { return appState.worktreeStatuses }
        return appState.worktreeStatuses.filter { status in
            status.branchDisplayTitle.lowercased().contains(q) ||
            status.displayName.lowercased().contains(q) ||
            status.info.path.lowercased().contains(q) ||
            (status.ownerKind.badgeTitle?.lowercased().contains(q) ?? false)
        }
    }

    private var secondaryWorktreeCount: Int {
        appState.worktreeStatuses.filter { !$0.info.isMain }.count
    }

    private var missingWorktreeCount: Int {
        appState.worktreeStatuses.filter { $0.healthStatus == .missing }.count
    }

    private var shouldShowQuickCreateBranchRow: Bool {
        guard activeTab == .branches, !trimmedSearch.isEmpty else { return false }
        let existsExact = appState.branches.contains { !$0.isRemote && $0.name == trimmedSearch }
        return !existsExact && !trimmedSearch.contains(where: { $0.isWhitespace }) && !trimmedSearch.hasPrefix("-")
    }

    private var canCreateBranch: Bool {
        let name = newBranchName.trimmingCharacters(in: .whitespacesAndNewlines)
        return !name.isEmpty && !name.hasPrefix("-") && !isCreatingBranch
    }

    private var isLoadingAny: Bool {
        appState.isBranchLoading || appState.isWorktreeStatusLoading || appState.isWorktreeOperating
    }

    private func filterBranches(_ list: [BranchInfo]) -> [BranchInfo] {
        let q = trimmedSearch.lowercased()
        guard !q.isEmpty else { return list }
        return list.filter { $0.name.lowercased().contains(q) }
    }

    private var branchSelectableItems: [BranchInfo] {
        localBranches + remoteBranches
    }

    private var totalSelectableCount: Int {
        switch activeTab {
        case .branches: return branchSelectableItems.count
        case .worktrees: return filteredWorktrees.count
        }
    }

    private func branchListHeight(localCount: Int, remoteCount: Int, hasQuickCreate: Bool) -> CGFloat {
        if localCount == 0 && remoteCount == 0 {
            return hasQuickCreate ? 88 : 96
        }
        var total: CGFloat = 10
        if hasQuickCreate { total += 34 }
        if localCount > 0 {
            total += 24 + CGFloat(localCount) * 32 + CGFloat(max(0, localCount - 1)) * 2
        }
        if remoteCount > 0 {
            total += 28 + CGFloat(remoteCount) * 30 + CGFloat(max(0, remoteCount - 1)) * 2
        }
        return min(310, max(84, total))
    }

    private func worktreeListHeight(count: Int) -> CGFloat {
        if count == 0 { return 110 }
        let content = CGFloat(count) * 48 + CGFloat(max(0, count - 1)) * 3 + 12
        return min(310, max(84, content))
    }

    var body: some View {
        let local = localBranches
        let remote = remoteBranches
        let worktrees = filteredWorktrees
        let occupiedMap = worktreeByBranchName

        VStack(alignment: .leading, spacing: 0) {
            headerBar

            IslandDivider()

            searchAndCreateSection

            IslandDivider()

            Group {
                switch activeTab {
                case .branches:
                    branchesContent(local: local, remote: remote, occupiedMap: occupiedMap)
                case .worktrees:
                    worktreesContent(worktrees: worktrees)
                }
            }

            IslandDivider()

            footerBar
        }
        .frame(width: 400)
        .onAppear {
            syncInitialHighlight()
            DispatchQueue.main.async {
                isSearchFocused = true
            }
        }
        .onChange(of: activeTab) { _, _ in
            hoveredRowID = nil
            syncInitialHighlight()
            DispatchQueue.main.async {
                isSearchFocused = true
            }
        }
        .onChange(of: searchText) { _, _ in
            highlightedIndex = 0
        }
        .onKeyPress(.upArrow) {
            guard !isNewBranchFocused else { return .ignored }
            moveHighlight(by: -1)
            return .handled
        }
        .onKeyPress(.downArrow) {
            guard !isNewBranchFocused else { return .ignored }
            moveHighlight(by: 1)
            return .handled
        }
        .onKeyPress(.return) {
            guard !isNewBranchFocused else { return .ignored }
            confirmHighlightedSelection(occupiedMap: occupiedMap)
            return .handled
        }
        .onKeyPress(.escape) {
            if showCreateBranchDrawer && isNewBranchFocused {
                showCreateBranchDrawer = false
                isSearchFocused = true
                return .handled
            }
            isPresented = false
            return .handled
        }
    }

    // MARK: - Header

    private var headerBar: some View {
        HStack(spacing: 8) {
            Text("分支 & Worktrees")
                .font(XcodeTheme.panelHeader)
                .lineLimit(1)

            Spacer(minLength: 4)

            // Compact segmented tab pill
            HStack(spacing: 2) {
                tabPill(
                    title: "分支",
                    count: appState.branches.count,
                    tab: .branches,
                    accentCount: false
                )
                tabPill(
                    title: "Worktrees",
                    count: appState.worktreeStatuses.count,
                    tab: .worktrees,
                    accentCount: secondaryWorktreeCount > 0
                )
            }
            .padding(2)
            .background(XcodeTheme.controlFill)
            .clipShape(RoundedRectangle(cornerRadius: XcodeTheme.controlCornerRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: XcodeTheme.controlCornerRadius, style: .continuous)
                    .strokeBorder(XcodeTheme.controlBorder, lineWidth: 1)
            )

            Button {
                refreshAll()
            } label: {
                Group {
                    if isLoadingAny {
                        ProgressView()
                            .controlSize(.small)
                            .scaleEffect(0.72)
                    } else {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(width: 22, height: 22)
                .background(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(XcodeTheme.controlFill)
                )
            }
            .buttonStyle(.plain)
            .disabled(isLoadingAny)
            .help("刷新分支与 Worktree 状态")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(XcodeTheme.islandHeaderSurface)
    }

    @ViewBuilder
    private func tabPill(title: String, count: Int, tab: Tab, accentCount: Bool) -> some View {
        let isSelected = (activeTab == tab)
        Button {
            withAnimation(.easeOut(duration: 0.14)) {
                activeTab = tab
            }
        } label: {
            HStack(spacing: 4) {
                Text(title)
                    .font(.system(size: 11, weight: isSelected ? .semibold : .medium))
                    .foregroundStyle(isSelected ? Color.primary : .secondary)

                Text("\(count)")
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .foregroundStyle(
                        isSelected
                            ? XcodeTheme.brandAccent
                            : (accentCount ? Color.orange : .secondary)
                    )
                    .padding(.horizontal, 4)
                    .padding(.vertical, 0.5)
                    .background(
                        Capsule()
                            .fill(
                                isSelected
                                    ? XcodeTheme.brandAccent.opacity(0.14)
                                    : (accentCount ? Color.orange.opacity(0.12) : Color.secondary.opacity(0.10))
                            )
                    )
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 3.5)
            .background(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(isSelected ? XcodeTheme.islandSurface : Color.clear)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .strokeBorder(isSelected ? XcodeTheme.controlBorder : Color.clear, lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
    }

    // MARK: - Search & Collapsible Create Branch Drawer

    private var searchAndCreateSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(XcodeTheme.sidebarSecondary)
                    .foregroundStyle(.secondary)
                TextField(
                    activeTab == .branches ? "搜索本地 / 远程分支..." : "搜索 Worktree、分支或路径...",
                    text: $searchText
                )
                .textFieldStyle(.plain)
                .font(XcodeTheme.toolbarControl)
                .focused($isSearchFocused)
                .onSubmit {
                    confirmHighlightedSelection(occupiedMap: worktreeByBranchName)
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

            if activeTab == .branches && showCreateBranchDrawer {
                HStack(spacing: 6) {
                    HStack(spacing: 6) {
                        Image(systemName: "arrow.triangle.branch")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(XcodeTheme.brandAccent)
                        TextField("输入新分支名（基于当前分支）...", text: $newBranchName)
                            .textFieldStyle(.plain)
                            .font(.system(size: 12, design: .monospaced))
                            .focused($isNewBranchFocused)
                            .onSubmit {
                                submitNewBranch()
                            }
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5.5)
                    .background(XcodeTheme.controlFill)
                    .clipShape(RoundedRectangle(cornerRadius: XcodeTheme.controlCornerRadius, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: XcodeTheme.controlCornerRadius, style: .continuous)
                            .strokeBorder(
                                isNewBranchFocused ? XcodeTheme.brandAccent.opacity(0.55) : XcodeTheme.controlBorder,
                                lineWidth: 1
                            )
                    )

                    Button {
                        submitNewBranch()
                    } label: {
                        Text("创建")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(canCreateBranch ? Color.white : Color.secondary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5.5)
                            .background(
                                RoundedRectangle(cornerRadius: XcodeTheme.controlCornerRadius, style: .continuous)
                                    .fill(canCreateBranch ? XcodeTheme.brandAccent : XcodeTheme.controlFill)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: XcodeTheme.controlCornerRadius, style: .continuous)
                                    .strokeBorder(canCreateBranch ? Color.clear : XcodeTheme.controlBorder, lineWidth: 1)
                            )
                    }
                    .buttonStyle(.plain)
                    .disabled(!canCreateBranch)
                }
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
    }

    // MARK: - Branches Tab

    private func branchesContent(
        local: [BranchInfo],
        remote: [BranchInfo],
        occupiedMap: [String: WorktreeDetailedStatus]
    ) -> some View {
        let showQuickCreate = shouldShowQuickCreateBranchRow

        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    if showQuickCreate {
                        quickCreateBranchRow(name: trimmedSearch)
                    }

                    if !local.isEmpty {
                        sectionHeader("本地分支 (\(local.count))", topPadding: showQuickCreate ? 6 : 2)
                        ForEach(Array(local.enumerated()), id: \.element.id) { idx, branch in
                            let occupiedWT = branch.isCurrent ? nil : occupiedMap[branch.name]
                            branchRow(
                                branch,
                                visibleIndex: idx,
                                occupiedWorktree: occupiedWT
                            )
                            .id(branch.id)
                        }
                    }

                    if !remote.isEmpty {
                        sectionHeader("远程分支 (\(remote.count))", topPadding: local.isEmpty ? (showQuickCreate ? 6 : 2) : 8)
                        ForEach(Array(remote.enumerated()), id: \.element.id) { offset, branch in
                            branchRow(
                                branch,
                                visibleIndex: local.count + offset,
                                occupiedWorktree: nil
                            )
                            .id(branch.id)
                        }
                    }

                    if local.isEmpty && remote.isEmpty && !showQuickCreate {
                        emptyState(
                            icon: "arrow.triangle.branch",
                            title: appState.branches.isEmpty ? "暂无分支" : "无匹配分支"
                        )
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
            }
            .frame(height: branchListHeight(localCount: local.count, remoteCount: remote.count, hasQuickCreate: showQuickCreate))
            .onChange(of: highlightedIndex) { _, newIdx in
                let list = branchSelectableItems
                if newIdx >= 0 && newIdx < list.count {
                    withAnimation(.easeOut(duration: 0.12)) {
                        proxy.scrollTo(list[newIdx].id, anchor: .center)
                    }
                }
            }
        }
    }

    private func quickCreateBranchRow(name: String) -> some View {
        Button {
            createBranchAndDismiss(name: name)
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "plus.circle.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(XcodeTheme.brandAccent)
                Text("基于当前分支新建分支")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                Text("「\(name)」")
                    .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: XcodeTheme.rowCornerRadius, style: .continuous)
                    .fill(XcodeTheme.brandAccent.opacity(0.08))
            )
            .overlay(
                RoundedRectangle(cornerRadius: XcodeTheme.rowCornerRadius, style: .continuous)
                    .strokeBorder(XcodeTheme.brandAccent.opacity(0.22), lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func branchRow(
        _ branch: BranchInfo,
        visibleIndex: Int,
        occupiedWorktree: WorktreeDetailedStatus?
    ) -> some View {
        let isHovered = (hoveredRowID == branch.id)
        let isHighlighted = (visibleIndex == highlightedIndex)
        let isOccupied = (occupiedWorktree != nil) || (branch.worktreePath != nil)

        HStack(spacing: 6) {
            Image(
                systemName: branch.isCurrent
                    ? "checkmark.circle.fill"
                    : (isOccupied ? "arrow.branch" : (branch.isRemote ? "cloud" : "arrow.triangle.branch"))
            )
            .font(.system(size: 11.5))
            .foregroundStyle(
                branch.isCurrent
                    ? XcodeTheme.brandAccent
                    : (isOccupied ? Color.orange : Color.secondary)
            )
            .frame(width: 14)

            VStack(alignment: .leading, spacing: 1) {
                Text(branch.name)
                    .font(.system(size: 12, weight: branch.isCurrent ? .semibold : .regular, design: .monospaced))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.middle)

                if let upstream = branch.upstream {
                    Text(upstream)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }

            Spacer(minLength: 4)

            if isHovered {
                if let occupiedWorktree {
                    Button {
                        switchToWorktree(occupiedWorktree, inNewWindow: false)
                    } label: {
                        Image(systemName: "arrow.up.right.square")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.orange)
                    }
                    .buttonStyle(.borderless)
                    .help("切换到检出此分支的 Worktree")
                } else {
                    Button {
                        openCreateWorktreeSheet(existingBranch: branch)
                    } label: {
                        Image(systemName: "plus.square.on.square")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.borderless)
                    .help("基于此分支新建 Worktree...")
                }
            }

            if let occupiedWorktree {
                Text("Worktree")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(.orange)
                    .padding(.horizontal, 5.5)
                    .padding(.vertical, 1.5)
                    .background(Capsule().fill(Color.orange.opacity(0.13)))
                    .help("已检出于 \(occupiedWorktree.info.path)\n点击直接切换到该 Worktree")
            } else if let wtPath = branch.worktreePath {
                Text("Worktree")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(.orange)
                    .padding(.horizontal, 5.5)
                    .padding(.vertical, 1.5)
                    .background(Capsule().fill(Color.orange.opacity(0.13)))
                    .help("已检出于 \(wtPath)\n点击直接切换到该 Worktree")
            } else if branch.isCurrent {
                Text("当前")
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(XcodeTheme.brandAccent)
                    .padding(.horizontal, 5.5)
                    .padding(.vertical, 1.5)
                    .background(Capsule().fill(XcodeTheme.brandAccent.opacity(0.12)))
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, branch.upstream != nil ? 4.5 : 6)
        .background(
            RoundedRectangle(cornerRadius: XcodeTheme.rowCornerRadius, style: .continuous)
                .fill(
                    isHighlighted
                        ? XcodeTheme.selectionFill
                        : (branch.isCurrent
                            ? XcodeTheme.brandAccent.opacity(0.06)
                            : (isHovered ? XcodeTheme.rowHoverFill : Color.clear))
                )
        )
        .overlay(
            RoundedRectangle(cornerRadius: XcodeTheme.rowCornerRadius, style: .continuous)
                .strokeBorder(
                    isHighlighted
                        ? XcodeTheme.selectionBorder
                        : (branch.isCurrent ? XcodeTheme.brandAccent.opacity(0.25) : Color.clear),
                    lineWidth: 1
                )
        )
        .contentShape(Rectangle())
        .onHover { hovering in
            if hovering {
                hoveredRowID = branch.id
                highlightedIndex = visibleIndex
            } else if hoveredRowID == branch.id {
                hoveredRowID = nil
            }
        }
        .onTapGesture {
            activateBranch(branch, occupiedWorktree: occupiedWorktree)
        }
        .contextMenu {
            if let occupiedWorktree {
                Button("切换到对应 Worktree") {
                    switchToWorktree(occupiedWorktree, inNewWindow: false)
                }
                Button("在新窗口打开对应 Worktree") {
                    switchToWorktree(occupiedWorktree, inNewWindow: true)
                }
                Divider()
                Button("重命名分支...") {
                    openRenameWorktreeSheet(occupiedWorktree)
                }
            } else {
                if !branch.isCurrent {
                    Button("切换分支") {
                        activateBranch(branch, occupiedWorktree: nil)
                    }
                }
                Button("基于此分支新建 Worktree...") {
                    openCreateWorktreeSheet(existingBranch: branch)
                }
                if !branch.isRemote,
                   let currentWT = appState.worktreeStatuses.first(where: { $0.info.branch == branch.name && !$0.info.isDetached }) {
                    Button("重命名分支...") {
                        openRenameWorktreeSheet(currentWT)
                    }
                }
            }
            Divider()
            Button("复制分支名") {
                copyToPasteboard(branch.name)
            }
        }
    }

    // MARK: - Worktrees Tab

    private func worktreesContent(worktrees: [WorktreeDetailedStatus]) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 3) {
                    if worktrees.isEmpty {
                        emptyState(
                            icon: "arrow.branch",
                            title: appState.worktreeStatuses.isEmpty ? "暂无 Worktree 信息" : "无匹配 Worktree"
                        )
                    } else {
                        ForEach(Array(worktrees.enumerated()), id: \.element.id) { idx, status in
                            worktreeRow(status, visibleIndex: idx)
                                .id(status.id)
                        }
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
            }
            .frame(height: worktreeListHeight(count: worktrees.count))
            .onChange(of: highlightedIndex) { _, newIdx in
                if newIdx >= 0 && newIdx < worktrees.count {
                    withAnimation(.easeOut(duration: 0.12)) {
                        proxy.scrollTo(worktrees[newIdx].id, anchor: .center)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func worktreeRow(_ status: WorktreeDetailedStatus, visibleIndex: Int) -> some View {
        let isHovered = (hoveredRowID == status.id)
        let isHighlighted = (visibleIndex == highlightedIndex)
        let isMissing = (status.healthStatus == .missing)
        let isRemote = appState.activeRepo?.isRemote == true

        HStack(alignment: .center, spacing: 7) {
            Image(
                systemName: isMissing
                    ? "exclamationmark.triangle.fill"
                    : (status.info.isMain ? "folder.fill" : "arrow.branch")
            )
            .font(.system(size: 12.5))
            .foregroundStyle(
                isMissing
                    ? Color.red
                    : (status.info.isMain ? XcodeTheme.brandAccent : Color.orange)
            )
            .frame(width: 16)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Text(status.branchDisplayTitle)
                        .font(.system(size: 12, weight: status.isCurrentActive ? .semibold : .medium, design: .monospaced))
                        .foregroundStyle(isMissing ? Color.secondary : Color.primary)
                        .strikethrough(isMissing, color: .secondary.opacity(0.6))
                        .lineLimit(1)
                        .truncationMode(.middle)

                    if status.isCurrentActive {
                        Image(systemName: "checkmark")
                            .font(.system(size: 9.5, weight: .bold))
                            .foregroundStyle(XcodeTheme.brandAccent)
                    }

                    if status.info.isMain {
                        Text("主仓")
                            .font(.system(size: 9.5, weight: .medium))
                            .foregroundStyle(XcodeTheme.brandAccent)
                            .padding(.horizontal, 4.5)
                            .padding(.vertical, 1)
                            .background(Capsule().fill(XcodeTheme.brandAccent.opacity(0.12)))
                    }

                    if let ownerBadge = status.ownerKind.badgeTitle {
                        let ownerColor: Color = (status.ownerKind == .antigravity) ? .purple : (status.ownerKind == .orca ? .teal : .secondary)
                        Text(ownerBadge)
                            .font(.system(size: 9.5, weight: .medium))
                            .foregroundStyle(ownerColor)
                            .padding(.horizontal, 4.5)
                            .padding(.vertical, 1)
                            .background(Capsule().fill(ownerColor.opacity(0.12)))
                    }

                    if status.hasRunningTerminal || status.hasRunningRunConfig {
                        Circle()
                            .fill(Color.green)
                            .frame(width: 6, height: 6)
                            .help("存在运行中的终端或项目进程")
                    }

                    if status.info.isLocked {
                        Image(systemName: "lock.fill")
                            .font(.system(size: 9.5))
                            .foregroundStyle(.secondary)
                            .help(status.info.lockReason ?? "已锁定")
                    }
                }

                Text(status.shortDisplayPath)
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(isMissing ? AnyShapeStyle(Color.red.opacity(0.75)) : AnyShapeStyle(.tertiary))
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer(minLength: 4)

            if isHovered {
                HStack(spacing: 4) {
                    if !isMissing {
                        Button {
                            switchToWorktree(status, inNewWindow: true)
                        } label: {
                            Image(systemName: "macwindow.badge.plus")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                                .frame(width: 20, height: 20)
                        }
                        .buttonStyle(.borderless)
                        .help("在新窗口中打开")
                    }

                    if !isMissing {
                        Button {
                            openRenameWorktreeSheet(status)
                        } label: {
                            Image(systemName: "pencil")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                                .frame(width: 20, height: 20)
                        }
                        .buttonStyle(.borderless)
                        .help("重命名...")
                    }

                    if !status.info.isMain {
                        Button {
                            openDeleteWorktreeSheet(status)
                        } label: {
                            Image(systemName: "trash")
                                .font(.system(size: 11))
                                .foregroundStyle(.red.opacity(0.85))
                                .frame(width: 20, height: 20)
                        }
                        .buttonStyle(.borderless)
                        .help("删除 Worktree...")
                    }
                }
            } else {
                worktreeStatusBadges(status)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: XcodeTheme.rowCornerRadius, style: .continuous)
                .fill(
                    isHighlighted
                        ? XcodeTheme.selectionFill
                        : (status.isCurrentActive
                            ? XcodeTheme.brandAccent.opacity(0.06)
                            : (isHovered ? XcodeTheme.rowHoverFill : Color.clear))
                )
        )
        .overlay(
            RoundedRectangle(cornerRadius: XcodeTheme.rowCornerRadius, style: .continuous)
                .strokeBorder(
                    isHighlighted
                        ? XcodeTheme.selectionBorder
                        : (status.isCurrentActive ? XcodeTheme.brandAccent.opacity(0.25) : Color.clear),
                    lineWidth: 1
                )
        )
        .contentShape(Rectangle())
        .onHover { hovering in
            if hovering {
                hoveredRowID = status.id
                highlightedIndex = visibleIndex
            } else if hoveredRowID == status.id {
                hoveredRowID = nil
            }
        }
        .onTapGesture {
            guard !isMissing, !status.isCurrentActive else {
                if !isMissing { isPresented = false }
                return
            }
            switchToWorktree(status, inNewWindow: false)
        }
        .contextMenu {
            if !isMissing {
                if !status.isCurrentActive {
                    Button("切换到此 Worktree") {
                        switchToWorktree(status, inNewWindow: false)
                    }
                }
                Button("在新窗口中打开") {
                    switchToWorktree(status, inNewWindow: true)
                }
                if !isRemote {
                    Button("在 Finder 中显示") {
                        NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: status.info.path)
                    }
                }
            }
            Button("复制路径") {
                copyToPasteboard(status.info.path)
            }
            if !isMissing || !status.info.isMain {
                Divider()
            }
            if !isMissing {
                Button("重命名...") {
                    openRenameWorktreeSheet(status)
                }
            }
            if !status.info.isMain {
                Button("删除 Worktree...", role: .destructive) {
                    openDeleteWorktreeSheet(status)
                }
            }
        }
        .help(worktreeTooltip(status))
    }

    @ViewBuilder
    private func worktreeStatusBadges(_ status: WorktreeDetailedStatus) -> some View {
        HStack(spacing: 4) {
            if status.healthStatus == .missing {
                Text("已失效")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.red)
                    .padding(.horizontal, 5.5)
                    .padding(.vertical, 1.5)
                    .background(Capsule().fill(Color.red.opacity(0.12)))
            } else {
                if status.dirtyCount > 0 {
                    Text("\(status.dirtyCount) 改动")
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .foregroundStyle(XcodeTheme.brandAccent)
                        .padding(.horizontal, 5.5)
                        .padding(.vertical, 1.5)
                        .background(Capsule().fill(XcodeTheme.selectionFill))
                }

                if !status.info.isMain && (status.aheadBehindMain.ahead > 0 || status.aheadBehindMain.behind > 0) {
                    HStack(spacing: 2) {
                        if status.aheadBehindMain.ahead > 0 {
                            Text("↑\(status.aheadBehindMain.ahead)")
                                .foregroundStyle(.green)
                        }
                        if status.aheadBehindMain.behind > 0 {
                            Text("↓\(status.aheadBehindMain.behind)")
                                .foregroundStyle(.orange)
                        }
                    }
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                } else if status.isMergedIntoMain && status.dirtyCount == 0 {
                    Text("已合并")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.green)
                        .padding(.horizontal, 5.5)
                        .padding(.vertical, 1.5)
                        .background(Capsule().fill(Color.green.opacity(0.12)))
                }
            }
        }
    }

    // MARK: - Footer

    private var footerBar: some View {
        HStack(spacing: 8) {
            if activeTab == .branches {
                Button {
                    withAnimation(.easeOut(duration: 0.14)) {
                        showCreateBranchDrawer.toggle()
                        if showCreateBranchDrawer {
                            DispatchQueue.main.async {
                                isNewBranchFocused = true
                            }
                        } else {
                            DispatchQueue.main.async {
                                isSearchFocused = true
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: showCreateBranchDrawer ? "chevron.up" : "plus")
                            .font(.system(size: 10, weight: .semibold))
                        Text("新建分支")
                            .font(XcodeTheme.toolbarControl)
                    }
                    .foregroundStyle(.primary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(
                        RoundedRectangle(cornerRadius: XcodeTheme.controlCornerRadius, style: .continuous)
                            .fill(showCreateBranchDrawer ? XcodeTheme.selectionFill : XcodeTheme.controlFill)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: XcodeTheme.controlCornerRadius, style: .continuous)
                            .strokeBorder(showCreateBranchDrawer ? XcodeTheme.selectionBorder : XcodeTheme.controlBorder, lineWidth: 1)
                    )
                }
                .buttonStyle(.plain)

                Button {
                    openCreateWorktreeSheet(baseBranch: appState.activeRepo?.branch)
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "plus.square.on.square")
                            .font(.system(size: 10.5))
                        Text("新建 Worktree...")
                            .font(XcodeTheme.toolbarControl)
                    }
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 4)
                    .background(
                        RoundedRectangle(cornerRadius: XcodeTheme.controlCornerRadius, style: .continuous)
                            .fill(XcodeTheme.controlFill)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: XcodeTheme.controlCornerRadius, style: .continuous)
                            .strokeBorder(XcodeTheme.controlBorder, lineWidth: 1)
                    )
                }
                .buttonStyle(.plain)

                Spacer()

                Text("↑↓ ⏎")
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(.tertiary)
            } else {
                Button {
                    openCreateWorktreeSheet(baseBranch: appState.activeRepo?.branch)
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "plus")
                            .font(.system(size: 10, weight: .semibold))
                        Text("新建 Worktree...")
                            .font(.system(size: 11.5, weight: .medium))
                    }
                    .foregroundStyle(Color.white)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(
                        RoundedRectangle(cornerRadius: XcodeTheme.controlCornerRadius, style: .continuous)
                            .fill(XcodeTheme.brandAccent)
                    )
                }
                .buttonStyle(.plain)

                if missingWorktreeCount > 0 {
                    Button {
                        isPresented = false
                        Task { await appState.pruneWorktrees() }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "sparkles")
                                .font(.system(size: 10))
                            Text("清理失效引用 (\(missingWorktreeCount))")
                                .font(XcodeTheme.toolbarControl)
                        }
                        .foregroundStyle(.red)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 4)
                        .background(
                            RoundedRectangle(cornerRadius: XcodeTheme.controlCornerRadius, style: .continuous)
                                .fill(Color.red.opacity(0.09))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: XcodeTheme.controlCornerRadius, style: .continuous)
                                .strokeBorder(Color.red.opacity(0.24), lineWidth: 1)
                        )
                    }
                    .buttonStyle(.plain)
                    .help("执行 git worktree prune 移除已不存在目录的引用记录")
                }

                Spacer()

                Text("\(appState.worktreeStatuses.count) 个")
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(XcodeTheme.islandHeaderSurface)
    }

    // MARK: - Helpers

    private func sectionHeader(_ title: String, topPadding: CGFloat) -> some View {
        Text(title)
            .font(XcodeTheme.sidebarSecondary.weight(.semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 6)
            .padding(.top, topPadding)
            .padding(.bottom, 2)
    }

    private func emptyState(icon: String, title: String) -> some View {
        VStack(spacing: 6) {
            Spacer()
            Image(systemName: icon)
                .font(.system(size: 16))
                .foregroundStyle(.tertiary)
            Text(title)
                .font(XcodeTheme.sidebarSecondary)
                .foregroundStyle(.tertiary)
            Spacer()
        }
        .frame(maxWidth: .infinity)
        .frame(height: 82)
    }

    private func worktreeTooltip(_ status: WorktreeDetailedStatus) -> String {
        var lines: [String] = [status.info.path]
        if status.info.isMain {
            lines.append("主仓库 Worktree")
        }
        if let owner = status.ownerKind.badgeTitle {
            lines.append("来源：\(owner)")
        }
        if status.healthStatus == .missing {
            lines.append("目录已不存在，建议执行清理失效引用 (prune)")
        } else if !status.info.isMain, let mainBranch = status.mainBranchName {
            lines.append("相对 \(mainBranch)：↑\(status.aheadBehindMain.ahead) ↓\(status.aheadBehindMain.behind)")
        }
        if status.info.isLocked {
            lines.append("已锁定" + (status.info.lockReason.map { "：\($0)" } ?? ""))
        }
        return lines.joined(separator: "\n")
    }

    private func syncInitialHighlight() {
        switch activeTab {
        case .branches:
            if let idx = branchSelectableItems.firstIndex(where: \.isCurrent) {
                highlightedIndex = idx
            } else {
                highlightedIndex = 0
            }
        case .worktrees:
            if let idx = filteredWorktrees.firstIndex(where: \.isCurrentActive) {
                highlightedIndex = idx
            } else {
                highlightedIndex = 0
            }
        }
    }

    private func moveHighlight(by delta: Int) {
        let count = totalSelectableCount
        guard count > 0 else { return }
        highlightedIndex = (highlightedIndex + delta + count) % count
    }

    private func confirmHighlightedSelection(occupiedMap: [String: WorktreeDetailedStatus]) {
        switch activeTab {
        case .branches:
            let list = branchSelectableItems
            if list.indices.contains(highlightedIndex) {
                let branch = list[highlightedIndex]
                activateBranch(branch, occupiedWorktree: branch.isCurrent ? nil : occupiedMap[branch.name])
            } else if shouldShowQuickCreateBranchRow {
                createBranchAndDismiss(name: trimmedSearch)
            }
        case .worktrees:
            let list = filteredWorktrees
            guard list.indices.contains(highlightedIndex) else { return }
            let target = list[highlightedIndex]
            guard target.healthStatus != .missing else { return }
            if target.isCurrentActive {
                isPresented = false
            } else {
                switchToWorktree(target, inNewWindow: false)
            }
        }
    }

    private func activateBranch(_ branch: BranchInfo, occupiedWorktree: WorktreeDetailedStatus?) {
        if let occupiedWorktree {
            switchToWorktree(occupiedWorktree, inNewWindow: false)
            return
        }
        guard !branch.isCurrent else {
            isPresented = false
            return
        }
        isPresented = false
        appState.requestNavigationWithUnsavedGuard {
            await appState.switchBranch(branch)
        }
    }

    private func switchToWorktree(_ status: WorktreeDetailedStatus, inNewWindow: Bool) {
        isPresented = false
        let path = status.info.path
        let coord = coordinator
        if inNewWindow {
            DispatchQueue.main.async {
                Task {
                    await appState.switchToWorktree(path: path, inNewWindow: true, coordinator: coord)
                }
            }
        } else {
            appState.requestNavigationWithUnsavedGuard {
                await appState.switchToWorktree(path: path, inNewWindow: false, coordinator: coord)
            }
        }
    }

    private func submitNewBranch() {
        let name = newBranchName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !name.hasPrefix("-") else { return }
        createBranchAndDismiss(name: name)
    }

    private func createBranchAndDismiss(name: String) {
        isPresented = false
        appState.requestNavigationWithUnsavedGuard {
            isCreatingBranch = true
            let ok = await appState.createBranch(name: name)
            isCreatingBranch = false
            if ok {
                newBranchName = ""
            }
        }
    }

    private func openCreateWorktreeSheet(baseBranch: String? = nil, existingBranch: BranchInfo? = nil) {
        isPresented = false
        let req = WorktreeCreateRequest(
            initialBaseBranch: baseBranch,
            initialExistingBranch: existingBranch
        )
        DispatchQueue.main.async {
            appState.pendingWorktreeCreateRequest = req
        }
    }

    private func openRenameWorktreeSheet(_ worktree: WorktreeDetailedStatus) {
        isPresented = false
        let req = WorktreeRenameRequest(worktree: worktree)
        DispatchQueue.main.async {
            appState.pendingWorktreeRenameRequest = req
        }
    }

    private func openDeleteWorktreeSheet(_ worktree: WorktreeDetailedStatus) {
        isPresented = false
        let req = WorktreeDeleteRequest(worktree: worktree)
        DispatchQueue.main.async {
            appState.pendingWorktreeDeleteRequest = req
        }
    }

    private func refreshAll() {
        Task {
            async let b: Void = appState.loadBranches()
            async let w: Void = appState.loadWorktreeStatuses()
            _ = await (b, w)
        }
    }

    private func copyToPasteboard(_ text: String) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
        appState.statusBanner = "已复制：\(text)"
    }
}
