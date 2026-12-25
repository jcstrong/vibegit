import SwiftUI
import AppKit

enum TooltipEdge {
    case bottom
    case top
    case trailing
}

@MainActor
final class InstantTooltipController {
    static let shared = InstantTooltipController()

    private var panel: NSPanel?
    private var hostingView: NSHostingView<TooltipBubbleView>?
    private var showTask: Task<Void, Never>?
    private var activeOwnerID: UUID?
    private var lastHideTimestamp: TimeInterval = 0
    private var mouseDownMonitor: Any?
    private var resignObserver: NSObjectProtocol?

    private init() {
        resignObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.hideAll()
            }
        }

        mouseDownMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] event in
            MainActor.assumeIsolated {
                self?.hideAll()
            }
            return event
        }
    }

    func scheduleShow(
        ownerID: UUID,
        text: String,
        anchorScreenRectProvider: @escaping @MainActor () -> NSRect?,
        edge: TooltipEdge = .bottom
    ) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        showTask?.cancel()
        activeOwnerID = ownerID

        // Warm-tooltip UX: if another tooltip was just visible, show almost immediately.
        let now = ProcessInfo.processInfo.systemUptime
        let isWarm = (panel?.isVisible == true) || (now - lastHideTimestamp) < 0.35
        let delayMs: Int = isWarm ? 30 : 180

        showTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(delayMs))
            guard !Task.isCancelled, let self, self.activeOwnerID == ownerID else { return }
            guard NSApplication.shared.isActive,
                  let anchorRect = anchorScreenRectProvider() else {
                return
            }
            self.present(text: trimmed, anchorScreenRect: anchorRect, edge: edge)
        }
    }

    func hide(ownerID: UUID) {
        guard activeOwnerID == ownerID else { return }
        hideAll()
    }

    func hideAll() {
        showTask?.cancel()
        showTask = nil
        activeOwnerID = nil
        if let panel, panel.isVisible {
            panel.orderOut(nil)
            lastHideTimestamp = ProcessInfo.processInfo.systemUptime
        }
    }

    private func present(text: String, anchorScreenRect: NSRect, edge: TooltipEdge) {
        let panel = ensurePanel()
        let content = TooltipBubbleView(text: text)

        if let hostingView {
            hostingView.rootView = content
        } else {
            let hv = NSHostingView(rootView: content)
            panel.contentView = hv
            self.hostingView = hv
        }

        guard let hostingView else { return }
        hostingView.invalidateIntrinsicContentSize()
        let fittingSize = hostingView.fittingSize
        let width = ceil(max(fittingSize.width, 24))
        let height = ceil(max(fittingSize.height, 22))

        let gap: CGFloat = 6
        var origin: NSPoint
        switch edge {
        case .bottom:
            origin = NSPoint(
                x: anchorScreenRect.midX - width / 2,
                y: anchorScreenRect.minY - height - gap
            )
        case .top:
            origin = NSPoint(
                x: anchorScreenRect.midX - width / 2,
                y: anchorScreenRect.maxY + gap
            )
        case .trailing:
            origin = NSPoint(
                x: anchorScreenRect.maxX + gap,
                y: anchorScreenRect.midY - height / 2
            )
        }

        // Clamp within the screen containing the anchor (or main screen) so tooltip never clips off-screen.
        let screen = NSScreen.screens.first(where: { $0.frame.intersects(anchorScreenRect) }) ?? NSScreen.main
        if let visible = screen?.visibleFrame {
            let margin: CGFloat = 8
            origin.x = min(max(origin.x, visible.minX + margin), visible.maxX - width - margin)
            if origin.y < visible.minY + margin && edge == .bottom {
                origin.y = anchorScreenRect.maxY + gap
            }
            origin.y = min(max(origin.y, visible.minY + margin), visible.maxY - height - margin)
        }

        panel.setFrame(NSRect(origin: origin, size: NSSize(width: width, height: height)), display: true)

        if !panel.isVisible {
            panel.alphaValue = 0
            panel.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.11
                panel.animator().alphaValue = 1
            }
        } else {
            panel.alphaValue = 1
            panel.orderFrontRegardless()
        }
    }

    private func ensurePanel() -> NSPanel {
        if let panel { return panel }
        let p = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 120, height: 28),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        p.level = .floating
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.ignoresMouseEvents = true
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        self.panel = p
        return p
    }
}

private struct TooltipBubbleView: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 11.5, weight: .medium))
            .foregroundStyle(.primary)
            .multilineTextAlignment(.leading)
            .lineLimit(3)
            .fixedSize(horizontal: true, vertical: true)
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(XcodeTheme.islandSurface)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(XcodeTheme.islandBorder, lineWidth: 1)
            )
            .shadow(color: Color.black.opacity(0.18), radius: 6, x: 0, y: 2)
            .padding(6) // room for soft shadow inside the borderless panel
    }
}

private final class TooltipAnchorBox {
    weak var view: NSView?
}

private struct TooltipAnchorRepresentable: NSViewRepresentable {
    let box: TooltipAnchorBox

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

struct InstantTooltipModifier: ViewModifier {
    let text: String
    let edge: TooltipEdge

    @State private var ownerID = UUID()
    @State private var anchorBox = TooltipAnchorBox()

    func body(content: Content) -> some View {
        content
            .background(
                TooltipAnchorRepresentable(box: anchorBox)
                    .allowsHitTesting(false)
            )
            .onHover { hovering in
                if hovering {
                    InstantTooltipController.shared.scheduleShow(
                        ownerID: ownerID,
                        text: text,
                        anchorScreenRectProvider: {
                            guard let view = anchorBox.view, let window = view.window else { return nil }
                            let rectInWindow = view.convert(view.bounds, to: nil)
                            return window.convertToScreen(rectInWindow)
                        },
                        edge: edge
                    )
                } else {
                    InstantTooltipController.shared.hide(ownerID: ownerID)
                }
            }
            .onDisappear {
                InstantTooltipController.shared.hide(ownerID: ownerID)
            }
            .accessibilityLabel(text)
    }
}

extension View {
    func instantTooltip(_ text: String, edge: TooltipEdge = .bottom) -> some View {
        modifier(InstantTooltipModifier(text: text, edge: edge))
    }
}
