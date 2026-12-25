import SwiftUI
import AppKit
import SwiftTerm

struct TerminalPanelView: View {
    @Environment(AppState.self) private var appState
    var pane: TerminalPane = .overlay
    var title: String = "终端"
    var onClose: (() -> Void)? = nil

    private var repoKey: String {
        appState.activeTerminalRepoKey
    }

    private var tabs: [TerminalTab] {
        appState.terminalManager.tabs(for: repoKey, pane: pane)
    }

    private var selectedTab: TerminalTab? {
        appState.terminalManager.selectedTab(for: repoKey, pane: pane)
    }

    var body: some View {
        VStack(spacing: 0) {
            // Compact Header + Multi-Tab Bar
            HStack(spacing: 8) {
                Text(title)
                    .font(XcodeTheme.panelHeader)

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 4) {
                        ForEach(tabs) { tab in
                            TerminalTabPill(
                                tab: tab,
                                isSelected: tab.id == selectedTab?.id,
                                onSelect: {
                                    appState.selectTerminalTab(id: tab.id, pane: pane)
                                },
                                onStop: {
                                    if let configID = tab.runConfigID {
                                        appState.stopRunConfiguration(id: configID)
                                    }
                                },
                                onClose: {
                                    appState.closeTerminalTab(id: tab.id, pane: pane)
                                }
                            )
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Button {
                    appState.createNewTerminalTab(in: pane)
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 11, weight: .semibold))
                        .frame(width: 20, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .help("新建终端标签页")

                Text(appState.activeRepo?.name ?? "~")
                    .font(XcodeTheme.sidebarSecondary)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)

                if let onClose {
                    Button {
                        onClose()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 10.5, weight: .semibold))
                            .frame(width: 18, height: 18)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
                    .help(appState.shortcutManager.tooltip("关闭\(title)", for: .closeActivePanel))
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(Color(nsColor: .controlBackgroundColor))

            Divider()

            if let selectedTab {
                TerminalHostRepresentable(
                    terminalView: selectedTab.terminalView,
                    focusRequestToken: appState.terminalManager.focusRequestToken,
                    editorFontSize: appState.editorFontSize,
                    terminalManager: appState.terminalManager
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                VStack(spacing: 8) {
                    Spacer()
                    Text("当前没有打开的终端标签页")
                        .font(XcodeTheme.sidebarSecondary)
                        .foregroundStyle(.tertiary)
                    Button("新建终端") {
                        appState.createNewTerminalTab(in: pane)
                    }
                    .controlSize(.small)
                    .buttonStyle(.borderedProminent)
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(XcodeTheme.editorBackgroundColor)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct TerminalTabPill: View {
    let tab: TerminalTab
    let isSelected: Bool
    let onSelect: () -> Void
    let onStop: () -> Void
    let onClose: () -> Void

    @State private var isHovering = false

    var body: some View {
        HStack(spacing: 5) {
            Button(action: onSelect) {
                HStack(spacing: 4) {
                    tabIcon
                    Text(tab.title)
                        .font(.system(size: 11.5, weight: isSelected ? .medium : .regular))
                        .foregroundStyle(isSelected ? .primary : .secondary)
                        .lineLimit(1)
                        .frame(maxWidth: 140, alignment: .leading)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if tab.isRunTab && tab.isRunning && (isHovering || isSelected) {
                Button(action: onStop) {
                    Image(systemName: "stop.fill")
                        .font(.system(size: 8, weight: .semibold))
                        .foregroundStyle(.red)
                        .frame(width: 14, height: 14)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("停止运行")
            }

            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 8.5, weight: .semibold))
                    .foregroundStyle(isHovering || isSelected ? .secondary : .tertiary)
                    .frame(width: 14, height: 14)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("关闭标签页")
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background(
            RoundedRectangle(cornerRadius: 5)
                .fill(
                    isSelected
                        ? Color.accentColor.opacity(0.16)
                        : (isHovering ? Color.secondary.opacity(0.12) : Color.secondary.opacity(0.06))
                )
        )
        .overlay(
            RoundedRectangle(cornerRadius: 5)
                .stroke(
                    isSelected ? Color.accentColor.opacity(0.35) : Color.clear,
                    lineWidth: 1
                )
        )
        .onHover { hovering in
            isHovering = hovering
        }
    }

    @ViewBuilder
    private var tabIcon: some View {
        if tab.isRunTab {
            if tab.isRunning {
                Circle()
                    .fill(Color.green)
                    .frame(width: 7, height: 7)
            } else if tab.exitCode == 0 {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 10))
                    .foregroundStyle(.green)
            } else {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 10))
                    .foregroundStyle(tab.exitCode == nil ? Color.orange : Color.red)
            }
        } else {
            Image(systemName: "terminal")
                .font(.system(size: 10))
                .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
        }
    }
}

// MARK: - AppKit Host Container

private struct TerminalHostRepresentable: NSViewRepresentable {
    let terminalView: LocalProcessTerminalView
    let focusRequestToken: Int
    let editorFontSize: CGFloat
    let terminalManager: TerminalSessionManager

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> TerminalHostContainerView {
        let container = TerminalHostContainerView(frame: .zero)
        container.terminalManager = terminalManager
        container.editorFontSize = editorFontSize
        container.attach(terminalView: terminalView, requestFocus: true)
        context.coordinator.lastFocusToken = focusRequestToken
        return container
    }

    func updateNSView(_ nsView: TerminalHostContainerView, context: Context) {
        nsView.terminalManager = terminalManager
        nsView.editorFontSize = editorFontSize

        let tabChanged = nsView.currentTerminalView !== terminalView
        let focusRequested = context.coordinator.lastFocusToken != focusRequestToken
        context.coordinator.lastFocusToken = focusRequestToken

        if tabChanged {
            nsView.attach(terminalView: terminalView, requestFocus: true)
        } else if focusRequested {
            nsView.focusAttachedTerminal()
        }
    }

    @MainActor
    final class Coordinator {
        var lastFocusToken: Int = -1
    }
}

@MainActor
private final class TerminalHostContainerView: NSView {
    weak var currentTerminalView: LocalProcessTerminalView?
    weak var terminalManager: TerminalSessionManager?
    var editorFontSize: CGFloat = XcodeTheme.defaultCodeFontSize

    override var isFlipped: Bool { true }

    func attach(terminalView: LocalProcessTerminalView, requestFocus: Bool) {
        if currentTerminalView !== terminalView {
            for subview in subviews {
                subview.removeFromSuperview()
            }
            terminalView.frame = bounds
            terminalView.autoresizingMask = [.width, .height]
            addSubview(terminalView)
            currentTerminalView = terminalView
            applyCurrentAppearance(to: terminalView)
        }
        if requestFocus {
            focusAttachedTerminal()
        }
    }

    func focusAttachedTerminal() {
        guard let terminalView = currentTerminalView else { return }
        DispatchQueue.main.async { [weak self, weak terminalView] in
            guard let self, let terminalView, let window = self.window else { return }
            if window.firstResponder !== terminalView {
                window.makeFirstResponder(terminalView)
            }
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let terminalView = currentTerminalView, window != nil {
            applyCurrentAppearance(to: terminalView)
            focusAttachedTerminal()
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        if let terminalView = currentTerminalView {
            applyCurrentAppearance(to: terminalView)
        }
    }

    private func applyCurrentAppearance(to terminalView: LocalProcessTerminalView) {
        let isDark = XcodeTheme.isDarkAppearance(effectiveAppearance)
        terminalManager?.applyAppearance(to: terminalView, isDark: isDark, fontSize: editorFontSize)
    }
}
