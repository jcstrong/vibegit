import Foundation

enum DiffParser {
    /// Parses unified diff text into `DiffHunk` objects, each containing a standalone `rawPatch`
    /// that can be passed directly to `git apply -R --unidiff-zero -`.
    static func parseHunks(from unifiedDiff: String) -> [DiffHunk] {
        guard !unifiedDiff.isEmpty else { return [] }
        let rawLines = unifiedDiff.components(separatedBy: "\n")

        var fileHeaderLines: [String] = []
        var hunks: [DiffHunk] = []
        var currentHeader: String?
        var currentOldStart = 0
        var currentOldCount = 0
        var currentNewStart = 0
        var currentNewCount = 0
        var currentRawHunkLines: [String] = []
        var currentParsedLines: [DiffLine] = []
        var oldCursor = 0
        var newCursor = 0
        var lineIdCounter = 0

        func flushHunk() {
            guard let header = currentHeader else { return }
            let patchLines = fileHeaderLines + [header] + currentRawHunkLines
            let rawPatch = patchLines.joined(separator: "\n") + "\n"
            hunks.append(DiffHunk(
                id: hunks.count,
                header: header,
                oldStart: currentOldStart,
                oldCount: currentOldCount,
                newStart: currentNewStart,
                newCount: currentNewCount,
                rawPatch: rawPatch,
                lines: currentParsedLines
            ))
            currentHeader = nil
            currentRawHunkLines = []
            currentParsedLines = []
        }

        for (index, line) in rawLines.enumerated() {
            if line.hasPrefix("diff --git") ||
                line.hasPrefix("index ") ||
                line.hasPrefix("--- ") ||
                line.hasPrefix("+++ ") ||
                line.hasPrefix("new file mode") ||
                line.hasPrefix("deleted file mode") {
                if currentHeader == nil {
                    fileHeaderLines.append(line)
                }
                continue
            }

            if line.hasPrefix("@@") {
                flushHunk()
                currentHeader = line
                let parsed = parseHunkHeader(line)
                currentOldStart = parsed.oldStart
                currentOldCount = parsed.oldCount
                currentNewStart = parsed.newStart
                currentNewCount = parsed.newCount
                oldCursor = parsed.oldStart
                newCursor = parsed.newStart
                continue
            }

            guard currentHeader != nil else { continue }

            // Avoid trailing empty split artifact at EOF
            if line.isEmpty && index == rawLines.count - 1 {
                continue
            }

            currentRawHunkLines.append(line)
            lineIdCounter += 1

            if line.hasPrefix("+") {
                currentParsedLines.append(DiffLine(
                    id: lineIdCounter,
                    kind: .added,
                    oldLineNumber: nil,
                    newLineNumber: newCursor,
                    text: String(line.dropFirst())
                ))
                newCursor += 1
            } else if line.hasPrefix("-") {
                currentParsedLines.append(DiffLine(
                    id: lineIdCounter,
                    kind: .deleted,
                    oldLineNumber: oldCursor,
                    newLineNumber: nil,
                    text: String(line.dropFirst())
                ))
                oldCursor += 1
            } else if line.hasPrefix(" ") {
                currentParsedLines.append(DiffLine(
                    id: lineIdCounter,
                    kind: .context,
                    oldLineNumber: oldCursor,
                    newLineNumber: newCursor,
                    text: String(line.dropFirst())
                ))
                oldCursor += 1
                newCursor += 1
            } else if line.hasPrefix("\\ No newline") {
                // Keep in rawHunkLines for accurate git apply
            }
        }

        flushHunk()
        return hunks
    }

    /// Builds side-by-side highlight maps and aligned lines from left/right file contents and unified diff.
    static func buildSideBySide(
        leftContent: String,
        rightContent: String,
        unifiedDiff: String,
        isTruncatedPreview: Bool = false,
        fileSizeBytes: Int = 0,
        detectedEncodingName: String? = nil,
        workingFaithfulFile: FaithfulTextFile? = nil
    ) -> DiffSideResult {
        let hunks = parseHunks(from: unifiedDiff)
        var leftHighlights: [Int: SideLineHighlight] = [:]
        var rightHighlights: [Int: SideLineHighlight] = [:]
        var leftInlineRanges: [Int: [NSRange]] = [:]
        var rightInlineRanges: [Int: [NSRange]] = [:]

        if hunks.isEmpty && leftContent.isEmpty && !rightContent.isEmpty {
            // Untracked or newly added file without unified diff
            let rightLineCount = countDisplayLines(in: rightContent)
            for lineNum in 1...rightLineCount {
                rightHighlights[lineNum] = .added
            }
        } else if hunks.isEmpty && !leftContent.isEmpty && rightContent.isEmpty {
            // Deleted file without unified diff
            let leftLineCount = countDisplayLines(in: leftContent)
            for lineNum in 1...leftLineCount {
                leftHighlights[lineNum] = .deleted
            }
        } else {
            for hunk in hunks {
                let hasDeleted = hunk.lines.contains { $0.kind == .deleted }
                let hasAdded = hunk.lines.contains { $0.kind == .added }
                let modifiedMode = hasDeleted && hasAdded

                for line in hunk.lines {
                    switch line.kind {
                    case .deleted:
                        if let n = line.oldLineNumber {
                            leftHighlights[n] = modifiedMode ? .modified : .deleted
                        }
                    case .added:
                        if let n = line.newLineNumber {
                            rightHighlights[n] = modifiedMode ? .modified : .added
                        }
                    case .context:
                        break
                    }
                }

                // Pair adjacent deleted/added runs within this hunk for inline word-level diff
                if modifiedMode {
                    var idx = 0
                    while idx < hunk.lines.count {
                        var deletedRun: [DiffLine] = []
                        while idx < hunk.lines.count && hunk.lines[idx].kind == .deleted {
                            deletedRun.append(hunk.lines[idx])
                            idx += 1
                        }
                        var addedRun: [DiffLine] = []
                        while idx < hunk.lines.count && hunk.lines[idx].kind == .added {
                            addedRun.append(hunk.lines[idx])
                            idx += 1
                        }
                        if !deletedRun.isEmpty && !addedRun.isEmpty {
                            let pairCount = min(deletedRun.count, addedRun.count)
                            for p in 0..<pairCount {
                                let oldLine = deletedRun[p]
                                let newLine = addedRun[p]
                                let inline = computeInlineWordDiff(oldLine: oldLine.text, newLine: newLine.text)
                                if let oldNum = oldLine.oldLineNumber, !inline.oldRanges.isEmpty {
                                    leftInlineRanges[oldNum] = inline.oldRanges
                                }
                                if let newNum = newLine.newLineNumber, !inline.newRanges.isEmpty {
                                    rightInlineRanges[newNum] = inline.newRanges
                                }
                            }
                        } else if deletedRun.isEmpty && addedRun.isEmpty {
                            idx += 1
                        }
                    }
                }
            }
        }

        var effectiveUnified = unifiedDiff
        if effectiveUnified.isEmpty && leftContent.isEmpty && !rightContent.isEmpty {
            let lines = rightContent.components(separatedBy: "\n")
            let body = lines.map { "+\($0)" }.joined(separator: "\n")
            effectiveUnified = "@@ -0,0 +1,\(lines.count) @@\n\(body)"
        } else if effectiveUnified.isEmpty && !leftContent.isEmpty && rightContent.isEmpty {
            let lines = leftContent.components(separatedBy: "\n")
            let body = lines.map { "-\($0)" }.joined(separator: "\n")
            effectiveUnified = "@@ -1,\(lines.count) +0,0 @@\n\(body)"
        }

        return DiffSideResult(
            leftContent: leftContent,
            rightContent: rightContent,
            leftHighlights: leftHighlights,
            rightHighlights: rightHighlights,
            leftInlineRanges: leftInlineRanges,
            rightInlineRanges: rightInlineRanges,
            sideLines: [],
            hunks: hunks,
            unifiedDiff: effectiveUnified,
            guardReason: nil,
            isTruncatedPreview: isTruncatedPreview,
            fileSizeBytes: fileSizeBytes,
            detectedEncodingName: detectedEncodingName,
            workingFaithfulFile: workingFaithfulFile
        )
    }

    /// Builds an in-memory side-by-side `DiffSideResult` directly from two normalized texts
    /// (used for external/Agent disk conflict comparison: disk latest vs local unsaved edits).
    static func buildInMemorySideBySide(
        leftContent: String,
        rightContent: String,
        fileSizeBytes: Int = 0,
        workingFaithfulFile: FaithfulTextFile? = nil
    ) -> DiffSideResult {
        let unifiedDiff = buildUnifiedDiff(from: leftContent, to: rightContent)
        return buildSideBySide(
            leftContent: leftContent,
            rightContent: rightContent,
            unifiedDiff: unifiedDiff,
            isTruncatedPreview: false,
            fileSizeBytes: fileSizeBytes,
            detectedEncodingName: nil,
            workingFaithfulFile: workingFaithfulFile
        )
    }

    static func buildUnifiedDiff(from oldText: String, to newText: String, contextLines: Int = 3) -> String {
        guard oldText != newText else { return "" }

        func splitLines(_ text: String) -> [String] {
            guard !text.isEmpty else { return [] }
            var parts = text.components(separatedBy: "\n")
            if parts.last == "" {
                parts.removeLast()
            }
            return parts
        }

        let oldLines = splitLines(oldText)
        let newLines = splitLines(newText)
        let diff = newLines.difference(from: oldLines)

        var removed = Set<Int>()
        var inserted = Set<Int>()
        for change in diff {
            switch change {
            case let .remove(offset, _, _): removed.insert(offset)
            case let .insert(offset, _, _): inserted.insert(offset)
            }
        }

        struct RawOp {
            enum Kind { case context, deleted, added }
            let kind: Kind
            let oldIdx: Int?
            let newIdx: Int?
            let text: String
        }

        var ops: [RawOp] = []
        var o = 0
        var n = 0
        while o < oldLines.count || n < newLines.count {
            while o < oldLines.count && removed.contains(o) {
                ops.append(RawOp(kind: .deleted, oldIdx: o, newIdx: nil, text: oldLines[o]))
                o += 1
            }
            while n < newLines.count && inserted.contains(n) {
                ops.append(RawOp(kind: .added, oldIdx: nil, newIdx: n, text: newLines[n]))
                n += 1
            }
            if o < oldLines.count && n < newLines.count {
                ops.append(RawOp(kind: .context, oldIdx: o, newIdx: n, text: oldLines[o]))
                o += 1
                n += 1
            }
        }

        let changeIndices = ops.indices.filter { ops[$0].kind != .context }
        guard !changeIndices.isEmpty else { return "" }

        var ranges: [(start: Int, end: Int)] = []
        for idx in changeIndices {
            let s = max(0, idx - contextLines)
            let e = min(ops.count - 1, idx + contextLines)
            if let last = ranges.last, s <= last.end + 1 {
                ranges[ranges.count - 1].end = max(last.end, e)
            } else {
                ranges.append((s, e))
            }
        }

        var out: [String] = []
        for range in ranges {
            let slice = ops[range.start...range.end]
            let oldCount = slice.filter { $0.kind != .added }.count
            let newCount = slice.filter { $0.kind != .deleted }.count
            let firstOld = slice.compactMap(\.oldIdx).first
            let firstNew = slice.compactMap(\.newIdx).first
            let oldStart = oldCount == 0 ? 0 : ((firstOld ?? 0) + 1)
            let newStart = newCount == 0 ? 0 : ((firstNew ?? 0) + 1)
            out.append("@@ -\(oldStart),\(oldCount) +\(newStart),\(newCount) @@")
            for op in slice {
                switch op.kind {
                case .context: out.append(" \(op.text)")
                case .deleted: out.append("-\(op.text)")
                case .added: out.append("+\(op.text)")
                }
            }
        }
        return out.joined(separator: "\n") + "\n"
    }

    // MARK: - Hunk Scroll Anchor Mapping

    /// Builds monotonically non-decreasing (leftLine, rightLine) anchors from hunks.
    static func buildScrollAnchors(from hunks: [DiffHunk]) -> [DiffScrollAnchor] {
        guard !hunks.isEmpty else { return [] }
        var anchors: [DiffScrollAnchor] = [DiffScrollAnchor(leftLine: 1, rightLine: 1)]
        anchors.reserveCapacity(hunks.count * 2 + 1)

        for hunk in hunks {
            let startL = max(1, hunk.oldStart)
            let startR = max(1, hunk.newStart)
            if let last = anchors.last, last.leftLine < startL || last.rightLine < startR {
                anchors.append(DiffScrollAnchor(leftLine: startL, rightLine: startR))
            }

            let endL = max(startL, hunk.oldStart + max(0, hunk.oldCount))
            let endR = max(startR, hunk.newStart + max(0, hunk.newCount))
            if let last = anchors.last, last.leftLine < endL || last.rightLine < endR {
                anchors.append(DiffScrollAnchor(leftLine: endL, rightLine: endR))
            }
        }
        return anchors
    }

    /// Piecewise-linearly maps a 1-based line number from one pane to the corresponding line in the other pane.
    static func mapLine(_ line: Double, fromLeft: Bool, anchors: [DiffScrollAnchor]) -> Double {
        guard !anchors.isEmpty else { return max(1.0, line) }
        let clamped = max(1.0, line)

        func source(_ a: DiffScrollAnchor) -> Double {
            Double(fromLeft ? a.leftLine : a.rightLine)
        }
        func target(_ a: DiffScrollAnchor) -> Double {
            Double(fromLeft ? a.rightLine : a.leftLine)
        }

        if clamped <= source(anchors[0]) {
            return max(1.0, target(anchors[0]) + (clamped - source(anchors[0])))
        }

        for i in 0..<(anchors.count - 1) {
            let a = anchors[i]
            let b = anchors[i + 1]
            let s0 = source(a)
            let s1 = source(b)
            if clamped >= s0 && clamped <= s1 {
                let t0 = target(a)
                let t1 = target(b)
                if s1 == s0 {
                    return t0
                }
                let ratio = (clamped - s0) / (s1 - s0)
                return max(1.0, t0 + ratio * (t1 - t0))
            }
        }

        // Beyond the last hunk: 1:1 offset preservation
        let last = anchors[anchors.count - 1]
        return max(1.0, target(last) + (clamped - source(last)))
    }

    // MARK: - Inline Word-Level Diff (Lightweight Token LCS)

    private struct WordToken {
        let text: String
        let utf16Range: NSRange
    }

    static let maxInlineDiffLineLength = 500

    /// Computes UTF-16 ranges (relative to each line) of words/tokens that differ between `oldLine` and `newLine`.
    static func computeInlineWordDiff(
        oldLine: String,
        newLine: String
    ) -> (oldRanges: [NSRange], newRanges: [NSRange]) {
        guard oldLine != newLine,
              !oldLine.isEmpty,
              !newLine.isEmpty,
              oldLine.count <= maxInlineDiffLineLength,
              newLine.count <= maxInlineDiffLineLength else {
            return ([], [])
        }

        let oldTokens = tokenizeWords(oldLine)
        let newTokens = tokenizeWords(newLine)
        let m = oldTokens.count
        let n = newTokens.count
        // Guard worst-case DP table size
        guard m > 0, n > 0, m * n <= 40_000 else {
            return ([], [])
        }

        // Standard bottom-up LCS length table
        var dp = Array(repeating: Array(repeating: 0, count: n + 1), count: m + 1)
        for i in stride(from: m - 1, through: 0, by: -1) {
            for j in stride(from: n - 1, through: 0, by: -1) {
                if oldTokens[i].text == newTokens[j].text {
                    dp[i][j] = dp[i + 1][j + 1] + 1
                } else {
                    dp[i][j] = max(dp[i + 1][j], dp[i][j + 1])
                }
            }
        }

        var oldMatched = Array(repeating: false, count: m)
        var newMatched = Array(repeating: false, count: n)
        var i = 0
        var j = 0
        while i < m && j < n {
            if oldTokens[i].text == newTokens[j].text {
                oldMatched[i] = true
                newMatched[j] = true
                i += 1
                j += 1
            } else if dp[i + 1][j] >= dp[i][j + 1] {
                i += 1
            } else {
                j += 1
            }
        }

        let oldRanges = mergeAdjacentRanges(
            zip(oldTokens, oldMatched).compactMap { $0.1 ? nil : $0.0.utf16Range }
        )
        let newRanges = mergeAdjacentRanges(
            zip(newTokens, newMatched).compactMap { $0.1 ? nil : $0.0.utf16Range }
        )
        return (oldRanges, newRanges)
    }

    private static func tokenizeWords(_ line: String) -> [WordToken] {
        var tokens: [WordToken] = []
        let utf16 = line.utf16
        var idx = utf16.startIndex
        var offset = 0

        func classify(_ unit: UInt16) -> Int {
            // 0 = word/identifier, 1 = whitespace, 2 = punctuation/symbol
            if (unit >= 48 && unit <= 57) || // 0-9
                (unit >= 65 && unit <= 90) || // A-Z
                (unit >= 97 && unit <= 122) || // a-z
                unit == 95 || // _
                unit >= 0x80 { // non-ASCII (e.g. CJK)
                return 0
            }
            if unit == 32 || unit == 9 { // space / tab
                return 1
            }
            return 2
        }

        while idx < utf16.endIndex {
            let startIdx = idx
            let startOffset = offset
            let cls = classify(utf16[idx])
            idx = utf16.index(after: idx)
            offset += 1

            // Keep punctuation tokens single-char for finer diff granularity; group word/whitespace runs
            if cls != 2 {
                while idx < utf16.endIndex && classify(utf16[idx]) == cls {
                    idx = utf16.index(after: idx)
                    offset += 1
                }
            }

            let slice = String(utf16[startIdx..<idx]) ?? ""
            tokens.append(WordToken(
                text: slice,
                utf16Range: NSRange(location: startOffset, length: offset - startOffset)
            ))
        }
        return tokens
    }

    private static func mergeAdjacentRanges(_ ranges: [NSRange]) -> [NSRange] {
        guard !ranges.isEmpty else { return [] }
        var merged: [NSRange] = [ranges[0]]
        for r in ranges.dropFirst() {
            let last = merged[merged.count - 1]
            if NSMaxRange(last) == r.location {
                merged[merged.count - 1] = NSRange(location: last.location, length: last.length + r.length)
            } else {
                merged.append(r)
            }
        }
        return merged
    }

    private static func countDisplayLines(in text: String) -> Int {
        guard !text.isEmpty else { return 0 }
        var lines = text.components(separatedBy: "\n")
        if lines.last == "" && lines.count > 1 {
            lines.removeLast()
        }
        return max(1, lines.count)
    }

    private static func parseHunkHeader(_ header: String) -> (oldStart: Int, oldCount: Int, newStart: Int, newCount: Int) {
        // Format: @@ -10,6 +10,8 @@ optional context
        let parts = header.split(separator: " ")
        var oldStart = 1
        var oldCount = 0
        var newStart = 1
        var newCount = 0

        for part in parts {
            if part.hasPrefix("-") && !part.hasPrefix("--") {
                let nums = part.dropFirst().split(separator: ",")
                oldStart = Int(nums.first ?? "1") ?? 1
                oldCount = nums.count > 1 ? (Int(nums[1]) ?? 1) : 1
            } else if part.hasPrefix("+") && !part.hasPrefix("++") {
                let nums = part.dropFirst().split(separator: ",")
                newStart = Int(nums.first ?? "1") ?? 1
                newCount = nums.count > 1 ? (Int(nums[1]) ?? 1) : 1
            }
        }
        return (oldStart, oldCount, newStart, newCount)
    }
}
