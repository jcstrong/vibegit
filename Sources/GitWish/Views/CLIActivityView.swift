import SwiftUI
import AppKit

struct CLIActivityBellButton: View {
    @Environment(AppState.self) private var appState
    @State private var isHovering = false

    private var store: CLIActivityStore {
        appState.cliActivityStore
    }

    private var hasUnread: Bool {
        store.unreadCount > 0
    }

    private var indicatorColor: Color? {
        if store.hasRunningActivity {
            return XcodeTheme.brandAccent
        }
        if store.hasUnreadFailure {
            return .red
        }
        if hasUnread {
            return XcodeTheme.brandAccent
        }
        return nil
    }

    private var helpText: String {
        if store.hasRunningActivity {
            return "通知中心（\(store.runningCount) 个 CLI 任务执行中）"
        }
        if store.unreadCount > 0 {
            return "通知中心（\(store.unreadCount) 条新记录）"
        }
        return "通知中心 · CLI 调用与 Git 任务"
    }

    var body: some View {
        @Bindable var state = appState

        Button {
            let opening = !appState.showCLIActivityPopover
            appState.showCLIActivityPopover = opening
            if opening {
                appState.cliActivityStore.markAllRead()
            }
        } label: {
            ZStack(alignment: .topTrailing) {
                Image(systemName: appState.showCLIActivityPopover || hasUnread ? "bell.fill" : "bell")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(
                        appState.showCLIActivityPopover
                            ? XcodeTheme.brandAccent
                            : (isHovering ? Color.primary : Color.secondary)
                    )
                    .frame(width: 24, height: 22)

                if let dotColor = indicatorColor {
                    Circle()
                        .fill(dotColor)
                        .frame(width: 6.5, height: 6.5)
                        .overlay(
                            Circle()
                                .strokeBorder(XcodeTheme.islandSurface, lineWidth: 1)
                        )
                        .offset(x: -3, y: 3)
                }
            }
            .padding(.horizontal, 1)
            .padding(.vertical, 1)
            .background(
                RoundedRectangle(cornerRadius: XcodeTheme.controlCornerRadius, style: .continuous)
                    .fill(
                        isHovering || appState.showCLIActivityPopover
                            ? XcodeTheme.controlHoverFill
                            : XcodeTheme.islandSurface.opacity(0.75)
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: XcodeTheme.controlCornerRadius, style: .continuous)
                    .strokeBorder(
                        appState.showCLIActivityPopover ? XcodeTheme.selectionBorder : XcodeTheme.controlBorder,
                        lineWidth: 1
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: XcodeTheme.controlCornerRadius, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
        .help(helpText)
        .ideaDropdownPopover(isPresented: $state.showCLIActivityPopover, alignment: .trailing) {
            CLIActivityPopoverView(isPresented: $state.showCLIActivityPopover)
                .environment(appState)
        }
    }
}

private enum NotificationCenterTab: String, CaseIterable, Identifiable {
    case cliHistory
    case gitTasks

    var id: String { rawValue }
}

private enum CLIActivityFilter: String, CaseIterable {
    case all
    case failures

    var title: String {
        switch self {
        case .all: return "全部"
        case .failures: return "仅失败"
        }
    }
}

private struct CLIActivityPopoverView: View {
    @Environment(AppState.self) private var appState
    @Binding var isPresented: Bool
    @State private var selectedTab: NotificationCenterTab = .cliHistory
    @State private var filter: CLIActivityFilter = .all
    @State private var hoveredID: UUID?
    @State private var hoveredSessionID: String?

    private var store: CLIActivityStore {
        appState.cliActivityStore
    }

    private var sessionStore: AgentSessionStore {
        appState.agentSessionStore
    }

    private var failureCount: Int {
        store.records.filter { $0.status.isTerminalFailure }.count
    }

    private var filteredRecords: [CLIActivityRecord] {
        switch filter {
        case .all:
            return store.records
        case .failures:
            return store.records.filter { $0.status.isTerminalFailure }
        }
    }

    private var gitTasks: [AgentSessionItem] {
        sessionStore.gitTaskSessions
    }

    private var runningSessionKeys: Set<String> {
        appState.terminalManager.runningAgentSessionKeys(for: appState.activeTerminalRepoKey)
    }

    private var headerCount: Int {
        switch selectedTab {
        case .cliHistory:
            return store.records.count
        case .gitTasks:
            return sessionStore.gitTaskSessionCount
        }
    }

    private var cliListHeight: CGFloat {
        let count = filteredRecords.count
        if count == 0 {
            return 110
        }
        let estimated = CGFloat(count) * 58 + CGFloat(max(0, count - 1)) * 2 + 12
        return min(380, max(72, estimated))
    }

    private var gitTaskListHeight: CGFloat {
        let count = gitTasks.count
        if count == 0 {
            return 120
        }
        let estimated = CGFloat(count) * 56 + CGFloat(max(0, count - 1)) * 2 + 12
        return min(380, max(72, estimated))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Header
            HStack(spacing: 6) {
                Image(systemName: "bell")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                Text("通知中心")
                    .font(XcodeTheme.panelHeader)

                Text("\(headerCount)")
                    .font(XcodeTheme.monoBadge)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1)
                    .background(XcodeTheme.controlFill)
                    .clipShape(Capsule())

                Spacer()

                switch selectedTab {
                case .cliHistory:
                    if !store.records.isEmpty {
                        Button {
                            store.clearAll()
                            filter = .all
                        } label: {
                            Text("清空")
                                .font(XcodeTheme.sidebarSecondary)
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(XcodeTheme.controlFill)
                                .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .help("清空所有 CLI 调用记录")
                    }
                case .gitTasks:
                    if sessionStore.isLoading {
                        ProgressView()
                            .controlSize(.mini)
                            .scaleEffect(0.72)
                            .frame(width: 20, height: 20)
                    } else {
                        Button {
                            appState.refreshAgentSessions(force: true)
                        } label: {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(.secondary)
                                .frame(width: 20, height: 20)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help("刷新 Git 任务会话")
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(XcodeTheme.islandHeaderSurface)

            IslandDivider()

            // Tab Switcher
            Picker("", selection: $selectedTab) {
                Text("CLI 调用 (\(store.records.count))")
                    .tag(NotificationCenterTab.cliHistory)
                Text("Git 任务 (\(sessionStore.gitTaskSessionCount))")
                    .tag(NotificationCenterTab.gitTasks)
            }
            .pickerStyle(.segmented)
            .controlSize(.small)
            .padding(.horizontal, 10)
            .padding(.vertical, 7)

            switch selectedTab {
            case .cliHistory:
                cliHistoryTabContent
            case .gitTasks:
                gitTasksTabContent
            }
        }
        .frame(width: 390)
        .onAppear {
            store.markAllRead()
            if !sessionStore.isLoading && !sessionStore.isUnsupportedRemote {
                appState.refreshAgentSessions(force: false)
            }
        }
        .onKeyPress(.escape) {
            isPresented = false
            return .handled
        }
    }

    @ViewBuilder
    private var cliHistoryTabContent: some View {
        let records = filteredRecords

        if !store.records.isEmpty && failureCount > 0 {
            IslandDivider()
            HStack(spacing: 6) {
                ForEach(CLIActivityFilter.allCases, id: \.self) { option in
                    let isSelected = filter == option
                    let label = option == .failures ? "\(option.title) (\(failureCount))" : option.title
                    Button {
                        filter = option
                    } label: {
                        Text(label)
                            .font(XcodeTheme.sidebarSecondary.weight(isSelected ? .semibold : .regular))
                            .foregroundStyle(isSelected ? XcodeTheme.brandAccent : .secondary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(
                                RoundedRectangle(cornerRadius: 4, style: .continuous)
                                    .fill(isSelected ? XcodeTheme.selectionFill : XcodeTheme.controlFill)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 4, style: .continuous)
                                    .strokeBorder(isSelected ? XcodeTheme.selectionBorder : Color.clear, lineWidth: 1)
                            )
                    }
                    .buttonStyle(.plain)
                }
                Spacer()
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
        }

        IslandDivider()

        if records.isEmpty {
            VStack(spacing: 6) {
                Spacer()
                Image(systemName: filter == .failures ? "checkmark.circle" : "clock.arrow.circlepath")
                    .font(.system(size: 18))
                    .foregroundStyle(.tertiary)
                Text(filter == .failures ? "暂无失败记录" : "暂无 CLI 调用记录")
                    .font(XcodeTheme.sidebarSecondary)
                    .foregroundStyle(.secondary)
                if filter == .all {
                    Text("生成提交信息、解释报错或调用 Agent 时会记录在此处")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.tertiary)
                }
                Spacer()
            }
            .frame(maxWidth: .infinity)
            .frame(height: cliListHeight)
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(records) { record in
                        CLIActivityRowView(
                            record: record,
                            isHovered: hoveredID == record.id
                        )
                        .onHover { hovering in
                            if hovering {
                                hoveredID = record.id
                            } else if hoveredID == record.id {
                                hoveredID = nil
                            }
                        }
                        .onTapGesture {
                            isPresented = false
                            appState.selectedCLIActivityRecord = record
                        }
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
            }
            .frame(height: cliListHeight)
        }
    }

    @ViewBuilder
    private var gitTasksTabContent: some View {
        let items = gitTasks
        let runningKeys = runningSessionKeys

        IslandDivider()

        if sessionStore.isUnsupportedRemote {
            VStack(spacing: 6) {
                Spacer()
                Image(systemName: "network.slash")
                    .font(.system(size: 18))
                    .foregroundStyle(.tertiary)
                Text("SSH 远程仓库暂不支持读取本地 Git 任务会话")
                    .font(XcodeTheme.sidebarSecondary)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 20)
                Spacer()
            }
            .frame(maxWidth: .infinity)
            .frame(height: 120)
        } else if sessionStore.isLoading && items.isEmpty {
            VStack(spacing: 8) {
                Spacer()
                ProgressView()
                    .controlSize(.small)
                Text("正在扫描 Git 任务会话...")
                    .font(XcodeTheme.sidebarSecondary)
                    .foregroundStyle(.secondary)
                Spacer()
            }
            .frame(maxWidth: .infinity)
            .frame(height: 120)
        } else if items.isEmpty {
            VStack(spacing: 6) {
                Spacer()
                Image(systemName: "clock.arrow.circlepath")
                    .font(.system(size: 18))
                    .foregroundStyle(.tertiary)
                Text("当前仓库暂无 Git 任务会话")
                    .font(XcodeTheme.sidebarSecondary)
                    .foregroundStyle(.secondary)
                Text("通过 Agent 执行提交、冲突解决、报错修复或运行配置扫描产生的会话会显示在此处")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.tertiary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 20)
                Spacer()
            }
            .frame(maxWidth: .infinity)
            .frame(height: gitTaskListHeight)
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(items) { item in
                        GitTaskSessionRowView(
                            item: item,
                            isRunning: runningKeys.contains(item.runtimeKey),
                            isHovered: hoveredSessionID == item.id,
                            onOpen: {
                                isPresented = false
                                appState.openAgentSession(item)
                            },
                            onOpenNewTab: {
                                isPresented = false
                                appState.openAgentSession(item, forceNewTab: true)
                            },
                            onShowDetail: {
                                isPresented = false
                                appState.selectedGitTaskSession = item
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
                        .onHover { hovering in
                            if hovering {
                                hoveredSessionID = item.id
                            } else if hoveredSessionID == item.id {
                                hoveredSessionID = nil
                            }
                        }
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
            }
            .frame(height: gitTaskListHeight)
        }
    }
}

private struct GitTaskSessionRowView: View {
    let item: AgentSessionItem
    let isRunning: Bool
    let isHovered: Bool
    let onOpen: () -> Void
    let onOpenNewTab: () -> Void
    let onShowDetail: () -> Void
    let onCopyID: () -> Void
    let onCopyResumeCommand: () -> Void
    let onRevealInFinder: () -> Void

    var body: some View {
        HStack(alignment: .center, spacing: 6) {
            Button(action: onOpen) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 5) {
                        Circle()
                            .fill(isRunning ? Color.green : Color.secondary.opacity(0.32))
                            .frame(width: 6, height: 6)

                        if let kind = item.utilitySessionKind {
                            Text(kind.badgeTitle)
                                .font(.system(size: 9.5, weight: .semibold))
                                .foregroundStyle(XcodeTheme.brandAccent)
                                .padding(.horizontal, 4)
                                .padding(.vertical, 0.5)
                                .background(XcodeTheme.brandAccent.opacity(0.14))
                                .clipShape(Capsule())
                        }

                        Text(item.displayTitleWithoutUtilityTag)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                            .truncationMode(.tail)

                        Spacer(minLength: 2)
                    }

                    HStack(spacing: 6) {
                        Text(item.source.displayName)
                            .font(.system(size: 9.5, weight: .medium))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 0.5)
                            .background(XcodeTheme.controlFill)
                            .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))

                        Text(AgentSessionPathMatcher.relativeTimeString(from: item.updatedAt))
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(.tertiary)

                        if let count = item.messageCount {
                            Text("\(count) 条")
                                .font(.system(size: 10))
                                .foregroundStyle(.tertiary)
                        }

                        Spacer(minLength: 0)
                    }
                    .padding(.leading, 11)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isHovered {
                Button(action: onShowDetail) {
                    Image(systemName: "info.circle")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("查看详情")
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: XcodeTheme.rowCornerRadius, style: .continuous)
                .fill(isHovered ? XcodeTheme.rowHoverFill : Color.clear)
        )
        .contentShape(Rectangle())
        .help("\(item.title)\nID: \(item.sessionID)\n目录: \(item.directory)\n点击在终端中打开")
        .contextMenu {
            Button("在终端中打开", action: onOpen)
            Button("在新标签页打开", action: onOpenNewTab)
            Button("查看详情", action: onShowDetail)
            Divider()
            Button("复制会话 ID", action: onCopyID)
            Button("复制恢复命令", action: onCopyResumeCommand)
            Divider()
            Button("在 Finder 中显示", action: onRevealInFinder)
        }
    }
}

private struct CLIActivityRowView: View {
    let record: CLIActivityRecord
    let isHovered: Bool

    private var previewText: String {
        let trimmedSummary = record.summary.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedSummary.isEmpty {
            return trimmedSummary
        }
        if let err = record.errorMessage?.trimmingCharacters(in: .whitespacesAndNewlines), !err.isEmpty {
            return err
        }
        if !record.command.isEmpty {
            return record.command
        }
        return record.workingDirectory
    }

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            statusIcon(for: record.status)
                .frame(width: 14, height: 16)
                .padding(.top, 1)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    Text(record.title)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .truncationMode(.tail)

                    Text(record.cliBadgeLabel)
                        .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 0.5)
                        .background(XcodeTheme.controlFill)
                        .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))

                    if let repoName = record.repoName, !repoName.isEmpty {
                        Text(repoName)
                            .font(.system(size: 9.5))
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }

                    Spacer(minLength: 2)
                }

                HStack(spacing: 6) {
                    Text(previewText)
                        .font(.system(size: 11, design: record.summary.isEmpty ? .monospaced : .default))
                        .foregroundStyle(record.status.isTerminalFailure ? Color.red.opacity(0.85) : Color.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)

                    Spacer(minLength: 4)

                    if let duration = record.formattedDuration {
                        Text(duration)
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(.tertiary)
                    }

                    Text(relativeTimeString(for: record.startedAt))
                        .font(.system(size: 10))
                        .foregroundStyle(.tertiary)
                        .fixedSize()
                }
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: XcodeTheme.rowCornerRadius, style: .continuous)
                .fill(isHovered ? XcodeTheme.rowHoverFill : Color.clear)
        )
        .contentShape(Rectangle())
    }
}

struct CLIActivityDetailSheet: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss
    let initialRecord: CLIActivityRecord

    @State private var isPromptExpanded = false
    @State private var copiedSection: String?

    private var record: CLIActivityRecord {
        appState.cliActivityStore.record(id: initialRecord.id) ?? initialRecord
    }

    var body: some View {
        let current = record

        VStack(alignment: .leading, spacing: 12) {
            // Header
            HStack(alignment: .center, spacing: 8) {
                statusIcon(for: current.status, size: 15)
                Text(current.title)
                    .font(.headline)
                    .lineLimit(1)
                statusBadge(for: current.status)
                Spacer()
                Text(current.mode.displayName)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(XcodeTheme.controlFill)
                    .clipShape(Capsule())
            }

            // Metadata grid
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 16) {
                    metaItem(label: "Agent CLI", value: current.agentPreset.title)
                    if !current.model.isEmpty {
                        metaItem(label: "模型", value: current.model, mono: true)
                    }
                    if let exitCode = current.exitCode {
                        metaItem(
                            label: "退出码",
                            value: "\(exitCode)",
                            mono: true,
                            valueColor: exitCode == 0 ? .primary : .red
                        )
                    }
                    if let duration = current.formattedDuration {
                        metaItem(label: "耗时", value: duration, mono: true)
                    }
                    Spacer()
                }
                HStack(spacing: 16) {
                    metaItem(label: "开始时间", value: formatFullTimestamp(current.startedAt), mono: true)
                    if let repoName = current.repoName, !repoName.isEmpty {
                        metaItem(label: "仓库", value: repoName)
                    }
                    Spacer()
                }
                if !current.workingDirectory.isEmpty {
                    metaItem(label: "工作目录", value: current.workingDirectory, mono: true)
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(XcodeTheme.controlFill)
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))

            // Scrollable detail content
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if !current.command.isEmpty {
                        detailSection(
                            id: "command",
                            title: "执行命令",
                            text: current.command,
                            isError: false,
                            maxHeight: 100
                        )
                    }

                    if let errorMessage = current.errorMessage, !errorMessage.isEmpty {
                        detailSection(
                            id: "error",
                            title: "错误信息",
                            text: errorMessage,
                            isError: true,
                            maxHeight: 140
                        )
                    }

                    if let stdout = current.stdout, !stdout.isEmpty {
                        detailSection(
                            id: "stdout",
                            title: "输出结果 (stdout)",
                            text: stdout,
                            isError: false,
                            maxHeight: 220
                        )
                    }

                    if let stderr = current.stderr, !stderr.isEmpty {
                        detailSection(
                            id: "stderr",
                            title: "标准错误 (stderr)",
                            text: stderr,
                            isError: current.status.isTerminalFailure,
                            maxHeight: 160
                        )
                    }

                    if let prompt = current.prompt, !prompt.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                DisclosureGroup(isExpanded: $isPromptExpanded) {
                                    EmptyView()
                                } label: {
                                    Text("发送的 Prompt（\(prompt.count) 字符）")
                                        .font(XcodeTheme.toolbarControl.weight(.medium))
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                copyButton(id: "prompt", text: prompt)
                            }

                            if isPromptExpanded {
                                ScrollView {
                                    Text(prompt)
                                        .font(.system(size: 11.5, design: .monospaced))
                                        .textSelection(.enabled)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .padding(10)
                                }
                                .frame(maxHeight: 220)
                                .background(Color(nsColor: .textBackgroundColor))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .stroke(Color.secondary.opacity(0.25), lineWidth: 1)
                                )
                            }
                        }
                    }
                }
                .padding(.trailing, 2)
            }
            .frame(maxHeight: .infinity)

            // Footer
            HStack {
                Button {
                    copyText(current.formattedFullDetail, sectionID: "all")
                } label: {
                    Label(copiedSection == "all" ? "已复制全部" : "复制全部详情", systemImage: copiedSection == "all" ? "checkmark" : "doc.on.doc")
                }
                .buttonStyle(.bordered)
                .controlSize(.regular)

                Spacer()

                Button("关闭") {
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(16)
        .frame(width: 640)
        .frame(minHeight: 460, maxHeight: 760)
    }

    @ViewBuilder
    private func detailSection(
        id: String,
        title: String,
        text: String,
        isError: Bool,
        maxHeight: CGFloat
    ) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(title)
                    .font(XcodeTheme.toolbarControl.weight(.medium))
                    .foregroundStyle(isError ? Color.red : Color.secondary)
                Spacer()
                copyButton(id: id, text: text)
            }

            ScrollView {
                Text(text)
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundStyle(isError ? Color.red : Color.primary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
            }
            .frame(maxHeight: maxHeight)
            .background(Color(nsColor: .textBackgroundColor))
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .stroke((isError ? Color.red : Color.secondary).opacity(0.25), lineWidth: 1)
            )
        }
    }

    private func copyButton(id: String, text: String) -> some View {
        Button {
            copyText(text, sectionID: id)
        } label: {
            Label(copiedSection == id ? "已复制" : "复制", systemImage: copiedSection == id ? "checkmark" : "doc.on.doc")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
        }
        .buttonStyle(.plain)
    }

    private func metaItem(label: String, value: String, mono: Bool = false, valueColor: Color = .primary) -> some View {
        HStack(spacing: 4) {
            Text("\(label):")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            Text(value)
                .font(.system(size: 11, weight: .medium, design: mono ? .monospaced : .default))
                .foregroundStyle(valueColor)
                .textSelection(.enabled)
                .lineLimit(1)
                .truncationMode(.middle)
        }
    }

    private func copyText(_ text: String, sectionID: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        copiedSection = sectionID
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            if copiedSection == sectionID {
                copiedSection = nil
            }
        }
    }
}

@ViewBuilder
private func statusIcon(for status: CLIActivityStatus, size: CGFloat = 12) -> some View {
    switch status {
    case .running:
        ProgressView()
            .controlSize(.mini)
            .scaleEffect(size / 14.0)
    case .succeeded:
        Image(systemName: "checkmark.circle.fill")
            .font(.system(size: size))
            .foregroundStyle(.green)
    case .launched:
        Image(systemName: "terminal.fill")
            .font(.system(size: size - 1))
            .foregroundStyle(XcodeTheme.brandAccent)
    case .failed:
        Image(systemName: "xmark.circle.fill")
            .font(.system(size: size))
            .foregroundStyle(.red)
    case .timedOut:
        Image(systemName: "clock.badge.exclamationmark.fill")
            .font(.system(size: size))
            .foregroundStyle(.orange)
    case .cancelled:
        Image(systemName: "slash.circle.fill")
            .font(.system(size: size))
            .foregroundStyle(.secondary)
    }
}

private func statusBadge(for status: CLIActivityStatus) -> some View {
    let color: Color
    switch status {
    case .running: color = XcodeTheme.brandAccent
    case .succeeded: color = .green
    case .launched: color = XcodeTheme.brandAccent
    case .failed: color = .red
    case .timedOut: color = .orange
    case .cancelled: color = .secondary
    }
    return Text(status.displayName)
        .font(.system(size: 10.5, weight: .semibold))
        .foregroundStyle(color)
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(color.opacity(0.14))
        .clipShape(Capsule())
}

private func relativeTimeString(for date: Date) -> String {
    let elapsed = Int(Date().timeIntervalSince(date))
    if elapsed < 5 {
        return "刚刚"
    }
    if elapsed < 60 {
        return "\(elapsed)秒前"
    }
    if elapsed < 3600 {
        return "\(elapsed / 60)分钟前"
    }
    if elapsed < 86400 {
        return "\(elapsed / 3600)小时前"
    }
    let formatter = DateFormatter()
    formatter.dateFormat = "MM-dd HH:mm"
    return formatter.string(from: date)
}

private func formatFullTimestamp(_ date: Date) -> String {
    let formatter = DateFormatter()
    formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
    return formatter.string(from: date)
}

struct GitTaskSessionDetailSheet: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss
    let item: AgentSessionItem

    @State private var copiedSection: String?

    private var resumeCommand: String {
        if let command = appState.agentSessionStore.resumeCommand(for: item) {
            return command
        }
        let quotedID = AgentBridge.shellSingleQuoted(item.sessionID)
        switch item.source {
        case .claude:
            return "claude --resume \(quotedID)"
        case .antigravityCLI:
            return "agy --conversation \(quotedID)"
        case .opencode:
            return "opencode -s \(quotedID)"
        case .codex:
            return "codex resume \(quotedID)"
        case .custom:
            return item.sessionID
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            // Header
            HStack(alignment: .center, spacing: 8) {
                if let kind = item.utilitySessionKind {
                    Text(kind.badgeTitle)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(XcodeTheme.brandAccent)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(XcodeTheme.brandAccent.opacity(0.14))
                        .clipShape(Capsule())
                }
                Text(item.displayTitleWithoutUtilityTag)
                    .font(.headline)
                    .lineLimit(1)
                Spacer()
                Text(item.source.displayName)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(XcodeTheme.controlFill)
                    .clipShape(Capsule())
            }

            // Metadata
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 16) {
                    detailMetaItem(label: "来源", value: item.source.displayName)
                    detailMetaItem(label: "更新时间", value: formatFullTimestamp(item.updatedAt), mono: true)
                    if let count = item.messageCount {
                        detailMetaItem(label: "消息数", value: "\(count) 条", mono: true)
                    }
                    Spacer()
                }
                detailMetaItem(label: "会话 ID", value: item.sessionID, mono: true)
                detailMetaItem(label: "工作目录", value: item.directory, mono: true)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(XcodeTheme.controlFill)
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))

            // Raw Title & Resume Command
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    sessionCodeBlock(id: "title", title: "原始标题", text: item.title, maxHeight: 160)
                    sessionCodeBlock(id: "command", title: "恢复命令", text: resumeCommand, maxHeight: 100)
                }
            }
            .frame(maxHeight: .infinity)

            // Footer
            HStack(spacing: 8) {
                Button {
                    appState.revealAgentSessionInFinder(item)
                } label: {
                    Label("在 Finder 中显示", systemImage: "folder")
                }
                .buttonStyle(.bordered)

                Spacer()

                Button("关闭") {
                    dismiss()
                }
                .buttonStyle(.bordered)

                Button {
                    dismiss()
                    appState.openAgentSession(item)
                } label: {
                    Label("在终端中打开", systemImage: "terminal")
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(16)
        .frame(width: 560)
        .frame(minHeight: 360, maxHeight: 560)
    }

    private func detailMetaItem(label: String, value: String, mono: Bool = false) -> some View {
        HStack(spacing: 4) {
            Text("\(label):")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            Text(value)
                .font(.system(size: 11, weight: .medium, design: mono ? .monospaced : .default))
                .foregroundStyle(.primary)
                .textSelection(.enabled)
                .lineLimit(1)
                .truncationMode(.middle)
        }
    }

    private func sessionCodeBlock(id: String, title: String, text: String, maxHeight: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(title)
                    .font(XcodeTheme.toolbarControl.weight(.medium))
                    .foregroundStyle(.secondary)
                Spacer()
                Button {
                    let pasteboard = NSPasteboard.general
                    pasteboard.clearContents()
                    pasteboard.setString(text, forType: .string)
                    copiedSection = id
                    Task { @MainActor in
                        try? await Task.sleep(nanoseconds: 1_500_000_000)
                        if copiedSection == id {
                            copiedSection = nil
                        }
                    }
                } label: {
                    Label(copiedSection == id ? "已复制" : "复制", systemImage: copiedSection == id ? "checkmark" : "doc.on.doc")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }

            ScrollView {
                Text(text)
                    .font(.system(size: 11.5, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
            }
            .frame(maxHeight: maxHeight)
            .background(Color(nsColor: .textBackgroundColor))
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .stroke(Color.secondary.opacity(0.25), lineWidth: 1)
            )
        }
    }
}
