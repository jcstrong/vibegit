import SwiftUI
import AppKit

struct CommitDetailView: View {
    let detail: CommitDetail?
    let isLoading: Bool

    @State private var copiedToast: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Text("提交详情")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)

                if let detail {
                    Text(detail.shortHash)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.tertiary)
                }

                Spacer()

                if let toast = copiedToast {
                    Text(toast)
                        .font(.caption2)
                        .foregroundStyle(.green)
                }

                if let detail {
                    Button {
                        copyToClipboard(detail.hash, toast: "已复制 Hash")
                    } label: {
                        Image(systemName: "number")
                            .font(.caption2)
                    }
                    .buttonStyle(.borderless)
                    .help("复制完整 Hash (\(detail.hash))")

                    Button {
                        copyToClipboard(detail.fullMessage, toast: "已复制提交信息")
                    } label: {
                        Label("复制信息", systemImage: "doc.on.doc")
                            .font(.caption2)
                    }
                    .buttonStyle(.borderless)
                    .help("复制完整多行提交信息")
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
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(.primary)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)

                        if !detail.body.isEmpty {
                            Text(detail.body)
                                .font(.system(size: 11.5, design: .monospaced))
                                .foregroundStyle(.primary.opacity(0.9))
                                .textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(6)
                                .background(Color(nsColor: .controlBackgroundColor).opacity(0.6))
                                .clipShape(RoundedRectangle(cornerRadius: 4))
                        }

                        Divider()

                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 4) {
                                Image(systemName: "person")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                Text(detail.authorEmail.isEmpty ? detail.author : "\(detail.author) <\(detail.authorEmail)>")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .textSelection(.enabled)
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                            }
                            HStack(spacing: 4) {
                                Image(systemName: "clock")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                Text(detail.dateISO)
                                    .font(.system(size: 10, design: .monospaced))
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
