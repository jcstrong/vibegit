import SwiftUI

struct RunConfigProposalSheet: View {
    @Environment(AppState.self) private var appState
    let proposal: AppState.PendingRunConfigProposal

    @State private var selectedIDs: Set<UUID> = []

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Header
            HStack(spacing: 8) {
                Image(systemName: "play.square.stack")
                    .font(.system(size: 16))
                    .foregroundStyle(Color.accentColor)
                VStack(alignment: .leading, spacing: 2) {
                    Text("运行配置提案")
                        .font(.headline)
                    Text("目标仓库：\(proposal.repoName)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 14)

            if let summary = proposal.summary, !summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Text(summary)
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 18)
                    .padding(.bottom, 10)
            }

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(proposal.configurations) { config in
                        let warnings = proposal.warningsByConfigID[config.id] ?? []
                        proposalCard(config: config, warnings: warnings)
                    }
                }
                .padding(16)
            }
            .frame(maxHeight: 380)

            Divider()

            HStack {
                Button("忽略") {
                    appState.dismissPendingRunConfigProposal()
                }
                .keyboardShortcut(.cancelAction)

                Spacer()

                Button("保存选中配置 (\(selectedIDs.count))") {
                    appState.confirmPendingRunConfigProposal(selectedIDs: selectedIDs)
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(selectedIDs.isEmpty)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
        }
        .frame(width: 560)
        .background(Color(nsColor: .windowBackgroundColor))
        .onAppear {
            selectedIDs = Set(proposal.configurations.map(\.id))
        }
    }

    @ViewBuilder
    private func proposalCard(config: RunConfiguration, warnings: [RunCommandRiskWarning]) -> some View {
        let isSelected = selectedIDs.contains(config.id)
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Toggle(isOn: Binding(
                    get: { isSelected },
                    set: { checked in
                        if checked {
                            selectedIDs.insert(config.id)
                        } else {
                            selectedIDs.remove(config.id)
                        }
                    }
                )) {
                    HStack(spacing: 6) {
                        Text(config.displayName)
                            .font(.system(size: 13, weight: .semibold))
                        Text(config.mode == .service ? "常驻服务" : "一次性")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(config.mode == .service ? .green : .blue)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background((config.mode == .service ? Color.green : Color.blue).opacity(0.14))
                            .clipShape(Capsule())
                        if let port = config.targetPort {
                            Text(":\(port)")
                                .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .toggleStyle(.checkbox)

                Spacer()
            }

            VStack(alignment: .leading, spacing: 4) {
                ForEach(config.steps) { step in
                    VStack(alignment: .leading, spacing: 2) {
                        if config.steps.count > 1 && !step.name.isEmpty {
                            Text(step.name)
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.secondary)
                        }
                        Text(step.command)
                            .font(.system(size: 11.5, design: .monospaced))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(6)
                    .background(Color(nsColor: .textBackgroundColor))
                    .clipShape(RoundedRectangle(cornerRadius: 4))
                }
            }

            if !warnings.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(warnings) { warning in
                        HStack(alignment: .top, spacing: 5) {
                            Image(systemName: warning.level == .high ? "exclamationmark.octagon.fill" : "exclamationmark.triangle.fill")
                                .font(.system(size: 11))
                                .foregroundStyle(warning.level == .high ? Color.red : Color.orange)
                                .padding(.top, 1)
                            Text(warning.reason)
                                .font(.system(size: 11.5))
                                .foregroundStyle(warning.level == .high ? Color.red : Color.orange)
                        }
                    }
                }
                .padding(6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background((warnings.contains(where: { $0.level == .high }) ? Color.red : Color.orange).opacity(0.1))
                .clipShape(RoundedRectangle(cornerRadius: 4))
            }
        }
        .padding(12)
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.6))
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(isSelected ? Color.accentColor.opacity(0.5) : Color.secondary.opacity(0.2), lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }
}
