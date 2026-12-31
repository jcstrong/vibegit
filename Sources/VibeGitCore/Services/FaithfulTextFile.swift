import Foundation
import CryptoKit
import Darwin

/// Line ending style for a single line in a text file.
public enum TextEOL: String, Sendable, Equatable, Codable {
    case lf = "\n"
    case crlf = "\r\n"
    case cr = "\r"
    case none = ""

    public var bytes: [UInt8] {
        switch self {
        case .lf: return [0x0A]
        case .crlf: return [0x0D, 0x0A]
        case .cr: return [0x0D]
        case .none: return []
        }
    }
}

/// A single logical line paired with its original line-ending terminator.
public struct FaithfulLine: Sendable, Equatable {
    public var text: String
    public var eol: TextEOL

    public init(text: String, eol: TextEOL) {
        self.text = text
        self.eol = eol
    }
}

public enum FaithfulWriteError: LocalizedError, Sendable, Equatable {
    case diskConflict(expectedSHA256: String, actualSHA256: String)
    case ioFailed(String)

    public var errorDescription: String? {
        switch self {
        case .diskConflict:
            return "磁盘上的文件已被外部进程修改，已阻止覆盖以保护外部改动。"
        case let .ioFailed(message):
            return message
        }
    }
}

/// Byte-faithful UTF-8 text file representation.
/// Preserves UTF-8 BOM, per-line EOL (`\n`, `\r\n`, `\r`, or missing trailing newline),
/// and provides zero-dirty-diff line-level patch & full-text reconciliation plus POSIX-safe writes.
public struct FaithfulTextFile: Sendable, Equatable {
    public static let utf8BOMBytes: [UInt8] = [0xEF, 0xBB, 0xBF]

    public var hasUTF8BOM: Bool
    public var lines: [FaithfulLine]
    public var dominantEOL: TextEOL
    public var diskSHA256: String

    public init(
        hasUTF8BOM: Bool = false,
        lines: [FaithfulLine] = [],
        dominantEOL: TextEOL = .lf,
        diskSHA256: String = ""
    ) {
        self.hasUTF8BOM = hasUTF8BOM
        self.lines = lines
        self.dominantEOL = dominantEOL == .none ? .lf : dominantEOL
        self.diskSHA256 = diskSHA256
    }

    /// Computes lowercase hex SHA-256 digest of arbitrary bytes.
    public static func sha256Hex(of data: Data) -> String {
        let digest = SHA256.hash(data: data)
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    /// Parses raw UTF-8 `Data` without normalizing line endings or stripping BOM silently.
    /// Returns `nil` if the bytes are not valid UTF-8.
    public static func parseUTF8(data: Data) -> FaithfulTextFile? {
        let hash = sha256Hex(of: data)
        let bytes = Array(data)
        var offset = 0
        var hasBOM = false

        if bytes.count >= 3,
           bytes[0] == 0xEF,
           bytes[1] == 0xBB,
           bytes[2] == 0xBF {
            hasBOM = true
            offset = 3
        }

        if offset == bytes.count {
            return FaithfulTextFile(
                hasUTF8BOM: hasBOM,
                lines: [],
                dominantEOL: .lf,
                diskSHA256: hash
            )
        }

        // Validate UTF-8 on the payload slice before line splitting.
        let payloadSlice = data.subdata(in: offset..<bytes.count)
        guard String(data: payloadSlice, encoding: .utf8) != nil else {
            return nil
        }

        var parsedLines: [FaithfulLine] = []
        var lfCount = 0
        var crlfCount = 0
        var crCount = 0
        var firstEOL: TextEOL?

        var lineStart = offset
        var i = offset
        while i < bytes.count {
            let b = bytes[i]
            if b == 0x0D { // \r
                let lineText = decodeUTF8Slice(bytes: bytes, start: lineStart, end: i)
                if i + 1 < bytes.count && bytes[i + 1] == 0x0A {
                    parsedLines.append(FaithfulLine(text: lineText, eol: .crlf))
                    crlfCount += 1
                    if firstEOL == nil { firstEOL = .crlf }
                    i += 2
                } else {
                    parsedLines.append(FaithfulLine(text: lineText, eol: .cr))
                    crCount += 1
                    if firstEOL == nil { firstEOL = .cr }
                    i += 1
                }
                lineStart = i
            } else if b == 0x0A { // \n
                let lineText = decodeUTF8Slice(bytes: bytes, start: lineStart, end: i)
                parsedLines.append(FaithfulLine(text: lineText, eol: .lf))
                lfCount += 1
                if firstEOL == nil { firstEOL = .lf }
                i += 1
                lineStart = i
            } else {
                i += 1
            }
        }

        if lineStart < bytes.count {
            let tailText = decodeUTF8Slice(bytes: bytes, start: lineStart, end: bytes.count)
            parsedLines.append(FaithfulLine(text: tailText, eol: .none))
        }

        let dominant = resolveDominantEOL(
            lfCount: lfCount,
            crlfCount: crlfCount,
            crCount: crCount,
            firstEOL: firstEOL
        )

        return FaithfulTextFile(
            hasUTF8BOM: hasBOM,
            lines: parsedLines,
            dominantEOL: dominant,
            diskSHA256: hash
        )
    }

    /// BOM-free, LF-normalized text suitable for editors (`NSTextView`, `<textarea>`, `cmark-gfm`).
    public var normalizedText: String {
        guard !lines.isEmpty else { return "" }
        var output = String()
        output.reserveCapacity(lines.reduce(0) { $0 + $1.text.utf8.count + 1 })
        for line in lines {
            output.append(line.text)
            if line.eol != .none {
                output.append("\n")
            }
        }
        return output
    }

    /// Reconstructs exact raw bytes preserving BOM and every line's original EOL.
    public func serialize() -> Data {
        var bytes: [UInt8] = []
        let estimated = (hasUTF8BOM ? 3 : 0) + lines.reduce(0) { $0 + $1.text.utf8.count + 2 }
        bytes.reserveCapacity(estimated)

        if hasUTF8BOM {
            bytes.append(contentsOf: Self.utf8BOMBytes)
        }
        for line in lines {
            bytes.append(contentsOf: line.text.utf8)
            bytes.append(contentsOf: line.eol.bytes)
        }
        return Data(bytes)
    }

    /// Applies a 1-based inclusive line-range patch (`startLine...endLine`) with raw lines (no trailing EOLs).
    /// Unedited lines never change; replaced lines inherit original EOLs; trailing-newline presence is preserved.
    public func applyingBlockPatch(
        startLine: Int,
        endLine: Int,
        newLines: [String]
    ) -> FaithfulTextFile {
        var copy = self

        // Handle empty file insertion cleanly
        if copy.lines.isEmpty {
            let eol = copy.dominantEOL == .none ? .lf : copy.dominantEOL
            copy.lines = newLines.map { FaithfulLine(text: $0, eol: eol) }
            return copy
        }

        let clampedStart = max(1, min(startLine, copy.lines.count + 1))
        let clampedEnd = max(clampedStart - 1, min(endLine, copy.lines.count))
        let startIdx = clampedStart - 1
        let endIdxExclusive = clampedEnd

        let oldSlice = Array(copy.lines[startIdx..<endIdxExclusive])
        let touchesOriginalLastLine = (endIdxExclusive == copy.lines.count) && !oldSlice.isEmpty
        let originalLastWasNone = touchesOriginalLastLine && (copy.lines.last?.eol == TextEOL.none)

        let patchedSlice = Self.reconcileLines(
            oldSlice: oldSlice,
            newTexts: newLines,
            dominantEOL: copy.dominantEOL
        )

        copy.lines.replaceSubrange(startIdx..<endIdxExclusive, with: patchedSlice)

        // Enforce structural EOL invariants:
        // 1. All non-final lines must have a concrete line terminator.
        if copy.lines.count > 1 {
            for idx in 0..<(copy.lines.count - 1) where copy.lines[idx].eol == .none {
                copy.lines[idx].eol = copy.dominantEOL
            }
        }
        // 2. If the patch touched the original last line and it had no trailing newline,
        //    keep the new last line terminator as `.none`.
        if touchesOriginalLastLine && !patchedSlice.isEmpty && !copy.lines.isEmpty {
            if originalLastWasNone {
                copy.lines[copy.lines.count - 1].eol = .none
            } else if copy.lines[copy.lines.count - 1].eol == .none {
                copy.lines[copy.lines.count - 1].eol = copy.dominantEOL
            }
        }

        return copy
    }

    /// Deletes a 1-based inclusive line range (`startLine...endLine`) representing one or more Markdown blocks,
    /// swallowing at most one adjacent separator blank line so deletion never leaves double blank lines
    /// or stray leading/trailing empty lines. Unrelated lines preserve their exact original EOLs.
    public func deletingBlockRange(startLine: Int, endLine: Int) -> FaithfulTextFile {
        guard !lines.isEmpty else { return self }
        let s = max(1, min(startLine, lines.count))
        let e = max(s, min(endLine, lines.count))

        func isBlankLine(_ oneBasedLine: Int) -> Bool {
            lines[oneBasedLine - 1].text.trimmingCharacters(in: .whitespaces).isEmpty
        }

        var effectiveStart = s
        var effectiveEnd = e

        if s > 1 && e < lines.count && isBlankLine(s - 1) && isBlankLine(e + 1) {
            effectiveEnd = e + 1
        } else if s == 1 && e < lines.count && isBlankLine(e + 1) {
            effectiveEnd = e + 1
        } else if e == lines.count && s > 1 && isBlankLine(s - 1) {
            effectiveStart = s - 1
        }

        return applyingBlockPatch(
            startLine: effectiveStart,
            endLine: effectiveEnd,
            newLines: []
        )
    }

    /// Reconciles an arbitrary edited LF-normalized full document text back onto this file's
    /// original line-ending structure using line-level Myers diff (`CollectionDifference`).
    /// Used by both Markdown full-mode transitions and existing `NSTextView` source/diff saves.
    public func applyingNormalizedText(_ newNormalizedText: String) -> FaithfulTextFile {
        var copy = self
        if newNormalizedText.isEmpty {
            copy.lines = []
            return copy
        }

        let parsedNew = Self.splitNormalizedLines(newNormalizedText)
        let newTexts = parsedNew.map(\.text)
        var reconciled = Self.reconcileLines(
            oldSlice: copy.lines,
            newTexts: newTexts,
            dominantEOL: copy.dominantEOL
        )

        // Re-apply explicit trailing newline presence from the normalized text.
        if !reconciled.isEmpty {
            for idx in 0..<(reconciled.count - 1) where reconciled[idx].eol == .none {
                reconciled[idx].eol = copy.dominantEOL
            }
            let lastHasNewline = parsedNew[parsedNew.count - 1].hasNewline
            if !lastHasNewline {
                reconciled[reconciled.count - 1].eol = .none
            } else if reconciled[reconciled.count - 1].eol == .none {
                reconciled[reconciled.count - 1].eol = copy.dominantEOL
            }
        }

        copy.lines = reconciled
        return copy
    }

    /// Toggles a Markdown GFM task list item checkbox (`- [ ]` <-> `- [x]`) on a 1-based line
    /// without touching indentation, list marker (`-`/`*`/`+`/`1.`), or any other character.
    public func togglingTaskCheckbox(atLine lineNumber: Int) -> FaithfulTextFile? {
        let idx = lineNumber - 1
        guard idx >= 0 && idx < lines.count else { return nil }
        let line = lines[idx].text

        // Match optional leading spaces/tabs, optional blockquote `>` prefixes, list marker, spaces, then `[ ]` / `[x]` / `[X]`.
        guard let range = Self.taskCheckboxBracketRange(in: line) else {
            return nil
        }

        let currentChar = line[range]
        let replacement = (currentChar == " ") ? "x" : " "
        var updated = line
        updated.replaceSubrange(range, with: replacement)

        var copy = self
        copy.lines[idx].text = updated
        return copy
    }

    /// Finds the exact character range of the state character inside `[ ]` / `[x]` / `[X]`
    /// on a GFM task list line.
    public static func taskCheckboxBracketRange(in line: String) -> Range<String.Index>? {
        var i = line.startIndex
        let end = line.endIndex

        func skipSpacesAndTabs() {
            while i < end && (line[i] == " " || line[i] == "\t") {
                i = line.index(after: i)
            }
        }

        skipSpacesAndTabs()
        // Allow nested blockquote markers `> `
        while i < end && line[i] == ">" {
            i = line.index(after: i)
            skipSpacesAndTabs()
        }

        guard i < end else { return nil }

        // Unordered list marker `-`, `*`, `+` OR ordered list marker `1.` / `1)`
        if line[i] == "-" || line[i] == "*" || line[i] == "+" {
            i = line.index(after: i)
        } else if line[i].isNumber {
            while i < end && line[i].isNumber {
                i = line.index(after: i)
            }
            guard i < end && (line[i] == "." || line[i] == ")") else { return nil }
            i = line.index(after: i)
        } else {
            return nil
        }

        // At least one space/tab after list marker
        let afterMarker = i
        skipSpacesAndTabs()
        guard i > afterMarker else { return nil }

        // Expect `[` + (` ` | `x` | `X`) + `]` followed by whitespace or end-of-line
        guard i < end && line[i] == "[" else { return nil }
        let stateStart = line.index(after: i)
        guard stateStart < end else { return nil }
        let stateChar = line[stateStart]
        guard stateChar == " " || stateChar == "x" || stateChar == "X" else { return nil }
        let stateEnd = line.index(after: stateStart)
        guard stateEnd < end && line[stateEnd] == "]" else { return nil }
        let afterClose = line.index(after: stateEnd)
        if afterClose < end && line[afterClose] != " " && line[afterClose] != "\t" {
            return nil
        }
        return stateStart..<stateEnd
    }

    // MARK: - POSIX-Safe Local Write (Preserves Symlinks, Hard Links, Mode & xattrs)

    /// Writes `data` safely to `fileURL` on local disk:
    /// - Resolves symlinks via `realpath` so symlinks are never replaced with regular files (`git typechange`).
    /// - Optionally verifies current disk SHA-256 equals `expectedSHA256` (CAS) to prevent overwriting external Agent edits.
    /// - When `st_nlink == 1`, creates a sibling temp file, clones POSIX mode/ACL/xattrs via `copyfile(..., COPYFILE_METADATA)`,
    ///   writes, `fsync`s, and atomically `rename`s onto the resolved target.
    /// - When `st_nlink > 1` (hard link) or sibling temp creation is denied, falls back to in-place `O_WRONLY | O_TRUNC` + `fsync`.
    /// Returns the SHA-256 hex digest of the written bytes.
    @discardableResult
    public static func writeDataSafely(
        _ data: Data,
        to fileURL: URL,
        expectedSHA256: String? = nil
    ) throws -> String {
        let originalPath = fileURL.path
        let targetPath = resolveWriteTargetPath(originalPath)

        var st = stat()
        let targetExists = (stat(targetPath, &st) == 0)

        if targetExists, let expectedSHA256 {
            let currentData = try Data(contentsOf: URL(fileURLWithPath: targetPath))
            let actualSHA = sha256Hex(of: currentData)
            if actualSHA != expectedSHA256 {
                throw FaithfulWriteError.diskConflict(
                    expectedSHA256: expectedSHA256,
                    actualSHA256: actualSHA
                )
            }
        }

        let targetURL = URL(fileURLWithPath: targetPath)
        let parentDir = targetURL.deletingLastPathComponent().path
        let baseName = targetURL.lastPathComponent

        if !targetExists {
            try FileManager.default.createDirectory(
                atPath: parentDir,
                withIntermediateDirectories: true
            )
        }

        let preserveHardLink = targetExists && st.st_nlink > 1
        if !preserveHardLink {
            let tmpPath = (parentDir as NSString).appendingPathComponent(
                ".\(baseName).vibegit.tmp.\(UUID().uuidString)"
            )
            let initialMode: mode_t = targetExists ? (st.st_mode & 0o7777) : 0o644
            let fd = open(tmpPath, O_WRONLY | O_CREAT | O_EXCL, initialMode)
            if fd >= 0 {
                do {
                    if targetExists {
                        // Best-effort clone of permissions, ACLs, and extended attributes.
                        _ = copyfile(targetPath, tmpPath, nil, copyfile_flags_t(COPYFILE_METADATA))
                        _ = fchmod(fd, st.st_mode & 0o7777)
                    }
                    try writeAllBytes(data, toFD: fd, pathForError: tmpPath)
                    _ = fsync(fd)
                    close(fd)
                    if rename(tmpPath, targetPath) != 0 {
                        let errCode = errno
                        _ = unlink(tmpPath)
                        throw FaithfulWriteError.ioFailed(
                            "原子替换文件失败 (\(targetPath)): \(String(cString: strerror(errCode)))"
                        )
                    }
                    return sha256Hex(of: data)
                } catch {
                    close(fd)
                    _ = unlink(tmpPath)
                    throw error
                }
            } else {
                let errCode = errno
                // Only fall back to in-place write when parent directory rejects temp file creation
                // and the target already exists.
                guard targetExists && (errCode == EACCES || errCode == EPERM || errCode == EROFS) else {
                    throw FaithfulWriteError.ioFailed(
                        "创建临时文件失败 (\(tmpPath)): \(String(cString: strerror(errCode)))"
                    )
                }
            }
        }

        // In-place write for hard links (`st_nlink > 1`) or read-only parent directory.
        let fd = open(targetPath, O_WRONLY | O_TRUNC)
        guard fd >= 0 else {
            let errCode = errno
            throw FaithfulWriteError.ioFailed(
                "原地打开文件写入失败 (\(targetPath)): \(String(cString: strerror(errCode)))"
            )
        }
        defer { close(fd) }
        try writeAllBytes(data, toFD: fd, pathForError: targetPath)
        _ = fsync(fd)
        return sha256Hex(of: data)
    }

    /// Convenience helper: writes this `FaithfulTextFile` safely to `fileURL` and returns an updated copy
    /// whose `diskSHA256` matches the written bytes.
    public func writeSafely(
        to fileURL: URL,
        checkCAS: Bool = false
    ) throws -> FaithfulTextFile {
        let payload = serialize()
        let newHash = try Self.writeDataSafely(
            payload,
            to: fileURL,
            expectedSHA256: checkCAS && !diskSHA256.isEmpty ? diskSHA256 : nil
        )
        var updated = self
        updated.diskSHA256 = newHash
        return updated
    }

    // MARK: - Internal Reconciliation & Helpers

    private static func resolveWriteTargetPath(_ path: String) -> String {
        var lst = stat()
        guard lstat(path, &lst) == 0, (lst.st_mode & S_IFMT) == S_IFLNK else {
            return path
        }
        if let resolvedPtr = realpath(path, nil) {
            defer { free(resolvedPtr) }
            return String(cString: resolvedPtr)
        }
        // Dangling symlink: resolve relative link target against symlink parent dir.
        if let linkTarget = try? FileManager.default.destinationOfSymbolicLink(atPath: path) {
            if linkTarget.hasPrefix("/") {
                return URL(fileURLWithPath: linkTarget).standardizedFileURL.path
            }
            let parent = URL(fileURLWithPath: path).deletingLastPathComponent()
            return parent.appendingPathComponent(linkTarget).standardizedFileURL.path
        }
        return path
    }

    private static func writeAllBytes(_ data: Data, toFD fd: Int32, pathForError: String) throws {
        guard !data.isEmpty else { return }
        try data.withUnsafeBytes { rawBuffer in
            guard let basePtr = rawBuffer.baseAddress else { return }
            var writtenTotal = 0
            let total = rawBuffer.count
            while writtenTotal < total {
                let remaining = total - writtenTotal
                let n = Darwin.write(fd, basePtr.advanced(by: writtenTotal), remaining)
                if n < 0 {
                    if errno == EINTR { continue }
                    let errCode = errno
                    throw FaithfulWriteError.ioFailed(
                        "写入文件失败 (\(pathForError)): \(String(cString: strerror(errCode)))"
                    )
                }
                writtenTotal += n
            }
        }
    }

    private static func decodeUTF8Slice(bytes: [UInt8], start: Int, end: Int) -> String {
        guard start < end else { return "" }
        return String(decoding: bytes[start..<end], as: UTF8.self)
    }

    private static func resolveDominantEOL(
        lfCount: Int,
        crlfCount: Int,
        crCount: Int,
        firstEOL: TextEOL?
    ) -> TextEOL {
        let maxCount = max(lfCount, max(crlfCount, crCount))
        guard maxCount > 0 else { return .lf }

        var winners: [TextEOL] = []
        if lfCount == maxCount { winners.append(.lf) }
        if crlfCount == maxCount { winners.append(.crlf) }
        if crCount == maxCount { winners.append(.cr) }

        if winners.count == 1 {
            return winners[0]
        }
        if let firstEOL, winners.contains(firstEOL) {
            return firstEOL
        }
        return winners[0]
    }

    private static func splitNormalizedLines(_ text: String) -> [(text: String, hasNewline: Bool)] {
        guard !text.isEmpty else { return [] }
        var result: [(text: String, hasNewline: Bool)] = []
        var lineStart = text.startIndex
        var i = text.startIndex
        let end = text.endIndex

        while i < end {
            let ch = text[i]
            if ch == "\r\n" {
                result.append((String(text[lineStart..<i]), true))
                i = text.index(after: i)
                lineStart = i
            } else if ch == "\n" || ch == "\r" {
                result.append((String(text[lineStart..<i]), true))
                i = text.index(after: i)
                lineStart = i
            } else {
                i = text.index(after: i)
            }
        }

        if lineStart < end {
            result.append((String(text[lineStart..<end]), false))
        }
        return result
    }

    /// Maps `newTexts` onto `oldSlice` using Myers `CollectionDifference`, preserving the original
    /// EOL on every unchanged line and pairing replacement hunks positionally.
    private static func reconcileLines(
        oldSlice: [FaithfulLine],
        newTexts: [String],
        dominantEOL: TextEOL
    ) -> [FaithfulLine] {
        guard !newTexts.isEmpty else { return [] }
        let fallbackEOL = dominantEOL == .none ? .lf : dominantEOL

        if oldSlice.isEmpty {
            return newTexts.map { FaithfulLine(text: $0, eol: fallbackEOL) }
        }

        let oldTexts = oldSlice.map(\.text)
        let diff = newTexts.difference(from: oldTexts)

        var removedIndices = Set<Int>()
        var insertedIndices = Set<Int>()
        for change in diff {
            switch change {
            case let .remove(offset, _, _):
                removedIndices.insert(offset)
            case let .insert(offset, _, _):
                insertedIndices.insert(offset)
            }
        }

        // Walk synchronized unchanged anchors to pair each (removedHunk, insertedHunk) between anchors.
        var result: [FaithfulLine] = []
        result.reserveCapacity(newTexts.count)

        var oldIdx = 0
        var newIdx = 0

        while oldIdx < oldSlice.count || newIdx < newTexts.count {
            let oldHunkStart = oldIdx
            while oldIdx < oldSlice.count && removedIndices.contains(oldIdx) {
                oldIdx += 1
            }
            let newHunkStart = newIdx
            while newIdx < newTexts.count && insertedIndices.contains(newIdx) {
                newIdx += 1
            }

            let oldHunkCount = oldIdx - oldHunkStart
            let newHunkCount = newIdx - newHunkStart
            if newHunkCount > 0 {
                for offset in 0..<newHunkCount {
                    let inheritedEOL: TextEOL
                    if offset < oldHunkCount {
                        let candidate = oldSlice[oldHunkStart + offset].eol
                        inheritedEOL = (candidate == .none) ? fallbackEOL : candidate
                    } else {
                        inheritedEOL = fallbackEOL
                    }
                    result.append(FaithfulLine(text: newTexts[newHunkStart + offset], eol: inheritedEOL))
                }
            }

            // Now both oldIdx and newIdx point at the next unchanged anchor (if within bounds).
            if oldIdx < oldSlice.count && newIdx < newTexts.count {
                result.append(oldSlice[oldIdx])
                oldIdx += 1
                newIdx += 1
            }
        }

        return result
    }
}
