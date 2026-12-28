import SwiftUI
import AppKit

struct AgentSessionSidebarView: View {
    @Environment(AppState.self) private var appState
    @State private var collapsedGroupIDs: Set<String> = []
    @FocusState private var isListFocused: Bool

    private var store: AgentSessionStore {
        appState.agentSessionStore
    }

    private var repoKey: String {
        appState.activeTerminalRepoKey
    }

    private var runningSessionKeys: Set<String> {
        appState.terminalManager.runningAgentSessionKeys(for: repoKey)
    }

    private var activeTerminalSessionKey: String? {
        guard let tab = appState.terminalManager.selectedTab(for: repoKey, pane: .overlay),
              case let .agentSession(source, sessionID) = tab.kind,
              let sessionID else {
            return nil
        }
        return "\(source.rawValue):\(sessionID)"
    }

    var body: some View {
        @Bindable var bindableStore = store

        VStack(spacing: 0) {
            headerBar
            IslandDivider()

            if store.isUnsupportedRemote {
                remoteUnsupportedView
            } else {
                searchBar(text: $bindableStore.searchText)
                categoryPicker(selection: $bindableStore.categoryFilter)
                IslandDivider()
                sessionListArea
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(XcodeTheme.islandSurface)
        .onAppear {
            if store.groups.isEmpty && !store.isLoading && !store.isUnsupportedRemote {
                appState.refreshAgentSessions(force: false)
            }
        }
    }

    // MARK: - Header

    private var headerBar: some View {
        HStack(spacing: 5) {
            Text("Agent 会话")
                .font(XcodeTheme.panelHeader)
                .lineLimit(1)

            Spacer(minLength: 4)

            if store.isLoading {
                ProgressView()
                    .controlSize(.mini)
                    .scaleEffect(0.72)
                    .frame(width: 20, height: 20)
            } else {
                IslandIconButton(
                    systemImage: "arrow.clockwise",
                    helpText: "刷新历史会话"
                ) {
                    appState.refreshAgentSessions(force: true)
                }
            }

            IslandIconButton(
                systemImage: "folder.badge.plus",
                isActive: store.includeSubdirectories,
                helpText: store.includeSubdirectories ? "已包含子目录（点击仅匹配当前目录）" : "包含子目录会话"
            ) {
                appState.setAgentSessionIncludeSubdirectories(!store.includeSubdirectories)
            }

            IslandIconButton(
                systemImage: "sidebar.left",
                helpText: "收起 Agent 会话侧栏"
            ) {
                appState.selectSidebarTab(.agentSessions)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(XcodeTheme.islandHeaderSurface)
    }

    // MARK: - Search

    private func searchBar(text: Binding<String>) -> some View {
        HStack(spacing: 5) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)

            TextField("搜索标题或会话 ID...", text: text)
                .textFieldStyle(.plain)
                .font(.system(size: 11.5))

            if !text.wrappedValue.isEmpty {
                Button {
                    text.wrappedValue = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
                .help("清除搜索")
            }
        }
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
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
    }

    private func categoryPicker(selection: Binding<AgentSessionStore.SessionCategoryFilter>) -> some View {
        Picker("", selection: selection) {
            Text("开发会话 (\(store.regularSessionCount))")
                .tag(AgentSessionStore.SessionCategoryFilter.regular)
            Text("Git 任务 (\(store.gitTaskSessionCount))")
                .tag(AgentSessionStore.SessionCategoryFilter.gitTasks)
        }
        .pickerStyle(.segmented)
        .controlSize(.small)
        .padding(.horizontal, 8)
        .padding(.bottom, 6)
    }

    // MARK: - SSH Remote Unsupported

    private var remoteUnsupportedView: some View {
        VStack(spacing: 10) {
            Spacer()
            Image(systemName: "network.slash")
                .font(.system(size: 24))
                .foregroundStyle(.secondary)
            Text("暂不支持")
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(.primary)
            Text("SSH 远程仓库暂不支持读取本地 Agent 历史会话")
                .font(XcodeTheme.sidebarSecondary)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 16)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - List Area

    @ViewBuilder
    private var sessionListArea: some View {
        let filtered = store.filteredGroups
        let totalVisibleCount = filtered.reduce(0) { $0 + $1.sessions.count }
        let hasAnyError = filtered.contains { $0.error != nil }
        let isFiltering = !store.searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

        if filtered.isEmpty && !store.isLoading {
            VStack(spacing: 8) {
                Spacer()
                Image(systemName: "bubble.left.and.bubble.right")
                    .font(.system(size: 22))
                    .foregroundStyle(.tertiary)
                Text("未启用任何 Agent 会话源")
                    .font(XcodeTheme.sidebarSecondary)
                    .foregroundStyle(.secondary)
                Button("前往设置") {
                    appState.openSettings(tab: .agent)
                }
                .controlSize(.small)
                .buttonStyle(.bordered)
                Spacer()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if totalVisibleCount == 0 && !store.isLoading && !hasAnyError && !isFiltering {
            emptySessionsGuide(groups: filtered)
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 6) {
                        ForEach(filtered) { group in
                            groupSection(group)
                        }
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 6)
                }
                .focusable()
                .focusEffectDisabled()
                .focused($isListFocused)
                .onKeyPress(.downArrow) {
                    moveSelection(delta: 1, proxy: proxy)
                    return .handled
                }
                .onKeyPress(.upArrow) {
                    moveSelection(delta: -1, proxy: proxy)
                    return .handled
                }
                .onKeyPress(.return) {
                    openSelectedSession()
                    return .handled
                }
            }
        }
    }

    private func groupSection(_ group: AgentSessionStore.SourceGroup) -> some View {
        let isCollapsed = collapsedGroupIDs.contains(group.id)
        let runningKeys = runningSessionKeys
        let activeKey = activeTerminalSessionKey

        return VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                Button {
                    if isCollapsed {
                        collapsedGroupIDs.remove(group.id)
                    } else {
                        collapsedGroupIDs.insert(group.id)
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: isCollapsed ? "chevron.right" : "chevron.down")
                            .font(.system(size: 8.5, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 10)

                        Image(systemName: group.source.systemImage)
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)

                        Text(group.displayName)
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)

                        if !group.sessions.isEmpty {
                            Text("\(group.sessions.count)")
                                .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 4)
                                .padding(.vertical, 0.5)
                                .background(XcodeTheme.controlFill)
                                .clipShape(Capsule())
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if let error = group.error {
                    Text(error.shortBadge)
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(errorTint(for: error))
                        .padding(.horizontal, 4.5)
                        .padding(.vertical, 1)
                        .background(errorTint(for: error).opacity(0.14))
                        .clipShape(Capsule())
                        .help(error.errorDescription ?? error.shortBadge)
                } else if group.isLoading {
                    ProgressView()
                        .controlSize(.mini)
                        .scaleEffect(0.6)
                }

                Spacer(minLength: 2)

                Button {
                    appState.startNewAgentSession(
                        groupID: group.id,
                        source: group.source,
                        displayName: group.displayName
                    )
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 18, height: 18)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("新建 \(group.displayName) 会话")
            }
            .padding(.horizontal, 4)
            .padding(.vertical, 3)

            if !isCollapsed {
                if let error = group.error, group.sessions.isEmpty {
                    Text(error.errorDescription ?? error.shortBadge)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .padding(.horizontal, 18)
                        .padding(.vertical, 2)
                } else if group.sessions.isEmpty && !group.isLoading {
                    Text("无匹配会话")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.tertiary)
                        .padding(.horizontal, 18)
                        .padding(.vertical, 2)
                } else {
                    ForEach(group.sessions) { item in
                        let isRunning = runningKeys.contains(item.runtimeKey)
                        let isSelected = store.selectedSessionID == item.id || activeKey == item.runtimeKey
                        AgentSessionRowView(
                            item: item,
                            isRunning: isRunning,
                            isSelected: isSelected,
                            onSelect: {
                                isListFocused = true
                                store.selectedSessionID = item.id
                                appState.openAgentSession(item)
                            },
                            onOpenNewTab: {
                                store.selectedSessionID = item.id
                                appState.openAgentSession(item, forceNewTab: true)
                            },
                            onCopyID: {
                                appState.copyAgentSessionID(item)
                            },
                            onCopyResumeCommand: {
                                appState.copyAgentSessionResumeCommand(item)
                            },
                            onRevealInFinder: {
                                appState.revealAgentSessionInFinder(item)
                            }
                        )
                        .id(item.id)
                    }
                }
            }
        }
    }

    private func emptySessionsGuide(groups: [AgentSessionStore.SourceGroup]) -> some View {
        VStack(spacing: 10) {
            Spacer()
            Image(systemName: "clock.arrow.circlepath")
                .font(.system(size: 24))
                .foregroundStyle(.tertiary)
            Text("当前目录暂无历史会话")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
            Text("可直接发起一个新的 Agent 会话")
                .font(XcodeTheme.sidebarSecondary)
                .foregroundStyle(.tertiary)

            VStack(spacing: 5) {
                ForEach(groups) { group in
                    Button {
                        appState.startNewAgentSession(
                            groupID: group.id,
                            source: group.source,
                            displayName: group.displayName
                        )
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "plus")
                                .font(.system(size: 10, weight: .semibold))
                            Text("新建 \(group.displayName) 会话")
                                .font(.system(size: 11.5))
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .controlSize(.small)
                    .buttonStyle(.bordered)
                }
            }
            .padding(.horizontal, 18)
            .padding(.top, 4)

            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Keyboard Navigation

    private func moveSelection(delta: Int, proxy: ScrollViewProxy) {
        let items = store.flattenedVisibleSessions
        guard !items.isEmpty else { return }
        let currentIndex = store.selectedSessionID.flatMap { selectedID in
            items.firstIndex(where: { $0.id == selectedID })
        }
        let nextIndex: Int
        if let currentIndex {
            nextIndex = min(max(currentIndex + delta, 0), items.count - 1)
        } else {
            nextIndex = delta > 0 ? 0 : items.count - 1
        }
        let target = items[nextIndex]
        store.selectedSessionID = target.id
        withAnimation(.easeOut(duration: 0.12)) {
            proxy.scrollTo(target.id, anchor: .center)
        }
    }

    private func openSelectedSession() {
        let items = store.flattenedVisibleSessions
        guard let selectedID = store.selectedSessionID,
              let target = items.first(where: { $0.id == selectedID }) else {
            return
        }
        appState.openAgentSession(target)
    }

    private func errorTint(for error: AgentSessionProviderError) -> Color {
        switch error {
        case .notInstalled, .dataNotFound:
            return .secondary
        case .formatChanged:
            return .orange
        case .io:
            return .red
        }
    }
}

private struct AgentSessionRowView: View {
    let item: AgentSessionItem
    let isRunning: Bool
    let isSelected: Bool
    let onSelect: () -> Void
    let onOpenNewTab: () -> Void
    let onCopyID: () -> Void
    let onCopyResumeCommand: () -> Void
    let onRevealInFinder: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: onSelect) {
            VStack(alignment: .leading, spacing: 2.5) {
                HStack(spacing: 5) {
                    if isRunning {
                        Circle()
                            .fill(Color.green)
                            .frame(width: 6, height: 6)
                    } else {
                        Circle()
                            .fill(Color.secondary.opacity(0.32))
                            .frame(width: 5, height: 5)
                    }

                    if let kind = item.utilitySessionKind {
                        Text(kind.badgeTitle)
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(Color.accentColor)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 0.5)
                            .background(Color.accentColor.opacity(0.14))
                            .clipShape(Capsule())
                    }

                    Text(item.displayTitleWithoutUtilityTag)
                        .font(.system(size: 11.5, weight: isSelected ? .medium : .regular))
                        .foregroundStyle(isSelected ? Color.primary : Color.primary.opacity(0.9))
                        .lineLimit(1)
                        .truncationMode(.tail)
                }

                HStack(spacing: 6) {
                    Text(AgentSessionPathMatcher.relativeTimeString(from: item.updatedAt))
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.secondary)

                    if let count = item.messageCount {
                        Text("\(count) 条")
                            .font(.system(size: 10))
                            .foregroundStyle(.tertiary)
                    }

                    Spacer(minLength: 0)
                }
                .padding(.leading, 11)
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: XcodeTheme.rowCornerRadius, style: .continuous)
                    .fill(
                        isSelected
                            ? XcodeTheme.selectionFill
                            : (isHovering ? XcodeTheme.rowHoverFill : Color.clear)
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: XcodeTheme.rowCornerRadius, style: .continuous)
                    .strokeBorder(
                        isSelected ? XcodeTheme.selectionBorder : Color.clear,
                        lineWidth: 1
                    )
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
        .help("\(item.title)\nID: \(item.sessionID)\n目录: \(item.directory)")
        .contextMenu {
            Button("在新标签页打开", action: onOpenNewTab)
            Divider()
            Button("复制会话 ID", action: onCopyID)
            Button("复制恢复命令", action: onCopyResumeCommand)
            Divider()
            Button("在 Finder 中显示", action: onRevealInFinder)
        }
    }
}
