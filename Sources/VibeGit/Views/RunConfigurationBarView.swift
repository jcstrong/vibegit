import SwiftUI

struct RunConfigurationBarView: View {
    @Environment(AppState.self) private var appState
    @State private var showPopover = false
    @State private var isHoveringSelector = false

    private var selectedConfig: RunConfiguration? {
        appState.selectedRunConfiguration
    }

    private var isSelectedRunning: Bool {
        appState.isSelectedRunConfigurationRunning
    }

    private var canStop: Bool {
        appState.hasAnyRunningRunConfigurationInActiveRepo
    }

    var body: some View {
        if appState.activeRepo != nil {
            HStack(spacing: 0) {
                // Left: Configuration Selector
                Button {
                    showPopover.toggle()
                } label: {
                    HStack(spacing: 5) {
                        if isSelectedRunning {
                            Circle()
                                .fill(Color.green)
                                .frame(width: 7, height: 7)
                        } else {
                            Image(systemName: "play.square")
                                .font(.system(size: 11))
                                .foregroundStyle(selectedConfig == nil ? Color.secondary : Color.accentColor)
                        }

                        Text(selectedConfig?.displayName ?? "添加运行配置")
                            .font(XcodeTheme.toolbarControl)
                            .foregroundStyle(selectedConfig == nil ? .secondary : .primary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .frame(maxWidth: 160, alignment: .leading)

                        Image(systemName: "chevron.down")
                            .font(.system(size: 8.5, weight: .semibold))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(isHoveringSelector || showPopover ? Color.secondary.opacity(0.14) : Color.clear)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { hovering in
                    isHoveringSelector = hovering
                }
                .help(
                    selectedConfig.map { "\($0.displayName)\n命令: \($0.command)\n点击切换或编辑运行配置" }
                        ?? "点击选择或添加运行配置"
                )
                .popover(isPresented: $showPopover, arrowEdge: .bottom) {
                    RunConfigurationPopoverView(isPresented: $showPopover)
                        .environment(appState)
                }

                Divider()
                    .frame(height: 14)

                // Middle: Run / Rerun
                Button {
                    appState.runSelectedConfiguration()
                } label: {
                    Image(systemName: isSelectedRunning ? "arrow.clockwise" : "play.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color.green)
                        .frame(width: 24, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(
                    selectedConfig.map {
                        appState.shortcutManager.tooltip(
                            isSelectedRunning ? "重新运行 \($0.displayName)" : "运行 \($0.displayName)",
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
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(canStop ? Color.red : Color.secondary.opacity(0.45))
                        .frame(width: 24, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!canStop)
                .help(canStop ? appState.shortcutManager.tooltip("停止运行", for: .stopSelected) : "当前没有正在运行的进程")
            }
            .background(
                RoundedRectangle(cornerRadius: 6)
                    .fill(Color.secondary.opacity(0.08))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 6)
                    .stroke(Color.secondary.opacity(0.22), lineWidth: 1)
            )
            .clipShape(RoundedRectangle(cornerRadius: 6))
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
                .frame(maxHeight: 260)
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
        .frame(width: 320)
    }

    @ViewBuilder
    private func configRow(_ config: RunConfiguration) -> some View {
        let isSelected = appState.selectedRunConfiguration?.id == config.id
        let isRunning = appState.isRunConfigurationRunning(config.id)
        let isHovered = hoveredID == config.id

        HStack(spacing: 7) {
            Image(systemName: isSelected ? "checkmark" : "")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(Color.accentColor)
                .frame(width: 12)

            if isRunning {
                Circle()
                    .fill(Color.green)
                    .frame(width: 7, height: 7)
            }

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Text(config.displayName)
                        .font(XcodeTheme.sidebarPrimary)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .truncationMode(.middle)

                    if config.source == .detected {
                        Text("自动")
                            .font(.system(size: 9.5, weight: .medium))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 0.5)
                            .background(Color.secondary.opacity(0.14))
                            .clipShape(RoundedRectangle(cornerRadius: 3))
                    }
                }

                HStack(spacing: 6) {
                    Text(config.command)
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
}
