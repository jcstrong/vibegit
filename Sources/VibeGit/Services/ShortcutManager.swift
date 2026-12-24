import Foundation
import Observation

// MARK: - DoubleShiftTracker

struct DoubleShiftTracker: Sendable {
    enum State: Sendable, Equatable {
        case idle
        case firstShiftDown
        case firstShiftUp(at: TimeInterval)
        case secondShiftDown(firstUpAt: TimeInterval)
    }

    let maxInterval: TimeInterval
    private(set) var state: State = .idle

    init(maxInterval: TimeInterval = 0.38) {
        self.maxInterval = maxInterval
    }

    mutating func handleKeyDown() {
        state = .idle
    }

    mutating func handleFlagsChanged(
        shiftPressed: Bool,
        otherModifiersPressed: Bool,
        timestamp: TimeInterval
    ) -> Bool {
        if otherModifiersPressed {
            state = .idle
            return false
        }

        switch state {
        case .idle:
            if shiftPressed {
                state = .firstShiftDown
            }
            return false

        case .firstShiftDown:
            if !shiftPressed {
                state = .firstShiftUp(at: timestamp)
            }
            return false

        case let .firstShiftUp(firstUpAt):
            if shiftPressed {
                if timestamp - firstUpAt <= maxInterval {
                    state = .secondShiftDown(firstUpAt: firstUpAt)
                } else {
                    state = .firstShiftDown
                }
            }
            return false

        case let .secondShiftDown(firstUpAt):
            if !shiftPressed {
                state = .idle
                return timestamp - firstUpAt <= maxInterval
            }
            return false
        }
    }
}

// MARK: - ShortcutManager

@MainActor
@Observable
final class ShortcutManager {
    private let defaults: UserDefaults
    private let overridesKey: String
    private let doubleShiftKey: String

    private(set) var overrides: [ShortcutAction: KeyShortcutOverride] = [:]
    var doubleShiftEnabled: Bool {
        didSet {
            defaults.set(doubleShiftEnabled, forKey: doubleShiftKey)
        }
    }
    var isRecordingShortcut: Bool = false
    private(set) var revision: Int = 0

    init(defaults: UserDefaults = .standard, keyPrefix: String = "vibegit.keymap") {
        self.defaults = defaults
        self.overridesKey = "\(keyPrefix).overrides"
        self.doubleShiftKey = "\(keyPrefix).doubleShiftEnabled"

        if defaults.object(forKey: doubleShiftKey) != nil {
            self.doubleShiftEnabled = defaults.bool(forKey: doubleShiftKey)
        } else {
            self.doubleShiftEnabled = true
        }

        loadOverrides()
    }

    func shortcut(for action: ShortcutAction) -> KeyShortcut? {
        if let override = overrides[action] {
            switch override {
            case let .custom(shortcut):
                return shortcut
            case .unbound:
                return nil
            }
        }
        return action.defaultShortcut
    }

    func displayString(for action: ShortcutAction) -> String {
        shortcut(for: action)?.displayString ?? ""
    }

    func tooltip(_ base: String, for action: ShortcutAction) -> String {
        let keyStr = displayString(for: action)
        return keyStr.isEmpty ? base : "\(base) (\(keyStr))"
    }

    func isCustomized(_ action: ShortcutAction) -> Bool {
        guard let override = overrides[action] else { return false }
        switch override {
        case let .custom(shortcut):
            return shortcut != action.defaultShortcut
        case .unbound:
            return action.defaultShortcut != nil
        }
    }

    var customizedCount: Int {
        ShortcutAction.allCases.filter { isCustomized($0) }.count
    }

    func conflict(for shortcut: KeyShortcut, excluding action: ShortcutAction) -> ShortcutAction? {
        for candidate in ShortcutAction.allCases where candidate != action {
            if self.shortcut(for: candidate) == shortcut {
                return candidate
            }
        }
        return nil
    }

    func setShortcut(_ shortcut: KeyShortcut?, for action: ShortcutAction, clearConflicts: Bool = true) {
        if let shortcut, clearConflicts {
            for other in ShortcutAction.allCases where other != action {
                if self.shortcut(for: other) == shortcut {
                    applyOverride(nil, for: other)
                }
            }
        }

        applyOverride(shortcut, for: action)
        saveOverrides()
        revision += 1
    }

    func resetShortcut(for action: ShortcutAction) {
        overrides.removeValue(forKey: action)
        saveOverrides()
        revision += 1
    }

    func resetAllShortcuts() {
        overrides.removeAll()
        doubleShiftEnabled = true
        saveOverrides()
        revision += 1
    }

    func matchingActions(query: String) -> [ShortcutAction] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmed.isEmpty else {
            return ShortcutAction.allCases
        }

        let scored: [(action: ShortcutAction, score: Int)] = ShortcutAction.allCases.compactMap { action in
            let titleLower = action.title.lowercased()
            let categoryLower = action.category.title.lowercased()
            let shortcutLower = displayString(for: action).lowercased()
            let hintLower = (action.ideaHint ?? "").lowercased()

            var bestScore: Int?
            if titleLower.hasPrefix(trimmed) {
                bestScore = 0
            } else if titleLower.contains(trimmed) {
                bestScore = 1
            } else if action.keywords.contains(where: { $0.lowercased().hasPrefix(trimmed) }) {
                bestScore = 2
            } else if action.keywords.contains(where: { $0.lowercased().contains(trimmed) }) {
                bestScore = 3
            } else if !shortcutLower.isEmpty && shortcutLower.contains(trimmed) {
                bestScore = 4
            } else if hintLower.contains(trimmed) || categoryLower.contains(trimmed) {
                bestScore = 5
            }

            guard let score = bestScore else { return nil }
            return (action, score)
        }

        return scored
            .sorted { lhs, rhs in
                if lhs.score != rhs.score {
                    return lhs.score < rhs.score
                }
                return lhs.action.title < rhs.action.title
            }
            .map(\.action)
    }

    // MARK: - Persistence

    private func applyOverride(_ shortcut: KeyShortcut?, for action: ShortcutAction) {
        if let shortcut {
            if shortcut == action.defaultShortcut {
                overrides.removeValue(forKey: action)
            } else {
                overrides[action] = .custom(shortcut)
            }
        } else {
            if action.defaultShortcut == nil {
                overrides.removeValue(forKey: action)
            } else {
                overrides[action] = .unbound
            }
        }
    }

    private func loadOverrides() {
        guard let data = defaults.data(forKey: overridesKey),
              let decoded = try? JSONDecoder().decode([String: KeyShortcutOverride].self, from: data) else {
            overrides = [:]
            return
        }

        var loaded: [ShortcutAction: KeyShortcutOverride] = [:]
        for (rawKey, value) in decoded {
            if let action = ShortcutAction(rawValue: rawKey) {
                loaded[action] = value
            }
        }
        overrides = loaded
    }

    private func saveOverrides() {
        if overrides.isEmpty {
            defaults.removeObject(forKey: overridesKey)
            return
        }
        let rawDict = Dictionary(uniqueKeysWithValues: overrides.map { ($0.key.rawValue, $0.value) })
        if let data = try? JSONEncoder().encode(rawDict) {
            defaults.set(data, forKey: overridesKey)
        }
    }
}
