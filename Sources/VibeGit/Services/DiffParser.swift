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
        detectedEncodingName: String? = nil
    ) -> DiffSideResult {
        let hunks = parseHunks(from: unifiedDiff)
        var leftHighlights: [Int: SideLineHighlight] = [:]
        var rightHighlights: [Int: SideLineHighlight] = [:]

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
            sideLines: [],
            hunks: hunks,
            unifiedDiff: effectiveUnified,
            guardReason: nil,
            isTruncatedPreview: isTruncatedPreview,
            fileSizeBytes: fileSizeBytes,
            detectedEncodingName: detectedEncodingName
        )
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
