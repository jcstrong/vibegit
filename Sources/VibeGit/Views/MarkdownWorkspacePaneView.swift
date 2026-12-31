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
            MarkdownWebViewContainer(
                host: appState.markdownWebHost,
                allowRemoteImages: appState.markdownAllowRemoteImages,
                onFocusLost: { [weak appState] in
                    guard let appState else { return }
                    appState.markdownWebHost.commitActiveBlockIfEditing()
                    appState.autoSaveMarkdownOnBlurIfNeeded(expectedFilePath: filePath)
                }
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

    private func wireCallbacks() {
        var cbs = MarkdownWebHost.Callbacks()
        cbs.onOpenBlock = { [weak appState] _, startLine, endLine in
            guard let appState else {
                return MarkdownDocumentSession.BlockEditPayload(rawText: "", prefersTabIndent: false)
            }
            return appState.markdownSession.rawBlockPayload(startLine: startLine, endLine: endLine)
        }
        cbs.onDraftChanged = { [weak appState] path, startLine, endLine, text in
            appState?.updateMarkdownBlockDraft(filePath: path, startLine: startLine, endLine: endLine, draftText: text)
        }
        cbs.onCommitBlock = { [weak appState] path, startLine, endLine, text, autoSave in
            appState?.commitMarkdownBlockEdit(filePath: path, startLine: startLine, endLine: endLine, newText: text, autoSave: autoSave)
        }
        cbs.onEditorBlurred = { [weak appState] path in
            appState?.autoSaveMarkdownOnBlurIfNeeded(expectedFilePath: path)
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
        cbs.onRequestSourceModeAtRange = { [weak appState] startLine, endLine, reason in
            guard let appState else { return }
            appState.setUserDiffDisplayMode(.sourceOnly)
            appState.requestLineJump(line: startLine, endLine: endLine)
            if reason == "malformedHTML" {
                appState.statusBanner = "该 HTML 块无法安全局部编辑，已跳转源码模式"
            }
        }
        cbs.onDeleteBlocks = { [weak appState] path, startLine, endLine, blockCount in
            appState?.deleteMarkdownBlocks(filePath: path, startLine: startLine, endLine: endLine, blockCount: blockCount)
        }
        cbs.onCopyBlocks = { [weak appState] startLine, endLine, blockCount in
            appState?.copyMarkdownBlocks(startLine: startLine, endLine: endLine, blockCount: blockCount)
        }
        cbs.onReplaceImage = { [weak appState] path, startLine, endLine, rawSrc, occurrenceIndex, blockImageIndex in
            appState?.handleMarkdownReplaceImage(
                filePath: path,
                startLine: startLine,
                endLine: endLine,
                rawSrc: rawSrc,
                occurrenceIndex: occurrenceIndex,
                blockImageIndex: blockImageIndex
            )
        }
        cbs.onRequestDocUndo = { [weak appState] in
            appState?.performMarkdownUndo()
        }
        cbs.onRequestDocRedo = { [weak appState] in
            appState?.performMarkdownRedo()
        }
        cbs.canDocUndo = { [weak appState] in
            appState?.markdownSession.canUndo ?? false
        }
        cbs.canDocRedo = { [weak appState] in
            appState?.markdownSession.canRedo ?? false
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
    var onFocusLost: () -> Void = {}

    @MainActor
    final class Coordinator: NSObject {
        var onFocusLost: () -> Void
        weak var containerView: NSView?
        nonisolated(unsafe) private var resignKeyObserver: NSObjectProtocol?
        nonisolated(unsafe) private var mouseDownMonitor: Any?

        init(onFocusLost: @escaping () -> Void) {
            self.onFocusLost = onFocusLost
        }

        deinit {
            tearDown()
        }

        func installMonitors(for container: NSView) {
            containerView = container
            guard resignKeyObserver == nil && mouseDownMonitor == nil else { return }

            resignKeyObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.didResignKeyNotification,
                object: nil,
                queue: .main
            ) { [weak self] note in
                let resignedID = note.object.map { ObjectIdentifier($0 as AnyObject) }
                MainActor.assumeIsolated {
                    guard let self,
                          let window = self.containerView?.window,
                          resignedID == ObjectIdentifier(window) else { return }
                    self.onFocusLost()
                }
            }

            mouseDownMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
                MainActor.assumeIsolated {
                    guard let self,
                          let container = self.containerView,
                          let window = container.window,
                          event.window === window else { return }
                    let localPoint = container.convert(event.locationInWindow, from: nil)
                    if !container.bounds.contains(localPoint) {
                        self.onFocusLost()
                    }
                }
                return event
            }
        }

        nonisolated func tearDown() {
            if let observer = resignKeyObserver {
                NotificationCenter.default.removeObserver(observer)
                resignKeyObserver = nil
            }
            if let monitor = mouseDownMonitor {
                NSEvent.removeMonitor(monitor)
                mouseDownMonitor = nil
            }
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(onFocusLost: onFocusLost)
    }

    func makeNSView(context: Context) -> NSView {
        let container = NSView(frame: .zero)
        attachWebView(to: container)
        context.coordinator.onFocusLost = onFocusLost
        context.coordinator.installMonitors(for: container)
        return container
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.onFocusLost = onFocusLost
        context.coordinator.installMonitors(for: nsView)
        attachWebView(to: nsView)
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.tearDown()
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
