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

    /// Deletes one or more rendered blocks (`startLine...endLine`, 1-based inclusive), swallowing one
    /// adjacent separator blank line and pushing the prior snapshot onto the document undo stack.
    func deleteBlocks(
        startLine: Int,
        endLine: Int
    ) -> (faithful: FaithfulTextFile, document: MarkdownRenderDocument) {
        let deleted = faithfulFile.deletingBlockRange(startLine: startLine, endLine: endLine)
        if deleted.normalizedText != faithfulFile.normalizedText {
            pushUndo(faithfulFile)
            faithfulFile = deleted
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

    /// Resolves a user-picked replacement image file into a Markdown link path.
    /// - Local files inside the active repo (outside `.git/`) return a POSIX relative path without copying.
    /// - Files outside the repo (or SSH-remote repos) are copied into `<mdDir>/assets/`.
    static func resolveReplacementImageLink(
        pickedFileURL: URL,
        repo: RepoItem,
        markdownRelativePath: String,
        gitRunner: GitRunner
    ) async throws -> (markdownLinkPath: String, repoAssetPath: String) {
        let mdDirRaw = (markdownRelativePath as NSString).deletingLastPathComponent
        let mdDir = (mdDirRaw == ".") ? "" : mdDirRaw

        if !repo.isRemote {
            let repoRoot = URL(fileURLWithPath: repo.path).resolvingSymlinksInPath().standardizedFileURL
            let resolvedPicked = pickedFileURL.resolvingSymlinksInPath().standardizedFileURL
            let rootPrefix = repoRoot.path.hasSuffix("/") ? repoRoot.path : (repoRoot.path + "/")
            if resolvedPicked.path.hasPrefix(rootPrefix) {
                let relFromRepo = String(resolvedPicked.path.dropFirst(rootPrefix.count))
                let segments = relFromRepo.split(separator: "/").map(String.init)
                if !segments.contains(".git") && !relFromRepo.isEmpty {
                    let mdDirParts = mdDir.isEmpty ? [] : mdDir.split(separator: "/").map(String.init)
                    let relativeLink = computeRelativePOSIXPath(fromDirParts: mdDirParts, toFileParts: segments)
                    return (relativeLink, relFromRepo)
                }
            }
        }

        // External file or SSH repo: copy into assets/ next to the Markdown file.
        let imageData = try Data(contentsOf: pickedFileURL)
        guard !imageData.isEmpty else {
            throw GitError.invalidInput("所选图片文件为空")
        }
        let rawExt = pickedFileURL.pathExtension.lowercased()
        let allowedExts: Set<String> = ["png", "jpg", "jpeg", "gif", "webp", "svg", "bmp", "heic", "tif", "tiff", "avif", "ico"]
        let ext = allowedExts.contains(rawExt) ? rawExt : "png"
        let baseRaw = pickedFileURL.deletingPathExtension().lastPathComponent
        let sanitizedBase = baseRaw
            .replacingOccurrences(of: #"[^\w\-.一-龥]+"#, with: "-", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: "-."))
        let stem = sanitizedBase.isEmpty ? "img" : String(sanitizedBase.prefix(40))
        let shortID = String(UUID().uuidString.prefix(4)).lowercased()
        let fileName = "\(stem)-\(shortID).\(ext)"

        let assetRelPath = mdDir.isEmpty ? "assets/\(fileName)" : "\(mdDir)/assets/\(fileName)"
        let markdownLinkPath = "assets/\(fileName)"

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
        return (markdownLinkPath, assetRelPath)
    }

    /// Replaces the URL of an image reference inside a Markdown block (inline `![alt](url)`,
    /// angle-bracket `![alt](<url>)`, or HTML `<img src="url">`).
    /// Prefers exact match on `oldRawSrc` at `occurrenceIndex`, falling back to `blockImageIndex`.
    static func replacingImageURL(
        in blockText: String,
        oldRawSrc: String,
        occurrenceIndex: Int,
        blockImageIndex: Int,
        newLinkPath: String
    ) -> String? {
        struct ImageTarget {
            let urlRange: Range<String.Index>
            let rawURL: String
            let isMarkdown: Bool
            let isAngleBracketed: Bool
        }

        let patterns: [(regex: NSRegularExpression, isMarkdown: Bool)] = {
            var list: [(NSRegularExpression, Bool)] = []
            // Inline Markdown image: ![alt](<url> optional-title) or ![alt](url optional-title)
            if let md = try? NSRegularExpression(
                pattern: #"!\[[^\]]*\]\(\s*(?:<([^>\n]+)>|([^\s\)\n]+))(?:\s+(?:"[^"]*"|'[^']*'|\([^)]*\)))?\s*\)"#
            ) {
                list.append((md, true))
            }
            // HTML <img ... src="..." / src='...' / src=unquoted>
            if let html = try? NSRegularExpression(
                pattern: #"<img\b[^>]*?\bsrc\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s>"']+))"#,
                options: [.caseInsensitive]
            ) {
                list.append((html, false))
            }
            return list
        }()

        var targets: [ImageTarget] = []
        let fullRange = NSRange(blockText.startIndex..<blockText.endIndex, in: blockText)
        for (regex, isMarkdown) in patterns {
            for match in regex.matches(in: blockText, range: fullRange) {
                if isMarkdown {
                    let angleGroup = match.range(at: 1)
                    let plainGroup = match.range(at: 2)
                    if angleGroup.location != NSNotFound, let r = Range(angleGroup, in: blockText) {
                        targets.append(ImageTarget(
                            urlRange: r,
                            rawURL: String(blockText[r]),
                            isMarkdown: true,
                            isAngleBracketed: true
                        ))
                    } else if plainGroup.location != NSNotFound, let r = Range(plainGroup, in: blockText) {
                        targets.append(ImageTarget(
                            urlRange: r,
                            rawURL: String(blockText[r]),
                            isMarkdown: true,
                            isAngleBracketed: false
                        ))
                    }
                } else {
                    for g in 1...3 {
                        let ns = match.range(at: g)
                        if ns.location != NSNotFound, let r = Range(ns, in: blockText) {
                            targets.append(ImageTarget(
                                urlRange: r,
                                rawURL: String(blockText[r]),
                                isMarkdown: false,
                                isAngleBracketed: false
                            ))
                            break
                        }
                    }
                }
            }
        }

        targets.sort { $0.urlRange.lowerBound < $1.urlRange.lowerBound }
        guard !targets.isEmpty else { return nil }

        let chosen: ImageTarget?
        if !oldRawSrc.isEmpty {
            let matching = targets.filter { $0.rawURL == oldRawSrc }
            if occurrenceIndex >= 0 && occurrenceIndex < matching.count {
                chosen = matching[occurrenceIndex]
            } else if let first = matching.first {
                chosen = first
            } else if blockImageIndex >= 0 && blockImageIndex < targets.count {
                chosen = targets[blockImageIndex]
            } else {
                chosen = nil
            }
        } else if blockImageIndex >= 0 && blockImageIndex < targets.count {
            chosen = targets[blockImageIndex]
        } else {
            chosen = nil
        }

        guard let target = chosen else { return nil }
        let formattedReplacement: String
        if target.isMarkdown && !target.isAngleBracketed && (newLinkPath.contains(" ") || newLinkPath.contains("(") || newLinkPath.contains(")")) {
            formattedReplacement = "<\(newLinkPath)>"
        } else {
            formattedReplacement = newLinkPath
        }

        var updated = blockText
        updated.replaceSubrange(target.urlRange, with: formattedReplacement)
        return updated
    }

    /// Replaces an image URL inside a block, or falls back to updating the matching reference-link
    /// definition line `[ref]: oldRawSrc` elsewhere in the document.
    func replaceImage(
        startLine: Int,
        endLine: Int,
        oldRawSrc: String,
        occurrenceIndex: Int,
        blockImageIndex: Int,
        newLinkPath: String
    ) -> (faithful: FaithfulTextFile, document: MarkdownRenderDocument)? {
        let payload = rawBlockPayload(startLine: startLine, endLine: endLine)
        if let updatedBlock = Self.replacingImageURL(
            in: payload.rawText,
            oldRawSrc: oldRawSrc,
            occurrenceIndex: occurrenceIndex,
            blockImageIndex: blockImageIndex,
            newLinkPath: newLinkPath
        ) {
            return commitBlockPatch(startLine: startLine, endLine: endLine, newText: updatedBlock)
        }

        // Fallback: check reference-style image definition `[label]: oldRawSrc`
        guard !oldRawSrc.isEmpty,
              let refRegex = try? NSRegularExpression(
                  pattern: #"^[ \t]*\[[^\]]+\]:[ \t]*(?:<([^>\n]+)>|([^\s\n]+))"#
              ) else {
            return nil
        }

        // If the block explicitly uses `![alt][ref]`, prefer that label first.
        var preferredLabels = Set<String>()
        if let useRegex = try? NSRegularExpression(pattern: #"!\[([^\]]*)\]\[([^\]]*)\]"#) {
            let nsRange = NSRange(payload.rawText.startIndex..<payload.rawText.endIndex, in: payload.rawText)
            for match in useRegex.matches(in: payload.rawText, range: nsRange) {
                if let labelRange = Range(match.range(at: 2), in: payload.rawText) {
                    let lbl = String(payload.rawText[labelRange]).trimmingCharacters(in: .whitespaces).lowercased()
                    if !lbl.isEmpty {
                        preferredLabels.insert(lbl)
                    } else if let altRange = Range(match.range(at: 1), in: payload.rawText) {
                        preferredLabels.insert(String(payload.rawText[altRange]).trimmingCharacters(in: .whitespaces).lowercased())
                    }
                }
            }
        }

        func patchRefLine(at idx: Int) -> (FaithfulTextFile, MarkdownRenderDocument)? {
            let lineText = faithfulFile.lines[idx].text
            let nsRange = NSRange(lineText.startIndex..<lineText.endIndex, in: lineText)
            guard let match = refRegex.firstMatch(in: lineText, range: nsRange) else { return nil }
            let angleNS = match.range(at: 1)
            let plainNS = match.range(at: 2)
            let urlRange: Range<String.Index>
            let urlStr: String
            let isAngle: Bool
            if angleNS.location != NSNotFound, let r = Range(angleNS, in: lineText) {
                urlRange = r
                urlStr = String(lineText[r])
                isAngle = true
            } else if plainNS.location != NSNotFound, let r = Range(plainNS, in: lineText) {
                urlRange = r
                urlStr = String(lineText[r])
                isAngle = false
            } else {
                return nil
            }
            guard urlStr == oldRawSrc else { return nil }
            if !preferredLabels.isEmpty,
               let openIdx = lineText.firstIndex(of: "["),
               let closeIdx = lineText[lineText.index(after: openIdx)...].firstIndex(of: "]") {
                let defLabel = String(lineText[lineText.index(after: openIdx)..<closeIdx]).trimmingCharacters(in: .whitespaces).lowercased()
                guard preferredLabels.contains(defLabel) else { return nil }
            }
            var updatedLine = lineText
            let replacement = (!isAngle && newLinkPath.contains(" ")) ? "<\(newLinkPath)>" : newLinkPath
            updatedLine.replaceSubrange(urlRange, with: replacement)
            return commitBlockPatch(startLine: idx + 1, endLine: idx + 1, newText: updatedLine)
        }

        for idx in faithfulFile.lines.indices {
            if let result = patchRefLine(at: idx) {
                return result
            }
        }
        return nil
    }

    private static func computeRelativePOSIXPath(fromDirParts: [String], toFileParts: [String]) -> String {
        var common = 0
        while common < fromDirParts.count && common < toFileParts.count - 1 && fromDirParts[common] == toFileParts[common] {
            common += 1
        }
        let upCount = max(0, fromDirParts.count - common)
        let prefix = Array(repeating: "..", count: upCount)
        let tail = Array(toFileParts[common...])
        return (prefix + tail).joined(separator: "/")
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
