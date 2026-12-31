import Foundation
import AppKit
import WebKit

/// Window-scoped lazy `WKWebView` host for GitHub-fidelity Markdown preview & block-level `<textarea>` editing.
/// - Zero instances until a window displays a Markdown document in `.rendered` mode.
/// - Shares a single `WKProcessPool` across windows and uses `WKWebsiteDataStore.nonPersistent()`.
/// - Tears down immediately on repo switch / window close, or after 180s idle without rendered Markdown tabs.
@MainActor
final class MarkdownWebHost: NSObject {
    private static let messageChannelName = "gitwishMarkdown"
    private static let idleTeardownSeconds: UInt64 = 180

    struct FlushedBlockEdit: Decodable, Sendable {
        let filePath: String
        let startLine: Int
        let endLine: Int
        let text: String
        let changed: Bool
        let hadDraft: Bool
    }

    struct Callbacks {
        var onOpenBlock: ((_ requestID: String, _ startLine: Int, _ endLine: Int) -> MarkdownDocumentSession.BlockEditPayload)?
        var onDraftChanged: ((_ filePath: String, _ startLine: Int, _ endLine: Int, _ text: String) -> Void)?
        var onCommitBlock: ((_ filePath: String, _ startLine: Int, _ endLine: Int, _ text: String, _ autoSave: Bool) -> Void)?
        var onEditorBlurred: ((_ filePath: String) -> Void)?
        var onToggleTask: ((_ line: Int) -> Void)?
        var onOpenExternalLink: ((_ url: URL) -> Void)?
        var onOpenRepoLink: ((_ relativePath: String, _ anchor: String?) -> Void)?
        var onRequestSourceModeAtRange: ((_ startLine: Int, _ endLine: Int?, _ reason: String?) -> Void)?
        var onDeleteBlocks: ((_ filePath: String, _ startLine: Int, _ endLine: Int, _ blockCount: Int) -> Void)?
        var onCopyBlocks: ((_ startLine: Int, _ endLine: Int, _ blockCount: Int) -> Void)?
        var onReplaceImage: ((_ filePath: String, _ startLine: Int, _ endLine: Int, _ rawSrc: String, _ occurrenceIndex: Int, _ blockImageIndex: Int) -> Void)?
        var onRequestDocUndo: (() -> Void)?
        var onRequestDocRedo: (() -> Void)?
        var canDocUndo: (() -> Bool)?
        var canDocRedo: (() -> Bool)?
        var onRequestSave: (() -> Void)?
        var onRequestFind: (() -> Void)?
        var onPasteImage: ((_ requestID: String, _ base64: String, _ mimeType: String) -> Void)?
        var onFindMatchCountChanged: ((_ totalCount: Int, _ activeIndex: Int) -> Void)?
    }

    var callbacks = Callbacks()

    private(set) var webView: WKWebView?
    private(set) var isEditingTextBlock: Bool = false
    private var lastAppliedFilePath: String = ""
    private var appSchemeHandler: MarkdownAppSchemeHandler?
    private var repoSchemeHandler: MarkdownRepoSchemeHandler?
    private var activeRepoToken: String?
    private var activeRepoID: String?
    private var isPageReady = false
    private var pendingDocumentJSON: String?
    private var lastDocumentJSON: String?
    private var idleTeardownTask: Task<Void, Never>?
    private var allowRemoteImages: Bool = true
    private var currentMarkdownDir: String = ""

    /// Weak script message proxy to break `WKUserContentController` -> `self` retain cycle.
    private final class WeakMessageHandler: NSObject, WKScriptMessageHandler {
        weak var owner: MarkdownWebHost?
        init(owner: MarkdownWebHost) { self.owner = owner }
        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            owner?.handleScriptMessage(message)
        }
    }

    /// Lightweight `WKWebView` subclass that cleanly routes `⌘⏎`, `⌘S`, `⌘Z`, and `⌘⇧Z`
    /// between browser-native `<textarea>` editing and GitWish's Swift-side preview undo/save actions.
    private final class MarkdownEditingWebView: WKWebView {
        var isEditingTextBlock: () -> Bool = { false }
        var canPreviewUndo: () -> Bool = { false }
        var canPreviewRedo: () -> Bool = { false }
        var onCommitActiveBlockShortcut: () -> Void = {}
        var onPreviewUndo: () -> Void = {}
        var onPreviewRedo: () -> Void = {}
        var onRequestSave: () -> Void = {}

        private var ownsFirstResponder: Bool {
            guard let responder = window?.firstResponder else { return false }
            if responder === self { return true }
            if let view = responder as? NSView {
                return view.isDescendant(of: self)
            }
            return false
        }

        override func performKeyEquivalent(with event: NSEvent) -> Bool {
            guard ownsFirstResponder else {
                return super.performKeyEquivalent(with: event)
            }
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            let chars = event.charactersIgnoringModifiers?.lowercased()

            // Cmd+Enter: commit active block instead of triggering global Git Commit menu item
            if (event.keyCode == 36 || event.keyCode == 76) && flags == [.command] {
                if isEditingTextBlock() {
                    onCommitActiveBlockShortcut()
                    return true
                }
            }

            // Cmd+S: route through AppState save so active block draft is flushed first
            if chars == "s" && flags == [.command] {
                onRequestSave()
                return true
            }

            // Cmd+Z / Cmd+Shift+Z: browser native inside <textarea>, Swift snapshot stack in preview
            if chars == "z" && flags == [.command] {
                if !isEditingTextBlock() {
                    onPreviewUndo()
                    return true
                }
                return super.performKeyEquivalent(with: event)
            }
            if chars == "z" && flags == [.command, .shift] {
                if !isEditingTextBlock() {
                    onPreviewRedo()
                    return true
                }
                return super.performKeyEquivalent(with: event)
            }

            return super.performKeyEquivalent(with: event)
        }

        @objc func undo(_ sender: Any?) {
            if isEditingTextBlock() {
                evaluateJavaScript("document.execCommand('undo');", completionHandler: nil)
                return
            }
            onPreviewUndo()
        }

        @objc func redo(_ sender: Any?) {
            if isEditingTextBlock() {
                evaluateJavaScript("document.execCommand('redo');", completionHandler: nil)
                return
            }
            onPreviewRedo()
        }

        override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
            if item.action == #selector(undo(_:)) {
                return isEditingTextBlock() ? true : canPreviewUndo()
            }
            if item.action == #selector(redo(_:)) {
                return isEditingTextBlock() ? true : canPreviewRedo()
            }
            return super.validateUserInterfaceItem(item)
        }
    }

    func ensureWebView(allowRemoteImages: Bool) -> WKWebView {
        cancelIdleTeardown()
        self.allowRemoteImages = allowRemoteImages

        if let existing = webView {
            return existing
        }

        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.defaultWebpagePreferences.allowsContentJavaScript = true

        let appHandler = MarkdownAppSchemeHandler { [weak self] in
            self?.allowRemoteImages ?? true
        }
        let repoHandler = MarkdownRepoSchemeHandler()
        config.setURLSchemeHandler(appHandler, forURLScheme: MarkdownAppSchemeHandler.scheme)
        config.setURLSchemeHandler(repoHandler, forURLScheme: MarkdownRepoSchemeHandler.scheme)

        let proxy = WeakMessageHandler(owner: self)
        config.userContentController.add(proxy, name: Self.messageChannelName)

        let wv = MarkdownEditingWebView(frame: .zero, configuration: config)
        wv.isEditingTextBlock = { [weak self] in
            self?.isEditingTextBlock ?? false
        }
        wv.canPreviewUndo = { [weak self] in
            self?.callbacks.canDocUndo?() ?? false
        }
        wv.canPreviewRedo = { [weak self] in
            self?.callbacks.canDocRedo?() ?? false
        }
        wv.onCommitActiveBlockShortcut = { [weak self] in
            self?.commitActiveBlockIfEditing()
        }
        wv.onPreviewUndo = { [weak self] in
            self?.callbacks.onRequestDocUndo?()
        }
        wv.onPreviewRedo = { [weak self] in
            self?.callbacks.onRequestDocRedo?()
        }
        wv.onRequestSave = { [weak self] in
            self?.callbacks.onRequestSave?()
        }
        wv.navigationDelegate = self
        wv.uiDelegate = self
        wv.setValue(false, forKey: "drawsBackground")
        wv.allowsMagnification = false
        wv.allowsBackForwardNavigationGestures = false

        self.appSchemeHandler = appHandler
        self.repoSchemeHandler = repoHandler
        self.webView = wv
        self.isPageReady = false

        if let entryURL = URL(string: "\(MarkdownAppSchemeHandler.scheme)://markdown/index.html") {
            wv.load(URLRequest(url: entryURL))
        }
        return wv
    }

    func bindRepository(_ repo: RepoItem?) -> String {
        guard let repo else {
            repoSchemeHandler?.revokeToken(activeRepoToken)
            activeRepoToken = nil
            activeRepoID = nil
            return ""
        }
        if activeRepoID == repo.id, let existing = activeRepoToken {
            return existing
        }
        repoSchemeHandler?.revokeToken(activeRepoToken)
        let token = repoSchemeHandler?.registerRepo(location: repo.location) ?? ""
        activeRepoToken = token
        activeRepoID = repo.id
        return token
    }

    func applyDocument(
        _ document: MarkdownRenderDocument,
        repo: RepoItem?,
        markdownRelativePath: String,
        isEditable: Bool,
        fontSize: CGFloat,
        isDark: Bool,
        allowRemoteImages: Bool,
        changedBlockIDs: [String] = []
    ) {
        self.allowRemoteImages = allowRemoteImages
        if lastAppliedFilePath != markdownRelativePath {
            isEditingTextBlock = false
            lastAppliedFilePath = markdownRelativePath
        }
        let dir = (markdownRelativePath as NSString).deletingLastPathComponent
        self.currentMarkdownDir = (dir == ".") ? "" : dir
        let token = bindRepository(repo)

        struct DocumentEnvelope: Encodable {
            let version: Int
            let filePath: String
            let lineCount: Int
            let blocks: [MarkdownRenderedBlock]
            let isEditable: Bool
            let repoToken: String
            let markdownDir: String
            let fontSize: Double
            let isDark: Bool
            let allowRemoteImages: Bool
            let changedBlockIDs: [String]
        }

        let envelope = DocumentEnvelope(
            version: document.version,
            filePath: markdownRelativePath,
            lineCount: document.lineCount,
            blocks: document.blocks,
            isEditable: isEditable,
            repoToken: token,
            markdownDir: self.currentMarkdownDir,
            fontSize: Double(fontSize),
            isDark: isDark,
            allowRemoteImages: allowRemoteImages,
            changedBlockIDs: changedBlockIDs
        )

        guard let data = try? JSONEncoder().encode(envelope),
              let json = String(data: data, encoding: .utf8) else {
            return
        }

        lastDocumentJSON = json
        if isPageReady, let wv = webView {
            evaluateBridgeFunction("vgApplyDocument", jsonPayload: json, in: wv)
        } else {
            pendingDocumentJSON = json
        }
    }

    func updateTheme(isDark: Bool, fontSize: CGFloat) {
        guard isPageReady, let wv = webView else { return }
        let payload = #"{"isDark":\#(isDark ? "true" : "false"),"fontSize":\#(Double(fontSize))}"#
        evaluateBridgeFunction("vgUpdateAppearance", jsonPayload: payload, in: wv)
    }

    func scrollToAnchor(_ anchorID: String) {
        guard isPageReady, let wv = webView else { return }
        guard let data = try? JSONEncoder().encode(["anchorID": anchorID]),
              let json = String(data: data, encoding: .utf8) else { return }
        evaluateBridgeFunction("vgScrollToAnchor", jsonPayload: json, in: wv)
    }

    func scrollToLine(_ line: Int) {
        guard isPageReady, let wv = webView else { return }
        let payload = #"{"line":\#(max(1, line))}"#
        evaluateBridgeFunction("vgScrollToLine", jsonPayload: payload, in: wv)
    }

    func updateFind(
        query: String,
        isCaseSensitive: Bool,
        isWholeWord: Bool,
        isRegex: Bool,
        activeIndex: Int
    ) {
        guard isPageReady, let wv = webView else { return }
        struct FindPayload: Encodable {
            let query: String
            let caseSensitive: Bool
            let wholeWord: Bool
            let isRegex: Bool
            let activeIndex: Int
        }
        guard let data = try? JSONEncoder().encode(FindPayload(
            query: query,
            caseSensitive: isCaseSensitive,
            wholeWord: isWholeWord,
            isRegex: isRegex,
            activeIndex: activeIndex
        )), let json = String(data: data, encoding: .utf8) else { return }
        evaluateBridgeFunction("vgApplyFind", jsonPayload: json, in: wv)
    }

    func refreshRepoImages(matching relativePaths: [String]) {
        guard isPageReady, let wv = webView, !relativePaths.isEmpty else { return }
        guard let data = try? JSONEncoder().encode(["paths": relativePaths]),
              let json = String(data: data, encoding: .utf8) else { return }
        evaluateBridgeFunction("vgRefreshImages", jsonPayload: json, in: wv)
    }

    func respondPasteImage(requestID: String, markdownPath: String?, error: String?) {
        guard isPageReady, let wv = webView else { return }
        struct PasteResp: Encodable {
            let requestID: String
            let markdownPath: String?
            let error: String?
        }
        guard let data = try? JSONEncoder().encode(PasteResp(
            requestID: requestID,
            markdownPath: markdownPath,
            error: error
        )), let json = String(data: data, encoding: .utf8) else { return }
        evaluateBridgeFunction("vgResolvePasteImage", jsonPayload: json, in: wv)
    }

    func commitActiveBlockIfEditing() {
        guard isPageReady, let wv = webView else { return }
        wv.evaluateJavaScript("window.vgCommitActiveBlock && window.vgCommitActiveBlock();", completionHandler: nil)
    }

    func flushActiveBlockEditIfEditing() async -> FlushedBlockEdit? {
        guard isPageReady, let wv = webView else { return nil }
        let js = "(() => { if (!window.vgFlushActiveBlock) return null; const res = window.vgFlushActiveBlock(); return res ? JSON.stringify(res) : null; })()"
        let result = try? await wv.evaluateJavaScript(js)
        isEditingTextBlock = false
        guard let json = result as? String,
              let data = json.data(using: .utf8) else {
            return nil
        }
        return try? JSONDecoder().decode(FlushedBlockEdit.self, from: data)
    }

    func scheduleIdleTeardown() {
        idleTeardownTask?.cancel()
        idleTeardownTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(Int(Self.idleTeardownSeconds)))
            guard !Task.isCancelled else { return }
            self?.teardownImmediately()
        }
    }

    func cancelIdleTeardown() {
        idleTeardownTask?.cancel()
        idleTeardownTask = nil
    }

    /// Destroys the `WKWebView` and revokes repository scheme access immediately to reclaim WebContent RAM.
    func teardownImmediately() {
        idleTeardownTask?.cancel()
        idleTeardownTask = nil
        repoSchemeHandler?.revokeAll()
        activeRepoToken = nil
        activeRepoID = nil
        isPageReady = false
        isEditingTextBlock = false
        lastAppliedFilePath = ""
        pendingDocumentJSON = nil
        if let wv = webView {
            wv.configuration.userContentController.removeScriptMessageHandler(forName: Self.messageChannelName)
            wv.navigationDelegate = nil
            wv.uiDelegate = nil
            wv.stopLoading()
            wv.removeFromSuperview()
        }
        webView = nil
        appSchemeHandler = nil
        repoSchemeHandler = nil
    }

    // MARK: - JS Bridge Messaging

    private func evaluateBridgeFunction(_ fnName: String, jsonPayload: String, in wv: WKWebView) {
        wv.callAsyncJavaScript(
            "if (typeof window.\(fnName) === 'function') { window.\(fnName)(JSON.parse(payload)); }",
            arguments: ["payload": jsonPayload],
            in: nil,
            in: .page,
            completionHandler: nil
        )
    }

    private func handleScriptMessage(_ message: WKScriptMessage) {
        guard let body = message.body as? [String: Any],
              let type = body["type"] as? String else {
            return
        }

        switch type {
        case "ready":
            isPageReady = true
            if let pending = pendingDocumentJSON, let wv = webView {
                pendingDocumentJSON = nil
                evaluateBridgeFunction("vgApplyDocument", jsonPayload: pending, in: wv)
            }

        case "openBlock":
            guard let requestID = body["requestID"] as? String,
                  let startLine = body["startLine"] as? Int,
                  let endLine = body["endLine"] as? Int,
                  let payload = callbacks.onOpenBlock?(requestID, startLine, endLine),
                  let wv = webView else {
                return
            }
            struct OpenResp: Encodable {
                let requestID: String
                let rawText: String
                let prefersTabIndent: Bool
            }
            if let data = try? JSONEncoder().encode(OpenResp(
                requestID: requestID,
                rawText: payload.rawText,
                prefersTabIndent: payload.prefersTabIndent
            )), let json = String(data: data, encoding: .utf8) {
                evaluateBridgeFunction("vgResolveOpenBlock", jsonPayload: json, in: wv)
            }

        case "draftChanged":
            guard let startLine = body["startLine"] as? Int,
                  let endLine = body["endLine"] as? Int,
                  let text = body["text"] as? String else { return }
            let filePath = (body["filePath"] as? String) ?? ""
            callbacks.onDraftChanged?(filePath, startLine, endLine, text)

        case "editingStateChanged":
            isEditingTextBlock = (body["isEditing"] as? Bool) ?? false

        case "commitBlock":
            guard let startLine = body["startLine"] as? Int,
                  let endLine = body["endLine"] as? Int,
                  let text = body["text"] as? String else { return }
            let filePath = (body["filePath"] as? String) ?? ""
            let autoSave = (body["autoSave"] as? Bool) ?? false
            callbacks.onCommitBlock?(filePath, startLine, endLine, text, autoSave)

        case "editorBlurred":
            let filePath = (body["filePath"] as? String) ?? ""
            callbacks.onEditorBlurred?(filePath)

        case "toggleTask":
            if let line = body["line"] as? Int {
                callbacks.onToggleTask?(line)
            }

        case "openExternalLink":
            if let urlStr = body["url"] as? String,
               let url = URL(string: urlStr),
               let scheme = url.scheme?.lowercased(),
               ["http", "https", "mailto"].contains(scheme) {
                callbacks.onOpenExternalLink?(url)
            }

        case "openRepoLink":
            if let rel = body["relativePath"] as? String {
                let anchor = body["anchor"] as? String
                callbacks.onOpenRepoLink?(rel, anchor)
            }

        case "requestSourceMode":
            let startLine = (body["startLine"] as? Int) ?? (body["line"] as? Int) ?? 1
            let endLine = body["endLine"] as? Int
            let reason = body["reason"] as? String
            callbacks.onRequestSourceModeAtRange?(startLine, endLine, reason)

        case "deleteBlocks":
            guard let startLine = body["startLine"] as? Int,
                  let endLine = body["endLine"] as? Int else { return }
            let filePath = (body["filePath"] as? String) ?? ""
            let blockCount = max(1, (body["blockCount"] as? Int) ?? 1)
            callbacks.onDeleteBlocks?(filePath, startLine, endLine, blockCount)

        case "copyBlocks":
            guard let startLine = body["startLine"] as? Int,
                  let endLine = body["endLine"] as? Int else { return }
            let blockCount = max(1, (body["blockCount"] as? Int) ?? 1)
            callbacks.onCopyBlocks?(startLine, endLine, blockCount)

        case "replaceImage":
            guard let startLine = body["startLine"] as? Int,
                  let endLine = body["endLine"] as? Int else { return }
            let filePath = (body["filePath"] as? String) ?? ""
            let rawSrc = (body["rawSrc"] as? String) ?? ""
            let occurrenceIndex = max(0, (body["occurrenceIndex"] as? Int) ?? 0)
            let blockImageIndex = max(0, (body["blockImageIndex"] as? Int) ?? 0)
            callbacks.onReplaceImage?(filePath, startLine, endLine, rawSrc, occurrenceIndex, blockImageIndex)

        case "requestDocUndo":
            callbacks.onRequestDocUndo?()

        case "requestDocRedo":
            callbacks.onRequestDocRedo?()

        case "requestSave":
            callbacks.onRequestSave?()

        case "requestFind":
            callbacks.onRequestFind?()

        case "pasteImage":
            if let requestID = body["requestID"] as? String,
               let base64 = body["base64"] as? String,
               let mimeType = body["mimeType"] as? String {
                callbacks.onPasteImage?(requestID, base64, mimeType)
            }

        case "findMatches":
            let total = (body["total"] as? Int) ?? 0
            let active = (body["activeIndex"] as? Int) ?? 0
            callbacks.onFindMatchCountChanged?(total, active)

        default:
            break
        }
    }
}

extension MarkdownWebHost: WKNavigationDelegate, WKUIDelegate {
    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void
    ) {
        guard let url = navigationAction.request.url else {
            decisionHandler(.cancel)
            return
        }

        // Allow only our bundled index entry page.
        if url.scheme == MarkdownAppSchemeHandler.scheme && url.host == "markdown" && url.lastPathComponent == "index.html" {
            decisionHandler(.allow)
            return
        }

        // Cancel all other top-level navigations; forward safe external links to macOS default browser.
        if navigationAction.navigationType == .linkActivated,
           let scheme = url.scheme?.lowercased(),
           ["http", "https", "mailto"].contains(scheme) {
            callbacks.onOpenExternalLink?(url)
        }
        decisionHandler(.cancel)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        // Recover seamlessly from WebContent crash using Swift's authoritative snapshot.
        isPageReady = false
        isEditingTextBlock = false
        pendingDocumentJSON = lastDocumentJSON
        if let entryURL = URL(string: "\(MarkdownAppSchemeHandler.scheme)://markdown/index.html") {
            webView.load(URLRequest(url: entryURL))
        }
    }

    func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        // Block popup windows; open external http(s) target in system browser instead.
        if let url = navigationAction.request.url,
           let scheme = url.scheme?.lowercased(),
           ["http", "https", "mailto"].contains(scheme) {
            callbacks.onOpenExternalLink?(url)
        }
        return nil
    }
}
