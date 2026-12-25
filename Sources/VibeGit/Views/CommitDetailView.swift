import SwiftUI
import AppKit

struct CommitDetailView: View {
    let detail: CommitDetail?
    let isLoading: Bool
    var onCherryPick: ((CommitDetail, Bool) -> Void)? = nil
    var onClose: (() -> Void)? = nil

    @State private var copiedToast: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Text("提交详情")
                    .font(XcodeTheme.panelHeader)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)

                if let detail {
                    Text(detail.shortHash)
                        .font(XcodeTheme.monoBadge)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .background(XcodeTheme.controlFill)
                        .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }

                Spacer(minLength: 4)

                if let toast = copiedToast {
                    Text(toast)
                        .font(XcodeTheme.sidebarSecondary)
                        .foregroundStyle(XcodeTheme.brandAccent)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }

                if let detail {
                    IslandIconButton(
                        systemImage: "number",
                        helpText: "复制完整 Hash (\(detail.hash))"
                    ) {
                        copyToClipboard(detail.hash, toast: "已复制 Hash")
                    }

                    IslandIconButton(
                        systemImage: "doc.on.doc",
                        label: "复制",
                        helpText: "复制完整多行提交信息"
                    ) {
                        copyToClipboard(detail.fullMessage, toast: "已复制信息")
                    }

                    if let onCherryPick {
                        Menu {
                            Button("Cherry-Pick 到当前分支") {
                                onCherryPick(detail, false)
                            }
                            Button("仅应用更改（--no-commit）") {
                                onCherryPick(detail, true)
                            }
                        } label: {
                            Image(systemName: "arrow.triangle.branch")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 4)
                                .background(
                                    RoundedRectangle(cornerRadius: XcodeTheme.controlCornerRadius, style: .continuous)
                                        .fill(XcodeTheme.controlFill)
                                )
                        }
                        .menuStyle(.borderlessButton)
                        .menuIndicator(.hidden)
                        .fixedSize()
                        .instantTooltip("Cherry-Pick 到当前分支")
                    }
                }

                if let onClose {
                    IslandIconButton(
                        systemImage: "xmark",
                        helpText: "收起提交详情"
                    ) {
                        onClose()
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(XcodeTheme.islandHeaderSurface)

            IslandDivider()

            if isLoading {
                HStack {
                    Spacer()
                    ProgressView()
                        .controlSize(.small)
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(XcodeTheme.islandSurface)
            } else if let detail {
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        // Full multiline commit message (never truncated, selectable)
                        Text(detail.subject)
                            .font(XcodeTheme.commitDetailSubject)
                            .foregroundStyle(.primary)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)

                        if !detail.body.isEmpty {
                            Text(detail.body)
                                .font(XcodeTheme.commitDetailBody)
                                .lineSpacing(3.5)
                                .foregroundStyle(.primary.opacity(0.9))
                                .textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(10)
                                .background(XcodeTheme.controlFill)
                                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                        }

                        IslandDivider()

                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 6) {
                                Image(systemName: "person")
                                    .font(XcodeTheme.commitDetailMeta)
                                    .foregroundStyle(.secondary)
                                Text(detail.authorEmail.isEmpty ? detail.author : "\(detail.author) <\(detail.authorEmail)>")
                                    .font(XcodeTheme.commitDetailMeta)
                                    .foregroundStyle(.secondary)
                                    .textSelection(.enabled)
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                            }
                            HStack(spacing: 6) {
                                Image(systemName: "clock")
                                    .font(XcodeTheme.commitDetailMeta)
                                    .foregroundStyle(.secondary)
                                Text(detail.dateISO)
                                    .font(XcodeTheme.commitDetailMetaMono)
                                    .foregroundStyle(.secondary)
                                    .textSelection(.enabled)
                            }
                        }
                    }
                    .padding(12)
                }
                .background(XcodeTheme.islandSurface)
            } else {
                VStack(spacing: 8) {
                    Spacer()
                    Image(systemName: "doc.text.magnifyingglass")
                        .font(.system(size: 20, weight: .light))
                        .foregroundStyle(.tertiary)
                    Text("选择一条提交查看完整详情")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(XcodeTheme.islandSurface)
            }
        }
    }

    private func copyToClipboard(_ text: String, toast: String) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
        copiedToast = toast
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.5))
            if copiedToast == toast {
                copiedToast = nil
            }
        }
    }
}
