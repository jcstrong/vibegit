import SwiftUI

struct RunConfigurationBarView: View {
    @Environment(AppState.self) private var appState
    @State private var showPopover = false
    @State private var isHoveringSelector = false

    private var selectedConfig: RunConfiguration? {
        appState.selectedRunConfiguration
    }

    private var selectedTab: TerminalTab? {
        guard let selected = selectedConfig else { return nil }
        return appState.runTab(for: selected.id)
    }

    private var isSelectedRunning: Bool {
        appState.isSelectedRunConfigurationRunning
    }

    private var canStop: Bool {
        appState.hasAnyRunningRunConfigurationInActiveRepo
    }

    private var statusDotColor: Color? {
        guard let tab = selectedTab else { return nil }
        switch tab.portStatus {
        case .listening:
            return .green
        case .starting:
            return tab.isRunning ? .orange : nil
        case .failed:
            return .red
        case .idle, .stopped:
            if tab.isRunning {
                return .green
            }
            if let code = tab.exitCode, code != 0 {
                return .red
            }
            return nil
        }
    }

    private var activePortLabel: String? {
        guard let config = selectedConfig, let port = config.targetPort else { return nil }
        if isSelectedRunning {
            return ":\(port)"
        }
        return nil
    }

    var body: some View {
        if appState.activeRepo != nil {
            HStack(spacing: 0) {
                // Left: Configuration Selector
                Button {
                    showPopover.toggle()
                } label: {
                    HStack(spacing: 5) {
                        if let dotColor = statusDotColor {
                            Circle()
                                .fill(dotColor)
                                .frame(width: 6.5, height: 6.5)
                        } else {
                            Image(systemName: selectedConfig?.mode == .service ? "server.rack" : "play.square")
                                .font(.system(size: 11))
                                .foregroundStyle(selectedConfig == nil ? Color.secondary : XcodeTheme.brandAccent)
                        }

                        Text(selectedConfig?.displayName ?? "运行配置")
                            .font(XcodeTheme.toolbarControl)
                            .foregroundStyle(selectedConfig == nil ? .secondary : .primary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .frame(maxWidth: 148, alignment: .leading)

                        if let portLabel = activePortLabel {
                            Text(portLabel)
                                .font(.system(size: 10, weight: .medium, design: .monospaced))
                                .foregroundStyle(statusDotColor == .green ? Color.green : Color.secondary)
                        }

                        Image(systemName: "chevron.down")
                            .font(.system(size: 8.5, weight: .semibold))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(isHoveringSelector || showPopover ? XcodeTheme.controlHoverFill : Color.clear)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { hovering in
                    isHoveringSelector = hovering
                }
                .help(
                    selectedConfig.map { cfg in
                        var lines = [cfg.displayName, cfg.commandSummary]
                        if let port = cfg.targetPort {
                            lines.append("端口: :\(port)")
                        }
                        lines.append("点击切换或编辑运行配置")
                        return lines.joined(separator: "\n")
                    } ?? "点击选择或添加运行配置"
                )
                .popover(isPresented: $showPopover, arrowEdge: .bottom) {
                    RunConfigurationPopoverView(isPresented: $showPopover)
                        .environment(appState)
                }

                Divider()
                    .frame(height: 14)

                // Middle: Run / Restart
                Button {
                    appState.runSelectedConfiguration()
                } label: {
                    Image(systemName: isSelectedRunning ? "arrow.clockwise" : "play.fill")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(Color.green)
                        .frame(width: 24, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(
                    selectedConfig.map {
                        appState.shortcutManager.tooltip(
                            isSelectedRunning ? "重启 \($0.displayName)" : "运行 \($0.displayName)",
                            for: .runSelected
                        )
                    } ?? appState.shortcutManager.tooltip("添加并运行配置", for: .runSelected)
                )

                Divider()
                    .frame(height: 14)

                // Right: Stop
                Button {
                    appState.stopSelectedRunConfiguration()
                } label: {
                    Image(systemName: "stop.fill")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(canStop ? Color.red : Color.secondary.opacity(0.45))
                        .frame(width: 24, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!canStop)
                .help(canStop ? appState.shortcutManager.tooltip("停止运行", for: .stopSelected) : "当前没有正在运行的进程")
            }
            .background(
                RoundedRectangle(cornerRadius: XcodeTheme.controlCornerRadius, style: .continuous)
                    .fill(XcodeTheme.islandSurface.opacity(0.75))
            )
            .overlay(
                RoundedRectangle(cornerRadius: XcodeTheme.controlCornerRadius, style: .continuous)
                    .strokeBorder(showPopover ? XcodeTheme.selectionBorder : XcodeTheme.controlBorder, lineWidth: 1)
            )
            .clipShape(RoundedRectangle(cornerRadius: XcodeTheme.controlCornerRadius, style: .continuous))
            .fixedSize()
        }
    }
}

private struct RunConfigurationPopoverView: View {
    @Environment(AppState.self) private var appState
    @Binding var isPresented: Bool
    @State private var hoveredID: UUID?

    private var configs: [RunConfiguration] {
        appState.activeRunConfigurations
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("运行配置")
                    .font(XcodeTheme.panelHeader)
                Spacer()
                Button {
                    isPresented = false
                    appState.discoverRunConfigurationsWithAgent()
                } label: {
                    Label("Agent 扫描", systemImage: "sparkles")
                        .font(XcodeTheme.sidebarSecondary)
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
                .help("调用 Agent 扫描项目并推荐常用运行配置")

                Button {
                    appState.redetectRunConfigurationsForActiveRepo()
                } label: {
                    Label("自动检测", systemImage: "arrow.clockwise")
                        .font(XcodeTheme.sidebarSecondary)
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
                .help("重新扫描项目特征文件生成常用运行命令")
            }

            Divider()

            if configs.isEmpty {
                VStack(spacing: 6) {
                    Spacer()
                    Image(systemName: "play.square.stack")
                        .font(.title3)
                        .foregroundStyle(.tertiary)
                    Text("未检测到运行配置，可手动新建")
                        .font(XcodeTheme.sidebarSecondary)
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .frame(maxWidth: .infinity)
                .frame(height: 100)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 3) {
                        ForEach(configs) { config in
                            configRow(config)
                        }
                    }
                }
                .frame(maxHeight: 280)
            }

            Divider()

            HStack {
                Button {
                    isPresented = false
                    appState.showRunConfigEditorSheet = true
                } label: {
                    Label("编辑运行配置...", systemImage: "slider.horizontal.3")
                        .font(XcodeTheme.toolbarControl)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Spacer()

                Text(
                    "\(appState.shortcutManager.displayString(for: .runSelected)) 运行 · " +
                    "\(appState.shortcutManager.displayString(for: .stopSelected)) 停止"
                )
                .font(XcodeTheme.sidebarSecondary)
                .foregroundStyle(.tertiary)
            }
        }
        .padding(12)
        .frame(width: 340)
    }

    @ViewBuilder
    private func configRow(_ config: RunConfiguration) -> some View {
        let isSelected = appState.selectedRunConfiguration?.id == config.id
        let isRunning = appState.isRunConfigurationRunning(config.id)
        let tab = appState.runTab(for: config.id)
        let isHovered = hoveredID == config.id
        let stepCount = config.effectiveSteps.count

        HStack(spacing: 7) {
            Image(systemName: isSelected ? "checkmark" : "")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(Color.accentColor)
                .frame(width: 12)

            if isRunning {
                Circle()
                    .fill(tab?.portStatus == .starting ? Color.orange : Color.green)
                    .frame(width: 7, height: 7)
            }

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Text(config.displayName)
                        .font(XcodeTheme.sidebarPrimary)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .truncationMode(.middle)

                    if config.mode == .service {
                        badge("服务", color: .blue)
                    }

                    if let port = config.targetPort {
                        badge(":\(port)", color: isRunning ? .green : .secondary, mono: true)
                    }

                    if stepCount > 1 {
                        badge("\(stepCount)步", color: .secondary)
                    }

                    if config.source == .detected {
                        badge("自动", color: .secondary)
                    } else if config.source == .agent {
                        badge("Agent", color: .purple)
                    }
                }

                HStack(spacing: 6) {
                    Text(config.commandSummary)
                        .font(XcodeTheme.monoBadge)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)

                    let dir = config.workingDirectory.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !dir.isEmpty && dir != "." {
                        Text("[\(dir)]")
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                    }
                }
            }

            Spacer(minLength: 4)

            if isHovered || isRunning {
                if isRunning {
                    Button {
                        appState.stopRunConfiguration(id: config.id)
                    } label: {
                        Image(systemName: "stop.fill")
                            .font(.system(size: 10))
                            .foregroundStyle(.red)
                            .frame(width: 20, height: 20)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("停止")
                } else {
                    Button {
                        isPresented = false
                        appState.runConfiguration(config)
                    } label: {
                        Image(systemName: "play.fill")
                            .font(.system(size: 10))
                            .foregroundStyle(.green)
                            .frame(width: 20, height: 20)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("运行")
                }
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(
            RoundedRectangle(cornerRadius: 5)
                .fill(isSelected ? Color.accentColor.opacity(0.14) : (isHovered ? Color.secondary.opacity(0.10) : Color.clear))
        )
        .contentShape(Rectangle())
        .onHover { hovering in
            if hovering {
                hoveredID = config.id
            } else if hoveredID == config.id {
                hoveredID = nil
            }
        }
        .onTapGesture {
            appState.selectRunConfiguration(id: config.id)
            isPresented = false
        }
    }

    private func badge(_ text: String, color: Color, mono: Bool = false) -> some View {
        Text(text)
            .font(.system(size: 9.5, weight: .medium, design: mono ? .monospaced : .default))
            .foregroundStyle(color)
            .padding(.horizontal, 4)
            .padding(.vertical, 0.5)
            .background(color.opacity(0.12))
            .clipShape(RoundedRectangle(cornerRadius: 3))
    }
}
