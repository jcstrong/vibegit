import Foundation
import SwiftUI
import AppKit

// MARK: - KeyCode

enum KeyCode: String, Codable, Hashable, CaseIterable, Sendable {
    // Letters
    case a, b, c, d, e, f, g, h, i, j, k, l, m
    case n, o, p, q, r, s, t, u, v, w, x, y, z

    // Digits
    case zero = "0"
    case one = "1"
    case two = "2"
    case three = "3"
    case four = "4"
    case five = "5"
    case six = "6"
    case seven = "7"
    case eight = "8"
    case nine = "9"

    // Punctuation & Symbols
    case plus = "+"
    case minus = "-"
    case equal = "="
    case backslash = "\\"
    case grave = "`"
    case comma = ","
    case period = "."
    case slash = "/"
    case semicolon = ";"
    case leftBracket = "["
    case rightBracket = "]"

    // Special Keys
    case `return` = "return"
    case tab = "tab"
    case space = "space"
    case delete = "delete"
    case escape = "escape"
    case upArrow = "upArrow"
    case downArrow = "downArrow"
    case leftArrow = "leftArrow"
    case rightArrow = "rightArrow"

    // Function Keys
    case f1, f2, f3, f4, f5, f6, f7, f8, f9, f10, f11, f12

    var displaySymbol: String {
        switch self {
        case .a, .b, .c, .d, .e, .f, .g, .h, .i, .j, .k, .l, .m,
             .n, .o, .p, .q, .r, .s, .t, .u, .v, .w, .x, .y, .z:
            return rawValue.uppercased()
        case .zero, .one, .two, .three, .four, .five, .six, .seven, .eight, .nine:
            return rawValue
        case .plus: return "+"
        case .minus: return "-"
        case .equal: return "="
        case .backslash: return "\\"
        case .grave: return "`"
        case .comma: return ","
        case .period: return "."
        case .slash: return "/"
        case .semicolon: return ";"
        case .leftBracket: return "["
        case .rightBracket: return "]"
        case .return: return "⏎"
        case .tab: return "⇥"
        case .space: return "␣"
        case .delete: return "⌫"
        case .escape: return "⎋"
        case .upArrow: return "↑"
        case .downArrow: return "↓"
        case .leftArrow: return "←"
        case .rightArrow: return "→"
        case .f1, .f2, .f3, .f4, .f5, .f6, .f7, .f8, .f9, .f10, .f11, .f12:
            return rawValue.uppercased()
        }
    }

    var swiftUIKeyEquivalent: KeyEquivalent {
        switch self {
        case .a: return KeyEquivalent("a")
        case .b: return KeyEquivalent("b")
        case .c: return KeyEquivalent("c")
        case .d: return KeyEquivalent("d")
        case .e: return KeyEquivalent("e")
        case .f: return KeyEquivalent("f")
        case .g: return KeyEquivalent("g")
        case .h: return KeyEquivalent("h")
        case .i: return KeyEquivalent("i")
        case .j: return KeyEquivalent("j")
        case .k: return KeyEquivalent("k")
        case .l: return KeyEquivalent("l")
        case .m: return KeyEquivalent("m")
        case .n: return KeyEquivalent("n")
        case .o: return KeyEquivalent("o")
        case .p: return KeyEquivalent("p")
        case .q: return KeyEquivalent("q")
        case .r: return KeyEquivalent("r")
        case .s: return KeyEquivalent("s")
        case .t: return KeyEquivalent("t")
        case .u: return KeyEquivalent("u")
        case .v: return KeyEquivalent("v")
        case .w: return KeyEquivalent("w")
        case .x: return KeyEquivalent("x")
        case .y: return KeyEquivalent("y")
        case .z: return KeyEquivalent("z")
        case .zero: return KeyEquivalent("0")
        case .one: return KeyEquivalent("1")
        case .two: return KeyEquivalent("2")
        case .three: return KeyEquivalent("3")
        case .four: return KeyEquivalent("4")
        case .five: return KeyEquivalent("5")
        case .six: return KeyEquivalent("6")
        case .seven: return KeyEquivalent("7")
        case .eight: return KeyEquivalent("8")
        case .nine: return KeyEquivalent("9")
        case .plus: return KeyEquivalent("+")
        case .minus: return KeyEquivalent("-")
        case .equal: return KeyEquivalent("=")
        case .backslash: return KeyEquivalent("\\")
        case .grave: return KeyEquivalent("`")
        case .comma: return KeyEquivalent(",")
        case .period: return KeyEquivalent(".")
        case .slash: return KeyEquivalent("/")
        case .semicolon: return KeyEquivalent(";")
        case .leftBracket: return KeyEquivalent("[")
        case .rightBracket: return KeyEquivalent("]")
        case .return: return .return
        case .tab: return .tab
        case .space: return .space
        case .delete: return .delete
        case .escape: return .escape
        case .upArrow: return .upArrow
        case .downArrow: return .downArrow
        case .leftArrow: return .leftArrow
        case .rightArrow: return .rightArrow
        case .f1: return KeyEquivalent(Character(UnicodeScalar(NSF1FunctionKey)!))
        case .f2: return KeyEquivalent(Character(UnicodeScalar(NSF2FunctionKey)!))
        case .f3: return KeyEquivalent(Character(UnicodeScalar(NSF3FunctionKey)!))
        case .f4: return KeyEquivalent(Character(UnicodeScalar(NSF4FunctionKey)!))
        case .f5: return KeyEquivalent(Character(UnicodeScalar(NSF5FunctionKey)!))
        case .f6: return KeyEquivalent(Character(UnicodeScalar(NSF6FunctionKey)!))
        case .f7: return KeyEquivalent(Character(UnicodeScalar(NSF7FunctionKey)!))
        case .f8: return KeyEquivalent(Character(UnicodeScalar(NSF8FunctionKey)!))
        case .f9: return KeyEquivalent(Character(UnicodeScalar(NSF9FunctionKey)!))
        case .f10: return KeyEquivalent(Character(UnicodeScalar(NSF10FunctionKey)!))
        case .f11: return KeyEquivalent(Character(UnicodeScalar(NSF11FunctionKey)!))
        case .f12: return KeyEquivalent(Character(UnicodeScalar(NSF12FunctionKey)!))
        }
    }

    var isFunctionKey: Bool {
        switch self {
        case .f1, .f2, .f3, .f4, .f5, .f6, .f7, .f8, .f9, .f10, .f11, .f12:
            return true
        default:
            return false
        }
    }

    var isNavigationOrActionKey: Bool {
        switch self {
        case .return, .delete, .escape, .upArrow, .downArrow, .leftArrow, .rightArrow:
            return true
        default:
            return false
        }
    }

    static func from(event: NSEvent) -> KeyCode? {
        // Check macOS virtual key codes first for special, function, and punctuation keys
        switch event.keyCode {
        case 36, 76: return .return
        case 48: return .tab
        case 49: return .space
        case 51, 117: return .delete
        case 53: return .escape
        case 126: return .upArrow
        case 125: return .downArrow
        case 123: return .leftArrow
        case 124: return .rightArrow
        case 122: return .f1
        case 120: return .f2
        case 99: return .f3
        case 118: return .f4
        case 96: return .f5
        case 97: return .f6
        case 98: return .f7
        case 100: return .f8
        case 101: return .f9
        case 109: return .f10
        case 103: return .f11
        case 111: return .f12
        case 24:
            return event.modifierFlags.contains(.shift) ? .plus : .equal
        case 69:
            return .plus
        case 27, 78:
            return .minus
        case 42: return .backslash
        case 50: return .grave
        case 43: return .comma
        case 47: return .period
        case 44: return .slash
        case 41: return .semicolon
        case 33: return .leftBracket
        case 30: return .rightBracket
        default:
            break
        }

        guard let chars = event.charactersIgnoringModifiers?.lowercased(),
              let first = chars.first else {
            return nil
        }

        switch first {
        case "a": return .a
        case "b": return .b
        case "c": return .c
        case "d": return .d
        case "e": return .e
        case "f": return .f
        case "g": return .g
        case "h": return .h
        case "i": return .i
        case "j": return .j
        case "k": return .k
        case "l": return .l
        case "m": return .m
        case "n": return .n
        case "o": return .o
        case "p": return .p
        case "q": return .q
        case "r": return .r
        case "s": return .s
        case "t": return .t
        case "u": return .u
        case "v": return .v
        case "w": return .w
        case "x": return .x
        case "y": return .y
        case "z": return .z
        case "0": return .zero
        case "1": return .one
        case "2": return .two
        case "3": return .three
        case "4": return .four
        case "5": return .five
        case "6": return .six
        case "7": return .seven
        case "8": return .eight
        case "9": return .nine
        case "+": return .plus
        case "-": return .minus
        case "=": return .equal
        case "\\": return .backslash
        case "`": return .grave
        case ",": return .comma
        case ".": return .period
        case "/": return .slash
        case ";": return .semicolon
        case "[": return .leftBracket
        case "]": return .rightBracket
        default:
            return nil
        }
    }
}

// MARK: - KeyModifiers

struct KeyModifiers: OptionSet, Codable, Hashable, Sendable {
    let rawValue: Int

    static let control = KeyModifiers(rawValue: 1 << 0)
    static let option  = KeyModifiers(rawValue: 1 << 1)
    static let shift   = KeyModifiers(rawValue: 1 << 2)
    static let command = KeyModifiers(rawValue: 1 << 3)

    init(rawValue: Int) {
        self.rawValue = rawValue
    }

    init(nsFlags: NSEvent.ModifierFlags) {
        var value: KeyModifiers = []
        if nsFlags.contains(.control) { value.insert(.control) }
        if nsFlags.contains(.option) { value.insert(.option) }
        if nsFlags.contains(.shift) { value.insert(.shift) }
        if nsFlags.contains(.command) { value.insert(.command) }
        self = value
    }

    var displaySymbols: String {
        var s = ""
        if contains(.control) { s += "⌃" }
        if contains(.option) { s += "⌥" }
        if contains(.shift) { s += "⇧" }
        if contains(.command) { s += "⌘" }
        return s
    }

    var swiftUIEventModifiers: EventModifiers {
        var result: EventModifiers = []
        if contains(.control) { result.insert(.control) }
        if contains(.option) { result.insert(.option) }
        if contains(.shift) { result.insert(.shift) }
        if contains(.command) { result.insert(.command) }
        return result
    }
}

// MARK: - KeyShortcut

struct KeyShortcut: Codable, Hashable, Sendable {
    let key: KeyCode
    let modifiers: KeyModifiers

    init(key: KeyCode, modifiers: KeyModifiers = []) {
        self.key = key
        self.modifiers = modifiers
    }

    var displayString: String {
        "\(modifiers.displaySymbols)\(key.displaySymbol)"
    }

    var swiftUIKeyboardShortcut: KeyboardShortcut {
        KeyboardShortcut(key.swiftUIKeyEquivalent, modifiers: modifiers.swiftUIEventModifiers)
    }

    /// Global shortcuts must include Command or Control, be a function key,
    /// or combine Option with a navigation/action key (to protect macOS Option+letter typing).
    var isValidGlobalShortcut: Bool {
        if modifiers.contains(.command) || modifiers.contains(.control) {
            return true
        }
        if key.isFunctionKey {
            return true
        }
        if modifiers.contains(.option) && key.isNavigationOrActionKey {
            return true
        }
        return false
    }
}

// MARK: - KeyShortcutOverride

enum KeyShortcutOverride: Codable, Equatable, Sendable {
    case custom(KeyShortcut)
    case unbound
}

// MARK: - ShortcutCategory

enum ShortcutCategory: String, CaseIterable, Identifiable, Sendable {
    case navigation
    case git
    case diff
    case view
    case runAndTerminal

    var id: String { rawValue }

    var title: String {
        switch self {
        case .navigation: return "导航与搜索"
        case .git: return "Git 与版本控制"
        case .diff: return "编辑器与 Diff"
        case .view: return "视图与工具窗口"
        case .runAndTerminal: return "运行与终端"
        }
    }

    var systemImage: String {
        switch self {
        case .navigation: return "magnifyingglass"
        case .git: return "arrow.triangle.branch"
        case .diff: return "doc.text.magnifyingglass"
        case .view: return "rectangle.3.group"
        case .runAndTerminal: return "play.square"
        }
    }
}

// MARK: - ShortcutAction

enum ShortcutAction: String, CaseIterable, Identifiable, Codable, Sendable {
    // Navigation & Search
    case findAction = "nav.findAction"
    case switchRepo = "nav.switchRepo"
    case searchFiles = "nav.searchFiles"
    case searchLog = "nav.searchLog"
    case openRepo = "nav.openRepo"
    case openSettings = "nav.openSettings"
    case openKeymap = "nav.openKeymap"

    // Git & Version Control
    case focusCommit = "git.focusCommit"
    case commit = "git.commit"
    case commitAndPush = "git.commitAndPush"
    case push = "git.push"
    case pull = "git.pull"
    case fetch = "git.fetch"
    case branches = "git.branches"
    case rollbackFile = "git.rollbackFile"
    case refresh = "git.refresh"
    case toggleAmend = "git.toggleAmend"
    case generateCommitMessage = "git.generateCommitMessage"

    // Diff & Editor
    case findInFile = "diff.findInFile"
    case saveDiff = "diff.save"
    case nextHunk = "diff.nextHunk"
    case prevHunk = "diff.prevHunk"
    case nextFile = "diff.nextFile"
    case prevFile = "diff.prevFile"
    case cycleDiffMode = "diff.cycleMode"
    case openExternalEditor = "diff.openExternal"
    case revealInFinder = "diff.revealInFinder"
    case copyAbsolutePath = "diff.copyAbsolutePath"

    // View & Tool Windows
    case newWindow = "view.newWindow"
    case closeWindow = "view.closeWindow"
    case closeActivePanel = "view.closeActivePanel"
    case toggleGitLog = "view.toggleGitLog"
    case toggleTerminal = "view.toggleTerminal"
    case increaseFontSize = "view.increaseFontSize"
    case decreaseFontSize = "view.decreaseFontSize"
    case resetFontSize = "view.resetFontSize"
    case resetLayout = "view.resetLayout"

    // Run & Terminal
    case runSelected = "run.runSelected"
    case stopSelected = "run.stopSelected"
    case editRunConfigurations = "run.editConfigurations"
    case newTerminalTab = "terminal.newTab"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .findAction: return "查找操作 / 命令面板"
        case .switchRepo: return "快速切换仓库"
        case .searchFiles: return "全局搜索 (搜索文件)"
        case .searchLog: return "搜索 Git 提交日志"
        case .openRepo: return "添加 Git 仓库..."
        case .openSettings: return "打开设置..."
        case .openKeymap: return "快捷键设置 (Keymap)"
        case .focusCommit: return "聚焦提交信息 (Commit)"
        case .commit: return "执行提交 (Commit)"
        case .commitAndPush: return "提交并推送 (Commit & Push)"
        case .push: return "推送 (Push)"
        case .pull: return "拉取 / 更新项目 (Pull)"
        case .fetch: return "获取远程更新 (Fetch)"
        case .branches: return "切换 / 新建分支 (Branches)"
        case .rollbackFile: return "回滚当前文件更改 (Rollback)"
        case .refresh: return "刷新当前仓库"
        case .toggleAmend: return "切换 Amend 模式"
        case .generateCommitMessage: return "生成提交信息"
        case .findInFile: return "文件内搜索 (Find)"
        case .saveDiff: return "保存当前编辑器修改"
        case .nextHunk: return "下一个差异块"
        case .prevHunk: return "上一个差异块"
        case .nextFile: return "下一个变更文件"
        case .prevFile: return "上一个变更文件"
        case .cycleDiffMode: return "切换 Diff 显示模式"
        case .openExternalEditor: return "在外部编辑器中打开"
        case .revealInFinder: return "在 Finder 中显示"
        case .copyAbsolutePath: return "复制文件绝对路径"
        case .newWindow: return "新建窗口"
        case .closeWindow: return "关闭当前窗口"
        case .closeActivePanel: return "关闭当前标签页 / 面板"
        case .toggleGitLog: return "显示/隐藏 Git 日志"
        case .toggleTerminal: return "显示/隐藏底部终端"
        case .increaseFontSize: return "放大代码字号"
        case .decreaseFontSize: return "缩小代码字号"
        case .resetFontSize: return "重置代码字号"
        case .resetLayout: return "重置默认窗口布局"
        case .runSelected: return "运行 / 重新运行当前配置"
        case .stopSelected: return "停止运行"
        case .editRunConfigurations: return "编辑运行配置..."
        case .newTerminalTab: return "新建终端标签页"
        }
    }

    var category: ShortcutCategory {
        switch self {
        case .findAction, .switchRepo, .searchFiles, .searchLog, .openRepo, .openSettings, .openKeymap:
            return .navigation
        case .focusCommit, .commit, .commitAndPush, .push, .pull, .fetch, .branches, .rollbackFile, .refresh, .toggleAmend, .generateCommitMessage:
            return .git
        case .findInFile, .saveDiff, .nextHunk, .prevHunk, .nextFile, .prevFile, .cycleDiffMode, .openExternalEditor, .revealInFinder, .copyAbsolutePath:
            return .diff
        case .newWindow, .closeWindow, .closeActivePanel, .toggleGitLog, .toggleTerminal, .increaseFontSize, .decreaseFontSize, .resetFontSize, .resetLayout:
            return .view
        case .runSelected, .stopSelected, .editRunConfigurations, .newTerminalTab:
            return .runAndTerminal
        }
    }

    var systemImage: String {
        switch self {
        case .findAction: return "command"
        case .switchRepo: return "folder.badge.gearshape"
        case .searchFiles: return "magnifyingglass"
        case .searchLog: return "magnifyingglass"
        case .openRepo: return "folder.badge.plus"
        case .openSettings: return "gearshape"
        case .openKeymap: return "keyboard"
        case .focusCommit: return "square.and.pencil"
        case .commit: return "checkmark.circle"
        case .commitAndPush: return "arrow.up.circle.fill"
        case .push: return "arrow.up"
        case .pull: return "arrow.down"
        case .fetch: return "arrow.triangle.2.circlepath"
        case .branches: return "arrow.triangle.branch"
        case .rollbackFile: return "arrow.uturn.backward"
        case .refresh: return "arrow.clockwise"
        case .toggleAmend: return "pencil.and.outline"
        case .generateCommitMessage: return "sparkles"
        case .findInFile: return "doc.text.magnifyingglass"
        case .saveDiff: return "square.and.arrow.down"
        case .nextHunk: return "chevron.down"
        case .prevHunk: return "chevron.up"
        case .nextFile: return "arrow.down.doc"
        case .prevFile: return "arrow.up.doc"
        case .cycleDiffMode: return "rectangle.split.2x1"
        case .openExternalEditor: return "arrow.up.forward.app"
        case .revealInFinder: return "folder"
        case .copyAbsolutePath: return "doc.on.doc"
        case .newWindow: return "macwindow.badge.plus"
        case .closeWindow: return "xmark.rectangle"
        case .closeActivePanel: return "xmark.square"
        case .toggleGitLog: return "rectangle.bottomthird.inset.filled"
        case .toggleTerminal: return "terminal"
        case .increaseFontSize: return "plus.magnifyingglass"
        case .decreaseFontSize: return "minus.magnifyingglass"
        case .resetFontSize: return "textformat.size"
        case .resetLayout: return "rectangle.3.group"
        case .runSelected: return "play.fill"
        case .stopSelected: return "stop.fill"
        case .editRunConfigurations: return "slider.horizontal.3"
        case .newTerminalTab: return "plus.rectangle.on.rectangle"
        }
    }

    var defaultShortcut: KeyShortcut? {
        switch self {
        case .findAction:
            return KeyShortcut(key: .a, modifiers: [.command, .shift])
        case .switchRepo:
            return KeyShortcut(key: .backslash, modifiers: [.command])
        case .searchFiles:
            return KeyShortcut(key: .f, modifiers: [.command, .shift])
        case .searchLog:
            return KeyShortcut(key: .f, modifiers: [.option, .command])
        case .openRepo:
            return KeyShortcut(key: .o, modifiers: [.command])
        case .openSettings:
            return KeyShortcut(key: .comma, modifiers: [.command])
        case .openKeymap:
            return KeyShortcut(key: .comma, modifiers: [.option, .command])
        case .focusCommit:
            return KeyShortcut(key: .k, modifiers: [.command])
        case .commit:
            return KeyShortcut(key: .return, modifiers: [.command])
        case .commitAndPush:
            return KeyShortcut(key: .return, modifiers: [.command, .shift])
        case .push:
            return KeyShortcut(key: .k, modifiers: [.command, .shift])
        case .pull:
            return KeyShortcut(key: .t, modifiers: [.command])
        case .fetch:
            return KeyShortcut(key: .t, modifiers: [.option, .command])
        case .branches:
            return KeyShortcut(key: .b, modifiers: [.control, .shift])
        case .rollbackFile:
            return KeyShortcut(key: .z, modifiers: [.option, .command])
        case .refresh:
            return KeyShortcut(key: .r, modifiers: [.command])
        case .toggleAmend:
            return KeyShortcut(key: .a, modifiers: [.control, .option])
        case .generateCommitMessage:
            return KeyShortcut(key: .g, modifiers: [.option, .command])
        case .findInFile:
            return KeyShortcut(key: .f, modifiers: [.command])
        case .saveDiff:
            return KeyShortcut(key: .s, modifiers: [.command])
        case .nextHunk:
            return KeyShortcut(key: .downArrow, modifiers: [.option])
        case .prevHunk:
            return KeyShortcut(key: .upArrow, modifiers: [.option])
        case .nextFile:
            return KeyShortcut(key: .downArrow, modifiers: [.control, .command])
        case .prevFile:
            return KeyShortcut(key: .upArrow, modifiers: [.control, .command])
        case .cycleDiffMode:
            return KeyShortcut(key: .d, modifiers: [.command, .shift])
        case .openExternalEditor:
            return KeyShortcut(key: .o, modifiers: [.option, .command])
        case .revealInFinder:
            return KeyShortcut(key: .r, modifiers: [.option, .command])
        case .copyAbsolutePath:
            return KeyShortcut(key: .c, modifiers: [.option, .command])
        case .newWindow:
            return KeyShortcut(key: .n, modifiers: [.command])
        case .closeWindow:
            return KeyShortcut(key: .w, modifiers: [.command, .shift])
        case .closeActivePanel:
            return KeyShortcut(key: .w, modifiers: [.command])
        case .toggleGitLog:
            return KeyShortcut(key: .j, modifiers: [.command])
        case .toggleTerminal:
            return KeyShortcut(key: .grave, modifiers: [.control])
        case .increaseFontSize:
            return KeyShortcut(key: .plus, modifiers: [.command])
        case .decreaseFontSize:
            return KeyShortcut(key: .minus, modifiers: [.command])
        case .resetFontSize:
            return KeyShortcut(key: .zero, modifiers: [.command])
        case .resetLayout:
            return nil
        case .runSelected:
            return KeyShortcut(key: .r, modifiers: [.control])
        case .stopSelected:
            return KeyShortcut(key: .r, modifiers: [.control, .shift])
        case .editRunConfigurations:
            return KeyShortcut(key: .r, modifiers: [.control, .option])
        case .newTerminalTab:
            return KeyShortcut(key: .t, modifiers: [.control, .shift])
        }
    }

    var ideaHint: String? {
        switch self {
        case .findAction: return "IDEA: Find Action (⌘⇧A / ⇧⇧)"
        case .switchRepo: return "快速切换仓库 / Worktree"
        case .searchFiles: return "VS Code: 全局搜索 (⇧⌘F)"
        case .searchLog: return "搜索 Git 提交历史日志"
        case .openRepo: return "IDEA: Open..."
        case .openSettings: return "IDEA: Settings..."
        case .openKeymap: return "IDEA: Keymap"
        case .focusCommit: return "IDEA: Commit (⌘K)"
        case .commit: return "IDEA: Commit Changes (⌘⏎)"
        case .commitAndPush: return "IDEA: Commit and Push (⌘⇧⏎)"
        case .push: return "IDEA: Push (⌘⇧K)"
        case .pull: return "IDEA: Update Project (⌘T)"
        case .fetch: return "IDEA: Fetch"
        case .branches: return "IDEA: Git Branches"
        case .rollbackFile: return "IDEA: Rollback (⌥⌘Z)"
        case .refresh: return "IDEA: Reload / Refresh"
        case .toggleAmend: return "切换修正最近一次提交"
        case .generateCommitMessage: return "根据已勾选的变更生成 Git 提交信息"
        case .findInFile: return "VS Code: 文件内搜索 (⌘F)"
        case .saveDiff: return "IDEA: Save All (⌘S)"
        case .nextHunk: return "IDEA: Next Change"
        case .prevHunk: return "IDEA: Previous Change"
        case .nextFile: return "切换下一个变更文件"
        case .prevFile: return "切换上一个变更文件"
        case .cycleDiffMode: return "并排 / 单栏 / 仅源码"
        case .openExternalEditor: return "用默认外部编辑器打开"
        case .revealInFinder: return "在 Finder 中定位当前文件"
        case .copyAbsolutePath: return "复制当前选中或打开文件的绝对路径 (⌥⌘C)"
        case .newWindow: return "打开新窗口以并行操作多个项目 (⌘N)"
        case .closeWindow: return "关闭当前 VibeGit 窗口 (⇧⌘W)"
        case .closeActivePanel: return "关闭当前 Diff、源码标签页或终端窗口（不关闭应用）"
        case .toggleGitLog: return "IDEA: Git Tool Window"
        case .toggleTerminal: return "IDEA: Terminal Tool Window"
        case .increaseFontSize: return "放大编辑器与 Diff 字号"
        case .decreaseFontSize: return "缩小编辑器与 Diff 字号"
        case .resetFontSize: return "重置编辑器字号"
        case .resetLayout: return "恢复各分栏默认宽度比例"
        case .runSelected: return "IDEA: Run (⌃R)"
        case .stopSelected: return "IDEA: Stop"
        case .editRunConfigurations: return "IDEA: Edit Configurations"
        case .newTerminalTab: return "IDEA: New Terminal Tab"
        }
    }

    var keywords: [String] {
        switch self {
        case .findAction: return ["find", "action", "command", "palette", "search", "命令", "查找", "操作", "面板"]
        case .switchRepo: return ["repo", "repository", "worktree", "switch", "仓库", "切换"]
        case .searchFiles: return ["search", "find", "files", "global", "project", "grep", "全局搜索", "搜索", "文件"]
        case .searchLog: return ["log", "search", "grep", "history", "commit", "日志", "搜索", "历史"]
        case .openRepo: return ["open", "add", "repo", "folder", "添加", "打开", "仓库"]
        case .openSettings: return ["settings", "preferences", "config", "设置", "偏好"]
        case .openKeymap: return ["keymap", "shortcut", "hotkey", "快捷键", "键位"]
        case .focusCommit: return ["commit", "message", "focus", "提交", "聚焦"]
        case .commit: return ["commit", "提交"]
        case .commitAndPush: return ["commit", "push", "提交并推送"]
        case .push: return ["push", "remote", "推送"]
        case .pull: return ["pull", "update", "fetch", "拉取", "更新"]
        case .fetch: return ["fetch", "remote", "获取", "远程"]
        case .branches: return ["branch", "checkout", "merge", "分支", "切换"]
        case .rollbackFile: return ["rollback", "revert", "discard", "回滚", "撤销", "丢弃"]
        case .refresh: return ["refresh", "reload", "status", "刷新"]
        case .toggleAmend: return ["amend", "修正", "修改提交"]
        case .generateCommitMessage: return ["agent", "ai", "generate", "commit", "message", "生成", "提交信息"]
        case .findInFile: return ["find", "search", "file", "in-file", "replace", "文件内搜索", "查找", "替换"]
        case .saveDiff: return ["save", "editor", "保存", "修改"]
        case .nextHunk: return ["next", "hunk", "diff", "change", "下一个", "差异块"]
        case .prevHunk: return ["prev", "previous", "hunk", "diff", "change", "上一个", "差异块"]
        case .nextFile: return ["next", "file", "下一个", "文件"]
        case .prevFile: return ["prev", "previous", "file", "上一个", "文件"]
        case .cycleDiffMode: return ["diff", "mode", "side", "unified", "source", "模式", "并排", "单栏"]
        case .openExternalEditor: return ["external", "editor", "open", "ide", "外部", "编辑器"]
        case .revealInFinder: return ["finder", "reveal", "show", "定位", "显示"]
        case .copyAbsolutePath: return ["copy", "path", "absolute", "full", "file", "复制", "路径", "绝对路径", "文件"]
        case .newWindow: return ["new", "window", "multi", "project", "workspace", "新建", "窗口", "多窗口", "多项目"]
        case .closeWindow: return ["close", "window", "关闭", "窗口"]
        case .closeActivePanel: return ["close", "tab", "panel", "diff", "editor", "terminal", "window", "关闭", "标签页", "面板", "终端", "源码"]
        case .toggleGitLog: return ["git", "log", "panel", "日志", "底栏"]
        case .toggleTerminal: return ["terminal", "shell", "console", "终端", "命令行"]
        case .increaseFontSize: return ["font", "zoom", "in", "increase", "放大", "字号"]
        case .decreaseFontSize: return ["font", "zoom", "out", "decrease", "缩小", "字号"]
        case .resetFontSize: return ["font", "reset", "字号", "重置"]
        case .resetLayout: return ["layout", "reset", "split", "布局", "重置"]
        case .runSelected: return ["run", "rerun", "start", "execute", "运行", "启动"]
        case .stopSelected: return ["stop", "kill", "terminate", "停止"]
        case .editRunConfigurations: return ["run", "configuration", "edit", "运行配置", "编辑"]
        case .newTerminalTab: return ["terminal", "tab", "new", "终端", "标签页", "新建"]
        }
    }
}

// MARK: - SwiftUI View Helper

extension View {
    @ViewBuilder
    func optionalKeyboardShortcut(_ shortcut: KeyShortcut?) -> some View {
        if let kb = shortcut?.swiftUIKeyboardShortcut {
            self.keyboardShortcut(kb)
        } else {
            self
        }
    }
}

// MARK: - AppSettingsTab

enum AppSettingsTab: String, CaseIterable, Identifiable, Sendable {
    case general
    case keymap
    case agent
    case prompts

    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: return "通用与外观"
        case .keymap: return "快捷键"
        case .agent: return "Agent 集成"
        case .prompts: return "提示词管理"
        }
    }

    var systemImage: String {
        switch self {
        case .general: return "slider.horizontal.3"
        case .keymap: return "keyboard"
        case .agent: return "terminal"
        case .prompts: return "text.bubble"
        }
    }
}
