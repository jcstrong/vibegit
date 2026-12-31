import SwiftUI

enum AgentActionButtonStyleKind: Sendable {
    case standard
    case errorAction
    case subtle
}

/// Reusable Agent action trigger button for Git surfaces across GitWish
/// (commit composer, conflict banner, error banner, error detail sheet).
struct AgentActionButton: View {
    let title: String
    let systemImage: String
    let isRunning: Bool
    let style: AgentActionButtonStyleKind
    let helpText: String
    var onCopyPrompt: (() -> Void)? = nil
    var onOpenSettings: (() -> Void)? = nil
    let action: () -> Void

    init(
        title: String = "Agent",
        systemImage: String = "sparkles",
        isRunning: Bool = false,
        style: AgentActionButtonStyleKind = .standard,
        helpText: String = "交给本地 Agent 处理",
        onCopyPrompt: (() -> Void)? = nil,
        onOpenSettings: (() -> Void)? = nil,
        action: @escaping () -> Void
    ) {
        self.title = title
        self.systemImage = systemImage
        self.isRunning = isRunning
        self.style = style
        self.helpText = helpText
        self.onCopyPrompt = onCopyPrompt
        self.onOpenSettings = onOpenSettings
        self.action = action
    }

    var body: some View {
        baseButton
            .contextMenu {
                if let onCopyPrompt {
                    Button {
                        onCopyPrompt()
                    } label: {
                        Label("复制 Prompt", systemImage: "doc.on.doc")
                    }
                }
                if let onOpenSettings {
                    Button {
                        onOpenSettings()
                    } label: {
                        Label("Agent 集成设置...", systemImage: "gearshape")
                    }
                }
            }
    }

    @ViewBuilder
    private var baseButton: some View {
        switch style {
        case .standard:
            Button(action: action) {
                buttonLabel
            }
            .font(XcodeTheme.toolbarControl)
            .controlSize(.small)
            .buttonStyle(.bordered)
            .help(isRunning ? "点击取消当前任务" : helpText)

        case .errorAction:
            Button(action: action) {
                HStack(spacing: 4) {
                    if isRunning {
                        ProgressView()
                            .controlSize(.mini)
                        Text("取消")
                            .font(.caption.weight(.semibold))
                    } else {
                        Image(systemName: systemImage)
                            .font(.caption2.weight(.semibold))
                        Text(title)
                            .font(.caption.weight(.semibold))
                    }
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 7)
                .padding(.vertical, 2.5)
                .background(
                    LinearGradient(
                        colors: [Color.accentColor, Color.purple.opacity(0.88)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
                .clipShape(RoundedRectangle(cornerRadius: 4))
            }
            .buttonStyle(.plain)
            .help(isRunning ? "点击取消正在执行的任务" : helpText)

        case .subtle:
            Button(action: action) {
                buttonLabel
            }
            .font(.caption)
            .controlSize(.mini)
            .buttonStyle(.borderless)
            .foregroundStyle(Color.accentColor)
            .help(isRunning ? "点击取消当前任务" : helpText)
        }
    }

    @ViewBuilder
    private var buttonLabel: some View {
        if isRunning {
            HStack(spacing: 4) {
                ProgressView()
                    .controlSize(.mini)
                Text("取消")
            }
        } else {
            Label(title, systemImage: systemImage)
        }
    }
}
