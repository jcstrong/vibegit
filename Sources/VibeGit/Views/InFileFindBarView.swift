import SwiftUI
import AppKit

/// VS Code-style floating in-file Find & Replace bar overlaid at the top-right of the editor/diff pane.
struct InFileFindBarView: View {
    @Environment(AppState.self) private var appState

    private var findState: InFileFindState {
        appState.inFileFindState
    }

    private var canReplace: Bool {
        appState.isCurrentFileEditableInWorkspace && findState.activePane == .right
    }

    var body: some View {
        @Bindable var state = findState

        HStack(alignment: .top, spacing: 6) {
            if canReplace {
                Button {
                    withAnimation(.easeOut(duration: 0.12)) {
                        findState.showReplace.toggle()
                    }
                } label: {
                    Image(systemName: findState.showReplace ? "chevron.down" : "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 18, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(findState.showReplace ? "收起替换" : "展开替换")
            }

            VStack(alignment: .leading, spacing: 5) {
                // Row 1: Find input + options + count + prev/next/close
                HStack(spacing: 5) {
                    HStack(spacing: 3) {
                        VSCodeFindTextField(
                            text: $state.query,
                            placeholder: "查找",
                            focusToken: findState.focusFindFieldToken,
                            onSubmit: {
                                findState.nextMatch()
                            },
                            onShiftSubmit: {
                                findState.previousMatch()
                            },
                            onEscape: {
                                appState.closeInFileFind(restoreEditorFocus: true)
                            }
                        )
                        .frame(minWidth: 165, maxWidth: 210, minHeight: 20, maxHeight: 20)

                        FindOptionToggleButton(
                            label: "Aa",
                            isActive: findState.isCaseSensitive,
                            tooltip: "区分大小写"
                        ) {
                            findState.isCaseSensitive.toggle()
                            appState.refreshInFileFind(preserveCurrentLocation: true, scrollToActive: true)
                        }

                        FindOptionToggleButton(
                            label: "ab",
                            isActive: findState.isWholeWord,
                            tooltip: "全字匹配",
                            underlined: true
                        ) {
                            findState.isWholeWord.toggle()
                            appState.refreshInFileFind(preserveCurrentLocation: true, scrollToActive: true)
                        }

                        FindOptionToggleButton(
                            label: ".*",
                            isActive: findState.isRegex,
                            tooltip: "使用正则表达式"
                        ) {
                            findState.isRegex.toggle()
                            appState.refreshInFileFind(preserveCurrentLocation: true, scrollToActive: true)
                        }
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill(Color(nsColor: .textBackgroundColor))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .strokeBorder(
                                findState.errorMessage != nil
                                    ? Color.red.opacity(0.8)
                                    : XcodeTheme.islandBorder,
                                lineWidth: 1
                            )
                    )

                    Text(findState.statusText)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(
                            findState.errorMessage != nil
                                ? Color.red
                                : ((!findState.query.isEmpty && findState.matches.isEmpty) ? Color.orange : Color.secondary)
                        )
                        .frame(minWidth: 52, alignment: .center)
                        .lineLimit(1)

                    HStack(spacing: 2) {
                        FindActionIconButton(
                            systemImage: "arrow.up",
                            tooltip: "上一个匹配项 (⇧⏎)",
                            disabled: findState.matches.isEmpty
                        ) {
                            findState.previousMatch()
                        }

                        FindActionIconButton(
                            systemImage: "arrow.down",
                            tooltip: "下一个匹配项 (⏎)",
                            disabled: findState.matches.isEmpty
                        ) {
                            findState.nextMatch()
                        }

                        FindActionIconButton(
                            systemImage: "xmark",
                            tooltip: "关闭 (Esc)",
                            disabled: false
                        ) {
                            appState.closeInFileFind(restoreEditorFocus: true)
                        }
                    }
                }

                if let errorMessage = findState.errorMessage {
                    Text(errorMessage)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.red)
                        .lineLimit(2)
                }

                // Row 2: Replace input + preserve case + replace / replace all
                if canReplace && findState.showReplace {
                    HStack(spacing: 5) {
                        HStack(spacing: 3) {
                            VSCodeFindTextField(
                                text: $state.replaceText,
                                placeholder: "替换",
                                focusToken: 0,
                                onSubmit: {
                                    appState.replaceCurrentInFileMatch()
                                },
                                onShiftSubmit: {
                                    appState.replaceCurrentInFileMatch()
                                },
                                onEscape: {
                                    appState.closeInFileFind(restoreEditorFocus: true)
                                }
                            )
                            .frame(minWidth: 165, maxWidth: 210, minHeight: 20, maxHeight: 20)

                            FindOptionToggleButton(
                                label: "AB",
                                isActive: findState.preserveCase,
                                tooltip: "保留大小写"
                            ) {
                                findState.preserveCase.toggle()
                            }
                        }
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .fill(Color(nsColor: .textBackgroundColor))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .strokeBorder(XcodeTheme.islandBorder, lineWidth: 1)
                        )

                        Button("替换") {
                            appState.replaceCurrentInFileMatch()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(findState.activeMatchRange == nil)
                        .help("替换当前匹配项 (⏎)")

                        Button("全部替换") {
                            appState.replaceAllInFileMatches()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(findState.matches.isEmpty)
                        .help("替换当前文件中的所有匹配项")
                    }
                }
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(XcodeTheme.islandHeaderSurface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(XcodeTheme.islandBorder, lineWidth: 1)
        )
        .shadow(color: Color.black.opacity(0.18), radius: 10, x: 0, y: 4)
        .onChange(of: findState.query) { _, _ in
            appState.refreshInFileFind(preserveCurrentLocation: false, scrollToActive: true)
        }
    }
}

private struct FindOptionToggleButton: View {
    let label: String
    let isActive: Bool
    let tooltip: String
    var underlined: Bool = false
    let action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            Text(label)
                .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                .underline(underlined, color: isActive ? XcodeTheme.brandAccent : .secondary)
                .foregroundStyle(isActive ? XcodeTheme.brandAccent : (isHovering ? .primary : .secondary))
                .frame(minWidth: 20, minHeight: 18)
                .padding(.horizontal, 2)
                .background(
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(isActive ? XcodeTheme.selectionFill : (isHovering ? XcodeTheme.controlHoverFill : Color.clear))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .strokeBorder(isActive ? XcodeTheme.selectionBorder : Color.clear, lineWidth: 1)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
        .help(tooltip)
    }
}

private struct FindActionIconButton: View {
    let systemImage: String
    let tooltip: String
    let disabled: Bool
    let action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(disabled ? Color.secondary.opacity(0.4) : (isHovering ? Color.primary : Color.secondary))
                .frame(width: 22, height: 22)
                .background(
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(!disabled && isHovering ? XcodeTheme.controlHoverFill : Color.clear)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .onHover { isHovering = $0 }
        .help(tooltip)
    }
}

/// AppKit-backed NSTextField for VS Code find/replace input:
/// supports auto-focus + select-all, Enter (next), Shift+Enter (previous), and Esc (close).
private struct VSCodeFindTextField: NSViewRepresentable {
    @Binding var text: String
    let placeholder: String
    let focusToken: Int
    let onSubmit: () -> Void
    let onShiftSubmit: () -> Void
    let onEscape: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField()
        field.isBordered = false
        field.isBezeled = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = NSFont.systemFont(ofSize: 12)
        field.placeholderString = placeholder
        field.lineBreakMode = .byTruncatingTail
        field.usesSingleLineMode = true
        field.stringValue = text
        field.delegate = context.coordinator

        if focusToken > 0 {
            context.coordinator.lastFocusToken = focusToken
            DispatchQueue.main.async {
                field.window?.makeFirstResponder(field)
                field.currentEditor()?.selectAll(nil)
            }
        }
        return field
    }

    func updateNSView(_ nsView: NSTextField, context: Context) {
        context.coordinator.parent = self
        if nsView.stringValue != text {
            nsView.stringValue = text
        }
        if focusToken > 0 && context.coordinator.lastFocusToken != focusToken {
            context.coordinator.lastFocusToken = focusToken
            DispatchQueue.main.async {
                nsView.window?.makeFirstResponder(nsView)
                nsView.currentEditor()?.selectAll(nil)
            }
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: VSCodeFindTextField
        var lastFocusToken: Int = 0

        init(_ parent: VSCodeFindTextField) {
            self.parent = parent
        }

        func controlTextDidChange(_ obj: Notification) {
            guard let field = obj.object as? NSTextField else { return }
            if parent.text != field.stringValue {
                parent.text = field.stringValue
            }
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            if commandSelector == #selector(NSResponder.insertNewline(_:)) {
                let isShift = NSApp.currentEvent?.modifierFlags.contains(.shift) == true
                if isShift {
                    parent.onShiftSubmit()
                } else {
                    parent.onSubmit()
                }
                return true
            }
            if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
                parent.onEscape()
                return true
            }
            return false
        }
    }
}
