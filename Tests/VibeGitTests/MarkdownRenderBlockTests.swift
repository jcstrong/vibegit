import Foundation
import Testing
import WebKit
@testable import VibeGit
@testable import VibeGitCore

@Suite("MarkdownRenderService GFM & Block Partitioning Tests")
struct MarkdownRenderBlockTests {
    @Test("Guarantees full-line coverage invariant across complex GitHub README constructs")
    func fullCoverageInvariantOnComplexReadme() {
        let readme = """
        <div align="center">

        # :rocket: VibeGit

        ![Build][build-badge]

        </div>

        > [!IMPORTANT]
        > Keep every byte **intact**!

        ## Features

        - [x] 中文已完成任务
        - [ ] 未完成任务

        | Feature | Status | Link |
        | :---: | :---: | --- |
        | GFM Tables | :white_check_mark: | [Docs](docs/guide.md) |

        ```makefile
        build:
        \tswift build
        ```

        <details>
        <summary>Details</summary>

        Inside details block.

        </details>

        <!-- standalone comment -->

        [build-badge]: https://img.shields.io/badge/build-passing-brightgreen
        """

        let file = FaithfulTextFile.parseUTF8(data: Data(readme.utf8))!
        let doc = MarkdownRenderService.render(file: file, version: 1)

        // Verify non-overlapping, sorted blocks AND every non-blank line is covered by exactly one block!
        var coveredLines = Set<Int>()
        var prevEnd = 0
        for block in doc.blocks {
            #expect(block.startLine >= 1)
            #expect(block.endLine >= block.startLine)
            #expect(block.endLine <= file.lines.count)
            #expect(block.startLine > prevEnd)
            prevEnd = block.endLine
            for l in block.startLine...block.endLine {
                #expect(!coveredLines.contains(l))
                coveredLines.insert(l)
            }
        }

        for lineNum in 1...file.lines.count {
            let trimmed = file.lines[lineNum - 1].text.trimmingCharacters(in: .whitespaces)
            if !trimmed.isEmpty {
                #expect(coveredLines.contains(lineNum), "Non-blank line \(lineNum) must be covered: \(trimmed)")
            }
        }

        // Verify specific GitHub constructs rendered accurately
        #expect(doc.blocks.first?.kind == .htmlGroup)
        #expect(doc.blocks.first?.html.contains("🚀") == true)
        #expect(doc.blocks.first?.html.contains("https://img.shields.io/badge/build-passing-brightgreen") == true)

        #expect(doc.blocks.contains { $0.kind == .alert && $0.html.contains("markdown-alert-important") })
        #expect(doc.blocks.contains { $0.kind == .table && $0.html.contains("docs/guide.md") })
        #expect(doc.blocks.contains { $0.kind == .meta && $0.html.contains("引用链接定义") })
        #expect(doc.headings.contains { $0.text == "Features" && $0.anchorID == "user-content-features" })
    }

    @Test("EOF safety valve prevents unclosed HTML tag from swallowing the rest of the document")
    func unclosedHTMLSafetyValve() {
        let md = """
        <div class="broken-unclosed">

        Paragraph 1 after unclosed div.

        ## Heading 2
        """
        let file = FaithfulTextFile.parseUTF8(data: Data(md.utf8))!
        let doc = MarkdownRenderService.render(file: file)

        // Must NOT merge everything into 1 giant htmlGroup block
        #expect(doc.blocks.count >= 3)
        #expect(doc.blocks.contains { $0.kind == .heading2 })
    }

    @Test("Rendered htmlHash invalidates referencing paragraph when bottom link definition changes")
    func htmlHashDetectsCrossBlockReferenceUpdate() {
        let v1 = """
        See [project][ref] here.

        [ref]: https://example.com/v1
        """
        let v2 = """
        See [project][ref] here.

        [ref]: https://example.com/v2
        """

        let doc1 = MarkdownRenderService.render(file: FaithfulTextFile.parseUTF8(data: Data(v1.utf8))!)
        let doc2 = MarkdownRenderService.render(file: FaithfulTextFile.parseUTF8(data: Data(v2.utf8))!)

        // Paragraph source lines are identical, yet rendered HTML changed -> htmlHash MUST differ!
        #expect(doc1.blocks[0].html.contains("https://example.com/v1"))
        #expect(doc2.blocks[0].html.contains("https://example.com/v2"))
        #expect(doc1.blocks[0].htmlHash != doc2.blocks[0].htmlHash)
    }

    @Test("Emoji shortcodes inside code spans and fenced code blocks are never replaced")
    func emojiSkipsCodeNodes() {
        let md = """
        Hello :rocket: and `:rocket:`!

        ```swift
        let icon = ":rocket:"
        ```
        """
        let doc = MarkdownRenderService.render(file: FaithfulTextFile.parseUTF8(data: Data(md.utf8))!)
        #expect(doc.blocks[0].html.contains("Hello 🚀"))
        #expect(doc.blocks[0].html.contains("<code>:rocket:</code>"))
        #expect(doc.blocks[1].html.contains("&quot;:rocket:&quot;"))
    }

    @Test("MarkdownRepoSchemeHandler blocks path traversal, .git access, non-images, and outside symlinks")
    @MainActor
    func repoSchemePathJailSecurity() throws {
        let tmpRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("vibegit-md-jail-\(UUID().uuidString)", isDirectory: true)
        let repoDir = tmpRoot.appendingPathComponent("repo", isDirectory: true)
        let docsDir = repoDir.appendingPathComponent("docs", isDirectory: true)
        let gitDir = repoDir.appendingPathComponent(".git", isDirectory: true)
        let outsideImg = tmpRoot.appendingPathComponent("secret.png")

        try FileManager.default.createDirectory(at: docsDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: gitDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpRoot) }

        let validImg = docsDir.appendingPathComponent("logo.png")
        let nonImage = docsDir.appendingPathComponent("evil.html")
        let gitImg = gitDir.appendingPathComponent("leak.png")
        let escapeSymlink = docsDir.appendingPathComponent("escape.png")

        try Data([0x89, 0x50, 0x4E, 0x47]).write(to: validImg)
        try Data("<script>alert(1)</script>".utf8).write(to: nonImage)
        try Data([0x89, 0x50, 0x4E, 0x47]).write(to: gitImg)
        try Data([0x89, 0x50, 0x4E, 0x47]).write(to: outsideImg)
        try FileManager.default.createSymbolicLink(at: escapeSymlink, withDestinationURL: outsideImg)

        // Valid image inside repo
        let ok = MarkdownRepoSchemeHandler.safeLocalImageURL(repoRoot: repoDir.path, relativePath: "docs/logo.png")
        #expect(ok != nil)
        #expect(ok?.mimeType == "image/png")

        // Blocked: traversal, .git/, non-image, symlink escaping repo root
        #expect(MarkdownRepoSchemeHandler.safeLocalImageURL(repoRoot: repoDir.path, relativePath: "../secret.png") == nil)
        #expect(MarkdownRepoSchemeHandler.safeLocalImageURL(repoRoot: repoDir.path, relativePath: "docs/../../secret.png") == nil)
        #expect(MarkdownRepoSchemeHandler.safeLocalImageURL(repoRoot: repoDir.path, relativePath: ".git/leak.png") == nil)
        #expect(MarkdownRepoSchemeHandler.safeLocalImageURL(repoRoot: repoDir.path, relativePath: "docs/evil.html") == nil)
        #expect(MarkdownRepoSchemeHandler.safeLocalImageURL(repoRoot: repoDir.path, relativePath: "docs/escape.png") == nil)
    }

    @Test("MarkdownResourceLocator resolves all bundled static MarkdownWeb assets")
    func locatesAllBundledStaticWebAssets() {
        let required = [
            "index.html",
            "github-markdown.css",
            "editor.css",
            "purify.min.js",
            "highlight.min.js",
            "editor.js"
        ]
        for fileName in required {
            let loaded = MarkdownResourceLocator.loadAppAsset(named: fileName)
            #expect(loaded != nil, "Missing MarkdownWeb asset: \(fileName)")
            #expect((loaded?.data.count ?? 0) > 0)
        }
        // Reject non-allowlisted arbitrary file
        #expect(MarkdownResourceLocator.loadAppAsset(named: "../Info.plist") == nil)
    }

    @Test("Marks malformed, stray-closing, and unsafe raw HTML blocks as isReadOnlyHTML while keeping balanced containers editable")
    func marksReadOnlyHTMLBlocksAccurately() {
        let md = """
        <div align="center">

        # Balanced Title

        </div>

        <details>
        <summary>More</summary>

        Inside details.

        </details>

        <div class="unclosed-broken">

        Paragraph after unclosed div.

        </div>

        </div>

        <script>alert(1)</script>
        """
        let file = FaithfulTextFile.parseUTF8(data: Data(md.utf8))!
        let doc = MarkdownRenderService.render(file: file)

        // Balanced <div align="center">...</div> stays editable
        #expect(doc.blocks[0].kind == .htmlGroup)
        #expect(doc.blocks[0].isReadOnlyHTML == false)

        // Balanced <details>...</details> stays editable
        let detailsBlock = doc.blocks.first { $0.html.contains("<details>") }
        #expect(detailsBlock?.isReadOnlyHTML == false)

        // Stray closing </div> and <script> are flagged read-only HTML for graceful source degradation
        let strayClosing = doc.blocks.filter { $0.isReadOnlyHTML && $0.html.contains("</div>") }
        #expect(!strayClosing.isEmpty)
        let scriptBlock = doc.blocks.first { $0.html.contains("<script>") }
        #expect(scriptBlock?.isReadOnlyHTML == true)

        // Pure unclosed container hitting EOF safety valve is flagged read-only
        let unclosedOnly = """
        <section class="broken">

        Still visible paragraph.
        """
        let unclosedDoc = MarkdownRenderService.render(file: FaithfulTextFile.parseUTF8(data: Data(unclosedOnly.utf8))!)
        #expect(unclosedDoc.blocks.first?.isReadOnlyHTML == true)
        #expect(unclosedDoc.blocks.last?.kind == .paragraph)
        #expect(unclosedDoc.blocks.last?.isReadOnlyHTML == false)
    }

    @Test("MarkdownDocumentSession deletes multiple blocks with undo/redo round-trip")
    @MainActor
    func documentSessionDeleteBlocksAndUndoRedo() {
        let md = "# H1\n\nPara 1\n\nPara 2\n\nFooter\n"
        let base = FaithfulTextFile.parseUTF8(data: Data(md.utf8))!
        let session = MarkdownDocumentSession()
        let (doc, _) = session.synchronize(
            relativePath: "README.md",
            normalizedText: base.normalizedText,
            baseFaithfulFile: base,
            gitChangedLines: [:],
            resetHistory: true
        )

        #expect(doc.blocks.count == 4)
        let (afterDel, delDoc) = session.deleteBlocks(startLine: doc.blocks[1].startLine, endLine: doc.blocks[2].endLine)
        #expect(afterDel.normalizedText == "# H1\n\nFooter\n")
        #expect(delDoc.blocks.count == 2)
        #expect(session.canUndo == true)

        let undone = session.undo()
        #expect(undone?.faithful.normalizedText == md)
        #expect(undone?.document.blocks.count == 4)

        let redone = session.redo()
        #expect(redone?.faithful.normalizedText == "# H1\n\nFooter\n")
    }

    @Test("replacingImageURL updates inline, titled, angle-bracket, HTML img, and duplicate occurrence images accurately")
    @MainActor
    func replacingImageURLHandlesAllForms() {
        // Inline + title
        let inline = #"![Logo](assets/old.png "Brand")"#
        #expect(MarkdownDocumentSession.replacingImageURL(
            in: inline,
            oldRawSrc: "assets/old.png",
            occurrenceIndex: 0,
            blockImageIndex: 0,
            newLinkPath: "assets/new.webp"
        ) == #"![Logo](assets/new.webp "Brand")"#)

        // New path with spaces wraps in angle brackets for Markdown inline syntax
        #expect(MarkdownDocumentSession.replacingImageURL(
            in: "![Pic](old.png)",
            oldRawSrc: "old.png",
            occurrenceIndex: 0,
            blockImageIndex: 0,
            newLinkPath: "images/my pic.png"
        ) == "![Pic](<images/my pic.png>)")

        // Angle-bracket source
        #expect(MarkdownDocumentSession.replacingImageURL(
            in: "![Pic](<old pic.png>)",
            oldRawSrc: "old pic.png",
            occurrenceIndex: 0,
            blockImageIndex: 0,
            newLinkPath: "new.png"
        ) == "![Pic](<new.png>)")

        // HTML <img>
        let html = #"<p><img src="a/old.jpg" width="200" alt="demo"></p>"#
        #expect(MarkdownDocumentSession.replacingImageURL(
            in: html,
            oldRawSrc: "a/old.jpg",
            occurrenceIndex: 0,
            blockImageIndex: 0,
            newLinkPath: "a/new.png"
        ) == #"<p><img src="a/new.png" width="200" alt="demo"></p>"#)

        // Duplicate identical images in same block -> replace ONLY second occurrence (index 1)
        let dup = "![First](same.png) and ![Second](same.png)"
        #expect(MarkdownDocumentSession.replacingImageURL(
            in: dup,
            oldRawSrc: "same.png",
            occurrenceIndex: 1,
            blockImageIndex: 1,
            newLinkPath: "second.png"
        ) == "![First](same.png) and ![Second](second.png)")
    }

    @Test("DiffParser.buildInMemorySideBySide builds accurate disk-vs-local conflict diff hunks and highlights")
    func buildInMemorySideBySideConflictDiff() {
        let disk = "# Title\n\nAgent edited line.\n\nFooter.\n"
        let local = "# Title\n\nHuman edited line.\n\nFooter.\n"
        let result = DiffParser.buildInMemorySideBySide(
            leftContent: disk,
            rightContent: local,
            fileSizeBytes: local.utf8.count,
            workingFaithfulFile: FaithfulTextFile.parseUTF8(data: Data(disk.utf8))
        )

        #expect(result.leftContent == disk)
        #expect(result.rightContent == local)
        #expect(result.hunks.count == 1)
        #expect(result.leftHighlights[3] == .modified)
        #expect(result.rightHighlights[3] == .modified)
    }

    @Test("MarkdownDocumentSession commits block edits, detects Makefile/Go tab indentation, and supports undo/redo")
    @MainActor
    func documentSessionBlockCommitTabDetectionAndUndoRedo() {
        let md = """
        # Demo

        ```makefile
        all:
        \tswift test
        ```

        - [ ] Todo item
        """
        let base = FaithfulTextFile.parseUTF8(data: Data(md.utf8))!
        let session = MarkdownDocumentSession()
        let (doc, _) = session.synchronize(
            relativePath: "README.md",
            normalizedText: base.normalizedText,
            baseFaithfulFile: base,
            gitChangedLines: [:],
            resetHistory: true
        )

        #expect(doc.blocks.count == 3)
        let codePayload = session.rawBlockPayload(startLine: doc.blocks[1].startLine, endLine: doc.blocks[1].endLine)
        #expect(codePayload.prefersTabIndent == true)
        #expect(codePayload.rawText.contains("\tswift test"))

        let (afterEdit, _) = session.commitBlockPatch(startLine: 1, endLine: 1, newText: "# Demo Updated")
        #expect(afterEdit.lines[0].text == "# Demo Updated")
        #expect(session.canUndo == true)

        let toggled = session.toggleTaskCheckbox(atLine: 8)
        #expect(toggled?.faithful.lines[7].text == "- [x] Todo item")

        let undone1 = session.undo()
        #expect(undone1?.faithful.lines[7].text == "- [ ] Todo item")

        let undone2 = session.undo()
        #expect(undone2?.faithful.lines[0].text == "# Demo")
        #expect(session.canRedo == true)

        let redone = session.redo()
        #expect(redone?.faithful.lines[0].text == "# Demo Updated")
    }

    @Test("MarkdownWebHost renders local relative repo images and blocks vibegit-repo href links")
    @MainActor
    func webViewRendersLocalRepoImagesAndBlocksInternalHref() async throws {
        let tmpRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("vibegit-md-webview-\(UUID().uuidString)", isDirectory: true)
        let imgDir = tmpRoot.appendingPathComponent("web/public", isDirectory: true)
        try FileManager.default.createDirectory(at: imgDir, withIntermediateDirectories: true)

        let host = MarkdownWebHost()
        defer {
            host.teardownImmediately()
            try? FileManager.default.removeItem(at: tmpRoot)
        }

        // Valid 1x1 transparent PNG
        let oneByOnePNG = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=")!
        try oneByOnePNG.write(to: imgDir.appendingPathComponent("icon-512.png"))

        let readme = """
        ![Hearth](web/public/icon-512.png)

        <img src="web/public/icon-512.png" width="64" />

        <a href="vibegit-repo://fake/secret.png">link</a>
        """
        let file = FaithfulTextFile.parseUTF8(data: Data(readme.utf8))!
        let doc = MarkdownRenderService.render(file: file, version: 1)
        let repo = RepoItem(
            name: "hearth",
            path: tmpRoot.path,
            branch: "main",
            dirtyCount: 0,
            worktrees: [],
            isWorktree: false
        )

        let webView = host.ensureWebView(allowRemoteImages: false)
        host.applyDocument(
            doc,
            repo: repo,
            markdownRelativePath: "README.md",
            isEditable: false,
            fontSize: 14,
            isDark: false,
            allowRemoteImages: false
        )

        let probeJS = """
        (() => {
          const imgs = Array.from(document.querySelectorAll("img"));
          const links = Array.from(document.querySelectorAll("a"));
          return JSON.stringify({
            imgCount: imgs.length,
            imgs: imgs.map(i => ({
              src: i.getAttribute("src") || "",
              complete: i.complete,
              naturalWidth: i.naturalWidth
            })),
            linkCount: links.length,
            firstLinkHasHref: links.length > 0 ? links[0].hasAttribute("href") : null
          });
        })()
        """

        struct ProbeResult: Decodable {
            struct ImgInfo: Decodable {
                let src: String
                let complete: Bool
                let naturalWidth: Int
            }
            let imgCount: Int
            let imgs: [ImgInfo]
            let linkCount: Int
            let firstLinkHasHref: Bool?
        }

        let deadline = Date().addingTimeInterval(5.0)
        var lastResult: ProbeResult?
        while Date() < deadline {
            try await Task.sleep(for: .milliseconds(50))
            if let json = try? await webView.evaluateJavaScript(probeJS) as? String,
               let data = json.data(using: .utf8),
               let parsed = try? JSONDecoder().decode(ProbeResult.self, from: data) {
                lastResult = parsed
                let allLoaded = parsed.imgCount == 2 && parsed.imgs.allSatisfy { $0.complete && $0.naturalWidth == 1 }
                if allLoaded && parsed.linkCount == 1 {
                    break
                }
            }
        }

        let result = try #require(lastResult, "Timed out waiting for WKWebView DOM probe")
        #expect(result.imgCount == 2)
        for img in result.imgs {
            #expect(img.src.hasPrefix("vibegit-repo://"), "Expected vibegit-repo:// src, got: \(img.src)")
            #expect(img.src.hasSuffix("/web/public/icon-512.png"), "Expected /web/public/icon-512.png suffix, got: \(img.src)")
            #expect(img.complete == true)
            #expect(img.naturalWidth == 1)
        }
        #expect(result.linkCount == 1)
        #expect(result.firstLinkHasHref == false)
    }

    @Test("MarkdownWebHost commits with autoSave on textarea blur only when modified")
    @MainActor
    func webViewCommitsWithAutoSaveOnBlurOnlyWhenModified() async throws {
        let host = MarkdownWebHost()
        defer { host.teardownImmediately() }

        let readme = "# Title\n\nParagraph text\n"
        let file = FaithfulTextFile.parseUTF8(data: Data(readme.utf8))!
        let session = MarkdownDocumentSession()
        let (doc, _) = session.synchronize(
            relativePath: "README.md",
            normalizedText: file.normalizedText,
            baseFaithfulFile: file,
            gitChangedLines: [:],
            resetHistory: true
        )

        struct CommitRecord: Equatable {
            let filePath: String
            let startLine: Int
            let endLine: Int
            let text: String
            let autoSave: Bool
        }
        var commits: [CommitRecord] = []

        var cbs = MarkdownWebHost.Callbacks()
        cbs.onOpenBlock = { _, startLine, endLine in
            session.rawBlockPayload(startLine: startLine, endLine: endLine)
        }
        cbs.onCommitBlock = { filePath, startLine, endLine, text, autoSave in
            commits.append(CommitRecord(filePath: filePath, startLine: startLine, endLine: endLine, text: text, autoSave: autoSave))
        }
        host.callbacks = cbs

        let webView = host.ensureWebView(allowRemoteImages: false)
        host.applyDocument(
            doc,
            repo: nil,
            markdownRelativePath: "README.md",
            isEditable: true,
            fontSize: 14,
            isDark: false,
            allowRemoteImages: false
        )

        // Wait until block 0 is rendered
        let readyDeadline = Date().addingTimeInterval(5.0)
        var blockReady = false
        while Date() < readyDeadline {
            try await Task.sleep(for: .milliseconds(40))
            if let count = try? await webView.evaluateJavaScript("document.querySelectorAll('.vg-block').length") as? Int,
               count >= 2 {
                blockReady = true
                break
            }
        }
        #expect(blockReady, "Timed out waiting for editable Markdown blocks")

        // 1. Open block 0, blur WITHOUT modifying -> must NOT emit commitBlock
        _ = try await webView.evaluateJavaScript("document.querySelectorAll('.vg-block .vg-edit-trigger')[0].click(); true;")
        let ta1Deadline = Date().addingTimeInterval(3.0)
        var ta1Ready = false
        while Date() < ta1Deadline {
            try await Task.sleep(for: .milliseconds(30))
            if let exists = try? await webView.evaluateJavaScript("!!document.querySelector('.vg-block-textarea')") as? Bool, exists {
                ta1Ready = true
                break
            }
        }
        #expect(ta1Ready, "Timed out waiting for textarea to mount (unmodified)")
        _ = try await webView.evaluateJavaScript("""
            (() => {
              const ta = document.querySelector('.vg-block-textarea');
              ta.focus();
              ta.dispatchEvent(new FocusEvent('blur', { bubbles: false }));
              return true;
            })()
        """)
        try await Task.sleep(for: .milliseconds(120))
        #expect(commits.isEmpty)

        // 2. Open block 0, modify text, blur -> MUST emit commitBlock with autoSave == false (memory-only unified save policy)
        _ = try await webView.evaluateJavaScript("document.querySelectorAll('.vg-block .vg-edit-trigger')[0].click(); true;")
        let ta2Deadline = Date().addingTimeInterval(3.0)
        var ta2Ready = false
        while Date() < ta2Deadline {
            try await Task.sleep(for: .milliseconds(30))
            if let exists = try? await webView.evaluateJavaScript("!!document.querySelector('.vg-block-textarea')") as? Bool, exists {
                ta2Ready = true
                break
            }
        }
        #expect(ta2Ready, "Timed out waiting for textarea to mount (modified)")
        _ = try await webView.evaluateJavaScript("""
            (() => {
              const ta = document.querySelector('.vg-block-textarea');
              ta.focus();
              ta.value = '# Title Modified';
              ta.dispatchEvent(new FocusEvent('blur', { bubbles: false }));
              return true;
            })()
        """)
        let commitDeadline = Date().addingTimeInterval(3.0)
        while Date() < commitDeadline && commits.isEmpty {
            try await Task.sleep(for: .milliseconds(30))
        }
        #expect(commits == [CommitRecord(filePath: "README.md", startLine: 1, endLine: 1, text: "# Title Modified", autoSave: false)])
    }
}
