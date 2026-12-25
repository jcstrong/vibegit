import SwiftUI

struct ActivityBarView: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        VStack(spacing: 6) {
            // 1. 文件浏览器
            ActivityIconButton(
                systemImage: "doc.text",
                isActive: appState.activeSidebarTab == .files,
                tooltip: "文件浏览器"
            ) {
                appState.selectSidebarTab(.files)
            }

            // 2. 搜索 (VS Code 风格全局搜索与替换)
            ActivityIconButton(
                systemImage: "magnifyingglass",
                isActive: appState.activeSidebarTab == .search,
                tooltip: "搜索"
            ) {
                appState.selectSidebarTab(.search)
            }

            // 3. Git 源代码管理 (a1 + a2 + b1)
            ActivityIconButton(
                systemImage: "arrow.triangle.branch",
                isActive: appState.activeSidebarTab == .git,
                badgeCount: appState.workingChanges.count,
                tooltip: "Git 源代码管理 (a1 + a2 + b1)"
            ) {
                appState.selectSidebarTab(.git)
            }

            // 3. 终端 (覆盖 Diff 编辑器区域)
            ActivityIconButton(
                systemImage: "terminal",
                isActive: appState.showTerminalOverlay,
                tooltip: appState.shortcutManager.tooltip("显示/隐藏终端（覆盖 Diff 编辑器区域）", for: .toggleTerminal)
            ) {
                appState.toggleTerminalOverlay()
            }

            // 4. 运行 (打开在 b1 位置，并在 b2+b3 位置自动打开新运行终端)
            ActivityIconButton(
                systemImage: "play.fill",
                isActive: appState.isRunPanelVisible,
                statusDotColor: appState.hasAnyRunningRunConfigurationInActiveRepo ? .green : nil,
                tooltip: "显示/隐藏运行配置（位于 b1 位置，并在右侧打开运行终端）"
            ) {
                appState.toggleRunPanel()
            }

            // 5. AI Git 助手
            ActivityIconButton(
                systemImage: AIPromptOperation.gitAgent.systemImage,
                isActive: appState.activeSidebarTab == .ai,
                isLoading: appState.isAISessionOperating,
                statusDotColor: appState.pendingChoiceSessionCount > 0 ? .orange : nil,
                tooltip: appState.shortcutManager.tooltip("AI Git 助手", for: .toggleAIDrawer)
            ) {
                appState.selectSidebarTab(.ai)
            }

            Spacer()

            // 底部: 设置
            ActivityIconButton(
                systemImage: "gearshape",
                isActive: appState.showAISettingsSheet,
                tooltip: appState.shortcutManager.tooltip("设置（快捷键、外部编辑器与 AI 配置）", for: .openSettings)
            ) {
                appState.openSettings(tab: .general)
            }
        }
        .padding(.vertical, 6)
        .padding(.horizontal, 5)
        .frame(width: 46)
        .frame(maxHeight: .infinity)
        .background(XcodeTheme.canvasBackground)
    }
}

private struct ActivityIconButton: View {
    let systemImage: String
    let isActive: Bool
    var badgeCount: Int = 0
    var isLoading: Bool = false
    var statusDotColor: Color? = nil
    let tooltip: String
    let action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            ZStack {
                if isLoading {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Image(systemName: systemImage)
                        .font(.system(size: 15.5, weight: isActive ? .semibold : .regular))
                        .foregroundStyle(isActive ? XcodeTheme.brandAccent : (isHovering ? Color.primary : Color.secondary))
                }

                if badgeCount > 0 {
                    Text(badgeCount > 99 ? "99+" : "\(badgeCount)")
                        .font(.system(size: 9, weight: .bold, design: .monospaced))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .background(XcodeTheme.brandAccent)
                        .clipShape(Capsule())
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                        .padding(.trailing, 2)
                        .padding(.bottom, 2)
                } else if let statusDotColor {
                    Circle()
                        .fill(statusDotColor)
                        .frame(width: 6.5, height: 6.5)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                        .padding(.top, 5)
                        .padding(.trailing, 5)
                }
            }
            .frame(width: 36, height: 34)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isActive ? XcodeTheme.selectionFill : (isHovering ? XcodeTheme.controlHoverFill : Color.clear))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(isActive ? XcodeTheme.selectionBorder : Color.clear, lineWidth: 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            isHovering = hovering
        }
        .help(tooltip)
    }
}
