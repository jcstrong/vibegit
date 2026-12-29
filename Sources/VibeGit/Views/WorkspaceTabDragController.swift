import SwiftUI
import AppKit
import Observation

enum TabDragIntent: Equatable {
    case reorder
    case detach
    case mergeIntoWindow(title: String)
}

@MainActor
@Observable
final class TabDragPreviewModel {
    var filePath: String = ""
    var fileName: String = ""
    var diffBadge: String?
    var hasUnsavedEdits: Bool = false
    var intent: TabDragIntent = .reorder
}

@MainActor
final class WorkspaceTabDragController {
    static let shared = WorkspaceTabDragController()

    private var panel: NSPanel?
    private var hostingView: NSHostingView<TabDragPreviewContentView>?
    private let model = TabDragPreviewModel()
    private var lastIntent: TabDragIntent?

    private init() {}

    func beginDrag(tab: WorkspaceTab, showsDiffBadge: Bool, at screenPoint: NSPoint) {
        model.filePath = tab.target.filePath
        model.fileName = tab.fileName
        if tab.kind == .diffPreview && showsDiffBadge {
            switch tab.target {
            case .workingFile:
                model.diffBadge = "Diff"
            case let .commitFile(commitHash, _):
                model.diffBadge = "Diff · \(String(commitHash.prefix(7)))"
            }
        } else {
            model.diffBadge = nil
        }
        model.hasUnsavedEdits = tab.hasUnsavedEdits
        model.intent = .reorder
        lastIntent = .reorder

        let content = TabDragPreviewContentView(model: model)
        let hosting = NSHostingView(rootView: content)
        hosting.layoutSubtreeIfNeeded()
        let size = hosting.fittingSize

        let panel = NSPanel(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = .floating
        panel.ignoresMouseEvents = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.contentView = hosting

        self.panel = panel
        self.hostingView = hosting

        positionPanel(panel, size: size, at: screenPoint)
        panel.orderFrontRegardless()
    }

    func updateDrag(at screenPoint: NSPoint, intent: TabDragIntent) {
        guard let panel, let hostingView else { return }
        if lastIntent != intent {
            model.intent = intent
            lastIntent = intent
            hostingView.layoutSubtreeIfNeeded()
        }
        let size = hostingView.fittingSize
        if panel.frame.size != size {
            panel.setContentSize(size)
        }
        positionPanel(panel, size: size, at: screenPoint)
    }

    func endDrag() {
        panel?.orderOut(nil)
        panel = nil
        hostingView = nil
        lastIntent = nil
    }

    private func positionPanel(_ panel: NSPanel, size: NSSize, at screenPoint: NSPoint) {
        let origin = NSPoint(
            x: screenPoint.x - size.width / 2,
            y: screenPoint.y + 14
        )
        panel.setFrameOrigin(origin)
    }

    static func tabBarScreenRect(for appState: AppState) -> NSRect? {
        guard let anchor = appState.tabBarAnchorView,
              let window = anchor.window else { return nil }
        let rectInWindow = anchor.convert(anchor.bounds, to: nil)
        return window.convertToScreen(rectInWindow)
    }

    static func positionWindow(_ window: NSWindow, near screenPoint: NSPoint) {
        let targetScreen = NSScreen.screens.first(where: { $0.frame.contains(screenPoint) }) ?? NSScreen.main
        var frame = window.frame
        if let visible = targetScreen?.visibleFrame {
            frame.size.width = min(frame.size.width, visible.width)
            frame.size.height = min(frame.size.height, visible.height)
            frame.origin.x = screenPoint.x - frame.size.width / 2
            frame.origin.y = screenPoint.y - frame.size.height + 28
            frame.origin.x = min(max(frame.origin.x, visible.minX), visible.maxX - frame.size.width)
            frame.origin.y = min(max(frame.origin.y, visible.minY), visible.maxY - frame.size.height)
        } else {
            frame.origin.x = screenPoint.x - frame.size.width / 2
            frame.origin.y = screenPoint.y - frame.size.height + 28
        }
        window.setFrame(frame, display: true)
    }
}

private struct TabDragPreviewContentView: View {
    let model: TabDragPreviewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 5) {
                FileIconView(path: model.filePath)

                if let badge = model.diffBadge {
                    Text(badge)
                        .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(XcodeTheme.brandAccent)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .background(
                            RoundedRectangle(cornerRadius: 3, style: .continuous)
                                .fill(XcodeTheme.brandAccent.opacity(0.14))
                        )
                        .fixedSize()
                }

                Text(model.fileName)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                if model.hasUnsavedEdits {
                    Circle()
                        .fill(Color.orange)
                        .frame(width: 6, height: 6)
                }
            }

            if let hint = intentHint {
                HStack(spacing: 4) {
                    Image(systemName: hint.icon)
                        .font(.system(size: 9.5, weight: .semibold))
                    Text(hint.text)
                        .font(.system(size: 10, weight: .medium))
                        .lineLimit(1)
                }
                .foregroundStyle(XcodeTheme.brandAccent)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(XcodeTheme.islandSurface.opacity(0.96))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(
                    model.intent == .reorder ? XcodeTheme.controlBorder : XcodeTheme.brandAccent,
                    lineWidth: model.intent == .reorder ? 1 : 1.5
                )
        )
        .padding(4)
    }

    private var intentHint: (icon: String, text: String)? {
        switch model.intent {
        case .reorder:
            return nil
        case .detach:
            return ("uiwindow.split.2x1", "松开以在新窗口打开")
        case let .mergeIntoWindow(title):
            return ("arrow.down.right.and.arrow.up.left", "移入「\(title)」")
        }
    }
}

struct TabBarAnchorView: NSViewRepresentable {
    let appState: AppState

    func makeNSView(context: Context) -> AnchorNSView {
        let view = AnchorNSView()
        view.appState = appState
        return view
    }

    func updateNSView(_ nsView: AnchorNSView, context: Context) {
        nsView.appState = appState
        if nsView.window != nil {
            appState.tabBarAnchorView = nsView
        }
    }

    static func dismantleNSView(_ nsView: AnchorNSView, coordinator: ()) {
        if nsView.appState?.tabBarAnchorView === nsView {
            nsView.appState?.tabBarAnchorView = nil
        }
    }

    final class AnchorNSView: NSView {
        weak var appState: AppState?

        override func hitTest(_ point: NSPoint) -> NSView? {
            nil
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil {
                appState?.tabBarAnchorView = self
            }
        }
    }
}
