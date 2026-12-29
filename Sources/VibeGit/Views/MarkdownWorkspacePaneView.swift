import SwiftUI
import AppKit
import WebKit

/// Renders a Markdown document using the window-scoped `MarkdownWebHost` (`WKWebView`),
/// wiring click-to-edit `<textarea>` blocks, task checkbox toggles, TOC anchoring,
/// clipboard image paste, and `InFileFindBarView` search highlighting.
struct MarkdownWorkspacePaneView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.colorScheme) private var colorScheme

    let filePath: String
    let isEditable: Bool

    private var isDark: Bool {
        colorScheme == .dark
    }

    var body: some View {
        VStack(spacing: 0) {
            if appState.externalDiskConflictPath == filePath {
                externalConflictBanner
                Divider()
            }

            MarkdownWebViewContainer(
                host: appState.markdownWebHost,
                allowRemoteImages: appState.markdownAllowRemoteImages
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .onAppear {
            wireCallbacks()
            pushDocumentToHost(resetHistory: true)
            applyPendingAnchorIfNeeded()
        }
        .onChange(of: filePath) { _, _ in
            wireCallbacks()
            pushDocumentToHost(resetHistory: true)
            applyPendingAnchorIfNeeded()
        }
        .onChange(of: appState.markdownDocumentSyncToken) { _, _ in
            pushDocumentToHost(resetHistory: false)
        }
        .onChange(of: appState.diffResult) { _, _ in
            pushDocumentToHost(resetHistory: false)
        }
        .onChange(of: colorScheme) { _, _ in
            appState.markdownWebHost.updateTheme(isDark: isDark, fontSize: appState.editorFontSize)
        }
        .onChange(of: appState.editorFontSize) { _, newSize in
            appState.markdownWebHost.updateTheme(isDark: isDark, fontSize: newSize)
        }
        .onChange(of: appState.markdownPendingAnchorToken) { _, _ in
            applyPendingAnchorIfNeeded()
        }
        .onChange(of: appState.lineJumpToken) { _, _ in
            if appState.diffDisplayMode == .rendered {
                appState.markdownWebHost.scrollToLine(appState.lineJumpLine)
            }
        }
        .onChange(of: appState.inFileFindState.isPresented) { _, presented in
            if presented {
                syncFindToWebView()
            } else {
                appState.markdownWebHost.updateFind(
                    query: "",
                    isCaseSensitive: false,
                    isWholeWord: false,
                    isRegex: false,
                    activeIndex: 0
                )
            }
        }
        .onChange(of: appState.inFileFindState.query) { _, _ in
            syncFindToWebView()
        }
        .onChange(of: appState.inFileFindState.isCaseSensitive) { _, _ in
            syncFindToWebView()
        }
        .onChange(of: appState.inFileFindState.isWholeWord) { _, _ in
            syncFindToWebView()
        }
        .onChange(of: appState.inFileFindState.isRegex) { _, _ in
            syncFindToWebView()
        }
        .onChange(of: appState.inFileFindState.currentMatchIndex) { _, _ in
            syncFindToWebView()
        }
    }

    private var externalConflictBanner: some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            Text("外部进程修改了 \(filePath)，与你本地未保存的编辑存在重叠。")
                .font(.caption)
                .foregroundStyle(.primary)
                .lineLimit(1)
            Spacer()
            if appState.isActiveDiffContext {
                Button("查看对比") {
                    appState.setUserDiffDisplayMode(.sideBySide)
                }
                .controlSize(.small)
            }
            Button("保留本地并保存") {
                Task { await appState.saveEditedRightContent(forceOverwrite: true) }
            }
            .controlSize(.small)
            Button("重新加载磁盘") {
                Task { await appState.reloadCurrentFileFromDisk() }
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(Color.orange.opacity(0.14))
    }

    private func wireCallbacks() {
        var cbs = MarkdownWebHost.Callbacks()
        cbs.onOpenBlock = { [weak appState] _, startLine, endLine in
            guard let appState else {
                return MarkdownDocumentSession.BlockEditPayload(rawText: "", prefersTabIndent: false)
            }
            return appState.markdownSession.rawBlockPayload(startLine: startLine, endLine: endLine)
        }
        cbs.onDraftChanged = { [weak appState] startLine, endLine, text in
            appState?.updateMarkdownBlockDraft(startLine: startLine, endLine: endLine, draftText: text)
        }
        cbs.onCommitBlock = { [weak appState] startLine, endLine, text in
            appState?.commitMarkdownBlockEdit(startLine: startLine, endLine: endLine, newText: text)
        }
        cbs.onToggleTask = { [weak appState] line in
            appState?.toggleMarkdownTaskCheckbox(atLine: line)
        }
        cbs.onOpenExternalLink = { url in
            NSWorkspace.shared.open(url)
        }
        cbs.onOpenRepoLink = { [weak appState] relativePath, anchor in
            appState?.openMarkdownRepoLink(relativePath: relativePath, anchor: anchor)
        }
        cbs.onRequestSourceModeAtLine = { [weak appState] line in
            guard let appState else { return }
            appState.setUserDiffDisplayMode(.sourceOnly)
            appState.requestLineJump(line: line)
        }
        cbs.onRequestDocUndo = { [weak appState] in
            appState?.performMarkdownUndo()
        }
        cbs.onRequestDocRedo = { [weak appState] in
            appState?.performMarkdownRedo()
        }
        cbs.onRequestSave = { [weak appState] in
            Task { await appState?.saveEditedRightContent() }
        }
        cbs.onRequestFind = { [weak appState] in
            appState?.openInFileFind()
        }
        cbs.onPasteImage = { [weak appState] requestID, base64, mimeType in
            guard let appState else { return }
            Task {
                await appState.handleMarkdownPastedImage(
                    requestID: requestID,
                    base64Data: base64,
                    mimeType: mimeType
                )
            }
        }
        appState.markdownWebHost.callbacks = cbs
    }

    private func pushDocumentToHost(resetHistory: Bool) {
        guard let result = appState.diffResult, result.guardReason == nil else { return }
        let activeText: String
        if isEditable {
            activeText = appState.hasUnsavedDiffEdits ? appState.editedRightContent : result.rightContent
        } else {
            activeText = result.rightContent.isEmpty ? result.leftContent : result.rightContent
        }

        let effectiveEditable = isEditable && !result.isTruncatedPreview && !result.isNonUTF8
        let gitChangedLines = MarkdownDocumentSession.mapGitHighlights(result.rightHighlights)
        let (doc, computedChangedIDs) = appState.markdownSession.synchronize(
            relativePath: filePath,
            normalizedText: activeText,
            baseFaithfulFile: result.workingFaithfulFile,
            gitChangedLines: gitChangedLines,
            resetHistory: resetHistory
        )

        let highlightIDs = appState.consumeMarkdownExternalChangedBlockIDs() ?? computedChangedIDs
        appState.markdownHeadings = doc.headings

        _ = appState.markdownWebHost.ensureWebView(allowRemoteImages: appState.markdownAllowRemoteImages)
        appState.markdownWebHost.applyDocument(
            doc,
            repo: appState.activeRepo,
            markdownRelativePath: filePath,
            isEditable: effectiveEditable,
            fontSize: appState.editorFontSize,
            isDark: isDark,
            allowRemoteImages: appState.markdownAllowRemoteImages,
            changedBlockIDs: resetHistory ? [] : highlightIDs
        )
    }

    private func applyPendingAnchorIfNeeded() {
        if let anchor = appState.consumePendingMarkdownAnchor() {
            appState.markdownWebHost.scrollToAnchor(anchor)
        }
    }

    private func syncFindToWebView() {
        let find = appState.inFileFindState
        guard find.isPresented else { return }
        appState.markdownWebHost.updateFind(
            query: find.query,
            isCaseSensitive: find.isCaseSensitive,
            isWholeWord: find.isWholeWord,
            isRegex: find.isRegex,
            activeIndex: find.currentMatchIndex ?? 0
        )
    }
}

/// Hosts the window-scoped `WKWebView` inside a lightweight container `NSView` so SwiftUI view
/// updates never recreate or reload the underlying `WKWebView`.
private struct MarkdownWebViewContainer: NSViewRepresentable {
    let host: MarkdownWebHost
    let allowRemoteImages: Bool

    func makeNSView(context: Context) -> NSView {
        let container = NSView(frame: .zero)
        attachWebView(to: container)
        return container
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        attachWebView(to: nsView)
    }

    private func attachWebView(to container: NSView) {
        let webView = host.ensureWebView(allowRemoteImages: allowRemoteImages)
        if webView.superview !== container {
            webView.removeFromSuperview()
            webView.translatesAutoresizingMaskIntoConstraints = false
            container.addSubview(webView)
            NSLayoutConstraint.activate([
                webView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
                webView.trailingAnchor.constraint(equalTo: container.trailingAnchor),
                webView.topAnchor.constraint(equalTo: container.topAnchor),
                webView.bottomAnchor.constraint(equalTo: container.bottomAnchor)
            ])
        }
    }
}
