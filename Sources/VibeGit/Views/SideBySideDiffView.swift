import SwiftUI
import AppKit

struct SideBySideDiffScrollTarget: Equatable {
    let line: Int
    let token: Int
}

struct SideBySideDiffView: NSViewRepresentable {
    let diffResult: DiffSideResult
    let filePath: String
    let isEditable: Bool
    var scrollTarget: SideBySideDiffScrollTarget?
    var onRightTextChanged: (String) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeNSView(context: Context) -> NSSplitView {
        let splitView = NSSplitView()
        splitView.isVertical = true
        splitView.dividerStyle = .thin

        let (leftScroll, leftTextView, leftRuler) = makePane(editable: false)
        let (rightScroll, rightTextView, rightRuler) = makePane(editable: isEditable)
        rightTextView.delegate = context.coordinator

        splitView.addArrangedSubview(leftScroll)
        splitView.addArrangedSubview(rightScroll)

        context.coordinator.leftScroll = leftScroll
        context.coordinator.rightScroll = rightScroll
        context.coordinator.leftTextView = leftTextView
        context.coordinator.rightTextView = rightTextView
        context.coordinator.leftRuler = leftRuler
        context.coordinator.rightRuler = rightRuler
        context.coordinator.installScrollSync()

        applyDiff(to: context.coordinator, forceUpdateRightText: true)
        return splitView
    }

    func updateNSView(_ nsView: NSSplitView, context: Context) {
        context.coordinator.parent = self
        guard let rightTV = context.coordinator.rightTextView else { return }
        rightTV.isEditable = isEditable

        let isNewResult = context.coordinator.lastAppliedResult != diffResult ||
            context.coordinator.lastAppliedFilePath != filePath
        if isNewResult {
            applyDiff(to: context.coordinator, forceUpdateRightText: true)
        }

        if let target = scrollTarget, target.token != context.coordinator.lastScrollToken {
            context.coordinator.lastScrollToken = target.token
            context.coordinator.scrollBothPanes(toLine: target.line)
        }
    }

    private func makePane(editable: Bool) -> (NSScrollView, NSTextView, LineNumberRulerView) {
        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder

        let textView = NSTextView()
        textView.isEditable = editable
        textView.isSelectable = true
        textView.isRichText = false
        textView.importsGraphics = false
        textView.allowsUndo = true
        textView.usesFindBar = true
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        textView.textContainerInset = NSSize(width: 8, height: 8)
        textView.minSize = NSSize(width: 0, height: 0)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = true
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = false
        textView.textContainer?.containerSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)

        scrollView.documentView = textView

        let ruler = LineNumberRulerView(scrollView: scrollView, textView: textView)
        scrollView.verticalRulerView = ruler
        scrollView.hasVerticalRuler = true
        scrollView.rulersVisible = true

        return (scrollView, textView, ruler)
    }

    private func applyDiff(to coordinator: Coordinator, forceUpdateRightText: Bool) {
        coordinator.cancelPendingHighlight()
        coordinator.lastAppliedResult = diffResult
        coordinator.lastAppliedFilePath = filePath

        guard let leftTV = coordinator.leftTextView,
              let rightTV = coordinator.rightTextView else { return }

        // Clear undo stacks on file switch so old file contents do not accumulate in memory.
        leftTV.undoManager?.removeAllActions()
        rightTV.undoManager?.removeAllActions()

        let language = FileTypeIcon.descriptor(for: filePath).language

        leftTV.textStorage?.setAttributedString(
            buildAttributedText(
                diffResult.leftContent,
                highlights: diffResult.leftHighlights,
                language: language
            )
        )
        coordinator.leftRuler?.highlights = diffResult.leftHighlights
        coordinator.leftRuler?.needsDisplay = true

        if forceUpdateRightText {
            coordinator.isUpdatingProgrammatically = true
            rightTV.textStorage?.setAttributedString(
                buildAttributedText(
                    diffResult.rightContent,
                    highlights: diffResult.rightHighlights,
                    language: language
                )
            )
            coordinator.isUpdatingProgrammatically = false
            coordinator.rightRuler?.highlights = diffResult.rightHighlights
            coordinator.rightRuler?.needsDisplay = true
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
                    let bgColor: NSColor
                    switch highlight {
                    case .added:
                        bgColor = NSColor.systemGreen.withAlphaComponent(0.16)
                    case .deleted:
                        bgColor = NSColor.systemRed.withAlphaComponent(0.16)
                    case .modified:
                        bgColor = NSColor.systemOrange.withAlphaComponent(0.16)
                    case .unchanged:
                        bgColor = .clear
                    }
                    attributed.addAttribute(.backgroundColor, value: bgColor, range: lineRange)
                }
                location = NSMaxRange(lineRange)
                lineNumber += 1
            }
        }

        SyntaxHighlighter.applyHighlighting(to: attributed, language: language)
        return attributed
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: SideBySideDiffView
        var lastAppliedResult: DiffSideResult?
        var lastAppliedFilePath: String = ""
        var lastScrollToken: Int = -1
        weak var leftScroll: NSScrollView?
        weak var rightScroll: NSScrollView?
        weak var leftTextView: NSTextView?
        weak var rightTextView: NSTextView?
        fileprivate weak var leftRuler: LineNumberRulerView?
        fileprivate weak var rightRuler: LineNumberRulerView?

        var isUpdatingProgrammatically = false
        private var isSyncingScroll = false
        nonisolated(unsafe) private var highlightTask: Task<Void, Never>?
        nonisolated(unsafe) private var observers: [NSObjectProtocol] = []

        init(_ parent: SideBySideDiffView) {
            self.parent = parent
        }

        deinit {
            highlightTask?.cancel()
            for observer in observers {
                NotificationCenter.default.removeObserver(observer)
            }
        }

        func cancelPendingHighlight() {
            highlightTask?.cancel()
            highlightTask = nil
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
                scrollTextView(leftTV, toLine: targetLine)
            }
            if let rightTV = rightTextView {
                scrollTextView(rightTV, toLine: targetLine)
            }
            leftRuler?.needsDisplay = true
            rightRuler?.needsDisplay = true
        }

        private func scrollTextView(_ textView: NSTextView, toLine targetLine: Int) {
            let nsString = textView.string as NSString
            guard nsString.length > 0 else { return }

            var currentLine = 1
            var location = 0
            while location < nsString.length && currentLine < targetLine {
                let lineRange = nsString.lineRange(for: NSRange(location: location, length: 0))
                location = NSMaxRange(lineRange)
                currentLine += 1
            }

            let clampedLoc = min(location, max(0, nsString.length - 1))
            let targetRange = nsString.lineRange(for: NSRange(location: clampedLoc, length: 0))
            textView.scrollRangeToVisible(targetRange)
        }

        func textDidChange(_ notification: Notification) {
            guard !isUpdatingProgrammatically, let rightTV = rightTextView else { return }
            let current = rightTV.string
            parent.onRightTextChanged(current)
            rightRuler?.needsDisplay = true
            scheduleVisibleHighlight()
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

@MainActor
fileprivate final class LineNumberRulerView: NSRulerView {
    weak var textView: NSTextView?
    var highlights: [Int: SideLineHighlight] = [:]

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
        guard content.length > 0 else { return }

        let visibleRect = textView.visibleRect
        let visibleGlyphRange = layoutManager.glyphRange(forBoundingRect: visibleRect, in: textContainer)
        let visibleCharRange = layoutManager.characterRange(forGlyphRange: visibleGlyphRange, actualGlyphRange: nil)

        let textInsetY = textView.textContainerInset.height
        let attrs: [NSAttributedString.Key: Any] = [
            .font: lineNumberFont,
            .foregroundColor: lineNumberColor
        ]

        // Count line number up to visibleCharRange.location efficiently.
        var lineNumber = 1
        var index = 0
        while index < visibleCharRange.location {
            let lineRange = content.lineRange(for: NSRange(location: index, length: 0))
            index = NSMaxRange(lineRange)
            lineNumber += 1
        }

        let endLocation = NSMaxRange(visibleCharRange)
        while index < endLocation && index < content.length {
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

            index = NSMaxRange(lineRange)
            lineNumber += 1
        }
    }
}
