import SwiftUI

struct AIAssistantDrawerView: View {
    @Environment(AppState.self) private var appState
    @State private var chatInputText: String = ""
    @State private var showClearHistoryConfirm: Bool = false

    var body: some View {
        VStack(spacing: 0) {
            drawerHeader
            Divider()

            if let session = appState.activeAISession {
                sessionConversationView(session: session)
            } else {
                historyListView
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .windowBackgroundColor))
        .alert(
            appState.showAllReposAIHistory ? "清空全部仓库的 AI 历史记录？" : "清空当前仓库的 AI 历史记录？",
            isPresented: $showClearHistoryConfirm
        ) {
            Button("清空记录", role: .destructive) {
                Task { await appState.clearDisplayedAIHistory() }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("清空后历史对话与执行流水将从本地移除，不会影响已执行的 Git 提交或远端状态。")
        }
    }

    // MARK: - Header

    private var drawerHeader: some View {
        HStack(spacing: 6) {
            if appState.activeAISession != nil {
                Button {
                    appState.closeActiveAISessionToHistory()
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 10, weight: .semibold))
                        Text("历史")
                            .font(XcodeTheme.toolbarControl)
                    }
                }
                .buttonStyle(.borderless)
                .help("返回历史处理记录列表")
            } else {
                Image(systemName: "sparkles")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                Text("AI Git 助手")
                    .font(XcodeTheme.panelHeader)
            }

            Spacer()

            if appState.isAISessionOperating {
                HStack(spacing: 4) {
                    ProgressView()
                        .controlSize(.mini)
                    Button("停止") {
                        appState.cancelActiveAITask()
                    }
                    .buttonStyle(.borderless)
                    .font(.caption2)
                    .foregroundStyle(.red)
                }
            }

            modelProfileSwitcherMenu

            Button {
                Task { await appState.startNewAIChatSession() }
            } label: {
                Image(systemName: "plus.bubble")
            }
            .buttonStyle(.borderless)
            .controlSize(.small)
            .disabled(appState.activeRepo == nil)
            .help("针对当前仓库新建 AI 对话")

            Button {
                appState.setAIDrawerVisible(false)
            } label: {
                Image(systemName: "xmark")
            }
            .buttonStyle(.borderless)
            .controlSize(.small)
            .help("收起 AI 侧边栏 (⌘⇧I)")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Color(nsColor: .controlBackgroundColor))
    }

    private var modelProfileSwitcherMenu: some View {
        let active = appState.aiConfig.activeProfile
        return Menu {
            ForEach(appState.aiConfig.profiles) { profile in
                Button {
                    appState.selectActiveAIModelProfile(id: profile.id)
                } label: {
                    let subtitle = profile.model.trimmingCharacters(in: .whitespacesAndNewlines)
                    let labelText = subtitle.isEmpty || subtitle == profile.displayName
                        ? profile.displayName
                        : "\(profile.displayName) (\(subtitle))"
                    if profile.id == active.id {
                        Label(labelText, systemImage: "checkmark")
                    } else {
                        Text(labelText)
                    }
                }
            }
            Divider()
            Button {
                appState.openSettings(tab: .aiModel)
            } label: {
                Label("管理模型配置…", systemImage: "slider.horizontal.3")
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "cpu")
                    .font(.system(size: 10))
                    .foregroundStyle(active.isReadyForRequest ? Color.accentColor : Color.orange)
                Text(active.displayName)
                    .font(.system(size: 11, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .frame(maxWidth: 120, alignment: .leading)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Color.secondary.opacity(0.1))
            .clipShape(RoundedRectangle(cornerRadius: 5))
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("当前 AI 模型配置：\(active.displayName)（\(active.model)），点击可快速切换")
    }

    // MARK: - Level 1: Session History List

    private var historyListView: some View {
        @Bindable var state = appState

        return VStack(spacing: 0) {
            HStack(spacing: 6) {
                Picker("", selection: $state.showAllReposAIHistory) {
                    Text("当前仓库").tag(false)
                    Text("全部仓库").tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.mini)
                .frame(width: 140)

                Spacer()

                if !appState.visibleAISessionSummaries.isEmpty {
                    Button("清空") {
                        showClearHistoryConfirm = true
                    }
                    .buttonStyle(.borderless)
                    .font(XcodeTheme.sidebarSecondary)
                    .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Color(nsColor: .controlBackgroundColor).opacity(0.6))

            Divider()

            let items = appState.visibleAISessionSummaries
            if items.isEmpty {
                VStack(spacing: 10) {
                    Spacer()
                    Image(systemName: "sparkles.rectangle.stack")
                        .font(.system(size: 30))
                        .foregroundStyle(.tertiary)
                    Text("暂无 AI 处理记录")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                    Text("当 Git 操作报错点击「✨ AI 解决」或主动发起对话后，所有处理流水都会保存在这里，点进去即可继续上下文对话。")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 20)
                    if appState.activeRepo != nil {
                        HStack(spacing: 8) {
                            Button {
                                Task { await appState.startNewAIChatSession() }
                            } label: {
                                Label("发起对话", systemImage: "plus.bubble")
                            }
                            .controlSize(.small)
                            .buttonStyle(.bordered)

                            Button {
                                appState.discoverRunConfigurationsWithAI()
                            } label: {
                                Label("扫描运行配置", systemImage: "wand.and.stars")
                            }
                            .controlSize(.small)
                            .buttonStyle(.borderedProminent)
                        }
                        .padding(.top, 4)
                    }
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 6) {
                        ForEach(items) { item in
                            AISessionHistoryRow(
                                summary: item,
                                showRepoName: appState.showAllReposAIHistory,
                                onOpen: {
                                    Task { await appState.openAISession(id: item.id) }
                                },
                                onDelete: {
                                    Task { await appState.deleteAISession(id: item.id) }
                                }
                            )
                        }
                    }
                    .padding(8)
                }
            }
        }
    }

    // MARK: - Level 2: Session Detail & Continuous Chat Dialog

    private func sessionConversationView(session: AISessionDetail) -> some View {
        VStack(spacing: 0) {
            // Context Banner
            HStack(spacing: 6) {
                Image(systemName: session.source.systemImage)
                    .font(.caption2)
                    .foregroundStyle(statusColor(for: session.status))
                Text(session.title)
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
                if session.repoPath != appState.activeRepo?.path {
                    Text(session.repoName)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .background(Color.secondary.opacity(0.12))
                        .clipShape(RoundedRectangle(cornerRadius: 3))
                }
                Spacer()
                statusBadge(session.status)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(Color(nsColor: .controlBackgroundColor).opacity(0.5))

            Divider()

            // Messages Stream
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        if session.messages.isEmpty {
                            VStack(alignment: .leading, spacing: 6) {
                                Text("已连接仓库上下文：\(session.repoName)")
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(.secondary)
                                Text("你可以直接输入需求，例如：\n• 代码更新后编译前端并重启 8080 端口服务，加到运行配置\n• 把刚才聊到的构建和重启命令固化到运行配置\n• 把运行配置里的后端端口改成 9090\n• 帮我在 GitHub 新建私有仓库并推送")
                                    .font(.caption2)
                                    .foregroundStyle(.tertiary)
                                    .lineSpacing(2)
                                Button {
                                    appState.discoverRunConfigurationsWithAI()
                                } label: {
                                    Label("AI 扫描项目并推荐运行配置", systemImage: "wand.and.stars")
                                        .font(.caption)
                                }
                                .controlSize(.small)
                                .buttonStyle(.bordered)
                                .padding(.top, 2)
                            }
                            .padding(10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color.secondary.opacity(0.06))
                            .clipShape(RoundedRectangle(cornerRadius: 6))
                        }

                        ForEach(session.messages) { msg in
                            AIMessageBubbleView(
                                sessionID: session.id,
                                message: msg
                            )
                            .id(msg.id)
                        }

                        if appState.isAISessionOperating {
                            HStack(spacing: 6) {
                                ProgressView()
                                    .controlSize(.small)
                                Text("AI 正在思考 / 执行 Git 操作...")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            .padding(8)
                            .id("__loading_indicator__")
                        }
                    }
                    .padding(10)
                }
                .onChange(of: session.messages.count) { _, _ in
                    if let lastID = session.messages.last?.id {
                        withAnimation(.easeOut(duration: 0.15)) {
                            proxy.scrollTo(lastID, anchor: .bottom)
                        }
                    }
                }
            }

            Divider()

            // Follow-Up Input Composer
            VStack(spacing: 6) {
                HStack(alignment: .bottom, spacing: 6) {
                    TextField("继续追问或下达 Git 指令...", text: $chatInputText, axis: .vertical)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12))
                        .lineLimit(1...5)
                        .padding(6)
                        .background(Color(nsColor: .textBackgroundColor))
                        .overlay(
                            RoundedRectangle(cornerRadius: 6)
                                .stroke(Color.secondary.opacity(0.28), lineWidth: 1)
                        )
                        .onSubmit {
                            submitFollowUp()
                        }

                    Button {
                        submitFollowUp()
                    } label: {
                        Image(systemName: "arrow.up.circle.fill")
                            .font(.system(size: 20))
                            .foregroundStyle(canSendFollowUp ? Color.accentColor : Color.secondary.opacity(0.4))
                    }
                    .buttonStyle(.plain)
                    .disabled(!canSendFollowUp)
                    .help("发送消息并携带最新 Git 状态继续处理 (⏎)")
                }
            }
            .padding(8)
            .background(Color(nsColor: .controlBackgroundColor))
        }
    }

    private var canSendFollowUp: Bool {
        !appState.isAISessionOperating &&
        !chatInputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func submitFollowUp() {
        let text = chatInputText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !appState.isAISessionOperating else { return }
        chatInputText = ""
        appState.sendFollowUpAIMessage(text)
    }

    private func statusColor(for status: AISessionStatus) -> Color {
        switch status {
        case .running: return .blue
        case .awaitingChoice: return .orange
        case .resolved: return .green
        case .chat: return .accentColor
        case .failed: return .red
        }
    }

    @ViewBuilder
    private func statusBadge(_ status: AISessionStatus) -> some View {
        let color = statusColor(for: status)
        Text(status.displayLabel)
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 5)
            .padding(.vertical, 1.5)
            .background(color.opacity(0.14))
            .clipShape(Capsule())
    }
}

// MARK: - History Row Card

private struct AISessionHistoryRow: View {
    let summary: AISessionSummary
    let showRepoName: Bool
    let onOpen: () -> Void
    let onDelete: () -> Void

    @State private var isHovering = false

    private static let relativeFormatter: RelativeDateTimeFormatter = {
        let fmt = RelativeDateTimeFormatter()
        fmt.unitsStyle = .abbreviated
        return fmt
    }()

    private var badgeColor: Color {
        switch summary.status {
        case .running: return .blue
        case .awaitingChoice: return .orange
        case .resolved: return .green
        case .chat: return .accentColor
        case .failed: return .red
        }
    }

    var body: some View {
        Button(action: onOpen) {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 5) {
                    Image(systemName: summary.source.systemImage)
                        .font(.system(size: 10.5))
                        .foregroundStyle(badgeColor)

                    Text(summary.title)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)

                    if showRepoName {
                        Text(summary.repoName)
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1)
                            .background(Color.secondary.opacity(0.12))
                            .clipShape(RoundedRectangle(cornerRadius: 3))
                    }

                    Spacer()

                    Text(summary.status.displayLabel)
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(badgeColor)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(badgeColor.opacity(0.14))
                        .clipShape(Capsule())
                }

                Text(summary.lastOutcomeSummary)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)

                HStack {
                    Text(Self.relativeFormatter.localizedString(for: summary.updatedAt, relativeTo: Date()))
                        .font(.system(size: 10))
                        .foregroundStyle(.tertiary)
                    Spacer()
                    if isHovering {
                        Button(action: onDelete) {
                            Image(systemName: "trash")
                                .font(.system(size: 10))
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .help("删除此条记录")
                    }
                }
            }
            .padding(8)
            .background(
                RoundedRectangle(cornerRadius: 6)
                    .fill(isHovering ? Color.secondary.opacity(0.12) : Color(nsColor: .controlBackgroundColor))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 6)
                    .stroke(
                        summary.status == .awaitingChoice
                            ? Color.orange.opacity(0.45)
                            : Color.secondary.opacity(0.16),
                        lineWidth: 1
                    )
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            isHovering = hovering
        }
    }
}

// MARK: - Message Bubble + Single-Question Interactive Choice Card + Command Logs

private struct AIMessageBubbleView: View {
    @Environment(AppState.self) private var appState
    let sessionID: UUID
    let message: AISessionMessage

    @State private var showExecutionLogs: Bool = false

    var body: some View {
        VStack(alignment: message.role == .user ? .trailing : .leading, spacing: 6) {
            HStack(spacing: 4) {
                if message.role != .user {
                    Image(systemName: "sparkles")
                        .font(.system(size: 10))
                        .foregroundStyle(Color.accentColor)
                    Text("AI 助手")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                } else {
                    Spacer()
                    Text("你")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(.tertiary)
                }
            }

            if !message.content.isEmpty {
                Text(message.content)
                    .font(.system(size: 12))
                    .textSelection(.enabled)
                    .lineSpacing(2)
                    .padding(9)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: 7)
                            .fill(
                                message.role == .user
                                    ? Color.accentColor.opacity(0.14)
                                    : Color(nsColor: .controlBackgroundColor)
                            )
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 7)
                            .stroke(
                                message.role == .user
                                    ? Color.accentColor.opacity(0.25)
                                    : Color.secondary.opacity(0.18),
                                lineWidth: 1
                            )
                    )
            }

            // Interactive Single-Question Choice Card
            if let prompt = message.choicePrompt {
                AIChoicePromptCardView(
                    sessionID: sessionID,
                    messageID: message.id,
                    prompt: prompt
                )
            }

            // Inline Run Configuration Proposal Card
            if let proposal = message.runConfigProposal {
                AIRunConfigProposalCardView(
                    sessionID: sessionID,
                    messageID: message.id,
                    proposal: proposal
                )
            }

            // Executed Git Commands Disclosure
            if !message.executions.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Button {
                        withAnimation(.easeInOut(duration: 0.15)) {
                            showExecutionLogs.toggle()
                        }
                    } label: {
                        HStack(spacing: 5) {
                            let allOK = message.executions.allSatisfy(\.succeeded)
                            Image(systemName: allOK ? "checkmark.circle.fill" : "xmark.circle.fill")
                                .font(.system(size: 11))
                                .foregroundStyle(allOK ? .green : .red)
                            Text("已执行 \(message.executions.count) 条命令")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(.secondary)
                            Spacer()
                            Image(systemName: showExecutionLogs ? "chevron.up" : "chevron.down")
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundStyle(.tertiary)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(Color.secondary.opacity(0.08))
                        .clipShape(RoundedRectangle(cornerRadius: 5))
                    }
                    .buttonStyle(.plain)

                    if showExecutionLogs {
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(message.executions) { rec in
                                VStack(alignment: .leading, spacing: 3) {
                                    HStack {
                                        Text("$ \(rec.commandDisplay)")
                                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                            .foregroundStyle(rec.succeeded ? Color.primary : Color.red)
                                        Spacer()
                                        Text("exit \(rec.exitCode)")
                                            .font(.system(size: 10, design: .monospaced))
                                            .foregroundStyle(rec.succeeded ? .green : .red)
                                    }
                                    Text(rec.output)
                                        .font(.system(size: 10.5, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                        .textSelection(.enabled)
                                        .lineLimit(12)
                                }
                                .padding(7)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(Color(nsColor: .textBackgroundColor))
                                .clipShape(RoundedRectangle(cornerRadius: 5))
                            }
                        }
                    }
                }
            }
        }
    }
}

private struct AIChoicePromptCardView: View {
    @Environment(AppState.self) private var appState
    let sessionID: UUID
    let messageID: UUID
    let prompt: AIChoicePrompt

    @State private var expandedOptionID: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 5) {
                Image(systemName: prompt.isPending ? "questionmark.circle.fill" : "checkmark.seal.fill")
                    .foregroundStyle(prompt.isPending ? .orange : .green)
                    .font(.system(size: 12))
                Text(prompt.question)
                    .font(.system(size: 11.5, weight: .semibold))
            }

            if let resolved = prompt.resolvedSummary, !prompt.isPending {
                Text(resolved)
                    .font(.system(size: 11))
                    .foregroundStyle(.green)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.green.opacity(0.10))
                    .clipShape(RoundedRectangle(cornerRadius: 5))
            } else {
                ForEach(prompt.options) { option in
                    AIChoiceOptionItemView(
                        sessionID: sessionID,
                        messageID: messageID,
                        option: option,
                        isExpanded: expandedOptionID == option.id || (expandedOptionID == nil && prompt.options.first?.id == option.id && option.inputKind != .none),
                        onExpand: {
                            withAnimation(.easeInOut(duration: 0.12)) {
                                expandedOptionID = option.id
                            }
                        }
                    )
                }
            }
        }
        .padding(9)
        .background(
            RoundedRectangle(cornerRadius: 7)
                .fill(Color.orange.opacity(prompt.isPending ? 0.06 : 0.02))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 7)
                .stroke(
                    prompt.isPending ? Color.orange.opacity(0.35) : Color.green.opacity(0.25),
                    lineWidth: 1
                )
        )
    }
}

private struct AIChoiceOptionItemView: View {
    @Environment(AppState.self) private var appState
    let sessionID: UUID
    let messageID: UUID
    let option: AIChoiceOption
    let isExpanded: Bool
    let onExpand: () -> Void

    @State private var repoName: String = ""
    @State private var visibility: RemoteRepoVisibility = .private
    @State private var provider: RemoteHostingProvider = .github
    @State private var remoteURL: String = ""
    @State private var inlineToken: String = ""

    private var needsInlineToken: Bool {
        guard case .createRemoteRepo = option.inputKind else { return false }
        let cliReady = appState.hostingCapabilities[provider]?.isAuthenticated == true
        if cliReady { return false }
        switch provider {
        case .github: return appState.aiConfig.effectiveGitHubToken.isEmpty
        case .gitlab: return appState.aiConfig.effectiveGitLabToken.isEmpty
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            if option.inputKind == .none {
                // Direct single-click execution card
                Button {
                    appState.submitAIChoiceSelection(
                        sessionID: sessionID,
                        messageID: messageID,
                        option: option
                    )
                } label: {
                    optionHeaderLabel(trailingIcon: "play.fill")
                }
                .buttonStyle(.plain)
                .disabled(appState.isAISessionOperating)
            } else {
                // Expandable option card with inline minimal parameters
                Button(action: onExpand) {
                    optionHeaderLabel(trailingIcon: isExpanded ? "chevron.up" : "chevron.down")
                }
                .buttonStyle(.plain)

                if isExpanded {
                    Divider()
                    inlineFormContent
                }
            }
        }
        .padding(8)
        .background(Color(nsColor: .textBackgroundColor))
        .overlay(
            RoundedRectangle(cornerRadius: 6)
                .stroke(
                    option.isDestructive ? Color.red.opacity(0.4) : Color.secondary.opacity(0.22),
                    lineWidth: 1
                )
        )
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .onAppear {
            switch option.inputKind {
            case let .createRemoteRepo(defaultName, defaultVisibility, defaultProvider):
                if repoName.isEmpty { repoName = defaultName }
                visibility = defaultVisibility
                provider = defaultProvider
            case .existingRemoteURL, .none:
                break
            }
        }
    }

    @ViewBuilder
    private func optionHeaderLabel(trailingIcon: String) -> some View {
        HStack(alignment: .top, spacing: 6) {
            VStack(alignment: .leading, spacing: 2) {
                Text(option.title)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(option.isDestructive ? Color.red : Color.primary)
                if !option.subtitle.isEmpty {
                    Text(option.subtitle)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer()
            Image(systemName: trailingIcon)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(option.isDestructive ? Color.red : Color.accentColor)
                .padding(.top, 2)
        }
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private var inlineFormContent: some View {
        switch option.inputKind {
        case .none:
            EmptyView()

        case .createRemoteRepo:
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Picker("平台", selection: $provider) {
                        ForEach(RemoteHostingProvider.allCases) { p in
                            Text(p.displayName).tag(p)
                        }
                    }
                    .labelsHidden()
                    .controlSize(.small)
                    .frame(width: 90)

                    Picker("可见性", selection: $visibility) {
                        ForEach(RemoteRepoVisibility.allCases) { v in
                            Text(v == .private ? "私有" : "公开").tag(v)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .controlSize(.small)
                }

                TextField("仓库名称（如 my-repo 或 org/my-repo）", text: $repoName)
                    .textFieldStyle(.roundedBorder)
                    .controlSize(.small)

                if let cap = appState.hostingCapabilities[provider], cap.isAuthenticated {
                    HStack(spacing: 4) {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                            .font(.system(size: 10))
                        Text("将通过本机已登录的 \(provider.cliExecutableName) CLI 直接创建并推送")
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                    }
                } else if needsInlineToken {
                    SecureField("输入 \(provider.displayName) Personal Access Token（会自动保存）", text: $inlineToken)
                        .textFieldStyle(.roundedBorder)
                        .controlSize(.small)
                    Text("未检测到已登录的 \(provider.cliExecutableName) CLI，填入具备 repo 权限的 Token 即可直接调 API 创建。")
                        .font(.system(size: 10))
                        .foregroundStyle(.tertiary)
                }

                HStack {
                    Spacer()
                    Button("立即新建并推送") {
                        appState.submitAIChoiceSelection(
                            sessionID: sessionID,
                            messageID: messageID,
                            option: option,
                            repoNameInput: repoName,
                            visibilityInput: visibility,
                            providerInput: provider,
                            inlineTokenInput: inlineToken
                        )
                    }
                    .controlSize(.small)
                    .buttonStyle(.borderedProminent)
                    .disabled(
                        appState.isAISessionOperating ||
                        repoName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                        (needsInlineToken && inlineToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    )
                }
            }

        case let .existingRemoteURL(placeholder, _):
            VStack(alignment: .leading, spacing: 6) {
                TextField(placeholder, text: $remoteURL)
                    .textFieldStyle(.roundedBorder)
                    .controlSize(.small)
                    .font(.system(size: 11, design: .monospaced))
                    .onSubmit {
                        if !remoteURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            appState.submitAIChoiceSelection(
                                sessionID: sessionID,
                                messageID: messageID,
                                option: option,
                                remoteURLInput: remoteURL
                            )
                        }
                    }

                HStack {
                    Spacer()
                    Button("关联并推送") {
                        appState.submitAIChoiceSelection(
                            sessionID: sessionID,
                            messageID: messageID,
                            option: option,
                            remoteURLInput: remoteURL
                        )
                    }
                    .controlSize(.small)
                    .buttonStyle(.borderedProminent)
                    .disabled(
                        appState.isAISessionOperating ||
                        remoteURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    )
                }
            }
        }
    }
}

// MARK: - Inline Run Configuration Proposal Card

private struct AIRunConfigProposalCardView: View {
    @Environment(AppState.self) private var appState
    let sessionID: UUID
    let messageID: UUID
    let proposal: AIRunConfigProposal

    private var unappliedCount: Int {
        proposal.items.filter { $0.appliedAt == nil }.count
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 5) {
                Image(systemName: "play.square.stack")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Color.purple)
                Text("运行配置提案")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.primary)
                Spacer()
                Text("\(proposal.items.count) 项")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.secondary)
            }

            if !proposal.warnings.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(proposal.warnings, id: \.self) { warning in
                        HStack(alignment: .top, spacing: 4) {
                            Image(systemName: "exclamationmark.circle.fill")
                                .font(.system(size: 10))
                                .foregroundStyle(.orange)
                                .padding(.top, 1)
                            Text(warning)
                                .font(.system(size: 10.5))
                                .foregroundStyle(.orange)
                        }
                    }
                }
            }

            VStack(spacing: 8) {
                ForEach(proposal.items) { item in
                    proposalItemCard(item)
                }
            }

            if proposal.items.count > 1 && unappliedCount > 1 {
                HStack {
                    Spacer()
                    Button {
                        appState.applyAllProposedRunConfigurations(
                            sessionID: sessionID,
                            messageID: messageID
                        )
                    } label: {
                        Label("全部添加到运行配置 (\(unappliedCount))", systemImage: "checkmark.circle.fill")
                            .font(.system(size: 11, weight: .medium))
                    }
                    .controlSize(.small)
                    .buttonStyle(.borderedProminent)
                }
            }
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(Color.purple.opacity(0.05))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(Color.purple.opacity(0.24), lineWidth: 1)
        )
    }

    @ViewBuilder
    private func proposalItemCard(_ item: AIRunConfigProposalItem) -> some View {
        let cfg = item.configuration
        let isApplied = item.appliedAt != nil
        let isUpdate = item.action == .update

        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 5) {
                Text(item.action.displayLabel)
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(isUpdate ? .orange : .blue)
                    .padding(.horizontal, 4)
                    .padding(.vertical, 1)
                    .background((isUpdate ? Color.orange : Color.blue).opacity(0.14))
                    .clipShape(RoundedRectangle(cornerRadius: 3))

                Text(cfg.displayName)
                    .font(.system(size: 11.5, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.tail)

                Text(cfg.mode == .service ? "服务" : "一次性")
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(cfg.mode == .service ? Color.blue : Color.secondary)
                    .padding(.horizontal, 4)
                    .padding(.vertical, 0.5)
                    .background(Color.secondary.opacity(0.12))
                    .clipShape(RoundedRectangle(cornerRadius: 3))

                if let port = cfg.targetPort {
                    Text(":\(port)")
                        .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(.green)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 0.5)
                        .background(Color.green.opacity(0.12))
                        .clipShape(RoundedRectangle(cornerRadius: 3))
                }

                Spacer()

                if isApplied {
                    Label("已入库", systemImage: "checkmark.circle.fill")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.green)
                }
            }

            if !cfg.description.isEmpty {
                Text(cfg.description)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }

            // Concise diff summary when updating an existing configuration
            if let prev = item.previousConfiguration {
                let diffs = computeDiffLines(from: prev, to: cfg)
                if !diffs.isEmpty {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(diffs, id: \.self) { line in
                            Text("Δ \(line)")
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundStyle(.orange)
                                .lineLimit(1)
                        }
                    }
                    .padding(5)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.orange.opacity(0.08))
                    .clipShape(RoundedRectangle(cornerRadius: 4))
                }
            }

            // Steps preview
            VStack(alignment: .leading, spacing: 3) {
                ForEach(Array(cfg.effectiveSteps.enumerated()), id: \.element.id) { idx, step in
                    VStack(alignment: .leading, spacing: 1) {
                        HStack(spacing: 4) {
                            Text("\(idx + 1). \(step.displayName)")
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(.secondary)
                            if step.onFailure == .continue {
                                Text("失败继续")
                                    .font(.system(size: 9))
                                    .foregroundStyle(.orange)
                            }
                            if let timeout = step.timeoutSeconds {
                                Text("\(timeout)s")
                                    .font(.system(size: 9, design: .monospaced))
                                    .foregroundStyle(.tertiary)
                            }
                        }
                        Text("$ \(step.command)")
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(.primary)
                            .textSelection(.enabled)
                            .lineLimit(2)
                    }
                }
            }
            .padding(6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(nsColor: .textBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 4))

            // Safety risk warnings
            if !item.warnings.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(item.warnings) { warning in
                        let tint: Color = warning.level == .high ? .red : .orange
                        HStack(alignment: .top, spacing: 4) {
                            Image(systemName: warning.level == .high ? "exclamationmark.octagon.fill" : "exclamationmark.triangle.fill")
                                .font(.system(size: 10))
                                .foregroundStyle(tint)
                                .padding(.top, 1)
                            Text("[\(warning.level == .high ? "高危" : "注意")] \(warning.reason)")
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(tint)
                        }
                    }
                }
                .padding(5)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background((item.warnings.contains { $0.level == .high } ? Color.red : Color.orange).opacity(0.09))
                .clipShape(RoundedRectangle(cornerRadius: 4))
            }

            // Action Buttons
            HStack(spacing: 6) {
                if isApplied {
                    Button {
                        appState.runConfiguration(cfg)
                    } label: {
                        Label("立即运行", systemImage: "play.fill")
                            .font(.system(size: 10.5, weight: .medium))
                    }
                    .controlSize(.mini)
                    .buttonStyle(.borderedProminent)

                    Button("微调") {
                        appState.selectRunConfiguration(id: cfg.id)
                        appState.showRunConfigEditorSheet = true
                    }
                    .controlSize(.mini)
                    .buttonStyle(.bordered)
                } else {
                    Button(isUpdate ? "应用更新" : "添加到运行配置") {
                        appState.applyProposedRunConfiguration(
                            sessionID: sessionID,
                            messageID: messageID,
                            itemID: item.id,
                            runImmediately: false
                        )
                    }
                    .controlSize(.mini)
                    .buttonStyle(.borderedProminent)

                    Button(isUpdate ? "应用并运行" : "添加并立即运行") {
                        appState.applyProposedRunConfiguration(
                            sessionID: sessionID,
                            messageID: messageID,
                            itemID: item.id,
                            runImmediately: true
                        )
                    }
                    .controlSize(.mini)
                    .buttonStyle(.bordered)

                    Spacer(minLength: 2)

                    Button("微调") {
                        appState.editProposedRunConfiguration(
                            sessionID: sessionID,
                            messageID: messageID,
                            itemID: item.id
                        )
                    }
                    .controlSize(.mini)
                    .buttonStyle(.borderless)
                }
            }
        }
        .padding(8)
        .background(Color(nsColor: .controlBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .overlay(
            RoundedRectangle(cornerRadius: 6)
                .stroke(
                    item.warnings.contains { $0.level == .high }
                        ? Color.red.opacity(0.45)
                        : Color.secondary.opacity(0.18),
                    lineWidth: 1
                )
        )
    }

    private func computeDiffLines(from prev: RunConfiguration, to next: RunConfiguration) -> [String] {
        var diffs: [String] = []
        if prev.mode != next.mode {
            diffs.append("模式: \(prev.mode.displayName) → \(next.mode.displayName)")
        }
        if prev.targetPort != next.targetPort {
            let oldPort = prev.targetPort.map { ":\($0)" } ?? "无"
            let newPort = next.targetPort.map { ":\($0)" } ?? "无"
            diffs.append("端口: \(oldPort) → \(newPort)")
        }
        if prev.workingDirectory != next.workingDirectory {
            diffs.append("目录: \(prev.workingDirectory.isEmpty ? "." : prev.workingDirectory) → \(next.workingDirectory.isEmpty ? "." : next.workingDirectory)")
        }
        if prev.steps.count != next.steps.count {
            diffs.append("步骤数: \(prev.steps.count) → \(next.steps.count)")
        } else {
            for (idx, pair) in zip(prev.steps, next.steps).enumerated() where pair.0.command != pair.1.command {
                diffs.append("步骤 \(idx + 1): \(pair.0.command) → \(pair.1.command)")
            }
        }
        return diffs
    }
}
