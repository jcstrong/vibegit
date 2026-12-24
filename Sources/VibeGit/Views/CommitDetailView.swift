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
                    .foregroundStyle(.secondary)

                if let detail {
                    Text(detail.shortHash)
                        .font(XcodeTheme.monoBadge)
                        .foregroundStyle(.tertiary)
                }

                Spacer()

                if let toast = copiedToast {
                    Text(toast)
                        .font(XcodeTheme.sidebarSecondary)
                        .foregroundStyle(.green)
                }

                if let detail {
                    Button {
                        copyToClipboard(detail.hash, toast: "已复制 Hash")
                    } label: {
                        Image(systemName: "number")
                            .font(XcodeTheme.sidebarSecondary)
                    }
                    .buttonStyle(.borderless)
                    .help("复制完整 Hash (\(detail.hash))")

                    Button {
                        copyToClipboard(detail.fullMessage, toast: "已复制提交信息")
                    } label: {
                        Label("复制信息", systemImage: "doc.on.doc")
                            .font(XcodeTheme.sidebarSecondary)
                    }
                    .buttonStyle(.borderless)
                    .help("复制完整多行提交信息")

                    if let onCherryPick {
                        Menu {
                            Button("Cherry-Pick 到当前分支") {
                                onCherryPick(detail, false)
                            }
                            Button("仅应用更改（--no-commit）") {
                                onCherryPick(detail, true)
                            }
                        } label: {
                            Label("Cherry-Pick", systemImage: "arrow.triangle.branch")
                                .font(XcodeTheme.sidebarSecondary)
                        }
                        .menuStyle(.borderlessButton)
                        .fixedSize()
                        .help("将此提交 Cherry-Pick 到当前分支")
                    }
                }

                if let onClose {
                    Button {
                        onClose()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.borderless)
                    .help("收起提交详情 (b2 + b3)")
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(Color(nsColor: .controlBackgroundColor))

            Divider()

            if isLoading {
                HStack {
                    Spacer()
                    ProgressView()
                        .controlSize(.small)
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let detail {
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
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
                                .padding(8)
                                .background(Color(nsColor: .controlBackgroundColor).opacity(0.6))
                                .clipShape(RoundedRectangle(cornerRadius: 4))
                        }

                        Divider()

                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 5) {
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
                            HStack(spacing: 5) {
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
                    .padding(8)
                }
                .background(Color(nsColor: .textBackgroundColor))
            } else {
                VStack {
                    Spacer()
                    Text("选择一条提交查看完整多行提交信息")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(nsColor: .textBackgroundColor))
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
