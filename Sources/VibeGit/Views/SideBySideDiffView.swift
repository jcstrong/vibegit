import SwiftUI
import AppKit

struct SideBySideDiffScrollTarget: Equatable {
    let line: Int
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
    let clearToken: Int
    var scrollTarget: SideBySideDiffScrollTarget?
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

        let leftPane = makePane(
            title: "旧版本 (只读)",
            editable: false,
            delegate: nil
        )
        let rightPane = makePane(
            title: effectiveEditable ? "工作区版本" : "提交版本",
            editable: effectiveEditable,
            delegate: context.coordinator
        )
        let unifiedPane = makePane(
            title: "单栏统一 Diff (只读)",
            editable: false,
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

        context.coordinator.lastClearToken = clearToken
        context.coordinator.splitView = splitView
        context.coordinator.leftContainer = leftPane.container
        context.coordinator.rightContainer = rightPane.container
        context.coordinator.unifiedContainer = unifiedPane.container
        context.coordinator.rightHeaderLabel = rightPane.headerLabel
        context.coordinator.rightEditableBadge = rightPane.editableBadge
        context.coordinator.leftScroll = leftPane.scrollView
        context.coordinator.rightScroll = rightPane.scrollView
        context.coordinator.unifiedScroll = unifiedPane.scrollView
        context.coordinator.leftTextView = leftPane.textView
        context.coordinator.rightTextView = rightPane.textView
        context.coordinator.unifiedTextView = unifiedPane.textView
        context.coordinator.leftRuler = leftPane.ruler
        context.coordinator.rightRuler = rightPane.ruler
        context.coordinator.unifiedRuler = unifiedPane.ruler
        context.coordinator.installScrollSync()

        applyDisplayMode(to: context.coordinator)
        applyDiff(to: context.coordinator, forceUpdateRightText: true)
        return container
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.parent = self
        guard let rightTV = context.coordinator.rightTextView else { return }

        if context.coordinator.lastClearToken != clearToken {
            context.coordinator.lastClearToken = clearToken
            context.coordinator.clearAllBuffers()
        }

        let effectiveEditable = isEditable && diffResult.guardReason == nil && !diffResult.isTruncatedPreview && !diffResult.isNonUTF8
        rightTV.isEditable = effectiveEditable
        context.coordinator.updateRightHeader(
            isEditable: effectiveEditable,
            isTruncated: diffResult.isTruncatedPreview,
            nonUTF8Encoding: diffResult.detectedEncodingName
        )

        let modeChanged = context.coordinator.lastDisplayMode != displayMode
        if modeChanged {
            applyDisplayMode(to: context.coordinator)
        }

        let isNewResult = context.coordinator.lastAppliedResult != diffResult ||
            context.coordinator.lastAppliedFilePath != filePath
        if isNewResult {
            applyDiff(to: context.coordinator, forceUpdateRightText: true)
        } else if modeChanged && displayMode == .unified && !context.coordinator.isUnifiedRendered {
            renderUnifiedPane(to: context.coordinator)
        }

        if let target = scrollTarget, target.token != context.coordinator.lastScrollToken {
            context.coordinator.lastScrollToken = target.token
            context.coordinator.scrollBothPanes(toLine: target.line)
        }
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.clearAllBuffers()
    }

    private struct PaneComponents {
        let container: EditablePaneContainerView
        let headerLabel: NSTextField
        let editableBadge: NSTextField
        let scrollView: AutoSizingDiffScrollView
        let textView: NSTextView
        let ruler: LineNumberRulerView
    }

    private func makePane(
        title: String,
        editable: Bool,
        delegate: NSTextViewDelegate?
    ) -> PaneComponents {
        let scrollView = AutoSizingDiffScrollView(frame: NSRect(x: 0, y: 0, width: 300, height: 377))
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder

        let textView = NSTextView(usingTextLayoutManager: false)
        textView.frame = NSRect(x: 0, y: 0, width: 300, height: 377)
        textView.isEditable = editable
        textView.isSelectable = true
        textView.isRichText = false
        textView.importsGraphics = false
        textView.allowsUndo = true
        textView.usesFindBar = true
        textView.isIncrementalSearchingEnabled = true
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        textView.textContainerInset = NSSize(width: 8, height: 8)
        textView.minSize = NSSize(width: 180, height: 180)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = true
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = false
        textView.textContainer?.containerSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.delegate = delegate

        scrollView.documentView = textView

        let ruler = LineNumberRulerView(scrollView: scrollView, textView: textView)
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

        switch displayMode {
        case .sideBySide:
            unifiedContainer.isHidden = true
            coordinator.clearUnifiedBuffer()
            splitView.isHidden = false
            leftContainer.isHidden = false
            rightContainer.isHidden = false
            splitView.needsEqualSplit = true
            splitView.scheduleEqualSplitIfNeeded()
        case .sourceOnly:
            unifiedContainer.isHidden = true
            coordinator.clearUnifiedBuffer()
            splitView.isHidden = false
            leftContainer.isHidden = true
            rightContainer.isHidden = false
            splitView.needsLayout = true
        case .unified:
            splitView.isHidden = true
            unifiedContainer.isHidden = false
            renderUnifiedPane(to: coordinator)
        }
        coordinator.syncTextViewMinSizes()
    }

    private func renderUnifiedPane(to coordinator: Coordinator) {
        guard let unifiedTV = coordinator.unifiedTextView else { return }
        let unifiedAttr = buildUnifiedAttributedText(diffResult.unifiedDiff)
        unifiedTV.textStorage?.setAttributedString(unifiedAttr)
        unifiedTV.undoManager?.removeAllActions()
        let unifiedIndex = LineIndex(text: diffResult.unifiedDiff)
        coordinator.unifiedRuler?.lineIndex = unifiedIndex
        coordinator.unifiedRuler?.highlights = [:]
        coordinator.unifiedRuler?.needsDisplay = true
        coordinator.isUnifiedRendered = true
    }

    private func applyDiff(to coordinator: Coordinator, forceUpdateRightText: Bool) {
        let isSameFile = (!coordinator.lastAppliedFilePath.isEmpty && coordinator.lastAppliedFilePath == filePath)
        coordinator.cancelPendingWork()
        coordinator.lastAppliedResult = diffResult
        coordinator.lastAppliedFilePath = filePath

        guard let leftTV = coordinator.leftTextView,
              let rightTV = coordinator.rightTextView else { return }

        let savedLeftOrigin = isSameFile ? coordinator.leftScroll?.contentView.bounds.origin : nil
        let savedRightOrigin = isSameFile ? coordinator.rightScroll?.contentView.bounds.origin : nil
        let savedRightSelection = isSameFile ? rightTV.selectedRange() : nil

        // Only clear undo stacks when switching to a different file so saving preserves Cmd+Z undo history.
        if !isSameFile {
            leftTV.undoManager?.removeAllActions()
            rightTV.undoManager?.removeAllActions()
        }

        let language = FileTypeIcon.descriptor(for: filePath).language

        // Update left pane (only replace text if content or highlights changed)
        let leftAttr = buildAttributedText(
            diffResult.leftContent,
            highlights: diffResult.leftHighlights,
            language: language
        )
        leftTV.textStorage?.setAttributedString(leftAttr)
        let leftIndex = LineIndex(text: diffResult.leftContent)
        coordinator.leftLineIndex = leftIndex
        coordinator.leftRuler?.lineIndex = leftIndex
        coordinator.leftRuler?.highlights = diffResult.leftHighlights
        coordinator.leftRuler?.needsDisplay = true

        if forceUpdateRightText {
            if isSameFile && rightTV.string == diffResult.rightContent, let textStorage = rightTV.textStorage {
                // Same file & identical text (e.g. post-save incremental refresh):
                // keep textStorage & undoManager intact; only refresh line background highlights & ruler.
                applyLineHighlights(diffResult.rightHighlights, to: textStorage)
                let rightIndex = LineIndex(text: diffResult.rightContent)
                coordinator.rightLineIndex = rightIndex
                coordinator.rightRuler?.lineIndex = rightIndex
                coordinator.rightRuler?.highlights = diffResult.rightHighlights
                coordinator.rightRuler?.needsDisplay = true
            } else {
                coordinator.isUpdatingProgrammatically = true
                let rightAttr = buildAttributedText(
                    diffResult.rightContent,
                    highlights: diffResult.rightHighlights,
                    language: language
                )
                rightTV.textStorage?.setAttributedString(rightAttr)
                coordinator.isUpdatingProgrammatically = false

                let rightIndex = LineIndex(text: diffResult.rightContent)
                coordinator.rightLineIndex = rightIndex
                coordinator.rightRuler?.lineIndex = rightIndex
                coordinator.rightRuler?.highlights = diffResult.rightHighlights
                coordinator.rightRuler?.needsDisplay = true
            }
        }

        // Lazy render unified pane only when active; otherwise keep buffer empty to save memory
        if displayMode == .unified {
            renderUnifiedPane(to: coordinator)
        } else {
            coordinator.clearUnifiedBuffer()
        }

        coordinator.syncTextViewMinSizes()

        // Restore cursor and scroll positions on same-file incremental refresh
        if isSameFile {
            if let sel = savedRightSelection {
                let maxLen = (rightTV.string as NSString).length
                let loc = min(sel.location, maxLen)
                let len = min(sel.length, max(0, maxLen - loc))
                rightTV.setSelectedRange(NSRange(location: loc, length: len))
            }
            if let origin = savedLeftOrigin, let leftClip = coordinator.leftScroll?.contentView {
                leftClip.scroll(to: origin)
                coordinator.leftScroll?.reflectScrolledClipView(leftClip)
            }
            if let origin = savedRightOrigin, let rightClip = coordinator.rightScroll?.contentView {
                rightClip.scroll(to: origin)
                coordinator.rightScroll?.reflectScrolledClipView(rightClip)
            }
        }
    }

    private func applyLineHighlights(_ highlights: [Int: SideLineHighlight], to textStorage: NSTextStorage) {
        let nsString = textStorage.string as NSString
        let fullRange = NSRange(location: 0, length: nsString.length)
        textStorage.beginEditing()
        textStorage.removeAttribute(.backgroundColor, range: fullRange)
        if !highlights.isEmpty && nsString.length > 0 {
            var lineNumber = 1
            var location = 0
            while location < nsString.length {
                let lineRange = nsString.lineRange(for: NSRange(location: location, length: 0))
                if let highlight = highlights[lineNumber], highlight != .unchanged {
                    textStorage.addAttribute(.backgroundColor, value: backgroundColor(for: highlight), range: lineRange)
                }
                location = NSMaxRange(lineRange)
                lineNumber += 1
            }
        }
        textStorage.endEditing()
    }

    private func backgroundColor(for highlight: SideLineHighlight) -> NSColor {
        switch highlight {
        case .added:
            return NSColor.systemGreen.withAlphaComponent(0.16)
        case .deleted:
            return NSColor.systemRed.withAlphaComponent(0.16)
        case .modified:
            return NSColor.systemOrange.withAlphaComponent(0.16)
        case .unchanged:
            return .clear
        }
    }

    private func buildAttributedText(
        _ content: String,
        highlights: [Int: SideLineHighlight],
        language: SyntaxLanguage
    ) -> NSAttributedString {
        let font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        let baseAttrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: NSColor.textColor
        ]
        let attributed = NSMutableAttributedString(string: content, attributes: baseAttrs)

        if !highlights.isEmpty && !content.isEmpty {
            let nsString = content as NSString
            var lineNumber = 1
            var location = 0

            while location < nsString.length {
                let lineRange = nsString.lineRange(for: NSRange(location: location, length: 0))
                if let highlight = highlights[lineNumber], highlight != .unchanged {
                    attributed.addAttribute(.backgroundColor, value: backgroundColor(for: highlight), range: lineRange)
                }
                location = NSMaxRange(lineRange)
                lineNumber += 1
            }
        }

        SyntaxHighlighter.applyHighlighting(to: attributed, language: language)
        return attributed
    }

    private func buildUnifiedAttributedText(_ unifiedDiff: String) -> NSAttributedString {
        let font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        let text = unifiedDiff.isEmpty ? "（无文本差异）" : unifiedDiff
        let baseAttrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: unifiedDiff.isEmpty ? NSColor.secondaryLabelColor : NSColor.textColor
        ]
        let attributed = NSMutableAttributedString(string: text, attributes: baseAttrs)
        guard !unifiedDiff.isEmpty else { return attributed }

        let nsString = text as NSString
        var location = 0
        while location < nsString.length {
            let lineRange = nsString.lineRange(for: NSRange(location: location, length: 0))
            let line = nsString.substring(with: lineRange)
            if line.hasPrefix("+") && !line.hasPrefix("+++") {
                attributed.addAttribute(.backgroundColor, value: NSColor.systemGreen.withAlphaComponent(0.16), range: lineRange)
            } else if line.hasPrefix("-") && !line.hasPrefix("---") {
                attributed.addAttribute(.backgroundColor, value: NSColor.systemRed.withAlphaComponent(0.16), range: lineRange)
            } else if line.hasPrefix("@@") {
                attributed.addAttribute(.backgroundColor, value: NSColor.systemBlue.withAlphaComponent(0.12), range: lineRange)
                attributed.addAttribute(.foregroundColor, value: NSColor.systemBlue, range: lineRange)
            } else if line.hasPrefix("diff --git") || line.hasPrefix("index ") || line.hasPrefix("---") || line.hasPrefix("+++") {
                attributed.addAttribute(.foregroundColor, value: NSColor.secondaryLabelColor, range: lineRange)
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
        var lastClearToken: Int = -1
        var lastScrollToken: Int = -1
        var isUnifiedRendered: Bool = false

        weak var splitView: BalancedDiffSplitView?
        fileprivate weak var leftContainer: EditablePaneContainerView?
        fileprivate weak var rightContainer: EditablePaneContainerView?
        fileprivate weak var unifiedContainer: EditablePaneContainerView?
        weak var rightHeaderLabel: NSTextField?
        weak var rightEditableBadge: NSTextField?

        fileprivate weak var leftScroll: AutoSizingDiffScrollView?
        fileprivate weak var rightScroll: AutoSizingDiffScrollView?
        fileprivate weak var unifiedScroll: AutoSizingDiffScrollView?
        weak var leftTextView: NSTextView?
        weak var rightTextView: NSTextView?
        weak var unifiedTextView: NSTextView?
        fileprivate weak var leftRuler: LineNumberRulerView?
        fileprivate weak var rightRuler: LineNumberRulerView?
        fileprivate weak var unifiedRuler: LineNumberRulerView?

        var leftLineIndex: LineIndex = .empty
        var rightLineIndex: LineIndex = .empty

        var isUpdatingProgrammatically = false
        private var isSyncingScroll = false
        nonisolated(unsafe) private var highlightTask: Task<Void, Never>?
        nonisolated(unsafe) private var lineIndexTask: Task<Void, Never>?
        nonisolated(unsafe) private var observers: [NSObjectProtocol] = []

        init(_ parent: SideBySideDiffView) {
            self.parent = parent
        }

        deinit {
            highlightTask?.cancel()
            lineIndexTask?.cancel()
            for observer in observers {
                NotificationCenter.default.removeObserver(observer)
            }
        }

        func cancelPendingWork() {
            highlightTask?.cancel()
            highlightTask = nil
            lineIndexTask?.cancel()
            lineIndexTask = nil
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
        }

        func updateRightHeader(isEditable: Bool, isTruncated: Bool, nonUTF8Encoding: String?) {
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
                rightHeaderLabel?.stringValue = "工作区版本"
                rightEditableBadge?.stringValue = "● 可直接编辑"
                rightEditableBadge?.textColor = .systemGreen
                rightContainer?.setEditableAccent(true)
            } else {
                rightHeaderLabel?.stringValue = "提交版本"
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

        func installScrollSync() {
            guard let leftClip = leftScroll?.contentView,
                  let rightClip = rightScroll?.contentView else { return }

            leftClip.postsBoundsChangedNotifications = true
            rightClip.postsBoundsChangedNotifications = true

            let obs1 = NotificationCenter.default.addObserver(
                forName: NSView.boundsDidChangeNotification,
                object: leftClip,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in
                    self?.syncScroll(fromLeft: true)
                    self?.leftRuler?.needsDisplay = true
                }
            }

            let obs2 = NotificationCenter.default.addObserver(
                forName: NSView.boundsDidChangeNotification,
                object: rightClip,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in
                    self?.syncScroll(fromLeft: false)
                    self?.rightRuler?.needsDisplay = true
                }
            }
            observers = [obs1, obs2]
        }

        private func syncScroll(fromLeft: Bool) {
            guard !isSyncingScroll,
                  parent.displayMode == .sideBySide,
                  let sourceClip = fromLeft ? leftScroll?.contentView : rightScroll?.contentView,
                  let targetClip = fromLeft ? rightScroll?.contentView : leftScroll?.contentView else { return }

            isSyncingScroll = true
            let origin = sourceClip.bounds.origin
            targetClip.scroll(to: origin)
            (fromLeft ? rightScroll : leftScroll)?.reflectScrolledClipView(targetClip)
            isSyncingScroll = false
        }

        func scrollBothPanes(toLine line: Int) {
            let targetLine = max(1, line)
            if let leftTV = leftTextView {
                scrollTextView(leftTV, lineIndex: leftLineIndex, toLine: targetLine)
            }
            if let rightTV = rightTextView {
                scrollTextView(rightTV, lineIndex: rightLineIndex, toLine: targetLine)
            }
            leftRuler?.needsDisplay = true
            rightRuler?.needsDisplay = true
        }

        private func scrollTextView(_ textView: NSTextView, lineIndex: LineIndex, toLine targetLine: Int) {
            let nsString = textView.string as NSString
            guard nsString.length > 0 else { return }
            let offset = lineIndex.utf16Offset(forLine: targetLine)
            let clampedLoc = min(offset, max(0, nsString.length - 1))
            let targetRange = nsString.lineRange(for: NSRange(location: clampedLoc, length: 0))
            textView.scrollRangeToVisible(targetRange)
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
                SyntaxHighlighter.applyHighlighting(to: textStorage, in: lineAligned, language: language)
                self.rightRuler?.needsDisplay = true
            }
        }
    }
}

/// Custom NSSplitView subclass that defers initial 50/50 split to the next RunLoop turn
/// to avoid re-entrant divider mutations inside layout()/setFrameSize(), and prevents subview collapse.
@MainActor
final class BalancedDiffSplitView: NSSplitView, NSSplitViewDelegate {
    var needsEqualSplit = true
    private var isSplitScheduled = false
    private let minPaneWidth: CGFloat = 180

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        self.delegate = self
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

    func splitView(_ splitView: NSSplitView, canCollapseSubview subview: NSView) -> Bool {
        false
    }

    func splitView(_ splitView: NSSplitView, constrainMinCoordinate proposedMinimumPosition: CGFloat, ofSubviewAt dividerIndex: Int) -> CGFloat {
        let maxAllowed = max(120, splitView.bounds.width / 2 - 20)
        return max(min(minPaneWidth, maxAllowed), proposedMinimumPosition)
    }

    func splitView(_ splitView: NSSplitView, constrainMaxCoordinate proposedMaximumPosition: CGFloat, ofSubviewAt dividerIndex: Int) -> CGFloat {
        let limit = splitView.bounds.width - dividerThickness - min(minPaneWidth, max(120, splitView.bounds.width / 2 - 20))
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
        if textView.minSize != content {
            textView.minSize = content
        }
        var frame = textView.frame
        var changed = false
        if frame.size.width < content.width {
            frame.size.width = content.width
            changed = true
        }
        if frame.size.height < content.height {
            frame.size.height = content.height
            changed = true
        }
        if changed {
            textView.frame = frame
        }
    }
}

@MainActor
fileprivate final class DiffRootView: NSView {
    weak var splitView: BalancedDiffSplitView?
    weak var unifiedContainer: NSView?

    override var isFlipped: Bool { true }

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

    override var isFlipped: Bool { true }

    init(title: String, editable: Bool, scrollView: AutoSizingDiffScrollView) {
        self.headerLabel = NSTextField(labelWithString: title)
        self.editableBadge = NSTextField(labelWithString: editable ? "● 可直接编辑" : "只读")
        self.scrollView = scrollView
        super.init(frame: NSRect(x: 0, y: 0, width: 300, height: 400))

        wantsLayer = true
        headerBar.wantsLayer = true
        headerBar.layer?.backgroundColor = NSColor.controlBackgroundColor.withAlphaComponent(0.85).cgColor

        headerLabel.font = .systemFont(ofSize: 10.5, weight: .medium)
        headerLabel.textColor = .secondaryLabelColor
        headerLabel.usesSingleLineMode = true
        headerLabel.maximumNumberOfLines = 1
        headerLabel.lineBreakMode = .byTruncatingTail

        editableBadge.font = .systemFont(ofSize: 10, weight: .medium)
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

        let headerHeight: CGFloat = 22
        let sepHeight: CGFloat = 1
        headerBar.frame = NSRect(x: 0, y: 0, width: w, height: headerHeight)

        let badgeWidth = min(max(editableBadge.intrinsicContentSize.width + 4, 40), max(40, w * 0.55))
        let labelWidth = max(0, w - badgeWidth - 20)
        let labelHeight: CGFloat = 15
        let labelY = floor((headerHeight - labelHeight) / 2)
        headerLabel.frame = NSRect(x: 8, y: labelY, width: labelWidth, height: labelHeight)
        editableBadge.frame = NSRect(x: w - badgeWidth - 8, y: labelY, width: badgeWidth, height: labelHeight)

        separator.frame = NSRect(x: 0, y: headerHeight, width: w, height: sepHeight)
        scrollView.frame = NSRect(x: 0, y: headerHeight + sepHeight, width: w, height: max(0, h - headerHeight - sepHeight))
        scrollView.syncDocumentMinSize()
    }

    func setEditableAccent(_ editable: Bool) {
        wantsLayer = true
        layer?.borderWidth = editable ? 1.0 : 0.0
        layer?.borderColor = editable ? NSColor.systemGreen.withAlphaComponent(0.32).cgColor : NSColor.clear.cgColor
    }
}

@MainActor
fileprivate final class LineNumberRulerView: NSRulerView {
    weak var textView: NSTextView?
    var highlights: [Int: SideLineHighlight] = [:]
    var lineIndex: LineIndex = .empty

    private let lineNumberFont = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .regular)
    private let lineNumberColor = NSColor.secondaryLabelColor

    init(scrollView: NSScrollView, textView: NSTextView) {
        self.textView = textView
        super.init(scrollView: scrollView, orientation: .verticalRuler)
        self.clientView = textView
        self.ruleThickness = 44
    }

    @available(*, unavailable)
    required init(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func drawHashMarksAndLabels(in rect: NSRect) {
        guard let textView,
              let layoutManager = textView.layoutManager,
              let textContainer = textView.textContainer else { return }

        NSColor.controlBackgroundColor.withAlphaComponent(0.6).setFill()
        rect.fill()

        NSColor.separatorColor.setFill()
        NSRect(x: bounds.width - 1, y: rect.minY, width: 1, height: rect.height).fill()

        let content = textView.string as NSString
        guard content.length > 0 else {
            // Draw line "1" for empty editable file so the editor feels alive
            let attrs: [NSAttributedString.Key: Any] = [
                .font: lineNumberFont,
                .foregroundColor: lineNumberColor
            ]
            let label = "1" as NSString
            let labelSize = label.size(withAttributes: attrs)
            let drawPoint = NSPoint(
                x: bounds.width - 8 - labelSize.width,
                y: textView.textContainerInset.height + 2
            )
            label.draw(at: drawPoint, withAttributes: attrs)
            return
        }

        let visibleRect = textView.visibleRect
        let visibleGlyphRange = layoutManager.glyphRange(forBoundingRect: visibleRect, in: textContainer)
        let visibleCharRange = layoutManager.characterRange(forGlyphRange: visibleGlyphRange, actualGlyphRange: nil)

        let textInsetY = textView.textContainerInset.height
        let attrs: [NSAttributedString.Key: Any] = [
            .font: lineNumberFont,
            .foregroundColor: lineNumberColor
        ]

        // O(log N) lookup of starting line number via cached LineIndex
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
                NSRect(x: bounds.width - 4, y: lineRect.minY, width: 3, height: max(lineRect.height, 14)).fill()
            }

            let label = "\(lineNumber)" as NSString
            let labelSize = label.size(withAttributes: attrs)
            let drawPoint = NSPoint(
                x: bounds.width - 8 - labelSize.width,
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
