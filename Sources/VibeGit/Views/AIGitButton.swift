import SwiftUI

enum AIGitButtonStyleKind: Sendable {
    case standard
    case errorAction
    case subtle
}

/// Reusable AI trigger button designed to be dropped into any Git surface across VibeGit
/// (error banners, commit composer, branch popovers, conflict files, commit log rows, diff hunks).
struct AIGitButton: View {
    let title: String
    let systemImage: String
    let isRunning: Bool
    let style: AIGitButtonStyleKind
    let helpText: String
    let action: () -> Void

    init(
        title: String = "AI",
        systemImage: String = AIPromptOperation.gitAgent.systemImage,
        isRunning: Bool = false,
        style: AIGitButtonStyleKind = .standard,
        helpText: String = "使用 AI 自动处理",
        action: @escaping () -> Void
    ) {
        self.title = title
        self.systemImage = systemImage
        self.isRunning = isRunning
        self.style = style
        self.helpText = helpText
        self.action = action
    }

    /// Convenience initializer bound directly to `AppState.triggerAIAction(_:)`.
    init(
        source: AIActionSource,
        appState: AppState,
        title: String = "AI",
        systemImage: String = AIPromptOperation.gitAgent.systemImage,
        style: AIGitButtonStyleKind = .standard,
        helpText: String? = nil
    ) {
        self.title = title
        self.systemImage = systemImage
        self.isRunning = appState.isAISessionOperating
        self.style = style
        self.helpText = helpText ?? "使用 AI 处理\(source.badgeTitle)"
        self.action = {
            appState.triggerAIAction(source)
        }
    }

    var body: some View {
        switch style {
        case .standard:
            Button(action: action) {
                buttonLabel
            }
            .font(XcodeTheme.toolbarControl)
            .controlSize(.small)
            .buttonStyle(.bordered)
            .help(isRunning ? "点击取消当前 AI 任务" : helpText)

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
            .help(isRunning ? "点击取消正在执行的 AI 修复" : helpText)

        case .subtle:
            Button(action: action) {
                buttonLabel
            }
            .font(.caption)
            .controlSize(.mini)
            .buttonStyle(.borderless)
            .foregroundStyle(Color.accentColor)
            .help(isRunning ? "点击取消当前 AI 任务" : helpText)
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
