import SwiftUI
import AppKit

struct SideBySideDiffView: NSViewRepresentable {
    let diffResult: DiffSideResult
    let isEditable: Bool
    var onRightTextChanged: (String) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeNSView(context: Context) -> NSSplitView {
        let splitView = NSSplitView()
        splitView.isVertical = true
        splitView.dividerStyle = .thin

        let (leftScroll, leftTextView) = makePane(editable: false)
        let (rightScroll, rightTextView) = makePane(editable: isEditable)
        rightTextView.delegate = context.coordinator

        splitView.addArrangedSubview(leftScroll)
        splitView.addArrangedSubview(rightScroll)

        context.coordinator.leftScroll = leftScroll
        context.coordinator.rightScroll = rightScroll
        context.coordinator.leftTextView = leftTextView
        context.coordinator.rightTextView = rightTextView
        context.coordinator.installScrollSync()

        applyDiff(to: context.coordinator, forceUpdateRightText: true)
        return splitView
    }

    func updateNSView(_ nsView: NSSplitView, context: Context) {
        context.coordinator.parent = self
        guard let rightTV = context.coordinator.rightTextView else { return }
        rightTV.isEditable = isEditable

        let isNewResult = context.coordinator.lastAppliedResult != diffResult
        if isNewResult {
            applyDiff(to: context.coordinator, forceUpdateRightText: true)
        }
    }

    private func makePane(editable: Bool) -> (NSScrollView, NSTextView) {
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
        return (scrollView, textView)
    }

    private func applyDiff(to coordinator: Coordinator, forceUpdateRightText: Bool) {
        coordinator.lastAppliedResult = diffResult
        guard let leftTV = coordinator.leftTextView,
              let rightTV = coordinator.rightTextView else { return }

        leftTV.textStorage?.setAttributedString(
            buildAttributedText(diffResult.leftContent, highlights: diffResult.leftHighlights)
        )

        if forceUpdateRightText {
            coordinator.isUpdatingProgrammatically = true
            rightTV.textStorage?.setAttributedString(
                buildAttributedText(diffResult.rightContent, highlights: diffResult.rightHighlights)
            )
            coordinator.isUpdatingProgrammatically = false
        }
    }

    private func buildAttributedText(_ content: String, highlights: [Int: SideLineHighlight]) -> NSAttributedString {
        let font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        let baseAttrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: NSColor.textColor
        ]
        let attributed = NSMutableAttributedString(string: content, attributes: baseAttrs)
        guard !highlights.isEmpty, !content.isEmpty else { return attributed }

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
        return attributed
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: SideBySideDiffView
        var lastAppliedResult: DiffSideResult?
        weak var leftScroll: NSScrollView?
        weak var rightScroll: NSScrollView?
        weak var leftTextView: NSTextView?
        weak var rightTextView: NSTextView?

        var isUpdatingProgrammatically = false
        private var isSyncingScroll = false
        nonisolated(unsafe) private var observers: [NSObjectProtocol] = []

        init(_ parent: SideBySideDiffView) {
            self.parent = parent
        }

        deinit {
            for observer in observers {
                NotificationCenter.default.removeObserver(observer)
            }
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
                }
            }

            let obs2 = NotificationCenter.default.addObserver(
                forName: NSView.boundsDidChangeNotification,
                object: rightClip,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in
                    self?.syncScroll(fromLeft: false)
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

        func textDidChange(_ notification: Notification) {
            guard !isUpdatingProgrammatically, let rightTV = rightTextView else { return }
            let current = rightTV.string
            parent.onRightTextChanged(current)
        }
    }
}
