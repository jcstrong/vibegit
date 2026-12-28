import Foundation

/// Manages the active Markdown document's byte-faithful state, rendered blocks,
/// block-level undo/redo stack, indent-style detection, and pasted image persistence.
@MainActor
final class MarkdownDocumentSession {
    struct BlockEditPayload: Sendable {
        let rawText: String
        let prefersTabIndent: Bool
    }

    private static let maxUndoDepth = 100

    private(set) var relativePath: String = ""
    private(set) var version: Int = 0
    private(set) var faithfulFile: FaithfulTextFile = FaithfulTextFile()
    private(set) var renderedDocument: MarkdownRenderDocument = MarkdownRenderDocument(
        version: 0,
        lineCount: 0,
        blocks: [],
        headings: []
    )
    private(set) var gitChangedLines: [Int: MarkdownBlockGitChange] = [:]

    private var undoStack: [FaithfulTextFile] = []
    private var redoStack: [FaithfulTextFile] = []

    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }

    /// Loads or synchronizes the session from a working/commit document.
    /// Returns the IDs of blocks whose rendered HTML changed relative to the previous snapshot
    /// (used for subtle AI-change highlight animations).
    @discardableResult
    func synchronize(
        relativePath: String,
        normalizedText: String,
        baseFaithfulFile: FaithfulTextFile?,
        gitChangedLines: [Int: MarkdownBlockGitChange],
        resetHistory: Bool
    ) -> (document: MarkdownRenderDocument, changedBlockIDs: [String]) {
        let isSameFile = (self.relativePath == relativePath)
        self.relativePath = relativePath
        self.gitChangedLines = gitChangedLines

        let nextFaithful: FaithfulTextFile
        if let base = baseFaithfulFile {
            nextFaithful = base.applyingNormalizedText(normalizedText)
        } else if let parsed = FaithfulTextFile.parseUTF8(data: Data(normalizedText.utf8)) {
            nextFaithful = parsed
        } else {
            nextFaithful = FaithfulTextFile()
        }

        if resetHistory || !isSameFile {
            undoStack.removeAll()
            redoStack.removeAll()
        }

        let previousHashesBySlot: [Int: String] = isSameFile
            ? Dictionary(uniqueKeysWithValues: renderedDocument.blocks.enumerated().map { ($0.offset, $0.element.htmlHash) })
            : [:]

        self.faithfulFile = nextFaithful
        self.version += 1
        let rendered = MarkdownRenderService.render(
            file: nextFaithful,
            version: self.version,
            gitChangedLines: gitChangedLines
        )
        self.renderedDocument = rendered

        var changedIDs: [String] = []
        if isSameFile && !previousHashesBySlot.isEmpty {
            for (idx, block) in rendered.blocks.enumerated() {
                if previousHashesBySlot[idx] != block.htmlHash {
                    changedIDs.append(block.blockID)
                }
            }
        }

        return (rendered, changedIDs)
    }

    /// Extracts raw lines for a 1-based inclusive block range `[startLine...endLine]`
    /// and detects whether Tab should insert literal `\t` (Go/Makefile/TSV fences or existing tab indents).
    func rawBlockPayload(startLine: Int, endLine: Int) -> BlockEditPayload {
        guard !faithfulFile.lines.isEmpty else {
            return BlockEditPayload(rawText: "", prefersTabIndent: false)
        }
        let s = max(1, min(startLine, faithfulFile.lines.count))
        let e = max(s, min(endLine, faithfulFile.lines.count))
        let slice = faithfulFile.lines[(s - 1)..<e].map(\.text)
        let prefersTab = Self.detectPrefersTabIndent(lines: slice)
        return BlockEditPayload(
            rawText: slice.joined(separator: "\n"),
            prefersTabIndent: prefersTab
        )
    }

    /// Commits a block-level edit, pushing the prior state onto the document undo stack.
    func commitBlockPatch(
        startLine: Int,
        endLine: Int,
        newText: String
    ) -> (faithful: FaithfulTextFile, document: MarkdownRenderDocument) {
        let newLines = Self.splitBlockNewText(newText)
        let patched = faithfulFile.applyingBlockPatch(
            startLine: startLine,
            endLine: endLine,
            newLines: newLines
        )
        if patched.normalizedText != faithfulFile.normalizedText {
            pushUndo(faithfulFile)
            faithfulFile = patched
            version += 1
            renderedDocument = MarkdownRenderService.render(
                file: faithfulFile,
                version: version,
                gitChangedLines: gitChangedLines
            )
        }
        return (faithfulFile, renderedDocument)
    }

    /// Computes preview normalized text for an in-progress draft without mutating undo history.
    func previewNormalizedText(
        startLine: Int,
        endLine: Int,
        draftText: String
    ) -> String {
        let newLines = Self.splitBlockNewText(draftText)
        let patched = faithfulFile.applyingBlockPatch(
            startLine: startLine,
            endLine: endLine,
            newLines: newLines
        )
        return patched.normalizedText
    }

    /// Toggles a GFM task list item checkbox (`- [ ]` <-> `- [x]`) on a 1-based line.
    func toggleTaskCheckbox(atLine lineNumber: Int) -> (faithful: FaithfulTextFile, document: MarkdownRenderDocument)? {
        guard let toggled = faithfulFile.togglingTaskCheckbox(atLine: lineNumber) else {
            return nil
        }
        pushUndo(faithfulFile)
        faithfulFile = toggled
        version += 1
        renderedDocument = MarkdownRenderService.render(
            file: faithfulFile,
            version: version,
            gitChangedLines: gitChangedLines
        )
        return (faithfulFile, renderedDocument)
    }

    func undo() -> (faithful: FaithfulTextFile, document: MarkdownRenderDocument)? {
        guard let previous = undoStack.popLast() else { return nil }
        redoStack.append(faithfulFile)
        faithfulFile = previous
        version += 1
        renderedDocument = MarkdownRenderService.render(
            file: faithfulFile,
            version: version,
            gitChangedLines: gitChangedLines
        )
        return (faithfulFile, renderedDocument)
    }

    func redo() -> (faithful: FaithfulTextFile, document: MarkdownRenderDocument)? {
        guard let next = redoStack.popLast() else { return nil }
        undoStack.append(faithfulFile)
        faithfulFile = next
        version += 1
        renderedDocument = MarkdownRenderService.render(
            file: faithfulFile,
            version: version,
            gitChangedLines: gitChangedLines
        )
        return (faithfulFile, renderedDocument)
    }

    /// Persists a pasted clipboard image into `assets/` next to the Markdown file (or repo root `assets/`)
    /// and returns the relative Markdown image path.
    static func savePastedImage(
        base64Data: String,
        mimeType: String,
        repo: RepoItem,
        markdownRelativePath: String,
        gitRunner: GitRunner
    ) async throws -> String {
        guard let imageData = Data(base64Encoded: base64Data, options: .ignoreUnknownCharacters),
              !imageData.isEmpty else {
            throw GitError.invalidInput("无效的剪贴板图片数据")
        }

        let ext: String
        switch mimeType.lowercased() {
        case "image/jpeg", "image/jpg": ext = "jpg"
        case "image/gif": ext = "gif"
        case "image/webp": ext = "webp"
        default: ext = "png"
        }

        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let stamp = formatter.string(from: Date())
        let shortID = String(UUID().uuidString.prefix(4)).lowercased()
        let fileName = "img-\(stamp)-\(shortID).\(ext)"

        let mdDir = (markdownRelativePath as NSString).deletingLastPathComponent
        let assetRelPath: String
        let markdownLinkPath: String
        if mdDir.isEmpty || mdDir == "." {
            assetRelPath = "assets/\(fileName)"
            markdownLinkPath = "assets/\(fileName)"
        } else {
            assetRelPath = "\(mdDir)/assets/\(fileName)"
            markdownLinkPath = "assets/\(fileName)"
        }

        if !repo.isRemote {
            let fullDir = URL(fileURLWithPath: repo.path)
                .appendingPathComponent((assetRelPath as NSString).deletingLastPathComponent)
            try FileManager.default.createDirectory(at: fullDir, withIntermediateDirectories: true)
        } else if let host = repo.sshHost {
            let remoteDir = repo.location.appendingRelativePath((assetRelPath as NSString).deletingLastPathComponent)
            let mkdirCmd = "mkdir -p \(SSHTransport.shellEscape(remoteDir))"
            _ = try await SSHTransport().runRemoteShell(host: host, command: mkdirCmd)
        }

        _ = try await gitRunner.writeWorkingFileData(
            in: repo.path,
            relativePath: assetRelPath,
            data: imageData
        )
        return markdownLinkPath
    }

    // MARK: - Helpers

    private func pushUndo(_ snapshot: FaithfulTextFile) {
        undoStack.append(snapshot)
        if undoStack.count > Self.maxUndoDepth {
            undoStack.removeFirst(undoStack.count - Self.maxUndoDepth)
        }
        redoStack.removeAll()
    }

    private static func splitBlockNewText(_ text: String) -> [String] {
        // Normalize any CR/CRLF coming from pasted clipboard text inside <textarea>
        let normalized = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        if normalized.isEmpty {
            return []
        }
        return normalized.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    }

    private static func detectPrefersTabIndent(lines: [String]) -> Bool {
        if let first = lines.first?.trimmingCharacters(in: .whitespaces).lowercased() {
            if first.hasPrefix("```") || first.hasPrefix("~~~") {
                let info = first.dropFirst(3).trimmingCharacters(in: .whitespaces)
                let lang = info.split(whereSeparator: { $0.isWhitespace || $0 == "{" }).first.map(String.init) ?? ""
                if ["go", "golang", "make", "makefile", "mk", "tsv"].contains(lang) {
                    return true
                }
            }
        }
        for line in lines {
            if line.hasPrefix("\t") {
                return true
            }
        }
        return false
    }

    static func mapGitHighlights(_ highlights: [Int: SideLineHighlight]) -> [Int: MarkdownBlockGitChange] {
        var result: [Int: MarkdownBlockGitChange] = [:]
        result.reserveCapacity(highlights.count)
        for (line, kind) in highlights {
            switch kind {
            case .added: result[line] = .added
            case .modified: result[line] = .modified
            case .deleted: result[line] = .deleted
            case .unchanged: break
            }
        }
        return result
    }
}
