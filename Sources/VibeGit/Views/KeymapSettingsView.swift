import SwiftUI
import AppKit

struct KeymapSettingsView: View {
    @Environment(AppState.self) private var appState

    @State private var searchText: String = ""
    @State private var recordingAction: ShortcutAction?
    @State private var keyMonitor: Any?
    @State private var invalidMessage: String?
    @State private var pendingConflict: (action: ShortcutAction, shortcut: KeyShortcut, conflictingAction: ShortcutAction)?

    private var matchingSet: Set<ShortcutAction> {
        Set(appState.shortcutManager.matchingActions(query: searchText))
    }

    var body: some View {
        @Bindable var manager = appState.shortcutManager

        VStack(spacing: 0) {
            // Top Controls
            VStack(spacing: 8) {
                HStack(spacing: 8) {
                    TextField("搜索操作名称、IDEA 关键词或快捷键...", text: $searchText)
                        .textFieldStyle(.roundedBorder)
                        .controlSize(.small)

                    Button("全部恢复默认") {
                        cancelRecording()
                        manager.resetAllShortcuts()
                    }
                    .controlSize(.small)
                    .disabled(manager.customizedCount == 0 && manager.doubleShiftEnabled)
                }

                HStack {
                    Toggle("双击 ⇧ (Shift × 2) 打开「查找操作 / 命令面板」", isOn: $manager.doubleShiftEnabled)
                        .font(.caption)
                    Spacer()
                    if manager.customizedCount > 0 {
                        Text("已自定义 \(manager.customizedCount) 项")
                            .font(XcodeTheme.monoBadge)
                            .foregroundStyle(Color.accentColor)
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(Color(nsColor: .controlBackgroundColor).opacity(0.45))

            if let conflict = pendingConflict {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text("「\(conflict.shortcut.displayString)」当前已绑定到「\(conflict.conflictingAction.title)」")
                        .font(.caption)
                        .lineLimit(1)
                    Spacer()
                    Button("替换原绑定") {
                        manager.setShortcut(conflict.shortcut, for: conflict.action, clearConflicts: true)
                        pendingConflict = nil
                        stopRecording()
                    }
                    .controlSize(.small)
                    .buttonStyle(.borderedProminent)

                    Button("取消") {
                        pendingConflict = nil
                        stopRecording()
                    }
                    .controlSize(.small)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 7)
                .background(Color.orange.opacity(0.12))
            } else if let invalidMessage {
                HStack(spacing: 8) {
                    Image(systemName: "xmark.octagon.fill")
                        .foregroundStyle(.red)
                    Text(invalidMessage)
                        .font(.caption)
                        .foregroundStyle(.red)
                    Spacer()
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 6)
                .background(Color.red.opacity(0.10))
            }

            Divider()

            // Categorized Shortcut List
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    ForEach(ShortcutCategory.allCases) { category in
                        let actions = ShortcutAction.allCases.filter {
                            $0.category == category && matchingSet.contains($0)
                        }
                        if !actions.isEmpty {
                            VStack(alignment: .leading, spacing: 4) {
                                Label(category.title, systemImage: category.systemImage)
                                    .font(.system(size: 11.5, weight: .semibold))
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 4)

                                VStack(spacing: 0) {
                                    ForEach(Array(actions.enumerated()), id: \.element.id) { idx, action in
                                        shortcutRow(action)
                                        if idx < actions.count - 1 {
                                            Divider()
                                                .padding(.leading, 32)
                                        }
                                    }
                                }
                                .background(Color(nsColor: .controlBackgroundColor).opacity(0.55))
                                .clipShape(RoundedRectangle(cornerRadius: 8))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 8)
                                        .stroke(Color.secondary.opacity(0.18), lineWidth: 1)
                                )
                            }
                        }
                    }
                }
                .padding(16)
            }

            Divider()

            HStack {
                Image(systemName: "info.circle")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Text("提示：⌘1–⌘9 固定用于快速切换第 1–9 个仓库；点击右侧键帽录制快捷键，按 ⌫ 解绑，按 ⎋ 取消。")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Spacer()
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 7)
            .background(Color(nsColor: .controlBackgroundColor).opacity(0.35))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onDisappear {
            cancelRecording()
        }
    }

    @ViewBuilder
    private func shortcutRow(_ action: ShortcutAction) -> some View {
        let manager = appState.shortcutManager
        let isRecording = recordingAction == action
        let isCustomized = manager.isCustomized(action)
        let currentDisplay = manager.displayString(for: action)

        HStack(spacing: 10) {
            Image(systemName: action.systemImage)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .frame(width: 18)

            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 5) {
                    Text(action.title)
                        .font(.system(size: 12.5, weight: isCustomized ? .semibold : .regular))
                    if isCustomized {
                        Circle()
                            .fill(Color.accentColor)
                            .frame(width: 5, height: 5)
                    }
                }
                if let hint = action.ideaHint {
                    Text(hint)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.tertiary)
                }
            }

            Spacer()

            if isCustomized {
                Button("恢复默认") {
                    if recordingAction == action {
                        cancelRecording()
                    }
                    manager.resetShortcut(for: action)
                }
                .buttonStyle(.borderless)
                .font(.caption2)
                .foregroundStyle(.secondary)
            }

            Button {
                if isRecording {
                    cancelRecording()
                } else {
                    startRecording(for: action)
                }
            } label: {
                Text(isRecording ? "请按下快捷键..." : (currentDisplay.isEmpty ? "未绑定" : currentDisplay))
                    .font(XcodeTheme.monoBadgeBold)
                    .foregroundStyle(
                        isRecording
                            ? Color.accentColor
                            : (currentDisplay.isEmpty ? Color.secondary : Color.primary)
                    )
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .frame(minWidth: 76)
                    .background(
                        RoundedRectangle(cornerRadius: 5)
                            .fill(isRecording ? Color.accentColor.opacity(0.14) : Color.secondary.opacity(0.12))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 5)
                            .stroke(isRecording ? Color.accentColor : Color.secondary.opacity(0.25), lineWidth: 1)
                    )
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
    }

    private func startRecording(for action: ShortcutAction) {
        cancelRecording()
        pendingConflict = nil
        invalidMessage = nil
        recordingAction = action
        appState.shortcutManager.isRecordingShortcut = true

        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let modifiers = KeyModifiers(nsFlags: event.modifierFlags)
            let keyCode = KeyCode.from(event: event)
            let shouldConsume = MainActor.assumeIsolated {
                handleRecordedKey(keyCode, modifiers: modifiers, for: action)
            }
            return shouldConsume ? nil : event
        }
    }

    private func handleRecordedKey(_ key: KeyCode?, modifiers: KeyModifiers, for action: ShortcutAction) -> Bool {
        guard recordingAction == action else { return false }

        guard let key else {
            invalidMessage = "暂不支持该按键，请尝试字母、数字、方向键或功能键"
            return true
        }

        // Esc without modifiers cancels recording
        if key == .escape && modifiers.isEmpty {
            cancelRecording()
            return true
        }

        // Delete / Backspace without modifiers unbinds
        if key == .delete && modifiers.isEmpty {
            appState.shortcutManager.setShortcut(nil, for: action, clearConflicts: false)
            cancelRecording()
            return true
        }

        let candidate = KeyShortcut(key: key, modifiers: modifiers)
        guard candidate.isValidGlobalShortcut else {
            invalidMessage = "请配合 ⌘ / ⌃ 或使用功能键（避免与普通打字冲突）"
            return true
        }

        invalidMessage = nil

        if let conflicting = appState.shortcutManager.conflict(for: candidate, excluding: action) {
            pendingConflict = (action, candidate, conflicting)
            stopRecording()
            return true
        }

        appState.shortcutManager.setShortcut(candidate, for: action, clearConflicts: true)
        cancelRecording()
        return true
    }

    private func stopRecording() {
        recordingAction = nil
        appState.shortcutManager.isRecordingShortcut = false
        if let monitor = keyMonitor {
            NSEvent.removeMonitor(monitor)
            keyMonitor = nil
        }
    }

    private func cancelRecording() {
        pendingConflict = nil
        invalidMessage = nil
        stopRecording()
    }
}
