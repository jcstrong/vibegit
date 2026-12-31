import SwiftUI

struct RunSidebarPanelView: View {
    @Environment(AppState.self) private var appState

    private var configs: [RunConfiguration] {
        appState.activeRunConfigurations
    }

    var body: some View {
        VStack(spacing: 0) {
            // Header
            HStack(spacing: 6) {
                Text("运行配置")
                    .font(XcodeTheme.panelHeader)
                    .lineLimit(1)

                Spacer()

                Button {
                    appState.redetectRunConfigurationsForActiveRepo()
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 11))
                }
                .buttonStyle(.borderless)
                .disabled(appState.activeRepo == nil)
                .help("重新扫描项目特征文件生成常用运行命令")

                Button {
                    appState.showRunConfigEditorSheet = true
                } label: {
                    Image(systemName: "slider.horizontal.3")
                        .font(.system(size: 11))
                }
                .buttonStyle(.borderless)
                .disabled(appState.activeRepo == nil)
                .help(appState.shortcutManager.tooltip("编辑运行配置...", for: .editRunConfigurations))

                Button {
                    appState.closeRunPanel()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10.5, weight: .semibold))
                }
                .buttonStyle(.borderless)
                .help("关闭运行窗口")
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Color(nsColor: .controlBackgroundColor))

            Divider()

            if appState.activeRepo == nil {
                VStack(spacing: 6) {
                    Spacer()
                    Text("请先选择仓库")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(nsColor: .textBackgroundColor))
            } else if configs.isEmpty {
                VStack(spacing: 10) {
                    Spacer()
                    Image(systemName: "play.square.stack")
                        .font(.title3)
                        .foregroundStyle(.tertiary)
                    Text("未检测到运行配置")
                        .font(XcodeTheme.sidebarSecondary)
                        .foregroundStyle(.secondary)
                    HStack(spacing: 8) {
                        Button("自动检测") {
                            appState.redetectRunConfigurationsForActiveRepo()
                        }
                        .controlSize(.small)
                        .buttonStyle(.bordered)

                        Button("新建配置") {
                            appState.showRunConfigEditorSheet = true
                        }
                        .controlSize(.small)
                        .buttonStyle(.borderedProminent)
                    }
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(nsColor: .textBackgroundColor))
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 6) {
                        ForEach(configs) { config in
                            runConfigCard(config)
                        }
                    }
                    .padding(8)
                }
                .background(Color(nsColor: .textBackgroundColor))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private func runConfigCard(_ config: RunConfiguration) -> some View {
        let isRunning = appState.isRunConfigurationRunning(config.id)
        let isSelected = appState.selectedRunConfiguration?.id == config.id
        let tab = appState.runTab(for: config.id)
        let stepCount = config.effectiveSteps.count

        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 5) {
                if isRunning {
                    Circle()
                        .fill(tab?.portStatus == .starting ? Color.orange : Color.green)
                        .frame(width: 7, height: 7)
                }

                Text(config.displayName)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.middle)

                if config.mode == .service {
                    metaBadge("服务", color: .blue)
                }

                if let port = config.targetPort {
                    metaBadge(":\(port)", color: isRunning ? .green : .secondary, mono: true)
                }

                if stepCount > 1 {
                    metaBadge("\(stepCount)步", color: .secondary)
                }

                if config.source == .detected {
                    metaBadge("自动", color: .secondary)
                } else if config.source == .agent {
                    metaBadge("Agent", color: .purple)
                }

                Spacer(minLength: 4)

                if isRunning {
                    Button {
                        appState.stopRunConfiguration(id: config.id)
                    } label: {
                        Label("停止", systemImage: "stop.fill")
                            .font(.system(size: 10.5, weight: .medium))
                    }
                    .controlSize(.mini)
                    .buttonStyle(.bordered)
                    .tint(.red)
                } else {
                    Button {
                        appState.runConfiguration(config)
                    } label: {
                        Label("运行", systemImage: "play.fill")
                            .font(.system(size: 10.5, weight: .medium))
                    }
                    .controlSize(.mini)
                    .buttonStyle(.borderedProminent)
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
        .padding(8)
        .background(
            RoundedRectangle(cornerRadius: 6)
                .fill(isSelected ? Color.accentColor.opacity(0.10) : Color(nsColor: .controlBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 6)
                .stroke(isSelected ? Color.accentColor.opacity(0.35) : Color.secondary.opacity(0.18), lineWidth: 1)
        )
        .contentShape(Rectangle())
        .onTapGesture {
            appState.selectRunConfiguration(id: config.id)
        }
    }

    private func metaBadge(_ text: String, color: Color, mono: Bool = false) -> some View {
        Text(text)
            .font(.system(size: 9.5, weight: .medium, design: mono ? .monospaced : .default))
            .foregroundStyle(color)
            .padding(.horizontal, 4)
            .padding(.vertical, 0.5)
            .background(color.opacity(0.12))
            .clipShape(RoundedRectangle(cornerRadius: 3))
    }
}
