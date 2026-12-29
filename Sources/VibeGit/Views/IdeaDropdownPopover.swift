import SwiftUI
import AppKit

private final class IdeaDropdownPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    var onEscape: (() -> Void)?

    override func cancelOperation(_ sender: Any?) {
        onEscape?()
    }
}

private struct DropdownCardSizeKey: PreferenceKey {
    static let defaultValue: CGSize = .zero

    static func reduce(value: inout CGSize, nextValue: () -> CGSize) {
        let next = nextValue()
        if next != .zero {
            value = next
        }
    }
}

private struct DropdownCardContainer<Content: View>: View {
    let onSizeChange: (CGSize) -> Void
    @ViewBuilder let content: () -> Content

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: XcodeTheme.islandCornerRadius, style: .continuous)

        content()
            .background(XcodeTheme.islandSurface)
            .clipShape(shape)
            .overlay(
                shape
                    .strokeBorder(XcodeTheme.islandBorder, lineWidth: 1)
                    .allowsHitTesting(false)
            )
            .background(
                GeometryReader { proxy in
                    Color.clear
                        .preference(key: DropdownCardSizeKey.self, value: proxy.size)
                }
            )
            .onPreferenceChange(DropdownCardSizeKey.self) { newSize in
                onSizeChange(newSize)
            }
            .fixedSize()
            .shadow(color: Color.black.opacity(0.11), radius: 7, x: 0, y: 3)
            .padding(.leading, IdeaDropdownController.shadowInsets.leading)
            .padding(.trailing, IdeaDropdownController.shadowInsets.trailing)
            .padding(.top, IdeaDropdownController.shadowInsets.top)
            .padding(.bottom, IdeaDropdownController.shadowInsets.bottom)
    }
}

@MainActor
private final class IdeaDropdownController {
    static let shadowInsets = EdgeInsets(top: 12, leading: 16, bottom: 20, trailing: 16)
    static let anchorGap: CGFloat = 5

    private var panel: IdeaDropdownPanel?
    private var hostingView: NSHostingView<AnyView>?
    private weak var parentWindow: NSWindow?
    private var anchorScreenRectProvider: (() -> NSRect?)?
    private var currentCardSize: CGSize = .zero
    private var alignment: HorizontalAlignment = .leading
    private var pendingResizeTask: DispatchWorkItem?
    private var isDismissingInternally = false

    nonisolated(unsafe) private var mouseDownMonitor: Any?
    nonisolated(unsafe) private var observers: [NSObjectProtocol] = []

    deinit {
        if let mouseDownMonitor {
            NSEvent.removeMonitor(mouseDownMonitor)
        }
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    func present<Content: View>(
        anchorView: NSView,
        alignment: HorizontalAlignment = .leading,
        anchorScreenRectProvider: @escaping @MainActor () -> NSRect?,
        onDismiss: @escaping @MainActor () -> Void,
        @ViewBuilder content: @escaping () -> Content
    ) {
        guard let parentWindow = anchorView.window else { return }

        self.parentWindow = parentWindow
        self.alignment = alignment
        self.anchorScreenRectProvider = anchorScreenRectProvider

        let wrapped = AnyView(
            DropdownCardContainer(
                onSizeChange: { [weak self] newSize in
                    self?.handleCardSizeChange(newSize)
                },
                content: content
            )
        )

        let panel = ensurePanel()
        panel.appearance = parentWindow.effectiveAppearance
        panel.onEscape = { [weak self] in
            self?.dismissAndNotify(onDismiss)
        }

        let hv = NSHostingView(rootView: wrapped)
        hv.sizingOptions = []
        hv.autoresizingMask = [.width, .height]
        panel.contentView = hv
        self.hostingView = hv

        hv.invalidateIntrinsicContentSize()
        let fitting = hv.fittingSize
        let horizontalInsets = Self.shadowInsets.leading + Self.shadowInsets.trailing
        let verticalInsets = Self.shadowInsets.top + Self.shadowInsets.bottom
        let initialCardSize = CGSize(
            width: fitting.width > horizontalInsets ? (fitting.width - horizontalInsets) : 360,
            height: fitting.height > verticalInsets ? (fitting.height - verticalInsets) : 220
        )
        currentCardSize = initialCardSize
        updatePanelFrame(cardSize: initialCardSize)

        if panel.parent !== parentWindow {
            panel.parent?.removeChildWindow(panel)
            parentWindow.addChildWindow(panel, ordered: .above)
        }

        installMonitors(parentWindow: parentWindow, onDismiss: onDismiss)
        panel.makeKeyAndOrderFront(nil)
    }

    func updateContent<Content: View>(@ViewBuilder content: @escaping () -> Content) {
        guard let hostingView, panel?.isVisible == true else { return }
        hostingView.rootView = AnyView(
            DropdownCardContainer(
                onSizeChange: { [weak self] newSize in
                    self?.handleCardSizeChange(newSize)
                },
                content: content
            )
        )
    }

    func dismiss(restoreParentFocus: Bool = true) {
        pendingResizeTask?.cancel()
        pendingResizeTask = nil
        tearDownMonitors()

        if let panel {
            let wasKey = panel.isKeyWindow
            let parent = panel.parent ?? parentWindow
            parent?.removeChildWindow(panel)
            panel.orderOut(nil)
            panel.onEscape = nil
            panel.contentView = nil
            if restoreParentFocus && wasKey && NSApplication.shared.isActive {
                parent?.makeKey()
            }
        }
        hostingView = nil
        currentCardSize = .zero
        parentWindow = nil
        anchorScreenRectProvider = nil
    }

    private func dismissAndNotify(_ onDismiss: @escaping @MainActor () -> Void, restoreParentFocus: Bool = true) {
        guard !isDismissingInternally else { return }
        isDismissingInternally = true
        dismiss(restoreParentFocus: restoreParentFocus)
        onDismiss()
        isDismissingInternally = false
    }

    private func handleCardSizeChange(_ newSize: CGSize) {
        guard newSize.width > 0, newSize.height > 0 else { return }
        guard abs(newSize.width - currentCardSize.width) > 1.0 ||
              abs(newSize.height - currentCardSize.height) > 1.0 else { return }
        currentCardSize = newSize

        pendingResizeTask?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.panel?.isVisible == true else { return }
                self.updatePanelFrame(cardSize: self.currentCardSize)
            }
        }
        pendingResizeTask = work
        DispatchQueue.main.async(execute: work)
    }

    private func updatePanelFrame(cardSize: CGSize) {
        guard let panel, let anchorRect = anchorScreenRectProvider?() else { return }

        let cardWidth = ceil(cardSize.width)
        let cardHeight = ceil(cardSize.height)

        var cardMinX: CGFloat
        switch alignment {
        case .trailing:
            cardMinX = anchorRect.maxX - cardWidth
        case .center:
            cardMinX = anchorRect.midX - cardWidth / 2
        default:
            cardMinX = anchorRect.minX
        }
        var cardMaxY = anchorRect.minY - Self.anchorGap

        let screen = NSScreen.screens.first(where: { $0.frame.intersects(anchorRect) }) ?? NSScreen.main
        if let visible = screen?.visibleFrame {
            let margin: CGFloat = 8
            if cardMinX + cardWidth > visible.maxX - margin {
                cardMinX = visible.maxX - margin - cardWidth
            }
            cardMinX = max(cardMinX, visible.minX + margin)

            if cardMaxY - cardHeight < visible.minY + margin {
                cardMaxY = min(visible.maxY - margin, visible.minY + margin + cardHeight)
            }
        }

        let cardMinY = cardMaxY - cardHeight
        let panelFrame = NSRect(
            x: cardMinX - Self.shadowInsets.leading,
            y: cardMinY - Self.shadowInsets.bottom,
            width: cardWidth + Self.shadowInsets.leading + Self.shadowInsets.trailing,
            height: cardHeight + Self.shadowInsets.top + Self.shadowInsets.bottom
        )

        let current = panel.frame
        let needsUpdate = abs(current.origin.x - panelFrame.origin.x) > 0.5 ||
                          abs(current.origin.y - panelFrame.origin.y) > 0.5 ||
                          abs(current.width - panelFrame.width) > 0.5 ||
                          abs(current.height - panelFrame.height) > 0.5
        if needsUpdate {
            panel.setFrame(panelFrame, display: false)
        }
    }

    private func visibleCardScreenRect() -> NSRect? {
        guard let panel, panel.isVisible else { return nil }
        let frame = panel.frame
        return NSRect(
            x: frame.minX + Self.shadowInsets.leading,
            y: frame.minY + Self.shadowInsets.bottom,
            width: max(0, frame.width - Self.shadowInsets.leading - Self.shadowInsets.trailing),
            height: max(0, frame.height - Self.shadowInsets.top - Self.shadowInsets.bottom)
        )
    }

    private func ensurePanel() -> IdeaDropdownPanel {
        if let panel { return panel }
        let p = IdeaDropdownPanel(
            contentRect: NSRect(x: 0, y: 0, width: 360, height: 240),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        p.identifier = NSUserInterfaceItemIdentifier("IdeaDropdownPanel")
        p.isReleasedWhenClosed = false
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.isMovable = false
        p.hidesOnDeactivate = true
        p.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .transient]
        self.panel = p
        return p
    }

    private func installMonitors(parentWindow: NSWindow, onDismiss: @escaping @MainActor () -> Void) {
        tearDownMonitors()

        mouseDownMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        ) { [weak self] event in
            let clickedWindow = event.window
            MainActor.assumeIsolated {
                guard let self, let panel = self.panel, panel.isVisible else { return }
                let mouseLocation = NSEvent.mouseLocation
                if let cardRect = self.visibleCardScreenRect(), cardRect.contains(mouseLocation) {
                    return
                }
                if let anchorRect = self.anchorScreenRectProvider?(), anchorRect.contains(mouseLocation) {
                    return
                }
                let clickedAnotherAppWindow = clickedWindow != nil
                    && clickedWindow !== panel
                    && clickedWindow !== self.parentWindow
                self.dismissAndNotify(onDismiss, restoreParentFocus: !clickedAnotherAppWindow)
            }
            return event
        }

        let center = NotificationCenter.default
        let appToken = center.addObserver(
            forName: NSApplication.didResignActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.dismissAndNotify(onDismiss)
            }
        }
        observers.append(appToken)

        let windowNotifications: [Notification.Name] = [
            NSWindow.willCloseNotification,
            NSWindow.willStartLiveResizeNotification,
            NSWindow.willEnterFullScreenNotification,
            NSWindow.willExitFullScreenNotification
        ]
        for name in windowNotifications {
            let token = center.addObserver(
                forName: name,
                object: parentWindow,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.dismissAndNotify(onDismiss)
                }
            }
            observers.append(token)
        }
    }

    private func tearDownMonitors() {
        if let mouseDownMonitor {
            NSEvent.removeMonitor(mouseDownMonitor)
            self.mouseDownMonitor = nil
        }
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
        }
        observers.removeAll()
    }
}

private final class IdeaDropdownAnchorBox {
    weak var view: NSView?
}

private struct IdeaDropdownAnchorRepresentable: NSViewRepresentable {
    let box: IdeaDropdownAnchorBox

    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        view.isHidden = true
        box.view = view
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        box.view = nsView
    }
}

private struct IdeaDropdownPopoverModifier<PopoverContent: View>: ViewModifier {
    @Binding var isPresented: Bool
    var alignment: HorizontalAlignment = .leading
    @ViewBuilder let popoverContent: () -> PopoverContent

    @State private var anchorBox = IdeaDropdownAnchorBox()
    @State private var controller = IdeaDropdownController()
    @State private var pendingShowTask: DispatchWorkItem?

    func body(content: Content) -> some View {
        content
            .background(
                IdeaDropdownAnchorRepresentable(box: anchorBox)
                    .allowsHitTesting(false)
            )
            .onChange(of: isPresented) { _, newValue in
                pendingShowTask?.cancel()
                pendingShowTask = nil
                if newValue {
                    let work = DispatchWorkItem {
                        MainActor.assumeIsolated {
                            if isPresented {
                                showDropdown()
                            }
                        }
                    }
                    pendingShowTask = work
                    DispatchQueue.main.async(execute: work)
                } else {
                    controller.dismiss()
                }
            }
            .onAppear {
                if isPresented {
                    pendingShowTask?.cancel()
                    let work = DispatchWorkItem {
                        MainActor.assumeIsolated {
                            if isPresented {
                                showDropdown()
                            }
                        }
                    }
                    pendingShowTask = work
                    DispatchQueue.main.async(execute: work)
                }
            }
            .onDisappear {
                pendingShowTask?.cancel()
                pendingShowTask = nil
                controller.dismiss()
            }
    }

    private func showDropdown() {
        guard let anchorView = anchorBox.view else {
            isPresented = false
            return
        }
        controller.present(
            anchorView: anchorView,
            alignment: alignment,
            anchorScreenRectProvider: {
                guard let view = anchorBox.view, let window = view.window else { return nil }
                let rectInWindow = view.convert(view.bounds, to: nil)
                return window.convertToScreen(rectInWindow)
            },
            onDismiss: {
                if isPresented {
                    isPresented = false
                }
            },
            content: popoverContent
        )
    }
}

extension View {
    func ideaDropdownPopover<Content: View>(
        isPresented: Binding<Bool>,
        alignment: HorizontalAlignment = .leading,
        @ViewBuilder content: @escaping () -> Content
    ) -> some View {
        modifier(IdeaDropdownPopoverModifier(isPresented: isPresented, alignment: alignment, popoverContent: content))
    }
}
