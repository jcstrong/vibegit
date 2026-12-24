import SwiftUI
import AppKit

struct CommandPaletteView: View {
    @Environment(AppState.self) private var appState
    @State private var query: String = ""
    @State private var selectedIndex: Int = 0
    @FocusState private var isSearchFocused: Bool

    private var filteredActions: [ShortcutAction] {
        appState.shortcutManager.matchingActions(query: query)
    }

    var body: some View {
        ZStack(alignment: .top) {
            Color.black.opacity(0.24)
                .ignoresSafeArea()
                .onTapGesture {
                    dismiss()
                }

            VStack(spacing: 0) {
                // Search Bar
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.secondary)

                    TextField("查找操作或快捷键 (如 Commit, Push, ⌘K, 终端)...", text: $query)
                        .textFieldStyle(.plain)
                        .font(.system(size: 14))
                        .focused($isSearchFocused)
                        .onSubmit {
                            executeSelected()
                        }

                    if !query.isEmpty {
                        Button {
                            query = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }

                    Text("⎋ 关闭")
                        .font(XcodeTheme.monoBadge)
                        .foregroundStyle(.tertiary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(Color.secondary.opacity(0.12))
                        .clipShape(RoundedRectangle(cornerRadius: 4))
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 11)
                .background(Color(nsColor: .controlBackgroundColor))

                Divider()

                if filteredActions.isEmpty {
                    VStack(spacing: 6) {
                        Image(systemName: "questionmark.circle")
                            .font(.title3)
                            .foregroundStyle(.tertiary)
                        Text("未找到匹配的操作")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 120)
                } else {
                    ScrollViewReader { proxy in
                        ScrollView {
                            LazyVStack(spacing: 2) {
                                ForEach(Array(filteredActions.enumerated()), id: \.element.id) { index, action in
                                    paletteRow(
                                        action: action,
                                        isSelected: index == selectedIndex,
                                        isEnabled: appState.canExecute(action)
                                    )
                                    .id(action.id)
                                    .onTapGesture {
                                        selectedIndex = index
                                        if appState.canExecute(action) {
                                            execute(action)
                                        }
                                    }
                                }
                            }
                            .padding(6)
                        }
                        .frame(maxHeight: 340)
                        .onChange(of: selectedIndex) { _, newIdx in
                            guard filteredActions.indices.contains(newIdx) else { return }
                            withAnimation(.easeOut(duration: 0.08)) {
                                proxy.scrollTo(filteredActions[newIdx].id, anchor: .center)
                            }
                        }
                    }
                }

                Divider()

                HStack(spacing: 12) {
                    Text("↑↓ 选择")
                    Text("⏎ 执行")
                    if appState.shortcutManager.doubleShiftEnabled {
                        Text("⇧⇧ 唤起")
                    }
                    Spacer()
                    Text("\(filteredActions.count) 项操作")
                }
                .font(.system(size: 10.5))
                .foregroundStyle(.tertiary)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(Color(nsColor: .controlBackgroundColor).opacity(0.6))
            }
            .frame(width: 540)
            .background(Color(nsColor: .windowBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .stroke(Color.secondary.opacity(0.28), lineWidth: 1)
            )
            .shadow(color: .black.opacity(0.28), radius: 22, x: 0, y: 10)
            .padding(.top, 56)
        }
        .onAppear {
            selectedIndex = 0
            DispatchQueue.main.async {
                isSearchFocused = true
            }
        }
        .onChange(of: query) { _, _ in
            selectedIndex = 0
        }
        .onKeyPress(.upArrow) {
            moveSelection(delta: -1)
            return .handled
        }
        .onKeyPress(.downArrow) {
            moveSelection(delta: 1)
            return .handled
        }
        .onKeyPress(.return) {
            executeSelected()
            return .handled
        }
        .onKeyPress(.escape) {
            dismiss()
            return .handled
        }
    }

    @ViewBuilder
    private func paletteRow(action: ShortcutAction, isSelected: Bool, isEnabled: Bool) -> some View {
        let shortcutStr = appState.shortcutManager.displayString(for: action)

        HStack(spacing: 9) {
            Image(systemName: action.systemImage)
                .font(.system(size: 12))
                .foregroundStyle(isSelected ? Color.accentColor : (isEnabled ? Color.secondary : Color.secondary.opacity(0.45)))
                .frame(width: 18)

            VStack(alignment: .leading, spacing: 1) {
                Text(action.title)
                    .font(.system(size: 12.5, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(isEnabled ? Color.primary : Color.secondary.opacity(0.6))
                    .lineLimit(1)

                if let hint = action.ideaHint {
                    Text(hint)
                        .font(.system(size: 10))
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 8)

            Text(action.category.title)
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Color.secondary.opacity(0.10))
                .clipShape(RoundedRectangle(cornerRadius: 4))

            if !shortcutStr.isEmpty {
                Text(shortcutStr)
                    .font(XcodeTheme.monoBadgeBold)
                    .foregroundStyle(isEnabled ? Color.primary : Color.secondary.opacity(0.6))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2.5)
                    .background(Color.secondary.opacity(isSelected ? 0.22 : 0.14))
                    .clipShape(RoundedRectangle(cornerRadius: 4))
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 6)
                .fill(isSelected ? Color.accentColor.opacity(0.16) : Color.clear)
        )
        .contentShape(Rectangle())
    }

    private func moveSelection(delta: Int) {
        guard !filteredActions.isEmpty else { return }
        selectedIndex = (selectedIndex + delta + filteredActions.count) % filteredActions.count
    }

    private func executeSelected() {
        guard filteredActions.indices.contains(selectedIndex) else { return }
        let action = filteredActions[selectedIndex]
        guard appState.canExecute(action) else { return }
        execute(action)
    }

    private func execute(_ action: ShortcutAction) {
        dismiss()
        appState.executeShortcutAction(action)
    }

    private func dismiss() {
        appState.showCommandPalette = false
    }
}
