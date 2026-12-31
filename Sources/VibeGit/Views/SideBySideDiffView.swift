import SwiftUI
import AppKit

struct SideBySideDiffScrollTarget: Equatable {
    let line: Int
    var endLine: Int? = nil
    var leftLine: Int? = nil
    var column: Int? = nil
    var matchLength: Int? = nil
    let token: Int
}

/// Caches UTF-16 line start offsets for O(log N) line-number lookup during ruler drawing & hunk jumps.
struct LineIndex: Sendable, Equatable {
    private(set) var lineStartOffsets: [Int]

    static let empty = LineIndex(lineStartOffsets: [0])

    init(lineStartOffsets: [Int]) {
        self.lineStartOffsets = lineStartOffsets.isEmpty ? [0] : lineStartOffsets
    }

    init(text: String) {
        var offsets: [Int] = [0]
        let utf16 = text.utf16
        offsets.reserveCapacity(max(16, utf16.count / 40))
        var idx = 0
        for unit in utf16 {
            idx += 1
            if unit == 0x000A { // '\n'
                offsets.append(idx)
            }
        }
        self.lineStartOffsets = offsets
    }

    var lineCount: Int {
        lineStartOffsets.count
    }

    /// Binary search in O(log N) returning 1-based line number for a UTF-16 character offset.
    func lineNumber(forUTF16Offset offset: Int) -> Int {
        let clamped = max(0, offset)
        var low = 0
        var high = lineStartOffsets.count - 1
        while low <= high {
            let mid = (low + high) >> 1
            if lineStartOffsets[mid] <= clamped {
                low = mid + 1
            } else {
                high = mid - 1
            }
        }
        return max(1, high + 1)
    }

    /// O(1) lookup of UTF-16 start offset for a 1-based line number.
    func utf16Offset(forLine lineNumber: Int) -> Int {
        let idx = max(0, min(lineNumber - 1, lineStartOffsets.count - 1))
        return lineStartOffsets[idx]
    }
}

struct SideBySideDiffView: NSViewRepresentable {
    let diffResult: DiffSideResult
    let filePath: String
    let isEditable: Bool
    let displayMode: DiffDisplayMode
    let fontSize: CGFloat
    let clearToken: Int
    var rightContentOverride: String? = nil
    var leftHeaderOverride: String? = nil
    var rightHeaderOverride: String? = nil
    var scrollTarget: SideBySideDiffScrollTarget?
    var findHighlights: InFileFindHighlightPayload = InFileFindHighlightPayload()
    var onCaretChanged: ((Int) -> Void)? = nil
    var onRightEditorBlur: (() -> Void)? = nil
    var onRevertHunk: ((DiffHunk) -> Void)?
    var onRightTextChanged: (String) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSView, context: Context) -> CGSize? {
        CGSize(
            width: max(proposal.width ?? 600, 200),
            height: max(proposal.height ?? 400, 120)
        )
    }

    func makeNSView(context: Context) -> NSView {
        let container = DiffRootView(frame: NSRect(x: 0, y: 0, width: 600, height: 400))

        let splitView = BalancedDiffSplitView(frame: container.bounds)
        splitView.isVertical = true
        splitView.dividerStyle = .thin

        let effectiveEditable = isEditable && diffResult.guardReason == nil && !diffResult.isTruncatedPreview && !diffResult.isNonUTF8
        let initialIsDark = XcodeTheme.isDarkAppearance(container.effectiveAppearance)

        let leftPane = makePane(
            title: leftHeaderOverride ?? "旧版本 (只读)",
            editable: false,
            showsCurrentLine: false,
            isDark: initialIsDark,
            delegate: nil
        )
        let rightPane = makePane(
            title: rightHeaderOverride ?? (effectiveEditable ? "工作区版本" : "提交版本"),
            editable: effectiveEditable,
            showsCurrentLine: true,
            isDark: initialIsDark,
            delegate: context.coordinator
        )
        let unifiedPane = makePane(
            title: "单栏统一 Diff (只读)",
            editable: false,
            showsCurrentLine: false,
            isDark: initialIsDark,
            delegate: nil
        )
        unifiedPane.container.frame = container.bounds
        unifiedPane.container.isHidden = true

        leftPane.container.frame = NSRect(x: 0, y: 0, width: 299, height: 400)
        rightPane.container.frame = NSRect(x: 300, y: 0, width: 300, height: 400)
        splitView.addArrangedSubview(leftPane.container)
        splitView.addArrangedSubview(rightPane.container)

        container.splitView = splitView
        container.unifiedContainer = unifiedPane.container
        container.addSubview(splitView)
        container.addSubview(unifiedPane.container)

        let coordinator = context.coordinator
        coordinator.rootView = container
        coordinator.lastClearToken = clearToken
        coordinator.lastFontSize = fontSize
        coordinator.lastIsDark = initialIsDark
        coordinator.splitView = splitView
        coordinator.leftContainer = leftPane.container
        coordinator.rightContainer = rightPane.container
        coordinator.unifiedContainer = unifiedPane.container
        coordinator.leftHeaderLabel = leftPane.headerLabel
        coordinator.rightHeaderLabel = rightPane.headerLabel
        coordinator.rightEditableBadge = rightPane.editableBadge
        coordinator.leftScroll = leftPane.scrollView
        coordinator.rightScroll = rightPane.scrollView
        coordinator.unifiedScroll = unifiedPane.scrollView
        coordinator.leftTextView = leftPane.textView
        coordinator.rightTextView = rightPane.textView
        coordinator.unifiedTextView = unifiedPane.textView
        coordinator.leftRuler = leftPane.ruler
        coordinator.rightRuler = rightPane.ruler
        coordinator.unifiedRuler = unifiedPane.ruler
        coordinator.installScrollSync()

        rightPane.textView.onSelectionChanged = { [weak coordinator] in
            coordinator?.rightRuler?.needsDisplay = true
            if let tv = coordinator?.rightTextView {
                coordinator?.parent.onCaretChanged?(tv.selectedRange().location)
            }
        }
        rightPane.textView.onResignFirstResponder = { [weak coordinator] in
            coordinator?.parent.onRightEditorBlur?()
        }
        coordinator.installFocusLossMonitors()
        rightPane.ruler.onRevertHunk = { [weak coordinator] hunk in
            coordinator?.parent.onRevertHunk?(hunk)
        }

        container.onAppearanceChanged = { [weak coordinator] in
            coordinator?.handleAppearanceOrFontChange()
        }

        applyDisplayMode(to: coordinator)
        applyDiff(to: coordinator, forceUpdateRightText: true)
        coordinator.applyFindHighlights(findHighlights)
        if let target = scrollTarget {
            coordinator.lastScrollToken = target.token
            coordinator.scrollBothPanes(
                toLine: target.line,
                endLine: target.endLine,
                leftLine: target.leftLine,
                column: target.column,
                matchLength: target.matchLength
            )
            DispatchQueue.main.async { [weak coordinator] in
                guard let coordinator, coordinator.lastScrollToken == target.token else { return }
                coordinator.scrollBothPanes(
                    toLine: target.line,
                    endLine: target.endLine,
                    leftLine: target.leftLine,
                    column: target.column,
                    matchLength: target.matchLength
                )
            }
        }
        return container
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        let coordinator = context.coordinator
        coordinator.parent = self
        guard let rightTV = coordinator.rightTextView else { return }

        if coordinator.lastClearToken != clearToken {
            coordinator.lastClearToken = clearToken
            coordinator.clearAllBuffers()
        }

        let effectiveEditable = isEditable && diffResult.guardReason == nil && !diffResult.isTruncatedPreview && !diffResult.isNonUTF8
        rightTV.isEditable = effectiveEditable
        coordinator.updateRightHeader(
            isEditable: effectiveEditable,
            isTruncated: diffResult.isTruncatedPreview,
            nonUTF8Encoding: diffResult.detectedEncodingName,
            displayMode: displayMode,
            leftHeaderOverride: leftHeaderOverride,
            rightHeaderOverride: rightHeaderOverride
        )

        let modeChanged = coordinator.lastDisplayMode != displayMode
        let editableModeChanged = coordinator.lastEffectiveEditable != effectiveEditable
        if modeChanged || editableModeChanged {
            applyDisplayMode(to: coordinator)
        }

        let currentIsDark = XcodeTheme.isDarkAppearance(nsView.effectiveAppearance)
        let styleChanged = (coordinator.lastFontSize != fontSize) || (coordinator.lastIsDark != currentIsDark)
        let isNewResult = coordinator.lastAppliedResult != diffResult ||
            coordinator.lastAppliedFilePath != filePath ||
            (rightContentOverride != nil && rightTV.string != rightContentOverride)

        if isNewResult {
            coordinator.lastFontSize = fontSize
            coordinator.lastIsDark = currentIsDark
            applyDiff(to: coordinator, forceUpdateRightText: true)
        } else if styleChanged {
            coordinator.lastFontSize = fontSize
            coordinator.lastIsDark = currentIsDark
            coordinator.restylePreservingState()
        } else if modeChanged {
            // Refresh right pane diff backgrounds (shown in sideBySide/unified, hidden in sourceOnly)
            if let rightStorage = rightTV.textStorage {
                let highlightsToApply = (displayMode == .sourceOnly) ? [:] : diffResult.rightHighlights
                let inlineToApply = (displayMode == .sourceOnly) ? [:] : diffResult.rightInlineRanges
                applyLineHighlights(highlightsToApply, inlineRanges: inlineToApply, isLeftPane: false, to: rightStorage, isDark: currentIsDark)
                coordinator.rightRuler?.highlights = highlightsToApply
                coordinator.rightRuler?.deletedMarkerLines = (displayMode == .sourceOnly) ? [] : deletionMarkerLines(from: diffResult.hunks)
                coordinator.rightRuler?.hunksByStartLine = (effectiveEditable && displayMode != .sourceOnly) ? hunksByStartLine(from: diffResult.hunks) : [:]
                coordinator.rightRuler?.needsDisplay = true
            }
            if displayMode == .unified && !effectiveEditable && !coordinator.isUnifiedRendered {
                renderUnifiedPane(to: coordinator)
            }
        }

        if let target = scrollTarget, target.token != coordinator.lastScrollToken {
            coordinator.lastScrollToken = target.token
            coordinator.scrollBothPanes(
                toLine: target.line,
                endLine: target.endLine,
                leftLine: target.leftLine,
                column: target.column,
                matchLength: target.matchLength
            )
            if isNewResult {
                DispatchQueue.main.async { [weak coordinator] in
                    guard let coordinator, coordinator.lastScrollToken == target.token else { return }
                    coordinator.scrollBothPanes(
                        toLine: target.line,
                        endLine: target.endLine,
                        leftLine: target.leftLine,
                        column: target.column,
                        matchLength: target.matchLength
                    )
                }
            }
        }

        coordinator.applyFindHighlights(findHighlights)
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.removeFocusLossMonitors()
        coordinator.clearAllBuffers()
    }

    private struct PaneComponents {
        let container: EditablePaneContainerView
        let headerLabel: NSTextField
        let editableBadge: NSTextField
        let scrollView: AutoSizingDiffScrollView
        let textView: XcodeCodeTextView
        let ruler: LineNumberRulerView
    }

    private func makePane(
        title: String,
        editable: Bool,
        showsCurrentLine: Bool,
        isDark: Bool,
        delegate: NSTextViewDelegate?
    ) -> PaneComponents {
        let scrollView = AutoSizingDiffScrollView(frame: NSRect(x: 0, y: 0, width: 300, height: 377))
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = true
        scrollView.backgroundColor = XcodeTheme.editorBackgroundColor(isDark: isDark)

        let textStorage = NSTextStorage()
        let layoutManager = NSLayoutManager()
        textStorage.addLayoutManager(layoutManager)
        let textContainer = NSTextContainer(size: NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude))
        textContainer.widthTracksTextView = false
        layoutManager.addTextContainer(textContainer)

        let textView = XcodeCodeTextView(frame: NSRect(x: 0, y: 0, width: 300, height: 377), textContainer: textContainer)
        textView.showsCurrentLineHighlight = showsCurrentLine
        textView.isEditable = editable
        textView.isSelectable = true
        textView.isRichText = false
        textView.importsGraphics = false
        textView.allowsUndo = true
        textView.usesFindBar = false
        textView.isIncrementalSearchingEnabled = false
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.drawsBackground = true
        textView.backgroundColor = XcodeTheme.editorBackgroundColor(isDark: isDark)
        textView.insertionPointColor = .labelColor
        textView.selectedTextAttributes = [.backgroundColor: XcodeTheme.editorSelectionColor(isDark: isDark)]
        textView.font = XcodeTheme.codeFont(size: fontSize, isDark: isDark)
        textView.typingAttributes = XcodeTheme.codeTypingAttributes(size: fontSize, isDark: isDark)
        textView.textContainerInset = NSSize(width: 8, height: 8)
        textView.minSize = NSSize(width: 180, height: 180)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = true
        textView.autoresizingMask = []
        textView.textContainer?.widthTracksTextView = false
        textView.textContainer?.containerSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.delegate = delegate

        scrollView.documentView = textView

        let ruler = LineNumberRulerView(scrollView: scrollView, textView: textView)
        ruler.codeFontSize = fontSize
        ruler.highlightsCurrentLine = showsCurrentLine
        scrollView.verticalRulerView = ruler
        scrollView.hasVerticalRuler = true
        scrollView.rulersVisible = true

        let container = EditablePaneContainerView(title: title, editable: editable, scrollView: scrollView)

        return PaneComponents(
            container: container,
            headerLabel: container.headerLabel,
            editableBadge: container.editableBadge,
            scrollView: scrollView,
            textView: textView,
            ruler: ruler
        )
    }

    private func applyDisplayMode(to coordinator: Coordinator) {
        coordinator.lastDisplayMode = displayMode
        guard let splitView = coordinator.splitView,
              let leftContainer = coordinator.leftContainer,
              let rightContainer = coordinator.rightContainer,
              let unifiedContainer = coordinator.unifiedContainer else { return }

        let effectiveEditable = isEditable && diffResult.guardReason == nil && !diffResult.isTruncatedPreview && !diffResult.isNonUTF8
        coordinator.lastEffectiveEditable = effectiveEditable

        switch displayMode {
        case .sideBySide:
            unifiedContainer.isHidden = true
            coordinator.clearUnifiedBuffer()
            splitView.isHidden = false
            leftContainer.isHidden = false
            rightContainer.isHidden = false
            splitView.needsEqualSplit = true
            splitView.scheduleEqualSplitIfNeeded()
        case .rendered, .sourceOnly:
            unifiedContainer.isHidden = true
            coordinator.clearUnifiedBuffer()
            splitView.isHidden = false
            leftContainer.isHidden = true
            rightContainer.isHidden = false
            splitView.adjustSubviews()
            splitView.needsLayout = true
        case .unified:
            if effectiveEditable {
                // Editable single-column diff: reuse full-width rightTextView with diff highlights & deletion markers
                unifiedContainer.isHidden = true
                coordinator.clearUnifiedBuffer()
                splitView.isHidden = false
                leftContainer.isHidden = true
                rightContainer.isHidden = false
                splitView.adjustSubviews()
                splitView.needsLayout = true
            } else {
                // Read-only history commit: render classic +/- unified diff
                splitView.isHidden = true
                unifiedContainer.isHidden = false
                renderUnifiedPane(to: coordinator)
            }
        }
        coordinator.syncDocumentContentWidths(allowShrink: true)
        coordinator.syncTextViewMinSizes()
    }

    fileprivate func deletionMarkerLines(from hunks: [DiffHunk]) -> Set<Int> {
        var markers = Set<Int>()
        for hunk in hunks where hunk.lines.contains(where: { $0.kind == .deleted }) {
            markers.insert(max(1, hunk.newStart))
        }
        return markers
    }

    fileprivate func hunksByStartLine(from hunks: [DiffHunk]) -> [Int: DiffHunk] {
        var map: [Int: DiffHunk] = [:]
        for hunk in hunks {
            let line = max(1, hunk.newStart)
            if map[line] == nil {
                map[line] = hunk
            }
        }
        return map
    }

    fileprivate func renderUnifiedPane(to coordinator: Coordinator) {
        guard let unifiedTV = coordinator.unifiedTextView else { return }
        let isDark = XcodeTheme.isDarkAppearance(coordinator.rootView?.effectiveAppearance)
        let bgColor = XcodeTheme.editorBackgroundColor(isDark: isDark)
        let selColor = XcodeTheme.editorSelectionColor(isDark: isDark)
        unifiedTV.backgroundColor = bgColor
        unifiedTV.selectedTextAttributes = [.backgroundColor: selColor]
        coordinator.unifiedScroll?.backgroundColor = bgColor
        let unifiedAttr = buildUnifiedAttributedText(diffResult.unifiedDiff, fontSize: fontSize, isDark: isDark)
        unifiedTV.textStorage?.setAttributedString(unifiedAttr)
        unifiedTV.undoManager?.removeAllActions()
        unifiedTV.typingAttributes = XcodeTheme.codeTypingAttributes(size: fontSize, isDark: isDark)
        unifiedTV.needsDisplay = true
        let unifiedIndex = LineIndex(text: diffResult.unifiedDiff)
        coordinator.unifiedRuler?.codeFontSize = fontSize
        coordinator.unifiedRuler?.lineIndex = unifiedIndex
        coordinator.unifiedRuler?.highlights = [:]
        coordinator.unifiedRuler?.needsDisplay = true
        coordinator.isUnifiedRendered = true
        coordinator.syncDocumentContentWidths(allowShrink: true)
    }

    private func applyDiff(to coordinator: Coordinator, forceUpdateRightText: Bool) {
        let isSameFile = (!coordinator.lastAppliedFilePath.isEmpty && coordinator.lastAppliedFilePath == filePath)
        let isDark = XcodeTheme.isDarkAppearance(coordinator.rootView?.effectiveAppearance)
        coordinator.cancelPendingWork()
        coordinator.lastAppliedResult = diffResult
        coordinator.lastAppliedFilePath = filePath

        guard let leftTV = coordinator.leftTextView,
              let rightTV = coordinator.rightTextView else { return }

        let bgColor = XcodeTheme.editorBackgroundColor(isDark: isDark)
        let selColor = XcodeTheme.editorSelectionColor(isDark: isDark)
        leftTV.backgroundColor = bgColor
        rightTV.backgroundColor = bgColor
        coordinator.unifiedTextView?.backgroundColor = bgColor
        coordinator.leftScroll?.backgroundColor = bgColor
        coordinator.rightScroll?.backgroundColor = bgColor
        coordinator.unifiedScroll?.backgroundColor = bgColor
        leftTV.selectedTextAttributes = [.backgroundColor: selColor]
        rightTV.selectedTextAttributes = [.backgroundColor: selColor]
        coordinator.unifiedTextView?.selectedTextAttributes = [.backgroundColor: selColor]
        leftTV.needsDisplay = true
        rightTV.needsDisplay = true

        let savedLeftOrigin = isSameFile ? coordinator.leftScroll?.contentView.bounds.origin : nil
        let savedRightOrigin = isSameFile ? coordinator.rightScroll?.contentView.bounds.origin : nil
        let savedRightSelection = isSameFile ? rightTV.selectedRange() : nil

        // Only clear undo stacks when switching to a different file so saving preserves Cmd+Z undo history.
        if !isSameFile {
            leftTV.undoManager?.removeAllActions()
            rightTV.undoManager?.removeAllActions()
        }

        let language = FileTypeIcon.descriptor(for: filePath).language
        let typingAttrs = XcodeTheme.codeTypingAttributes(size: fontSize, isDark: isDark)
        leftTV.typingAttributes = typingAttrs
        rightTV.typingAttributes = typingAttrs

        let leftAttr = buildAttributedText(
            diffResult.leftContent,
            highlights: diffResult.leftHighlights,
            inlineRanges: diffResult.leftInlineRanges,
            isLeftPane: true,
            language: language,
            fontSize: fontSize,
            isDark: isDark
        )
        leftTV.textStorage?.setAttributedString(leftAttr)
        let leftIndex = LineIndex(text: diffResult.leftContent)
        coordinator.leftLineIndex = leftIndex
        coordinator.scrollAnchors = DiffParser.buildScrollAnchors(from: diffResult.hunks)
        coordinator.leftRuler?.codeFontSize = fontSize
        coordinator.leftRuler?.lineIndex = leftIndex
        coordinator.leftRuler?.highlights = diffResult.leftHighlights
        coordinator.leftRuler?.needsDisplay = true

        let effectiveEditable = isEditable && diffResult.guardReason == nil && !diffResult.isTruncatedPreview && !diffResult.isNonUTF8
        let effectiveRightHighlights = (displayMode == .sourceOnly) ? [:] : diffResult.rightHighlights
        let effectiveRightInline = (displayMode == .sourceOnly) ? [:] : diffResult.rightInlineRanges
        let deletionMarkers = (displayMode == .sourceOnly) ? Set<Int>() : deletionMarkerLines(from: diffResult.hunks)
        let hunkMap = (effectiveEditable && displayMode != .sourceOnly) ? hunksByStartLine(from: diffResult.hunks) : [:]

        let desiredRightContent = rightContentOverride ?? diffResult.rightContent

        if forceUpdateRightText {
            if isSameFile && rightTV.string == desiredRightContent, let textStorage = rightTV.textStorage {
                // Same file & identical text (e.g. post-save incremental refresh):
                // keep textStorage & undoManager intact; only refresh line background highlights & ruler.
                applyLineHighlights(effectiveRightHighlights, inlineRanges: effectiveRightInline, isLeftPane: false, to: textStorage, isDark: isDark)
                let rightIndex = LineIndex(text: desiredRightContent)
                coordinator.rightLineIndex = rightIndex
                coordinator.rightRuler?.codeFontSize = fontSize
                coordinator.rightRuler?.lineIndex = rightIndex
                coordinator.rightRuler?.highlights = effectiveRightHighlights
                coordinator.rightRuler?.deletedMarkerLines = deletionMarkers
                coordinator.rightRuler?.hunksByStartLine = hunkMap
                coordinator.rightRuler?.needsDisplay = true
            } else {
                coordinator.isUpdatingProgrammatically = true
                let rightAttr = buildAttributedText(
                    desiredRightContent,
                    highlights: effectiveRightHighlights,
                    inlineRanges: effectiveRightInline,
                    isLeftPane: false,
                    language: language,
                    fontSize: fontSize,
                    isDark: isDark
                )
                rightTV.textStorage?.setAttributedString(rightAttr)
                coordinator.isUpdatingProgrammatically = false

                let rightIndex = LineIndex(text: desiredRightContent)
                coordinator.rightLineIndex = rightIndex
                coordinator.rightRuler?.codeFontSize = fontSize
                coordinator.rightRuler?.lineIndex = rightIndex
                coordinator.rightRuler?.highlights = effectiveRightHighlights
                coordinator.rightRuler?.deletedMarkerLines = deletionMarkers
                coordinator.rightRuler?.hunksByStartLine = hunkMap
                coordinator.rightRuler?.needsDisplay = true
            }
        }

        // Lazy render read-only unified pane only for non-editable commits in .unified mode
        if displayMode == .unified && !effectiveEditable {
            renderUnifiedPane(to: coordinator)
        } else {
            coordinator.clearUnifiedBuffer()
        }

        coordinator.syncDocumentContentWidths(allowShrink: true)
        coordinator.syncTextViewMinSizes()

        // Restore cursor and scroll positions on same-file incremental refresh;
        // reset to top-left (respecting contentInsets) when opening a different file.
        if isSameFile {
            if let sel = savedRightSelection {
                let maxLen = (rightTV.string as NSString).length
                let loc = min(sel.location, maxLen)
                let len = min(sel.length, max(0, maxLen - loc))
                rightTV.setSelectedRange(NSRange(location: loc, length: len))
            }
            coordinator.performWithoutScrollSync {
                if let origin = savedLeftOrigin, let leftClip = coordinator.leftScroll?.contentView {
                    leftClip.scroll(to: origin)
                    coordinator.leftScroll?.reflectScrolledClipView(leftClip)
                }
                if let origin = savedRightOrigin, let rightClip = coordinator.rightScroll?.contentView {
                    rightClip.scroll(to: origin)
                    coordinator.rightScroll?.reflectScrolledClipView(rightClip)
                }
            }
        } else {
            coordinator.performWithoutScrollSync {
                if let leftScroll = coordinator.leftScroll {
                    let clip = leftScroll.contentView
                    let origin = NSPoint(x: -clip.contentInsets.left, y: -clip.contentInsets.top)
                    clip.scroll(to: origin)
                    leftScroll.reflectScrolledClipView(clip)
                }
                if let rightScroll = coordinator.rightScroll {
                    let clip = rightScroll.contentView
                    let origin = NSPoint(x: -clip.contentInsets.left, y: -clip.contentInsets.top)
                    clip.scroll(to: origin)
                    rightScroll.reflectScrolledClipView(clip)
                }
            }
        }

        coordinator.applyFindHighlights(findHighlights)
    }

    fileprivate func applyLineHighlights(
        _ highlights: [Int: SideLineHighlight],
        inlineRanges: [Int: [NSRange]],
        isLeftPane: Bool,
        to textStorage: NSTextStorage,
        isDark: Bool
    ) {
        let nsString = textStorage.string as NSString
        let fullRange = NSRange(location: 0, length: nsString.length)
        textStorage.beginEditing()
        textStorage.removeAttribute(.backgroundColor, range: fullRange)
        if (!highlights.isEmpty || !inlineRanges.isEmpty) && nsString.length > 0 {
            let inlineColor = isLeftPane ? XcodeTheme.diffDeletedInline(isDark: isDark) : XcodeTheme.diffAddedInline(isDark: isDark)
            var lineNumber = 1
            var location = 0
            while location < nsString.length {
                let lineRange = nsString.lineRange(for: NSRange(location: location, length: 0))
                if let highlight = highlights[lineNumber], highlight != .unchanged {
                    textStorage.addAttribute(
                        .backgroundColor,
                        value: XcodeTheme.diffBackground(for: highlight, isDark: isDark),
                        range: lineRange
                    )
                }
                if let wordRanges = inlineRanges[lineNumber] {
                    for rel in wordRanges {
                        let abs = NSRange(location: lineRange.location + rel.location, length: rel.length)
                        if NSMaxRange(abs) <= NSMaxRange(lineRange) && NSMaxRange(abs) <= nsString.length {
                            textStorage.addAttribute(.backgroundColor, value: inlineColor, range: abs)
                        }
                    }
                }
                location = NSMaxRange(lineRange)
                lineNumber += 1
            }
        }
        textStorage.endEditing()
    }

    fileprivate func buildAttributedText(
        _ content: String,
        highlights: [Int: SideLineHighlight],
        inlineRanges: [Int: [NSRange]],
        isLeftPane: Bool,
        language: SyntaxLanguage,
        fontSize: CGFloat,
        isDark: Bool
    ) -> NSAttributedString {
        let baseAttrs = XcodeTheme.codeTypingAttributes(size: fontSize, isDark: isDark)
        let attributed = NSMutableAttributedString(string: content, attributes: baseAttrs)

        if (!highlights.isEmpty || !inlineRanges.isEmpty) && !content.isEmpty {
            let nsString = content as NSString
            let inlineColor = isLeftPane ? XcodeTheme.diffDeletedInline(isDark: isDark) : XcodeTheme.diffAddedInline(isDark: isDark)
            var lineNumber = 1
            var location = 0

            while location < nsString.length {
                let lineRange = nsString.lineRange(for: NSRange(location: location, length: 0))
                if let highlight = highlights[lineNumber], highlight != .unchanged {
                    attributed.addAttribute(
                        .backgroundColor,
                        value: XcodeTheme.diffBackground(for: highlight, isDark: isDark),
                        range: lineRange
                    )
                }
                if let wordRanges = inlineRanges[lineNumber] {
                    for rel in wordRanges {
                        let abs = NSRange(location: lineRange.location + rel.location, length: rel.length)
                        if NSMaxRange(abs) <= NSMaxRange(lineRange) && NSMaxRange(abs) <= nsString.length {
                            attributed.addAttribute(.backgroundColor, value: inlineColor, range: abs)
                        }
                    }
                }
                location = NSMaxRange(lineRange)
                lineNumber += 1
            }
        }

        SyntaxHighlighter.applyHighlighting(to: attributed, language: language, fontSize: fontSize, isDark: isDark)
        return attributed
    }

    fileprivate func buildUnifiedAttributedText(
        _ unifiedDiff: String,
        fontSize: CGFloat,
        isDark: Bool
    ) -> NSAttributedString {
        let text = unifiedDiff.isEmpty ? "（无文本差异）" : unifiedDiff
        let baseFont = XcodeTheme.codeFont(size: fontSize, isDark: isDark)
        let baseAttrs: [NSAttributedString.Key: Any] = [
            .font: baseFont,
            .foregroundColor: unifiedDiff.isEmpty ? NSColor.secondaryLabelColor : XcodeTheme.plainText(isDark: isDark),
            .paragraphStyle: XcodeTheme.codeParagraphStyle(fontSize: fontSize)
        ]
        let attributed = NSMutableAttributedString(string: text, attributes: baseAttrs)
        guard !unifiedDiff.isEmpty else { return attributed }

        let nsString = text as NSString
        var location = 0
        while location < nsString.length {
            let lineRange = nsString.lineRange(for: NSRange(location: location, length: 0))
            let line = nsString.substring(with: lineRange)
            if line.hasPrefix("+") && !line.hasPrefix("+++") {
                attributed.addAttribute(.backgroundColor, value: XcodeTheme.diffAddedBackground(isDark: isDark), range: lineRange)
            } else if line.hasPrefix("-") && !line.hasPrefix("---") {
                attributed.addAttribute(.backgroundColor, value: XcodeTheme.diffDeletedBackground(isDark: isDark), range: lineRange)
            } else if line.hasPrefix("@@") {
                attributed.addAttribute(.backgroundColor, value: XcodeTheme.typeDeclaration(isDark: isDark).withAlphaComponent(0.12), range: lineRange)
                attributed.addAttribute(.foregroundColor, value: XcodeTheme.typeDeclaration(isDark: isDark), range: lineRange)
            } else if line.hasPrefix("diff --git") || line.hasPrefix("index ") || line.hasPrefix("---") || line.hasPrefix("+++") {
                attributed.addAttribute(.foregroundColor, value: XcodeTheme.comment(isDark: isDark), range: lineRange)
            }
            location = NSMaxRange(lineRange)
        }
        return attributed
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: SideBySideDiffView
        var lastAppliedResult: DiffSideResult?
        var lastAppliedFilePath: String = ""
        var lastDisplayMode: DiffDisplayMode = .sideBySide
        var lastEffectiveEditable: Bool?
        var lastFontSize: CGFloat = XcodeTheme.defaultCodeFontSize
        var lastIsDark: Bool = true
        var lastClearToken: Int = -1
        var lastScrollToken: Int = -1
        var lastFindHighlights: InFileFindHighlightPayload?
        var lastFindScrollToken: Int = 0
        var lastFindFocusEditorToken: Int = 0
        var isUnifiedRendered: Bool = false

        fileprivate weak var rootView: DiffRootView?
        weak var splitView: BalancedDiffSplitView?
        fileprivate weak var leftContainer: EditablePaneContainerView?
        fileprivate weak var rightContainer: EditablePaneContainerView?
        fileprivate weak var unifiedContainer: EditablePaneContainerView?
        weak var leftHeaderLabel: NSTextField?
        weak var rightHeaderLabel: NSTextField?
        weak var rightEditableBadge: NSTextField?

        fileprivate weak var leftScroll: AutoSizingDiffScrollView?
        fileprivate weak var rightScroll: AutoSizingDiffScrollView?
        fileprivate weak var unifiedScroll: AutoSizingDiffScrollView?
        fileprivate weak var leftTextView: XcodeCodeTextView?
        fileprivate weak var rightTextView: XcodeCodeTextView?
        fileprivate weak var unifiedTextView: XcodeCodeTextView?
        fileprivate weak var leftRuler: LineNumberRulerView?
        fileprivate weak var rightRuler: LineNumberRulerView?
        fileprivate weak var unifiedRuler: LineNumberRulerView?

        var leftLineIndex: LineIndex = .empty
        var rightLineIndex: LineIndex = .empty
        var scrollAnchors: [DiffScrollAnchor] = []

        var isUpdatingProgrammatically = false
        private var isSyncingScroll = false
        private var lastSyncedLeftX: CGFloat?
        private var lastSyncedRightX: CGFloat?
        private var lastSyncedLeftY: CGFloat?
        private var lastSyncedRightY: CGFloat?
        nonisolated(unsafe) private var highlightTask: Task<Void, Never>?
        nonisolated(unsafe) private var lineIndexTask: Task<Void, Never>?
        nonisolated(unsafe) private var observers: [NSObjectProtocol] = []
        nonisolated(unsafe) private var resignKeyObserver: NSObjectProtocol?
        nonisolated(unsafe) private var mouseDownMonitor: Any?

        init(_ parent: SideBySideDiffView) {
            self.parent = parent
        }

        deinit {
            highlightTask?.cancel()
            lineIndexTask?.cancel()
            for observer in observers {
                NotificationCenter.default.removeObserver(observer)
            }
            removeFocusLossMonitors()
        }

        func installFocusLossMonitors() {
            guard resignKeyObserver == nil && mouseDownMonitor == nil else { return }
            resignKeyObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.didResignKeyNotification,
                object: nil,
                queue: .main
            ) { [weak self] note in
                let resignedID = note.object.map { ObjectIdentifier($0 as AnyObject) }
                MainActor.assumeIsolated {
                    guard let self,
                          let rightTV = self.rightTextView,
                          let window = rightTV.window,
                          resignedID == ObjectIdentifier(window),
                          window.firstResponder === rightTV else { return }
                    self.parent.onRightEditorBlur?()
                }
            }

            mouseDownMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
                MainActor.assumeIsolated {
                    guard let self,
                          let rightTV = self.rightTextView,
                          let rightScroll = self.rightScroll,
                          let window = rightTV.window,
                          event.window === window,
                          window.firstResponder === rightTV else { return }
                    let localPoint = rightScroll.convert(event.locationInWindow, from: nil)
                    if !rightScroll.bounds.contains(localPoint) {
                        self.parent.onRightEditorBlur?()
                    }
                }
                return event
            }
        }

        nonisolated func removeFocusLossMonitors() {
            if let observer = resignKeyObserver {
                NotificationCenter.default.removeObserver(observer)
                resignKeyObserver = nil
            }
            if let monitor = mouseDownMonitor {
                NSEvent.removeMonitor(monitor)
                mouseDownMonitor = nil
            }
        }

        func cancelPendingWork() {
            highlightTask?.cancel()
            highlightTask = nil
            lineIndexTask?.cancel()
            lineIndexTask = nil
        }

        func handleAppearanceOrFontChange() {
            let newIsDark = XcodeTheme.isDarkAppearance(rootView?.effectiveAppearance)
            guard newIsDark != lastIsDark || parent.fontSize != lastFontSize else { return }
            lastIsDark = newIsDark
            lastFontSize = parent.fontSize
            restylePreservingState()
        }

        /// Re-applies Xcode font weights, line spacing, and syntax colors on appearance/zoom change
        /// while preserving scroll position, selection, and undo history.
        func restylePreservingState() {
            guard let leftTV = leftTextView,
                  let rightTV = rightTextView else { return }

            let isDark = XcodeTheme.isDarkAppearance(rootView?.effectiveAppearance)
            let fontSize = parent.fontSize
            let language = FileTypeIcon.descriptor(for: parent.filePath).language
            let typingAttrs = XcodeTheme.codeTypingAttributes(size: fontSize, isDark: isDark)

            let savedLeftOrigin = leftScroll?.contentView.bounds.origin
            let savedRightOrigin = rightScroll?.contentView.bounds.origin
            let savedSelection = rightTV.selectedRange()

            let bgColor = XcodeTheme.editorBackgroundColor(isDark: isDark)
            let selColor = XcodeTheme.editorSelectionColor(isDark: isDark)
            leftTV.backgroundColor = bgColor
            rightTV.backgroundColor = bgColor
            unifiedTextView?.backgroundColor = bgColor
            leftScroll?.backgroundColor = bgColor
            rightScroll?.backgroundColor = bgColor
            unifiedScroll?.backgroundColor = bgColor
            leftTV.selectedTextAttributes = [.backgroundColor: selColor]
            rightTV.selectedTextAttributes = [.backgroundColor: selColor]
            unifiedTextView?.selectedTextAttributes = [.backgroundColor: selColor]
            unifiedTextView?.needsDisplay = true
            leftTV.typingAttributes = typingAttrs
            rightTV.typingAttributes = typingAttrs

            if let leftStorage = leftTV.textStorage, leftStorage.length > 0 {
                restyleTextStorage(
                    leftStorage,
                    highlights: parent.diffResult.leftHighlights,
                    inlineRanges: parent.diffResult.leftInlineRanges,
                    isLeftPane: true,
                    language: language,
                    fontSize: fontSize,
                    isDark: isDark
                )
            }
            let effectiveRightHighlights = (parent.displayMode == .sourceOnly) ? [:] : parent.diffResult.rightHighlights
            let effectiveRightInline = (parent.displayMode == .sourceOnly) ? [:] : parent.diffResult.rightInlineRanges
            if let rightStorage = rightTV.textStorage, rightStorage.length > 0 {
                restyleTextStorage(
                    rightStorage,
                    highlights: effectiveRightHighlights,
                    inlineRanges: effectiveRightInline,
                    isLeftPane: false,
                    language: language,
                    fontSize: fontSize,
                    isDark: isDark
                )
            }

            leftRuler?.codeFontSize = fontSize
            rightRuler?.codeFontSize = fontSize
            unifiedRuler?.codeFontSize = fontSize
            leftRuler?.needsDisplay = true
            rightRuler?.needsDisplay = true
            leftTV.needsDisplay = true
            rightTV.needsDisplay = true

            let effectiveEditable = parent.isEditable &&
                parent.diffResult.guardReason == nil &&
                !parent.diffResult.isTruncatedPreview &&
                !parent.diffResult.isNonUTF8
            if parent.displayMode == .unified && !effectiveEditable {
                parent.renderUnifiedPane(to: self)
            }

            let maxLen = (rightTV.string as NSString).length
            let loc = min(savedSelection.location, maxLen)
            let len = min(savedSelection.length, max(0, maxLen - loc))
            rightTV.setSelectedRange(NSRange(location: loc, length: len))

            syncDocumentContentWidths(allowShrink: true)

            performWithoutScrollSync {
                if let origin = savedLeftOrigin, let leftClip = leftScroll?.contentView {
                    leftClip.scroll(to: origin)
                    leftScroll?.reflectScrolledClipView(leftClip)
                }
                if let origin = savedRightOrigin, let rightClip = rightScroll?.contentView {
                    rightClip.scroll(to: origin)
                    rightScroll?.reflectScrolledClipView(rightClip)
                }
            }
        }

        private func restyleTextStorage(
            _ textStorage: NSTextStorage,
            highlights: [Int: SideLineHighlight],
            inlineRanges: [Int: [NSRange]],
            isLeftPane: Bool,
            language: SyntaxLanguage,
            fontSize: CGFloat,
            isDark: Bool
        ) {
            let fullRange = NSRange(location: 0, length: textStorage.length)
            let baseAttrs = XcodeTheme.codeTypingAttributes(size: fontSize, isDark: isDark)
            textStorage.beginEditing()
            textStorage.setAttributes(baseAttrs, range: fullRange)
            textStorage.endEditing()

            parent.applyLineHighlights(highlights, inlineRanges: inlineRanges, isLeftPane: isLeftPane, to: textStorage, isDark: isDark)
            SyntaxHighlighter.applyHighlighting(to: textStorage, in: fullRange, language: language, fontSize: fontSize, isDark: isDark)
        }

        func clearUnifiedBuffer() {
            guard isUnifiedRendered else { return }
            unifiedTextView?.textStorage?.setAttributedString(NSAttributedString())
            unifiedTextView?.undoManager?.removeAllActions()
            unifiedRuler?.lineIndex = .empty
            isUnifiedRendered = false
        }

        func clearAllBuffers() {
            cancelPendingWork()
            isUpdatingProgrammatically = true
            leftTextView?.textStorage?.setAttributedString(NSAttributedString())
            rightTextView?.textStorage?.setAttributedString(NSAttributedString())
            unifiedTextView?.textStorage?.setAttributedString(NSAttributedString())
            leftTextView?.undoManager?.removeAllActions()
            rightTextView?.undoManager?.removeAllActions()
            unifiedTextView?.undoManager?.removeAllActions()
            isUpdatingProgrammatically = false
            isUnifiedRendered = false
            leftLineIndex = .empty
            rightLineIndex = .empty
            leftRuler?.lineIndex = .empty
            rightRuler?.lineIndex = .empty
            unifiedRuler?.lineIndex = .empty
            lastAppliedResult = nil
            lastAppliedFilePath = ""
            lastSyncedLeftX = nil
            lastSyncedRightX = nil
            lastSyncedLeftY = nil
            lastSyncedRightY = nil
        }

        func performWithoutScrollSync(_ body: () -> Void) {
            let wasSyncing = isSyncingScroll
            isSyncingScroll = true
            defer { isSyncingScroll = wasSyncing }
            body()
            lastSyncedLeftX = nil
            lastSyncedRightX = nil
            lastSyncedLeftY = nil
            lastSyncedRightY = nil
        }

        func updateRightHeader(
            isEditable: Bool,
            isTruncated: Bool,
            nonUTF8Encoding: String?,
            displayMode: DiffDisplayMode,
            leftHeaderOverride: String? = nil,
            rightHeaderOverride: String? = nil
        ) {
            leftHeaderLabel?.stringValue = leftHeaderOverride ?? "旧版本 (只读)"
            if isTruncated {
                rightHeaderLabel?.stringValue = "截断预览 (前 200KB)"
                rightEditableBadge?.stringValue = "只读"
                rightEditableBadge?.textColor = .systemOrange
                rightContainer?.setEditableAccent(false)
            } else if let enc = nonUTF8Encoding {
                rightHeaderLabel?.stringValue = "非 UTF-8 (\(enc))"
                rightEditableBadge?.stringValue = "只读（请用外部编辑器）"
                rightEditableBadge?.textColor = .systemOrange
                rightContainer?.setEditableAccent(false)
            } else if isEditable {
                if let rightHeaderOverride {
                    rightHeaderLabel?.stringValue = rightHeaderOverride
                } else {
                    switch displayMode {
                    case .sideBySide:
                        rightHeaderLabel?.stringValue = "工作区版本"
                    case .unified:
                        rightHeaderLabel?.stringValue = "单栏 Diff"
                    case .rendered:
                        rightHeaderLabel?.stringValue = "Markdown 预览"
                    case .sourceOnly:
                        rightHeaderLabel?.stringValue = "源码编辑"
                    }
                }
                rightEditableBadge?.stringValue = "● 可直接编辑"
                rightEditableBadge?.textColor = .systemGreen
                rightContainer?.setEditableAccent(true)
            } else {
                rightHeaderLabel?.stringValue = rightHeaderOverride ?? "提交版本"
                rightEditableBadge?.stringValue = "只读"
                rightEditableBadge?.textColor = .tertiaryLabelColor
                rightContainer?.setEditableAccent(false)
            }
        }

        func syncTextViewMinSizes() {
            leftScroll?.syncDocumentMinSize()
            rightScroll?.syncDocumentMinSize()
            unifiedScroll?.syncDocumentMinSize()
        }

        func syncDocumentContentWidths(allowShrink: Bool) {
            let isDark = XcodeTheme.isDarkAppearance(rootView?.effectiveAppearance)
            let fontSize = parent.fontSize

            switch parent.displayMode {
            case .sideBySide:
                let leftWidth = leftTextView.map { requiredContentWidth(for: $0, fontSize: fontSize, isDark: isDark) } ?? 0
                let rightWidth = rightTextView.map { requiredContentWidth(for: $0, fontSize: fontSize, isDark: isDark) } ?? 0
                let sharedWidth = max(leftWidth, rightWidth)
                leftScroll?.applyContentWidth(sharedWidth, allowShrink: allowShrink)
                rightScroll?.applyContentWidth(sharedWidth, allowShrink: allowShrink)
            case .rendered, .sourceOnly:
                let leftWidth = leftTextView.map { requiredContentWidth(for: $0, fontSize: fontSize, isDark: isDark) } ?? 0
                let rightWidth = rightTextView.map { requiredContentWidth(for: $0, fontSize: fontSize, isDark: isDark) } ?? 0
                leftScroll?.applyContentWidth(leftWidth, allowShrink: allowShrink)
                rightScroll?.applyContentWidth(rightWidth, allowShrink: allowShrink)
            case .unified:
                let effectiveEditable = parent.isEditable &&
                    parent.diffResult.guardReason == nil &&
                    !parent.diffResult.isTruncatedPreview &&
                    !parent.diffResult.isNonUTF8
                if effectiveEditable {
                    let leftWidth = leftTextView.map { requiredContentWidth(for: $0, fontSize: fontSize, isDark: isDark) } ?? 0
                    let rightWidth = rightTextView.map { requiredContentWidth(for: $0, fontSize: fontSize, isDark: isDark) } ?? 0
                    leftScroll?.applyContentWidth(leftWidth, allowShrink: allowShrink)
                    rightScroll?.applyContentWidth(rightWidth, allowShrink: allowShrink)
                } else if isUnifiedRendered, let unifiedTV = unifiedTextView {
                    let unifiedWidth = requiredContentWidth(for: unifiedTV, fontSize: fontSize, isDark: isDark)
                    unifiedScroll?.applyContentWidth(unifiedWidth, allowShrink: allowShrink)
                }
            }
        }

        private func requiredContentWidth(for textView: NSTextView, fontSize: CGFloat, isDark: Bool) -> CGFloat {
            let content = textView.string
            guard !content.isEmpty else { return 0 }

            let utf16 = content.utf16
            var lineStart = 0
            var lineUTF16Len = 0
            var lineEstimatedWidth = 0

            var bestVisualStart = 0
            var bestVisualLen = 0
            var bestVisualScore = -1

            var bestRawStart = 0
            var bestRawLen = 0

            var offset = 0
            for unit in utf16 {
                if unit == 0x000A { // '\n'
                    if lineEstimatedWidth > bestVisualScore {
                        bestVisualScore = lineEstimatedWidth
                        bestVisualStart = lineStart
                        bestVisualLen = lineUTF16Len
                    }
                    if lineUTF16Len > bestRawLen {
                        bestRawLen = lineUTF16Len
                        bestRawStart = lineStart
                    }
                    offset += 1
                    lineStart = offset
                    lineUTF16Len = 0
                    lineEstimatedWidth = 0
                    continue
                }
                if unit != 0x000D { // ignore '\r'
                    lineEstimatedWidth += (unit == 0x0009) ? 8 : (unit < 128 ? 1 : 2)
                }
                lineUTF16Len += 1
                offset += 1
            }

            // Handle final line without trailing newline
            if lineUTF16Len > 0 {
                if lineEstimatedWidth > bestVisualScore {
                    bestVisualScore = lineEstimatedWidth
                    bestVisualStart = lineStart
                    bestVisualLen = lineUTF16Len
                }
                if lineUTF16Len > bestRawLen {
                    bestRawLen = lineUTF16Len
                    bestRawStart = lineStart
                }
            }

            let nsContent = content as NSString
            let measureAttrs: [NSAttributedString.Key: Any] = [
                .font: XcodeTheme.codeKeywordFont(size: fontSize, isDark: isDark),
                .paragraphStyle: XcodeTheme.codeParagraphStyle(fontSize: fontSize)
            ]

            var measuredWidth: CGFloat = 0
            if bestVisualLen > 0 && bestVisualStart + bestVisualLen <= nsContent.length {
                let candidate = nsContent.substring(with: NSRange(location: bestVisualStart, length: bestVisualLen))
                measuredWidth = max(measuredWidth, NSAttributedString(string: candidate, attributes: measureAttrs).size().width)
            }
            if bestRawLen > 0 && bestRawStart != bestVisualStart && bestRawStart + bestRawLen <= nsContent.length {
                let candidate = nsContent.substring(with: NSRange(location: bestRawStart, length: bestRawLen))
                measuredWidth = max(measuredWidth, NSAttributedString(string: candidate, attributes: measureAttrs).size().width)
            }

            let padding = (textView.textContainer?.lineFragmentPadding ?? 5) * 2
            let horizontalInset = textView.textContainerInset.width * 2
            let totalMeasured = measuredWidth + horizontalInset + padding + 24

            var usedRectWidth: CGFloat = 0
            if let layoutManager = textView.layoutManager,
               let textContainer = textView.textContainer {
                usedRectWidth = layoutManager.usedRect(for: textContainer).maxX + horizontalInset + 24
            }

            return ceil(max(totalMeasured, usedRectWidth))
        }

        func installScrollSync() {
            guard let leftClip = leftScroll?.contentView,
                  let rightClip = rightScroll?.contentView else { return }

            leftClip.postsBoundsChangedNotifications = true
            rightClip.postsBoundsChangedNotifications = true

            let obs1 = NotificationCenter.default.addObserver(
                forName: NSView.boundsDidChangeNotification,
                object: leftClip,
                queue: nil
            ) { [weak self] _ in
                if Thread.isMainThread {
                    MainActor.assumeIsolated {
                        self?.syncScroll(fromLeft: true)
                        self?.leftRuler?.needsDisplay = true
                    }
                } else {
                    DispatchQueue.main.async { [weak self] in
                        self?.syncScroll(fromLeft: true)
                        self?.leftRuler?.needsDisplay = true
                    }
                }
            }

            let obs2 = NotificationCenter.default.addObserver(
                forName: NSView.boundsDidChangeNotification,
                object: rightClip,
                queue: nil
            ) { [weak self] _ in
                if Thread.isMainThread {
                    MainActor.assumeIsolated {
                        self?.syncScroll(fromLeft: false)
                        self?.rightRuler?.needsDisplay = true
                    }
                } else {
                    DispatchQueue.main.async { [weak self] in
                        self?.syncScroll(fromLeft: false)
                        self?.rightRuler?.needsDisplay = true
                    }
                }
            }
            observers = [obs1, obs2]
        }

        private func syncScroll(fromLeft: Bool) {
            guard !isSyncingScroll,
                  parent.displayMode == .sideBySide,
                  let sourceScroll = fromLeft ? leftScroll : rightScroll,
                  let targetScroll = fromLeft ? rightScroll : leftScroll,
                  let sourceTV = fromLeft ? leftTextView : rightTextView,
                  let targetTV = fromLeft ? rightTextView : leftTextView else { return }

            let sourceClip = sourceScroll.contentView
            let targetClip = targetScroll.contentView
            let origin = sourceClip.bounds.origin
            let sourceInsets = sourceClip.contentInsets
            let targetInsets = targetClip.contentInsets

            let sourceMinY = -sourceInsets.top
            let targetMinY = -targetInsets.top
            let sourceMaxY = max(sourceMinY, sourceTV.bounds.height - sourceClip.bounds.height + sourceInsets.bottom)
            let targetMaxY = max(targetMinY, targetTV.bounds.height - targetClip.bounds.height + targetInsets.bottom)
            let sourceScrollableY = max(0, sourceMaxY - sourceMinY)
            let targetScrollableY = max(0, targetMaxY - targetMinY)
            let clampedSourceOffsetY = min(max(0, origin.y - sourceMinY), sourceScrollableY)

            let sourceMinX = -sourceInsets.left
            let targetMinX = -targetInsets.left
            let sourceMaxX = max(sourceMinX, sourceTV.bounds.width - sourceClip.bounds.width + sourceInsets.right)
            let targetMaxX = max(targetMinX, targetTV.bounds.width - targetClip.bounds.width + targetInsets.right)
            let sourceScrollableX = max(0, sourceMaxX - sourceMinX)
            let targetScrollableX = max(0, targetMaxX - targetMinX)
            let clampedSourceOffsetX = min(max(0, origin.x - sourceMinX), sourceScrollableX)

            let axisEpsilon: CGFloat = 0.01
            let lastSourceX = fromLeft ? lastSyncedLeftX : lastSyncedRightX
            let lastSourceY = fromLeft ? lastSyncedLeftY : lastSyncedRightY
            let horizontalBoundaryReached = lastSourceX.map {
                (clampedSourceOffsetX == 0 && $0 > 0) || (sourceScrollableX > 0 && clampedSourceOffsetX >= sourceScrollableX && $0 < sourceScrollableX)
            } ?? false
            let verticalBoundaryReached = lastSourceY.map {
                (clampedSourceOffsetY == 0 && $0 > 0) || (sourceScrollableY > 0 && clampedSourceOffsetY >= sourceScrollableY && $0 < sourceScrollableY)
            } ?? false
            let horizontalChanged = (lastSourceX.map { abs($0 - clampedSourceOffsetX) >= axisEpsilon } ?? true) || horizontalBoundaryReached
            let verticalChanged = (lastSourceY.map { abs($0 - clampedSourceOffsetY) >= axisEpsilon } ?? true) || verticalBoundaryReached

            if horizontalChanged {
                if fromLeft {
                    lastSyncedLeftX = clampedSourceOffsetX
                } else {
                    lastSyncedRightX = clampedSourceOffsetX
                }
            }
            if verticalChanged {
                if fromLeft {
                    lastSyncedLeftY = clampedSourceOffsetY
                } else {
                    lastSyncedRightY = clampedSourceOffsetY
                }
            }

            let currentTargetOrigin = targetClip.bounds.origin
            var clampedX = currentTargetOrigin.x
            var clampedY = currentTargetOrigin.y

            if horizontalChanged && sourceScrollableX > 0 {
                let targetOffsetX = min(max(0, clampedSourceOffsetX), targetScrollableX)
                clampedX = targetMinX + targetOffsetX
            }

            if verticalChanged && sourceScrollableY > 0 {
                let targetOffsetY: CGFloat
                if targetScrollableY <= 0 {
                    targetOffsetY = 0
                } else if !scrollAnchors.isEmpty,
                          let srcLM = sourceTV.layoutManager,
                          let srcTC = sourceTV.textContainer,
                          let dstLM = targetTV.layoutManager,
                          let dstTC = targetTV.textContainer,
                          !(sourceTV.string.isEmpty || targetTV.string.isEmpty) {
                    let srcIndex = fromLeft ? leftLineIndex : rightLineIndex
                    let dstIndex = fromLeft ? rightLineIndex : leftLineIndex

                    let rawTargetY = anchorMappedTargetY(
                        forSourceY: clampedSourceOffsetY,
                        fromLeft: fromLeft,
                        sourceTV: sourceTV,
                        targetTV: targetTV,
                        srcLM: srcLM,
                        srcTC: srcTC,
                        dstLM: dstLM,
                        dstTC: dstTC,
                        srcIndex: srcIndex,
                        dstIndex: dstIndex,
                        targetMaxY: targetScrollableY
                    )
                    let mappedAtBottom = anchorMappedTargetY(
                        forSourceY: sourceScrollableY,
                        fromLeft: fromLeft,
                        sourceTV: sourceTV,
                        targetTV: targetTV,
                        srcLM: srcLM,
                        srcTC: srcTC,
                        dstLM: dstLM,
                        dstTC: dstTC,
                        srcIndex: srcIndex,
                        dstIndex: dstIndex,
                        targetMaxY: targetScrollableY
                    )
                    let deficit = max(0, targetScrollableY - mappedAtBottom)
                    if deficit > 0.5 {
                        let visibleSourceHeight = max(1, sourceClip.bounds.height - sourceInsets.top - sourceInsets.bottom)
                        let tailSpan = min(sourceScrollableY, visibleSourceHeight)
                        let tailStart = sourceScrollableY - tailSpan
                        let t = min(max(0, (clampedSourceOffsetY - tailStart) / tailSpan), 1.0)
                        targetOffsetY = min(targetScrollableY, rawTargetY + deficit * t)
                    } else {
                        targetOffsetY = min(targetScrollableY, rawTargetY)
                    }
                } else {
                    targetOffsetY = min(targetScrollableY, (clampedSourceOffsetY / sourceScrollableY) * targetScrollableY)
                }
                clampedY = targetMinY + targetOffsetY
            }

            let targetXNeedsUpdate = abs(currentTargetOrigin.x - clampedX) >= axisEpsilon
                || (horizontalChanged && clampedX == targetMinX && currentTargetOrigin.x != targetMinX)
                || (horizontalChanged && targetScrollableX > 0 && clampedX >= targetMaxX && currentTargetOrigin.x < targetMaxX)
            let targetYNeedsUpdate = abs(currentTargetOrigin.y - clampedY) >= axisEpsilon
                || (verticalChanged && clampedY == targetMinY && currentTargetOrigin.y != targetMinY)
                || (verticalChanged && targetScrollableY > 0 && clampedY >= targetMaxY && currentTargetOrigin.y < targetMaxY)
            guard targetXNeedsUpdate || targetYNeedsUpdate else {
                return
            }

            isSyncingScroll = true
            defer { isSyncingScroll = false }

            if fromLeft {
                if horizontalChanged || lastSyncedRightX == nil { lastSyncedRightX = max(0, clampedX - targetMinX) }
                if verticalChanged || lastSyncedRightY == nil { lastSyncedRightY = max(0, clampedY - targetMinY) }
            } else {
                if horizontalChanged || lastSyncedLeftX == nil { lastSyncedLeftX = max(0, clampedX - targetMinX) }
                if verticalChanged || lastSyncedLeftY == nil { lastSyncedLeftY = max(0, clampedY - targetMinY) }
            }

            targetClip.scroll(to: NSPoint(x: clampedX, y: clampedY))
            targetScroll.reflectScrolledClipView(targetClip)
            (fromLeft ? rightRuler : leftRuler)?.needsDisplay = true
        }

        private func anchorMappedTargetY(
            forSourceY sourceY: CGFloat,
            fromLeft: Bool,
            sourceTV: NSTextView,
            targetTV: NSTextView,
            srcLM: NSLayoutManager,
            srcTC: NSTextContainer,
            dstLM: NSLayoutManager,
            dstTC: NSTextContainer,
            srcIndex: LineIndex,
            dstIndex: LineIndex,
            targetMaxY: CGFloat
        ) -> CGFloat {
            let srcNSString = sourceTV.string as NSString
            let dstNSString = targetTV.string as NSString
            guard srcNSString.length > 0, dstNSString.length > 0 else { return 0 }

            let probeY = max(0, sourceY - sourceTV.textContainerInset.height)
            let glyphIdx = srcLM.glyphIndex(for: NSPoint(x: 0, y: probeY), in: srcTC)
            let charIdx = srcLM.characterIndexForGlyph(at: glyphIdx)
            let srcLine = srcIndex.lineNumber(forUTF16Offset: charIdx)

            let srcOffset = min(srcIndex.utf16Offset(forLine: srcLine), max(0, srcNSString.length - 1))
            let srcLineRange = srcNSString.lineRange(for: NSRange(location: srcOffset, length: 0))
            let srcGlyphRange = srcLM.glyphRange(forCharacterRange: srcLineRange, actualCharacterRange: nil)
            let srcRect = srcLM.boundingRect(forGlyphRange: srcGlyphRange, in: srcTC)
            let srcFrac = srcRect.height > 0 ? min(max(0, (probeY - srcRect.origin.y) / srcRect.height), 1.0) : 0.0

            let mappedLine = DiffParser.mapLine(Double(srcLine) + Double(srcFrac), fromLeft: fromLeft, anchors: scrollAnchors)
            let targetLineInt = max(1, min(dstIndex.lineCount, Int(floor(mappedLine))))
            let frac = mappedLine - floor(mappedLine)

            let dstOffset = min(dstIndex.utf16Offset(forLine: targetLineInt), max(0, dstNSString.length - 1))
            let dstLineRange = dstNSString.lineRange(for: NSRange(location: dstOffset, length: 0))
            let dstGlyphRange = dstLM.glyphRange(forCharacterRange: dstLineRange, actualCharacterRange: nil)
            let dstRect = dstLM.boundingRect(forGlyphRange: dstGlyphRange, in: dstTC)

            let targetY = max(0, dstRect.origin.y + targetTV.textContainerInset.height + frac * dstRect.height)
            return min(targetY, targetMaxY)
        }

        func scrollBothPanes(
            toLine line: Int,
            endLine: Int? = nil,
            leftLine: Int? = nil,
            column: Int? = nil,
            matchLength: Int? = nil
        ) {
            let targetRightLine = max(1, line)
            let targetLeftLine = max(1, leftLine ?? line)
            performWithoutScrollSync {
                if let leftTV = leftTextView {
                    scrollTextView(
                        leftTV,
                        in: leftScroll,
                        lineIndex: leftLineIndex,
                        toLine: targetLeftLine,
                        endLine: nil,
                        column: nil,
                        matchLength: nil
                    )
                }
                if let rightTV = rightTextView {
                    scrollTextView(
                        rightTV,
                        in: rightScroll,
                        lineIndex: rightLineIndex,
                        toLine: targetRightLine,
                        endLine: endLine,
                        column: column,
                        matchLength: matchLength
                    )
                }
            }
            leftRuler?.needsDisplay = true
            rightRuler?.needsDisplay = true
        }

        func applyFindHighlights(_ payload: InFileFindHighlightPayload) {
            let highlightsChanged = (lastFindHighlights?.isActive != payload.isActive)
                || (lastFindHighlights?.rightMatches != payload.rightMatches)
                || (lastFindHighlights?.leftMatches != payload.leftMatches)
                || (lastFindHighlights?.unifiedMatches != payload.unifiedMatches)
                || (lastFindHighlights?.activePane != payload.activePane)
                || (lastFindHighlights?.activeRange != payload.activeRange)

            if highlightsChanged {
                rightTextView?.searchMatchRanges = payload.isActive ? payload.rightMatches : []
                rightTextView?.activeSearchMatchRange = (payload.isActive && payload.activePane == .right) ? payload.activeRange : nil
                rightTextView?.needsDisplay = true

                leftTextView?.searchMatchRanges = payload.isActive ? payload.leftMatches : []
                leftTextView?.activeSearchMatchRange = (payload.isActive && payload.activePane == .left) ? payload.activeRange : nil
                leftTextView?.needsDisplay = true

                unifiedTextView?.searchMatchRanges = payload.isActive ? payload.unifiedMatches : []
                unifiedTextView?.activeSearchMatchRange = (payload.isActive && payload.activePane == .unified) ? payload.activeRange : nil
                unifiedTextView?.needsDisplay = true
            }

            if payload.scrollToken != lastFindScrollToken {
                lastFindScrollToken = payload.scrollToken
                if payload.isActive, let range = payload.activeRange {
                    scrollToSearchMatch(range, pane: payload.activePane)
                }
            }

            if payload.focusEditorToken != lastFindFocusEditorToken {
                lastFindFocusEditorToken = payload.focusEditorToken
                focusTargetPane(payload.activePane, selecting: lastFindHighlights?.activeRange)
            }

            lastFindHighlights = payload
        }

        private func scrollToSearchMatch(_ range: NSRange, pane: InFileFindTargetPane) {
            let targetTV: XcodeCodeTextView?
            let targetScroll: NSScrollView?
            switch pane {
            case .right:
                targetTV = rightTextView
                targetScroll = rightScroll
            case .left:
                targetTV = leftTextView
                targetScroll = leftScroll
            case .unified:
                targetTV = unifiedTextView
                targetScroll = unifiedScroll
            }
            guard let textView = targetTV,
                  let scrollView = targetScroll,
                  let layoutManager = textView.layoutManager,
                  let textContainer = textView.textContainer else {
                return
            }

            let nsString = textView.string as NSString
            guard range.location != NSNotFound,
                  range.location >= 0,
                  NSMaxRange(range) <= nsString.length else {
                return
            }

            layoutManager.ensureLayout(forCharacterRange: range)
            let glyphRange = layoutManager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            var matchRect = layoutManager.boundingRect(forGlyphRange: glyphRange, in: textContainer)
            matchRect.origin.x += textView.textContainerInset.width
            matchRect.origin.y += textView.textContainerInset.height

            let clip = scrollView.contentView
            let visible = clip.bounds
            let verticalMargin = min(max(matchRect.height * 3, 36), visible.height * 0.25)

            var targetOrigin = visible.origin
            // Vertically center match if it is outside the comfortable visible band
            if matchRect.minY < visible.minY + verticalMargin || matchRect.maxY > visible.maxY - verticalMargin {
                let centeredY = matchRect.midY - visible.height * 0.42
                let maxY = max(0, textView.bounds.height - visible.height)
                targetOrigin.y = min(max(0, centeredY), maxY)
            }
            // Horizontally scroll if match is outside visible width
            let horizontalMargin: CGFloat = 32
            if matchRect.minX < visible.minX + horizontalMargin {
                targetOrigin.x = max(0, matchRect.minX - horizontalMargin)
            } else if matchRect.maxX > visible.maxX - horizontalMargin {
                let maxX = max(0, textView.bounds.width - visible.width)
                targetOrigin.x = min(maxX, max(0, matchRect.maxX - visible.width + horizontalMargin))
            }

            clip.scroll(to: targetOrigin)
            scrollView.reflectScrolledClipView(clip)
            textView.needsDisplay = true
        }

        private func focusTargetPane(_ pane: InFileFindTargetPane, selecting range: NSRange?) {
            let targetTV: XcodeCodeTextView?
            switch pane {
            case .right:
                targetTV = rightTextView
            case .left:
                targetTV = leftTextView
            case .unified:
                targetTV = unifiedTextView
            }
            guard let textView = targetTV else { return }
            if let range, range.location != NSNotFound, NSMaxRange(range) <= (textView.string as NSString).length {
                textView.setSelectedRange(range)
            }
            textView.window?.makeFirstResponder(textView)
        }

        private func scrollTextView(
            _ textView: NSTextView,
            in scrollView: NSScrollView?,
            lineIndex: LineIndex,
            toLine targetLine: Int,
            endLine: Int?,
            column: Int?,
            matchLength: Int?
        ) {
            let nsString = textView.string as NSString
            guard nsString.length > 0 else { return }
            let offset = lineIndex.utf16Offset(forLine: targetLine)
            let clampedLoc = min(offset, max(0, nsString.length - 1))
            let lineRange = nsString.lineRange(for: NSRange(location: clampedLoc, length: 0))

            if let layoutManager = textView.layoutManager,
               let textContainer = textView.textContainer {
                layoutManager.ensureLayout(forCharacterRange: lineRange)
                if let scrollView {
                    let clip = scrollView.contentView
                    let insets = clip.contentInsets
                    let visibleHeight = max(0, clip.bounds.height - insets.top - insets.bottom)
                    if visibleHeight > 0 {
                        let glyphRange = layoutManager.glyphRange(forCharacterRange: lineRange, actualCharacterRange: nil)
                        let lineRect = layoutManager.boundingRect(forGlyphRange: glyphRange, in: textContainer)
                        let usedHeight = max(textView.bounds.height, layoutManager.usedRect(for: textContainer).height + textView.textContainerInset.height * 2)
                        let maxOffsetY = max(0, usedHeight - visibleHeight)
                        let topContextPadding = min(max(lineRect.height * 4, 48), visibleHeight * 0.25)
                        let desiredOffsetY = min(
                            max(0, lineRect.origin.y + textView.textContainerInset.height - topContextPadding),
                            maxOffsetY
                        )
                        let desiredY = -insets.top + desiredOffsetY
                        let currentX = clip.bounds.origin.x
                        clip.scroll(to: NSPoint(x: currentX, y: desiredY))
                        scrollView.reflectScrolledClipView(clip)
                    } else {
                        textView.scrollRangeToVisible(lineRange)
                    }
                } else {
                    textView.scrollRangeToVisible(lineRange)
                }
            } else {
                textView.scrollRangeToVisible(lineRange)
            }

            if let endLine, endLine >= targetLine {
                let clampedEndLine = min(max(targetLine, endLine), lineIndex.lineCount)
                let endLineOffset = min(lineIndex.utf16Offset(forLine: clampedEndLine), max(0, nsString.length - 1))
                let endLineRange = nsString.lineRange(for: NSRange(location: endLineOffset, length: 0))
                let startLoc = min(lineRange.location, nsString.length)
                let rawEnd = min(NSMaxRange(endLineRange), nsString.length)
                // Trim trailing newline so selection highlights cleanly across the targeted lines
                var effectiveEnd = rawEnd
                if effectiveEnd > startLoc && nsString.character(at: effectiveEnd - 1) == 0x0A {
                    effectiveEnd -= 1
                }
                if effectiveEnd > startLoc && nsString.character(at: effectiveEnd - 1) == 0x0D {
                    effectiveEnd -= 1
                }
                let selRange = NSRange(location: startLoc, length: max(0, effectiveEnd - startLoc))
                textView.window?.makeFirstResponder(textView)
                textView.setSelectedRange(selRange)
                textView.scrollRangeToVisible(selRange)
                if selRange.length > 0 {
                    textView.showFindIndicator(for: selRange)
                }
            } else if let column, let matchLength, matchLength > 0 {
                let start = min(lineRange.location + max(0, column), nsString.length)
                let len = min(matchLength, max(0, nsString.length - start))
                let matchRange = NSRange(location: start, length: len)
                textView.setSelectedRange(matchRange)
                textView.scrollRangeToVisible(matchRange)
                textView.showFindIndicator(for: matchRange)
            }
        }

        func textDidChange(_ notification: Notification) {
            guard !isUpdatingProgrammatically, let rightTV = rightTextView else { return }
            let current = rightTV.string
            parent.onRightTextChanged(current)
            rightRuler?.needsDisplay = true
            scheduleLineIndexRebuild()
            scheduleVisibleHighlight()
        }

        /// Debounced (120ms) LineIndex rebuild so typing in large files stays smooth.
        private func scheduleLineIndexRebuild() {
            lineIndexTask?.cancel()
            lineIndexTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(120))
                guard !Task.isCancelled,
                      let self,
                      let rightTV = self.rightTextView else { return }
                let updatedIndex = LineIndex(text: rightTV.string)
                self.rightLineIndex = updatedIndex
                self.rightRuler?.lineIndex = updatedIndex
                self.rightRuler?.needsDisplay = true
                self.syncDocumentContentWidths(allowShrink: true)
            }
        }

        private func scheduleVisibleHighlight() {
            highlightTask?.cancel()
            highlightTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(250))
                guard !Task.isCancelled,
                      let self,
                      let rightTV = self.rightTextView,
                      let textStorage = rightTV.textStorage else { return }
                let language = FileTypeIcon.descriptor(for: self.parent.filePath).language
                guard language != .plain else { return }

                let totalLength = (textStorage.string as NSString).length
                guard totalLength > 0 else { return }

                let targetRange: NSRange
                if totalLength <= 32_768 {
                    targetRange = NSRange(location: 0, length: totalLength)
                } else if let layoutManager = rightTV.layoutManager,
                          let textContainer = rightTV.textContainer {
                    let visibleRect = rightTV.visibleRect
                    let glyphRange = layoutManager.glyphRange(forBoundingRect: visibleRect, in: textContainer)
                    let charRange = layoutManager.characterRange(forGlyphRange: glyphRange, actualGlyphRange: nil)
                    let start = max(0, charRange.location - 4000)
                    let end = min(totalLength, NSMaxRange(charRange) + 4000)
                    targetRange = NSRange(location: start, length: max(0, end - start))
                } else {
                    targetRange = NSRange(location: 0, length: min(totalLength, 32_768))
                }

                let nsString = textStorage.string as NSString
                let lineAligned = nsString.lineRange(for: targetRange)
                let isDark = XcodeTheme.isDarkAppearance(self.rootView?.effectiveAppearance)
                SyntaxHighlighter.applyHighlighting(
                    to: textStorage,
                    in: lineAligned,
                    language: language,
                    fontSize: self.parent.fontSize,
                    isDark: isDark
                )
                self.rightRuler?.needsDisplay = true
            }
        }
    }
}

/// Custom NSTextView that draws Xcode-style current-line highlight in drawBackground(in:)
/// without touching textStorage or undoManager.
@MainActor
fileprivate final class XcodeCodeTextView: NSTextView {
    var showsCurrentLineHighlight: Bool = false
    var onSelectionChanged: (() -> Void)?
    var onResignFirstResponder: (() -> Void)?
    var searchMatchRanges: [NSRange] = []
    var activeSearchMatchRange: NSRange? = nil

    override func resignFirstResponder() -> Bool {
        let ok = super.resignFirstResponder()
        if ok {
            onResignFirstResponder?()
        }
        return ok
    }

    override func setSelectedRanges(
        _ ranges: [NSValue],
        affinity: NSSelectionAffinity,
        stillSelecting stillSelectingFlag: Bool
    ) {
        super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelectingFlag)
        if showsCurrentLineHighlight {
            needsDisplay = true
            onSelectionChanged?()
        }
    }

    override func drawBackground(in rect: NSRect) {
        super.drawBackground(in: rect)
        guard let layoutManager, let textContainer else { return }
        let isDark = XcodeTheme.isDarkAppearance(effectiveAppearance)

        if showsCurrentLineHighlight, isEditable {
            let sel = selectedRange()
            if sel.length == 0 {
                let content = string as NSString
                var lineRect: NSRect
                if content.length == 0 {
                    let lineHeight = layoutManager.defaultLineHeight(for: font ?? NSFont.monospacedSystemFont(ofSize: 12.5, weight: .regular))
                    lineRect = NSRect(x: 0, y: textContainerInset.height, width: bounds.width, height: max(lineHeight, 18))
                } else {
                    let clampedLoc = min(sel.location, max(0, content.length - 1))
                    let lineRange = content.lineRange(for: NSRange(location: clampedLoc, length: 0))
                    let glyphRange = layoutManager.glyphRange(forCharacterRange: lineRange, actualCharacterRange: nil)
                    lineRect = layoutManager.boundingRect(forGlyphRange: glyphRange, in: textContainer)
                    lineRect.origin.y += textContainerInset.height
                    lineRect.origin.x = 0
                    lineRect.size.width = max(bounds.width, visibleRect.width)
                }

                if lineRect.intersects(rect) {
                    XcodeTheme.editorCurrentLineColor(isDark: isDark).setFill()
                    lineRect.fill()
                }
            }
        }

        if !searchMatchRanges.isEmpty {
            drawSearchMatchHighlights(in: rect, layoutManager: layoutManager, textContainer: textContainer, isDark: isDark)
        }
    }

    private func drawSearchMatchHighlights(
        in rect: NSRect,
        layoutManager: NSLayoutManager,
        textContainer: NSTextContainer,
        isDark: Bool
    ) {
        let totalLength = (string as NSString).length
        guard totalLength > 0 else { return }

        var containerRect = rect
        containerRect.origin.x -= textContainerInset.width
        containerRect.origin.y -= textContainerInset.height
        let visibleGlyphRange = layoutManager.glyphRange(forBoundingRectWithoutAdditionalLayout: containerRect, in: textContainer)
        let visibleCharRange = layoutManager.characterRange(forGlyphRange: visibleGlyphRange, actualGlyphRange: nil)
        let visibleStart = visibleCharRange.location
        let visibleEnd = NSMaxRange(visibleCharRange)

        // Binary search first match that could overlap visibleStart
        var low = 0
        var high = searchMatchRanges.count
        while low < high {
            let mid = (low + high) >> 1
            if NSMaxRange(searchMatchRanges[mid]) <= visibleStart {
                low = mid + 1
            } else {
                high = mid
            }
        }

        let matchFill = NSColor.systemYellow.withAlphaComponent(isDark ? 0.26 : 0.34)
        let activeFill = NSColor.systemOrange.withAlphaComponent(isDark ? 0.54 : 0.46)
        let activeBorder = NSColor.systemOrange.withAlphaComponent(isDark ? 0.92 : 0.85)

        for idx in low..<searchMatchRanges.count {
            let matchRange = searchMatchRanges[idx]
            if matchRange.location > visibleEnd {
                break
            }
            guard NSMaxRange(matchRange) <= totalLength else { continue }
            let isActive = (activeSearchMatchRange == matchRange)
            let glyphRange = layoutManager.glyphRange(forCharacterRange: matchRange, actualCharacterRange: nil)
            layoutManager.enumerateEnclosingRects(
                forGlyphRange: glyphRange,
                withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0),
                in: textContainer
            ) { enclosingRect, _ in
                var drawRect = enclosingRect
                drawRect.origin.x += self.textContainerInset.width
                drawRect.origin.y += self.textContainerInset.height
                guard drawRect.intersects(rect) else { return }
                let path = NSBezierPath(roundedRect: drawRect.insetBy(dx: -1, dy: 0), xRadius: 2.5, yRadius: 2.5)
                (isActive ? activeFill : matchFill).setFill()
                path.fill()
                if isActive {
                    activeBorder.setStroke()
                    path.lineWidth = 1.0
                    path.stroke()
                }
            }
        }
    }
}

/// Custom NSSplitView subclass that defers initial 50/50 split to the next RunLoop turn
/// to avoid re-entrant divider mutations inside layout()/setFrameSize(), and prevents subview collapse.
@MainActor
final class BalancedDiffSplitView: NSSplitView {
    var needsEqualSplit = true
    private var isSplitScheduled = false
    fileprivate let minPaneWidth: CGFloat = 180
    private var delegateProxy: BalancedDiffSplitViewDelegateProxy?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        let proxy = BalancedDiffSplitViewDelegateProxy(minPaneWidth: minPaneWidth)
        self.delegateProxy = proxy
        self.delegate = proxy
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layout() {
        super.layout()
        scheduleEqualSplitIfNeeded()
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        scheduleEqualSplitIfNeeded()
    }

    func scheduleEqualSplitIfNeeded() {
        guard needsEqualSplit,
              !isSplitScheduled,
              arrangedSubviews.count == 2,
              !arrangedSubviews[0].isHidden,
              !arrangedSubviews[1].isHidden,
              bounds.width > (minPaneWidth * 2 + dividerThickness) else {
            return
        }
        isSplitScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.isSplitScheduled = false
            guard self.needsEqualSplit,
                  self.arrangedSubviews.count == 2,
                  !self.arrangedSubviews[0].isHidden,
                  !self.arrangedSubviews[1].isHidden,
                  self.bounds.width > (self.minPaneWidth * 2 + self.dividerThickness) else {
                return
            }
            self.needsEqualSplit = false
            self.adjustSubviews()
            let half = floor((self.bounds.width - self.dividerThickness) / 2.0)
            self.setPosition(half, ofDividerAt: 0)
        }
    }
}

/// Separate delegate proxy to avoid `splitView.delegate = self` infinite recursion in
/// `-[NSSplitView(NSSplitViewSidebar) respondsToSelector:]` on macOS 26/27.
@MainActor
fileprivate final class BalancedDiffSplitViewDelegateProxy: NSObject, NSSplitViewDelegate {
    let minPaneWidth: CGFloat

    init(minPaneWidth: CGFloat) {
        self.minPaneWidth = minPaneWidth
    }

    func splitView(_ splitView: NSSplitView, canCollapseSubview subview: NSView) -> Bool {
        false
    }

    func splitView(_ splitView: NSSplitView, constrainMinCoordinate proposedMinimumPosition: CGFloat, ofSubviewAt dividerIndex: Int) -> CGFloat {
        let maxAllowed = max(120, splitView.bounds.width / 2 - 20)
        return max(min(minPaneWidth, maxAllowed), proposedMinimumPosition)
    }

    func splitView(_ splitView: NSSplitView, constrainMaxCoordinate proposedMaximumPosition: CGFloat, ofSubviewAt dividerIndex: Int) -> CGFloat {
        let limit = splitView.bounds.width - splitView.dividerThickness - min(minPaneWidth, max(120, splitView.bounds.width / 2 - 20))
        return min(limit, proposedMaximumPosition)
    }

    func splitView(_ splitView: NSSplitView, shouldAdjustSizeOfSubview view: NSView) -> Bool {
        true
    }
}

/// Keeps the embedded NSTextView's minSize synchronized with scrollView.contentSize
/// so empty or 1-line files remain clickable and editable across the full viewport.
@MainActor
fileprivate final class AutoSizingDiffScrollView: NSScrollView {
    var minimumContentWidth: CGFloat = 0

    override func layout() {
        super.layout()
        syncDocumentMinSize()
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        syncDocumentMinSize()
    }

    func syncDocumentMinSize() {
        guard let textView = documentView as? NSTextView else { return }
        let content = contentSize
        guard content.width > 0 && content.height > 0 else { return }
        let insets = contentView.contentInsets
        let visibleWidth = max(0, content.width - insets.left - insets.right)
        let visibleHeight = max(0, content.height - insets.top - insets.bottom)
        let targetMinWidth = max(visibleWidth, minimumContentWidth)
        let targetMinHeight = max(visibleHeight, 1)
        let targetMinSize = NSSize(width: targetMinWidth, height: targetMinHeight)
        if textView.minSize != targetMinSize {
            textView.minSize = targetMinSize
        }
        var frame = textView.frame
        var changed = false
        if frame.size.width < targetMinWidth {
            frame.size.width = targetMinWidth
            changed = true
        }
        if frame.size.height < targetMinHeight {
            frame.size.height = targetMinHeight
            changed = true
        }
        if changed {
            textView.frame = frame
        }
    }

    func applyContentWidth(_ contentWidth: CGFloat, allowShrink: Bool) {
        minimumContentWidth = max(0, contentWidth)
        guard let textView = documentView as? NSTextView else { return }
        let content = contentSize
        guard content.width > 0 else { return }
        let clip = contentView
        let insets = clip.contentInsets
        let visibleWidth = max(0, content.width - insets.left - insets.right)
        let visibleHeight = max(0, content.height - insets.top - insets.bottom)
        let targetWidth = max(visibleWidth, minimumContentWidth)
        let targetMinSize = NSSize(width: targetWidth, height: max(visibleHeight, 180))
        if textView.minSize != targetMinSize {
            textView.minSize = targetMinSize
        }
        var frame = textView.frame
        if allowShrink {
            if abs(frame.size.width - targetWidth) > 0.5 {
                frame.size.width = targetWidth
                textView.frame = frame
            }
            let minOriginX = -insets.left
            let maxOriginX = max(minOriginX, targetWidth - clip.bounds.width + insets.right)
            if clip.bounds.origin.x > maxOriginX + 0.5 || clip.bounds.origin.x < minOriginX - 0.5 {
                let clampedX = min(max(minOriginX, clip.bounds.origin.x), maxOriginX)
                clip.scroll(to: NSPoint(x: clampedX, y: clip.bounds.origin.y))
                reflectScrolledClipView(clip)
            }
        } else if frame.size.width < targetWidth {
            frame.size.width = targetWidth
            textView.frame = frame
        }
    }
}

@MainActor
fileprivate final class DiffRootView: NSView {
    weak var splitView: BalancedDiffSplitView?
    weak var unifiedContainer: NSView?
    var onAppearanceChanged: (() -> Void)?

    override var isFlipped: Bool { true }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        DispatchQueue.main.async { [weak self] in
            self?.onAppearanceChanged?()
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil else { return }
        DispatchQueue.main.async { [weak self] in
            self?.onAppearanceChanged?()
        }
    }

    override func layout() {
        super.layout()
        guard bounds.width > 0 && bounds.height > 0 else { return }
        if let splitView, splitView.frame != bounds {
            splitView.frame = bounds
            splitView.scheduleEqualSplitIfNeeded()
        }
        if let unifiedContainer, unifiedContainer.frame != bounds {
            unifiedContainer.frame = bounds
        }
    }
}

@MainActor
fileprivate final class EditablePaneContainerView: NSView {
    let headerBar = NSView()
    let headerLabel: NSTextField
    let editableBadge: NSTextField
    let separator = NSBox()
    let scrollView: AutoSizingDiffScrollView
    private var isEditableAccent: Bool = false

    override var isFlipped: Bool { true }

    init(title: String, editable: Bool, scrollView: AutoSizingDiffScrollView) {
        self.headerLabel = NSTextField(labelWithString: title)
        self.editableBadge = NSTextField(labelWithString: editable ? "● 可直接编辑" : "只读")
        self.scrollView = scrollView
        self.isEditableAccent = editable
        super.init(frame: NSRect(x: 0, y: 0, width: 300, height: 400))

        wantsLayer = true
        headerBar.wantsLayer = true

        headerLabel.font = .systemFont(ofSize: 11.5, weight: .medium)
        headerLabel.textColor = .secondaryLabelColor
        headerLabel.usesSingleLineMode = true
        headerLabel.maximumNumberOfLines = 1
        headerLabel.lineBreakMode = .byTruncatingTail

        editableBadge.font = .systemFont(ofSize: 11, weight: .medium)
        editableBadge.textColor = editable ? .systemGreen : .tertiaryLabelColor
        editableBadge.usesSingleLineMode = true
        editableBadge.maximumNumberOfLines = 1
        editableBadge.alignment = .right

        separator.boxType = .separator

        headerBar.addSubview(headerLabel)
        headerBar.addSubview(editableBadge)
        addSubview(headerBar)
        addSubview(separator)
        addSubview(scrollView)
        setEditableAccent(editable)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layout() {
        super.layout()
        let w = bounds.width
        let h = bounds.height
        guard w > 0 && h > 0 else { return }

        let headerHeight: CGFloat = 24
        let sepHeight: CGFloat = 1
        headerBar.frame = NSRect(x: 0, y: 0, width: w, height: headerHeight)

        let badgeWidth = min(max(editableBadge.intrinsicContentSize.width + 4, 44), max(44, w * 0.55))
        let labelWidth = max(0, w - badgeWidth - 20)
        let labelHeight: CGFloat = 16
        let labelY = floor((headerHeight - labelHeight) / 2)
        headerLabel.frame = NSRect(x: 8, y: labelY, width: labelWidth, height: labelHeight)
        editableBadge.frame = NSRect(x: w - badgeWidth - 8, y: labelY, width: badgeWidth, height: labelHeight)

        separator.frame = NSRect(x: 0, y: headerHeight, width: w, height: sepHeight)
        scrollView.frame = NSRect(x: 0, y: headerHeight + sepHeight, width: w, height: max(0, h - headerHeight - sepHeight))
        scrollView.syncDocumentMinSize()
    }

    func setEditableAccent(_ editable: Bool) {
        isEditableAccent = editable
        wantsLayer = true
        layer?.borderWidth = editable ? 1.0 : 0.0
        updateLayerColors()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil else { return }
        updateLayerColors()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateLayerColors()
    }

    private func updateLayerColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            headerBar.layer?.backgroundColor = NSColor.controlBackgroundColor.withAlphaComponent(0.85).cgColor
            layer?.borderColor = isEditableAccent
                ? NSColor.systemGreen.withAlphaComponent(0.32).cgColor
                : NSColor.clear.cgColor
        }
    }
}

@MainActor
fileprivate final class LineNumberRulerView: NSRulerView {
    weak var textView: NSTextView?
    var highlights: [Int: SideLineHighlight] = [:]
    var deletedMarkerLines: Set<Int> = []
    var hunksByStartLine: [Int: DiffHunk] = [:]
    var onRevertHunk: ((DiffHunk) -> Void)?
    var lineIndex: LineIndex = .empty
    var codeFontSize: CGFloat = XcodeTheme.defaultCodeFontSize
    var highlightsCurrentLine: Bool = false

    private var visibleRevertHitRects: [(rect: NSRect, hunk: DiffHunk)] = []
    private var hoveredHunkID: Int?
    private var trackingArea: NSTrackingArea?

    init(scrollView: NSScrollView, textView: NSTextView) {
        self.textView = textView
        super.init(scrollView: scrollView, orientation: .verticalRuler)
        self.clientView = textView
        self.ruleThickness = 54
    }

    @available(*, unavailable)
    required init(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea {
            removeTrackingArea(trackingArea)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseMoved(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        if let hit = visibleRevertHitRects.first(where: { $0.rect.contains(pt) }) {
            if hoveredHunkID != hit.hunk.id {
                hoveredHunkID = hit.hunk.id
                toolTip = "回滚此代码块 (\(hit.hunk.summary))"
                NSCursor.pointingHand.set()
                needsDisplay = true
            }
        } else if hoveredHunkID != nil {
            hoveredHunkID = nil
            toolTip = nil
            NSCursor.arrow.set()
            needsDisplay = true
        }
    }

    override func mouseExited(with event: NSEvent) {
        if hoveredHunkID != nil {
            hoveredHunkID = nil
            toolTip = nil
            NSCursor.arrow.set()
            needsDisplay = true
        }
    }

    override func mouseDown(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        if let hit = visibleRevertHitRects.first(where: { $0.rect.contains(pt) }) {
            onRevertHunk?(hit.hunk)
            return
        }
        super.mouseDown(with: event)
    }

    override func drawHashMarksAndLabels(in rect: NSRect) {
        visibleRevertHitRects.removeAll(keepingCapacity: true)

        guard let textView,
              let layoutManager = textView.layoutManager,
              let textContainer = textView.textContainer else { return }

        let isDark = XcodeTheme.isDarkAppearance(effectiveAppearance)
        XcodeTheme.editorGutterBackgroundColor(isDark: isDark).setFill()
        bounds.intersection(rect).fill()

        XcodeTheme.editorGutterSeparatorColor(isDark: isDark).setFill()
        NSRect(x: bounds.width - 1, y: bounds.minY, width: 1, height: bounds.height).fill()

        let numberFont = XcodeTheme.gutterLineNumberFont(codeFontSize: codeFontSize)
        let normalAttrs: [NSAttributedString.Key: Any] = [
            .font: numberFont,
            .foregroundColor: XcodeTheme.editorLineNumberColor(isDark: isDark)
        ]
        let activeAttrs: [NSAttributedString.Key: Any] = [
            .font: numberFont,
            .foregroundColor: XcodeTheme.editorCurrentLineNumberColor(isDark: isDark)
        ]

        let content = textView.string as NSString
        guard content.length > 0 else {
            let label = "1" as NSString
            let labelSize = label.size(withAttributes: highlightsCurrentLine ? activeAttrs : normalAttrs)
            let drawPoint = NSPoint(
                x: bounds.width - 9 - labelSize.width,
                y: textView.textContainerInset.height + 2
            )
            label.draw(at: drawPoint, withAttributes: highlightsCurrentLine ? activeAttrs : normalAttrs)
            return
        }

        let currentCaretLine: Int? = if highlightsCurrentLine && textView.isEditable {
            lineIndex.lineNumber(forUTF16Offset: textView.selectedRange().location)
        } else {
            nil
        }

        let visibleRect = textView.visibleRect
        let visibleGlyphRange = layoutManager.glyphRange(forBoundingRect: visibleRect, in: textContainer)
        let visibleCharRange = layoutManager.characterRange(forGlyphRange: visibleGlyphRange, actualGlyphRange: nil)
        let textInsetY = textView.textContainerInset.height

        var lineNumber = lineIndex.lineNumber(forUTF16Offset: visibleCharRange.location)
        var index = min(lineIndex.utf16Offset(forLine: lineNumber), max(0, content.length - 1))

        let endLocation = NSMaxRange(visibleCharRange)
        while index <= endLocation && index < content.length {
            let lineRange = content.lineRange(for: NSRange(location: index, length: 0))
            let glyphRange = layoutManager.glyphRange(forCharacterRange: lineRange, actualCharacterRange: nil)
            var lineRect = layoutManager.boundingRect(forGlyphRange: glyphRange, in: textContainer)
            lineRect.origin.y += textInsetY - visibleRect.origin.y

            if let highlight = highlights[lineNumber], highlight != .unchanged {
                let barColor: NSColor
                switch highlight {
                case .added: barColor = .systemGreen
                case .deleted: barColor = .systemRed
                case .modified: barColor = .systemOrange
                case .unchanged: barColor = .clear
                }
                barColor.setFill()
                NSRect(x: bounds.width - 4, y: lineRect.minY, width: 3, height: max(lineRect.height, 16)).fill()
            }

            if deletedMarkerLines.contains(lineNumber) {
                NSColor.systemRed.setFill()
                NSRect(x: bounds.width - 8, y: lineRect.minY, width: 7, height: 2).fill()
            }

            if let hunk = hunksByStartLine[lineNumber], onRevertHunk != nil {
                let btnSize: CGFloat = 15
                let btnRect = NSRect(
                    x: 3,
                    y: lineRect.minY + (lineRect.height - btnSize) / 2,
                    width: btnSize,
                    height: btnSize
                )
                visibleRevertHitRects.append((btnRect, hunk))
                let isHovered = (hoveredHunkID == hunk.id)
                if isHovered {
                    NSColor.systemOrange.withAlphaComponent(0.24).setFill()
                    NSBezierPath(roundedRect: btnRect, xRadius: 3, yRadius: 3).fill()
                }
                let symbol = "↩" as NSString
                let symAttrs: [NSAttributedString.Key: Any] = [
                    .font: NSFont.systemFont(ofSize: 10.5, weight: isHovered ? .bold : .medium),
                    .foregroundColor: isHovered ? NSColor.systemOrange : XcodeTheme.editorLineNumberColor(isDark: isDark)
                ]
                let symSize = symbol.size(withAttributes: symAttrs)
                let symPoint = NSPoint(
                    x: btnRect.minX + (btnRect.width - symSize.width) / 2,
                    y: btnRect.minY + (btnRect.height - symSize.height) / 2
                )
                symbol.draw(at: symPoint, withAttributes: symAttrs)
            }

            let isCurrentLine = (currentCaretLine == lineNumber)
            let attrs = isCurrentLine ? activeAttrs : normalAttrs
            let label = "\(lineNumber)" as NSString
            let labelSize = label.size(withAttributes: attrs)
            let drawPoint = NSPoint(
                x: bounds.width - 9 - labelSize.width,
                y: lineRect.minY + (lineRect.height - labelSize.height) / 2
            )
            label.draw(at: drawPoint, withAttributes: attrs)

            let nextIndex = NSMaxRange(lineRange)
            if nextIndex <= index { break }
            index = nextIndex
            lineNumber += 1
        }
    }
}
