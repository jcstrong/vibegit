import Foundation
import Observation

// MARK: - Target Pane

enum InFileFindTargetPane: Equatable, Sendable {
    case right
    case left
    case unified
}

// MARK: - Highlight Payload (passed to SideBySideDiffView)

struct InFileFindHighlightPayload: Equatable {
    var isActive: Bool = false
    var rightMatches: [NSRange] = []
    var leftMatches: [NSRange] = []
    var unifiedMatches: [NSRange] = []
    var activePane: InFileFindTargetPane = .right
    var activeRange: NSRange? = nil
    var scrollToken: Int = 0
    var focusEditorToken: Int = 0
}

// MARK: - Pure VS Code-Compatible In-File Find & Replace Engine

enum InFileFindEngine {
    static let defaultMaxMatches = 10_000

    static func findMatches(
        in text: String,
        query: String,
        isCaseSensitive: Bool,
        isWholeWord: Bool,
        isRegex: Bool,
        maxMatches: Int = defaultMaxMatches
    ) -> (matches: [NSRange], errorMessage: String?) {
        guard !query.isEmpty, !text.isEmpty else {
            return ([], nil)
        }

        let options = WorkspaceSearchOptions(
            query: query,
            isCaseSensitive: isCaseSensitive,
            isWholeWord: isWholeWord,
            isRegex: isRegex
        )

        let regex: NSRegularExpression
        do {
            regex = try WorkspaceSearchService.compileRegex(for: options)
        } catch {
            return ([], "无效的正则表达式：\(error.localizedDescription)")
        }

        let nsText = text as NSString
        let fullRange = NSRange(location: 0, length: nsText.length)
        var ranges: [NSRange] = []
        ranges.reserveCapacity(64)

        regex.enumerateMatches(in: text, options: [], range: fullRange) { match, _, stop in
            guard let match, match.range.length > 0 else { return }
            ranges.append(match.range)
            if ranges.count >= maxMatches {
                stop.pointee = true
            }
        }

        return (ranges, nil)
    }

    /// VS Code behavior: select the first match at or after the current caret position;
    /// wrap around to index 0 if no match exists after the caret.
    static func initialMatchIndex(for matches: [NSRange], caretUTF16Offset: Int) -> Int? {
        guard !matches.isEmpty else { return nil }
        let clampedCaret = max(0, caretUTF16Offset)
        if let idx = matches.firstIndex(where: { $0.location >= clampedCaret }) {
            return idx
        }
        return 0
    }

    static func nextMatchIndex(current: Int?, count: Int) -> Int? {
        guard count > 0 else { return nil }
        guard let current else { return 0 }
        return (current + 1) % count
    }

    static func previousMatchIndex(current: Int?, count: Int) -> Int? {
        guard count > 0 else { return nil }
        guard let current else { return count - 1 }
        return (current - 1 + count) % count
    }

    static func replaceMatch(
        in text: String,
        range: NSRange,
        replacementTemplate: String,
        query: String,
        isCaseSensitive: Bool,
        isWholeWord: Bool,
        isRegex: Bool,
        preserveCase: Bool
    ) -> (updatedText: String, replacedRange: NSRange)? {
        let nsText = text as NSString
        guard range.location != NSNotFound,
              range.location >= 0,
              NSMaxRange(range) <= nsText.length else {
            return nil
        }

        let options = WorkspaceSearchOptions(
            query: query,
            isCaseSensitive: isCaseSensitive,
            isWholeWord: isWholeWord,
            isRegex: isRegex
        )
        guard let regex = try? WorkspaceSearchService.compileRegex(for: options) else {
            return nil
        }

        let matchedSubstring = nsText.substring(with: range)
        let resolvedReplacement: String
        if isRegex {
            guard let match = regex.firstMatch(in: text, options: [], range: range) else {
                return nil
            }
            let expanded = regex.replacementString(for: match, in: text, offset: 0, template: replacementTemplate)
            resolvedReplacement = preserveCase
                ? WorkspaceSearchService.applyPreserveCase(source: matchedSubstring, target: expanded)
                : expanded
        } else {
            resolvedReplacement = preserveCase
                ? WorkspaceSearchService.applyPreserveCase(source: matchedSubstring, target: replacementTemplate)
                : replacementTemplate
        }

        let mutable = NSMutableString(string: text)
        mutable.replaceCharacters(in: range, with: resolvedReplacement)
        let newRange = NSRange(location: range.location, length: (resolvedReplacement as NSString).length)
        return (mutable as String, newRange)
    }

    static func replaceAllMatches(
        in text: String,
        query: String,
        replacementTemplate: String,
        isCaseSensitive: Bool,
        isWholeWord: Bool,
        isRegex: Bool,
        preserveCase: Bool
    ) -> (updatedText: String, count: Int)? {
        guard !query.isEmpty else { return nil }

        let options = WorkspaceSearchOptions(
            query: query,
            isCaseSensitive: isCaseSensitive,
            isWholeWord: isWholeWord,
            isRegex: isRegex
        )
        guard let regex = try? WorkspaceSearchService.compileRegex(for: options) else {
            return nil
        }

        let nsText = text as NSString
        let fullRange = NSRange(location: 0, length: nsText.length)
        let matches = regex.matches(in: text, options: [], range: fullRange)
            .filter { $0.range.length > 0 }
        guard !matches.isEmpty else {
            return (text, 0)
        }

        let mutable = NSMutableString(string: text)
        for match in matches.reversed() {
            let matchedSubstring = nsText.substring(with: match.range)
            let resolvedReplacement: String
            if isRegex {
                let expanded = regex.replacementString(for: match, in: text, offset: 0, template: replacementTemplate)
                resolvedReplacement = preserveCase
                    ? WorkspaceSearchService.applyPreserveCase(source: matchedSubstring, target: expanded)
                    : expanded
            } else {
                resolvedReplacement = preserveCase
                    ? WorkspaceSearchService.applyPreserveCase(source: matchedSubstring, target: replacementTemplate)
                    : replacementTemplate
            }
            mutable.replaceCharacters(in: match.range, with: resolvedReplacement)
        }

        return (mutable as String, matches.count)
    }
}

// MARK: - Observable In-File Find State

@MainActor
@Observable
final class InFileFindState {
    var isPresented: Bool = false
    var query: String = ""
    var replaceText: String = ""
    var showReplace: Bool = false
    var isCaseSensitive: Bool = false
    var isWholeWord: Bool = false
    var isRegex: Bool = false
    var preserveCase: Bool = false

    var matches: [NSRange] = []
    var leftMatches: [NSRange] = []
    var activePane: InFileFindTargetPane = .right
    var currentMatchIndex: Int? = nil
    var errorMessage: String? = nil

    var focusFindFieldToken: Int = 0
    var scrollToMatchToken: Int = 0
    var focusEditorToken: Int = 0
    var lastEditorCaretOffset: Int = 0

    var activeMatchRange: NSRange? {
        guard let idx = currentMatchIndex, idx >= 0, idx < matches.count else { return nil }
        return matches[idx]
    }

    var statusText: String {
        if query.isEmpty {
            return ""
        }
        if errorMessage != nil {
            return "正则错误"
        }
        if matches.isEmpty {
            return "无结果"
        }
        let current = (currentMatchIndex ?? 0) + 1
        return "\(current) / \(matches.count)"
    }

    func highlightPayload() -> InFileFindHighlightPayload {
        guard isPresented, !query.isEmpty, errorMessage == nil else {
            return InFileFindHighlightPayload(
                isActive: false,
                activePane: activePane,
                activeRange: nil,
                scrollToken: scrollToMatchToken,
                focusEditorToken: focusEditorToken
            )
        }
        switch activePane {
        case .right:
            return InFileFindHighlightPayload(
                isActive: true,
                rightMatches: matches,
                leftMatches: leftMatches,
                unifiedMatches: [],
                activePane: .right,
                activeRange: activeMatchRange,
                scrollToken: scrollToMatchToken,
                focusEditorToken: focusEditorToken
            )
        case .left:
            return InFileFindHighlightPayload(
                isActive: true,
                rightMatches: [],
                leftMatches: matches,
                unifiedMatches: [],
                activePane: .left,
                activeRange: activeMatchRange,
                scrollToken: scrollToMatchToken,
                focusEditorToken: focusEditorToken
            )
        case .unified:
            return InFileFindHighlightPayload(
                isActive: true,
                rightMatches: [],
                leftMatches: [],
                unifiedMatches: matches,
                activePane: .unified,
                activeRange: activeMatchRange,
                scrollToken: scrollToMatchToken,
                focusEditorToken: focusEditorToken
            )
        }
    }

    func open(initialQuery: String? = nil, showReplace: Bool = false) {
        if let initialQuery, !initialQuery.isEmpty {
            query = initialQuery
        }
        if showReplace {
            self.showReplace = true
        }
        isPresented = true
        focusFindFieldToken += 1
    }

    func close(restoreEditorFocus: Bool = true) {
        guard isPresented else { return }
        isPresented = false
        if restoreEditorFocus {
            focusEditorToken += 1
        }
    }

    func recompute(
        rightText: String,
        leftText: String,
        unifiedText: String,
        displayMode: DiffDisplayMode,
        isRightEditable: Bool,
        preserveCurrentLocation: Bool = false,
        scrollToActive: Bool = true
    ) {
        guard isPresented, !query.isEmpty else {
            matches = []
            leftMatches = []
            currentMatchIndex = nil
            errorMessage = nil
            return
        }

        let previousLocation = activeMatchRange?.location

        let targetPane: InFileFindTargetPane
        let primaryText: String
        let secondaryLeftText: String?

        switch displayMode {
        case .rendered, .sourceOnly:
            targetPane = .right
            primaryText = rightText
            secondaryLeftText = nil
        case .unified:
            if isRightEditable {
                targetPane = .right
                primaryText = rightText
            } else {
                targetPane = .unified
                primaryText = unifiedText
            }
            secondaryLeftText = nil
        case .sideBySide:
            if !rightText.isEmpty || leftText.isEmpty {
                targetPane = .right
                primaryText = rightText
                secondaryLeftText = leftText
            } else {
                // Deleted file: only left pane has content
                targetPane = .left
                primaryText = leftText
                secondaryLeftText = nil
            }
        }

        activePane = targetPane
        let primaryResult = InFileFindEngine.findMatches(
            in: primaryText,
            query: query,
            isCaseSensitive: isCaseSensitive,
            isWholeWord: isWholeWord,
            isRegex: isRegex
        )

        errorMessage = primaryResult.errorMessage
        matches = primaryResult.matches

        if let secondaryLeftText, errorMessage == nil {
            leftMatches = InFileFindEngine.findMatches(
                in: secondaryLeftText,
                query: query,
                isCaseSensitive: isCaseSensitive,
                isWholeWord: isWholeWord,
                isRegex: isRegex
            ).matches
        } else {
            leftMatches = []
        }

        let anchorOffset = preserveCurrentLocation
            ? (previousLocation ?? lastEditorCaretOffset)
            : lastEditorCaretOffset
        currentMatchIndex = InFileFindEngine.initialMatchIndex(for: matches, caretUTF16Offset: anchorOffset)

        if scrollToActive, currentMatchIndex != nil {
            scrollToMatchToken += 1
        }
    }

    func nextMatch() {
        guard let next = InFileFindEngine.nextMatchIndex(current: currentMatchIndex, count: matches.count) else {
            return
        }
        currentMatchIndex = next
        scrollToMatchToken += 1
    }

    func previousMatch() {
        guard let prev = InFileFindEngine.previousMatchIndex(current: currentMatchIndex, count: matches.count) else {
            return
        }
        currentMatchIndex = prev
        scrollToMatchToken += 1
    }
}
