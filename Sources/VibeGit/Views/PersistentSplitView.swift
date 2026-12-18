import SwiftUI
import AppKit

enum SplitAxis: Sendable {
    /// Side-by-side panes (AppKit NSSplitView `isVertical = true`).
    case horizontal
    /// Stacked top-and-bottom panes (AppKit NSSplitView `isVertical = false`).
    case vertical

    var appKitIsVertical: Bool {
        switch self {
        case .horizontal: return true
        case .vertical: return false
        }
    }
}

enum SplitDefaultSizing: Sendable, Equatable {
    case fixed(CGFloat)
    case fraction(CGFloat)
    case flexible
}

struct SplitPaneSpec: Sendable, Equatable {
    let minSize: CGFloat
    let maxSize: CGFloat?
    let defaultSizing: SplitDefaultSizing
    let holdingPriority: NSLayoutConstraint.Priority

    init(
        minSize: CGFloat,
        maxSize: CGFloat? = nil,
        defaultSizing: SplitDefaultSizing = .flexible,
        holdingPriority: NSLayoutConstraint.Priority = .defaultLow
    ) {
        self.minSize = minSize
        self.maxSize = maxSize
        self.defaultSizing = defaultSizing
        self.holdingPriority = holdingPriority
    }
}

enum PersistentSplitDefaults {
    static let keyPrefix = "vibegit.split."

    static func key(for autosaveName: String) -> String {
        keyPrefix + autosaveName
    }

    static func loadPositions(for autosaveName: String) -> [Double]? {
        guard !autosaveName.isEmpty else { return nil }
        return UserDefaults.standard.array(forKey: key(for: autosaveName)) as? [Double]
    }

    static func savePositions(_ positions: [Double], for autosaveName: String) {
        guard !autosaveName.isEmpty, !positions.isEmpty else { return }
        UserDefaults.standard.set(positions, forKey: key(for: autosaveName))
    }

    static func clearAllSavedLayouts() {
        let defaults = UserDefaults.standard
        for existingKey in defaults.dictionaryRepresentation().keys where existingKey.hasPrefix(keyPrefix) {
            defaults.removeObject(forKey: existingKey)
        }
    }
}

// MARK: - 2-Pane Persistent Split View

struct PersistentSplitView<First: View, Second: View>: NSViewRepresentable {
    let axis: SplitAxis
    let autosaveName: String
    let resetToken: Int
    let firstSpec: SplitPaneSpec
    let secondSpec: SplitPaneSpec
    let first: First
    let second: Second

    init(
        axis: SplitAxis,
        autosaveName: String,
        resetToken: Int = 0,
        firstSpec: SplitPaneSpec,
        secondSpec: SplitPaneSpec,
        @ViewBuilder first: () -> First,
        @ViewBuilder second: () -> Second
    ) {
        self.axis = axis
        self.autosaveName = autosaveName
        self.resetToken = resetToken
        self.firstSpec = firstSpec
        self.secondSpec = secondSpec
        self.first = first()
        self.second = second()
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSView, context: Context) -> CGSize? {
        CGSize(
            width: max(proposal.width ?? 600, 100),
            height: max(proposal.height ?? 400, 100)
        )
    }

    func makeNSView(context: Context) -> NSView {
        let root = SplitRootContainerView(frame: .zero)
        let splitView = ManagedSplitView(
            axis: axis,
            autosaveName: autosaveName,
            specs: [firstSpec, secondSpec]
        )
        splitView.frame = .zero

        let host1 = NSHostingView(rootView: first)
        let host2 = NSHostingView(rootView: second)
        host1.translatesAutoresizingMaskIntoConstraints = true
        host2.translatesAutoresizingMaskIntoConstraints = true

        splitView.addArrangedSubview(host1)
        splitView.addArrangedSubview(host2)
        splitView.applyHoldingPriorities()

        root.splitView = splitView
        root.addSubview(splitView)

        context.coordinator.splitView = splitView
        context.coordinator.host1 = host1
        context.coordinator.host2 = host2
        context.coordinator.lastResetToken = resetToken
        return root
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.host1?.rootView = first
        context.coordinator.host2?.rootView = second

        if let splitView = context.coordinator.splitView {
            splitView.specs = [firstSpec, secondSpec]
            splitView.applyHoldingPriorities()
            if context.coordinator.lastResetToken != resetToken {
                context.coordinator.lastResetToken = resetToken
                splitView.resetToDefaultLayout()
            }
        }
    }

    @MainActor
    final class Coordinator {
        weak var splitView: ManagedSplitView?
        weak var host1: NSHostingView<First>?
        weak var host2: NSHostingView<Second>?
        var lastResetToken: Int = 0
    }
}

// MARK: - 3-Pane Persistent Split View

struct PersistentThreeSplitView<First: View, Second: View, Third: View>: NSViewRepresentable {
    let axis: SplitAxis
    let autosaveName: String
    let resetToken: Int
    let firstSpec: SplitPaneSpec
    let secondSpec: SplitPaneSpec
    let thirdSpec: SplitPaneSpec
    let first: First
    let second: Second
    let third: Third

    init(
        axis: SplitAxis,
        autosaveName: String,
        resetToken: Int = 0,
        firstSpec: SplitPaneSpec,
        secondSpec: SplitPaneSpec,
        thirdSpec: SplitPaneSpec,
        @ViewBuilder first: () -> First,
        @ViewBuilder second: () -> Second,
        @ViewBuilder third: () -> Third
    ) {
        self.axis = axis
        self.autosaveName = autosaveName
        self.resetToken = resetToken
        self.firstSpec = firstSpec
        self.secondSpec = secondSpec
        self.thirdSpec = thirdSpec
        self.first = first()
        self.second = second()
        self.third = third()
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSView, context: Context) -> CGSize? {
        CGSize(
            width: max(proposal.width ?? 800, 100),
            height: max(proposal.height ?? 260, 100)
        )
    }

    func makeNSView(context: Context) -> NSView {
        let root = SplitRootContainerView(frame: .zero)
        let splitView = ManagedSplitView(
            axis: axis,
            autosaveName: autosaveName,
            specs: [firstSpec, secondSpec, thirdSpec]
        )
        splitView.frame = .zero

        let host1 = NSHostingView(rootView: first)
        let host2 = NSHostingView(rootView: second)
        let host3 = NSHostingView(rootView: third)
        host1.translatesAutoresizingMaskIntoConstraints = true
        host2.translatesAutoresizingMaskIntoConstraints = true
        host3.translatesAutoresizingMaskIntoConstraints = true

        splitView.addArrangedSubview(host1)
        splitView.addArrangedSubview(host2)
        splitView.addArrangedSubview(host3)
        splitView.applyHoldingPriorities()

        root.splitView = splitView
        root.addSubview(splitView)

        context.coordinator.splitView = splitView
        context.coordinator.host1 = host1
        context.coordinator.host2 = host2
        context.coordinator.host3 = host3
        context.coordinator.lastResetToken = resetToken
        return root
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.host1?.rootView = first
        context.coordinator.host2?.rootView = second
        context.coordinator.host3?.rootView = third

        if let splitView = context.coordinator.splitView {
            splitView.specs = [firstSpec, secondSpec, thirdSpec]
            splitView.applyHoldingPriorities()
            if context.coordinator.lastResetToken != resetToken {
                context.coordinator.lastResetToken = resetToken
                splitView.resetToDefaultLayout()
            }
        }
    }

    @MainActor
    final class Coordinator {
        weak var splitView: ManagedSplitView?
        weak var host1: NSHostingView<First>?
        weak var host2: NSHostingView<Second>?
        weak var host3: NSHostingView<Third>?
        var lastResetToken: Int = 0
    }
}

// MARK: - AppKit Backing Split View

@MainActor
fileprivate final class SplitRootContainerView: NSView {
    weak var splitView: ManagedSplitView?

    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        guard bounds.width > 0 && bounds.height > 0 else { return }
        if let splitView, splitView.frame != bounds {
            splitView.frame = bounds
            splitView.scheduleInitialLayoutIfNeeded()
        }
    }
}

@MainActor
final class ManagedSplitView: NSSplitView {
    let axis: SplitAxis
    let autosaveNameString: String
    var specs: [SplitPaneSpec]

    private var hasAppliedInitialLayout = false
    private var isApplyingLayout = false
    private var isLayoutScheduled = false
    private var delegateProxy: ManagedSplitViewDelegateProxy?

    init(axis: SplitAxis, autosaveName: String, specs: [SplitPaneSpec]) {
        self.axis = axis
        self.autosaveNameString = autosaveName
        self.specs = specs
        super.init(frame: NSRect(x: 0, y: 0, width: 600, height: 400))
        self.isVertical = axis.appKitIsVertical
        self.dividerStyle = .thin
        let proxy = ManagedSplitViewDelegateProxy(owner: self)
        self.delegateProxy = proxy
        self.delegate = proxy
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func applyHoldingPriorities() {
        for (idx, spec) in specs.enumerated() where idx < arrangedSubviews.count {
            setHoldingPriority(spec.holdingPriority, forSubviewAt: idx)
        }
    }

    func resetToDefaultLayout() {
        hasAppliedInitialLayout = false
        scheduleInitialLayoutIfNeeded()
    }

    override func layout() {
        super.layout()
        scheduleInitialLayoutIfNeeded()
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        scheduleInitialLayoutIfNeeded()
    }

    func scheduleInitialLayoutIfNeeded() {
        guard !hasAppliedInitialLayout,
              !isLayoutScheduled,
              window != nil,
              arrangedSubviews.count == specs.count,
              totalDimension > minimumRequiredDimension else {
            return
        }
        isLayoutScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.isLayoutScheduled = false
            self.applyInitialOrSavedLayout()
        }
    }

    private var totalDimension: CGFloat {
        axis == .horizontal ? bounds.width : bounds.height
    }

    private var minimumRequiredDimension: CGFloat {
        let minSum = specs.reduce(0) { $0 + $1.minSize }
        let dividerSum = dividerThickness * CGFloat(max(0, specs.count - 1))
        return max(40, min(minSum + dividerSum, 120))
    }

    private func applyInitialOrSavedLayout() {
        guard !hasAppliedInitialLayout,
              arrangedSubviews.count == specs.count else { return }
        let total = totalDimension
        let dividerCount = max(0, specs.count - 1)
        let available = total - dividerThickness * CGFloat(dividerCount)
        guard available > 40 else { return }

        let targetPositions: [CGFloat]
        if let saved = PersistentSplitDefaults.loadPositions(for: autosaveNameString),
           saved.count == dividerCount {
            targetPositions = saved.map { CGFloat($0) }
        } else {
            let sizes = computeDefaultSizes(available: available)
            var positions: [CGFloat] = []
            var running: CGFloat = 0
            for idx in 0..<dividerCount {
                running += sizes[idx]
                positions.append(running)
                running += dividerThickness
            }
            targetPositions = positions
        }

        isApplyingLayout = true
        adjustSubviews()
        for (idx, pos) in targetPositions.enumerated() {
            let clamped = clampDividerPosition(pos, at: idx)
            setPosition(clamped, ofDividerAt: idx)
        }
        hasAppliedInitialLayout = true
        isApplyingLayout = false
    }

    private func computeDefaultSizes(available: CGFloat) -> [CGFloat] {
        var sizes = Array(repeating: CGFloat(0), count: specs.count)
        var used: CGFloat = 0
        var flexibleIndices: [Int] = []

        for (idx, spec) in specs.enumerated() {
            switch spec.defaultSizing {
            case let .fixed(px):
                let clamped = clampPaneSize(px, spec: spec)
                sizes[idx] = clamped
                used += clamped
            case let .fraction(frac):
                let raw = floor(available * frac)
                let clamped = clampPaneSize(raw, spec: spec)
                sizes[idx] = clamped
                used += clamped
            case .flexible:
                flexibleIndices.append(idx)
            }
        }

        let remaining = max(0, available - used)
        if !flexibleIndices.isEmpty {
            let share = floor(remaining / CGFloat(flexibleIndices.count))
            for idx in flexibleIndices {
                sizes[idx] = clampPaneSize(share, spec: specs[idx])
            }
        }

        return sizes
    }

    private func clampPaneSize(_ size: CGFloat, spec: SplitPaneSpec) -> CGFloat {
        var result = max(spec.minSize, size)
        if let maxSize = spec.maxSize {
            result = min(maxSize, result)
        }
        return result
    }

    private func clampDividerPosition(_ pos: CGFloat, at dividerIndex: Int) -> CGFloat {
        let minCoord = constrainedMinCoordinate(0, ofSubviewAt: dividerIndex)
        let maxCoord = constrainedMaxCoordinate(totalDimension, ofSubviewAt: dividerIndex)
        return max(minCoord, min(pos, maxCoord))
    }

    private func currentDividerPositions() -> [Double] {
        let dividerCount = max(0, arrangedSubviews.count - 1)
        guard dividerCount > 0 else { return [] }
        var positions: [Double] = []
        var running: CGFloat = 0
        for idx in 0..<dividerCount {
            let sub = arrangedSubviews[idx]
            let size = (axis == .horizontal) ? sub.frame.width : sub.frame.height
            running += size
            positions.append(Double(running))
            running += dividerThickness
        }
        return positions
    }

    // MARK: - Delegate Logic (Invoked by ManagedSplitViewDelegateProxy)

    fileprivate func constrainedMinCoordinate(_ proposedMinimumPosition: CGFloat, ofSubviewAt dividerIndex: Int) -> CGFloat {
        guard dividerIndex < specs.count else { return proposedMinimumPosition }
        let leadingStart: CGFloat
        if dividerIndex == 0 {
            leadingStart = 0
        } else {
            let prev = arrangedSubviews[dividerIndex - 1]
            leadingStart = (axis == .horizontal ? prev.frame.maxX : prev.frame.maxY) + dividerThickness
        }
        let minByLeftPane = leadingStart + specs[dividerIndex].minSize

        // Also respect maxSize of the trailing pane if present (for 2-pane splits)
        var minByRightMax = proposedMinimumPosition
        if specs.count == 2, let rightMax = specs[1].maxSize {
            minByRightMax = totalDimension - dividerThickness - rightMax
        }
        return max(proposedMinimumPosition, minByLeftPane, minByRightMax)
    }

    fileprivate func constrainedMaxCoordinate(_ proposedMaximumPosition: CGFloat, ofSubviewAt dividerIndex: Int) -> CGFloat {
        guard dividerIndex + 1 < specs.count else { return proposedMaximumPosition }
        let trailingEnd: CGFloat
        if dividerIndex + 2 >= arrangedSubviews.count {
            trailingEnd = totalDimension
        } else {
            let nextNext = arrangedSubviews[dividerIndex + 2]
            trailingEnd = (axis == .horizontal ? nextNext.frame.minX : nextNext.frame.minY) - dividerThickness
        }
        let maxByRightPane = trailingEnd - dividerThickness - specs[dividerIndex + 1].minSize

        // Also respect maxSize of the leading pane if present
        var maxByLeftMax = proposedMaximumPosition
        if let leftMax = specs[dividerIndex].maxSize {
            let leadingStart: CGFloat
            if dividerIndex == 0 {
                leadingStart = 0
            } else {
                let prev = arrangedSubviews[dividerIndex - 1]
                leadingStart = (axis == .horizontal ? prev.frame.maxX : prev.frame.maxY) + dividerThickness
            }
            maxByLeftMax = leadingStart + leftMax
        }
        return min(proposedMaximumPosition, maxByRightPane, maxByLeftMax)
    }

    fileprivate func handleResizeSubviews(oldSize: NSSize) {
        let count = arrangedSubviews.count
        guard count == specs.count, count >= 2 else {
            adjustSubviews()
            return
        }
        let total = totalDimension
        let dividerCount = count - 1
        let available = total - dividerThickness * CGFloat(dividerCount)
        guard available > 0 else {
            adjustSubviews()
            return
        }

        // Preserve current sizes of high-priority panes; distribute remaining space to flexible/low-priority panes.
        var newSizes = Array(repeating: CGFloat(0), count: count)
        var fixedUsed: CGFloat = 0
        var lowPriorityIndices: [Int] = []

        for idx in 0..<count {
            let sub = arrangedSubviews[idx]
            let current = (axis == .horizontal) ? sub.frame.width : sub.frame.height
            let spec = specs[idx]
            if spec.holdingPriority >= .defaultHigh && current > 0 {
                let clamped = clampPaneSize(current, spec: spec)
                newSizes[idx] = clamped
                fixedUsed += clamped
            } else {
                lowPriorityIndices.append(idx)
            }
        }

        if lowPriorityIndices.isEmpty {
            adjustSubviews()
            return
        }

        let remaining = available - fixedUsed
        let lowMinSum = lowPriorityIndices.reduce(CGFloat(0)) { $0 + specs[$1].minSize }

        if remaining >= lowMinSum {
            let oldLowSum = lowPriorityIndices.reduce(CGFloat(0)) { sum, idx in
                let sub = arrangedSubviews[idx]
                return sum + max(1, (axis == .horizontal) ? sub.frame.width : sub.frame.height)
            }
            var assigned: CGFloat = 0
            for (i, idx) in lowPriorityIndices.enumerated() {
                if i == lowPriorityIndices.count - 1 {
                    newSizes[idx] = max(specs[idx].minSize, remaining - assigned)
                } else {
                    let sub = arrangedSubviews[idx]
                    let oldVal = max(1, (axis == .horizontal) ? sub.frame.width : sub.frame.height)
                    let share = floor(remaining * (oldVal / oldLowSum))
                    let clamped = clampPaneSize(share, spec: specs[idx])
                    newSizes[idx] = clamped
                    assigned += clamped
                }
            }
        } else {
            adjustSubviews()
            return
        }

        let crossDim = (axis == .horizontal) ? bounds.height : bounds.width
        var cursor: CGFloat = 0
        for idx in 0..<count {
            let size = newSizes[idx]
            if axis == .horizontal {
                arrangedSubviews[idx].frame = NSRect(x: cursor, y: 0, width: size, height: crossDim)
            } else {
                arrangedSubviews[idx].frame = NSRect(x: 0, y: cursor, width: crossDim, height: size)
            }
            cursor += size + dividerThickness
        }
    }

    fileprivate func handleDidResizeSubviews() {
        guard !isApplyingLayout, hasAppliedInitialLayout, window != nil else { return }
        let positions = currentDividerPositions()
        if positions.count == max(0, specs.count - 1), positions.allSatisfy({ $0 > 0 }) {
            PersistentSplitDefaults.savePositions(positions, for: autosaveNameString)
        }
    }
}

/// Separate delegate proxy object to avoid `splitView.delegate = self` infinite recursion in
/// `-[NSSplitView(NSSplitViewSidebar) respondsToSelector:]` on macOS 26/27.
@MainActor
fileprivate final class ManagedSplitViewDelegateProxy: NSObject, NSSplitViewDelegate {
    weak var owner: ManagedSplitView?

    init(owner: ManagedSplitView) {
        self.owner = owner
    }

    func splitView(_ splitView: NSSplitView, canCollapseSubview subview: NSView) -> Bool {
        false
    }

    func splitView(_ splitView: NSSplitView, shouldAdjustSizeOfSubview view: NSView) -> Bool {
        true
    }

    func splitView(_ splitView: NSSplitView, constrainMinCoordinate proposedMinimumPosition: CGFloat, ofSubviewAt dividerIndex: Int) -> CGFloat {
        owner?.constrainedMinCoordinate(proposedMinimumPosition, ofSubviewAt: dividerIndex) ?? proposedMinimumPosition
    }

    func splitView(_ splitView: NSSplitView, constrainMaxCoordinate proposedMaximumPosition: CGFloat, ofSubviewAt dividerIndex: Int) -> CGFloat {
        owner?.constrainedMaxCoordinate(proposedMaximumPosition, ofSubviewAt: dividerIndex) ?? proposedMaximumPosition
    }

    func splitView(_ splitView: NSSplitView, resizeSubviewsWithOldSize oldSize: NSSize) {
        owner?.handleResizeSubviews(oldSize: oldSize)
    }

    func splitViewDidResizeSubviews(_ notification: Notification) {
        owner?.handleDidResizeSubviews()
    }
}
