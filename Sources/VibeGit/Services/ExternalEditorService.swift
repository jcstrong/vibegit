import Foundation
import AppKit

struct ExternalEditor: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let appURL: URL? // nil means macOS system default application
    let systemImage: String

    static let systemDefault = ExternalEditor(
        id: "system-default",
        name: "系统默认应用",
        appURL: nil,
        systemImage: "arrow.up.forward.app"
    )
}

@MainActor
enum ExternalEditorService {
    private static let defaultEditorKey = "vibegit.defaultExternalEditorID"
    private static let doubleClickExternalKey = "vibegit.doubleClickOpensExternal"

    private struct Candidate {
        let id: String
        let name: String
        let bundleIDs: [String]
        let fallbackPaths: [String]
        let systemImage: String
    }

    private static let candidates: [Candidate] = [
        Candidate(
            id: "cursor",
            name: "Cursor",
            bundleIDs: ["com.todesktop.230313mzl4w4u92"],
            fallbackPaths: ["/Applications/Cursor.app"],
            systemImage: "chevron.left.forwardslash.chevron.right"
        ),
        Candidate(
            id: "vscode",
            name: "Visual Studio Code",
            bundleIDs: ["com.microsoft.VSCode", "com.microsoft.VSCodeInsiders"],
            fallbackPaths: ["/Applications/Visual Studio Code.app", "/Applications/Visual Studio Code - Insiders.app"],
            systemImage: "chevron.left.forwardslash.chevron.right"
        ),
        Candidate(
            id: "zed",
            name: "Zed",
            bundleIDs: ["dev.zed.Zed", "dev.zed.Zed-Preview"],
            fallbackPaths: ["/Applications/Zed.app"],
            systemImage: "bolt.horizontal.fill"
        ),
        Candidate(
            id: "intellij",
            name: "IntelliJ IDEA",
            bundleIDs: ["com.jetbrains.intellij", "com.jetbrains.intellij.ce"],
            fallbackPaths: ["/Applications/IntelliJ IDEA.app", "/Applications/IntelliJ IDEA CE.app"],
            systemImage: "hammer"
        ),
        Candidate(
            id: "goland",
            name: "GoLand",
            bundleIDs: ["com.jetbrains.goland"],
            fallbackPaths: ["/Applications/GoLand.app"],
            systemImage: "hammer"
        ),
        Candidate(
            id: "webstorm",
            name: "WebStorm",
            bundleIDs: ["com.jetbrains.WebStorm"],
            fallbackPaths: ["/Applications/WebStorm.app"],
            systemImage: "hammer"
        ),
        Candidate(
            id: "xcode",
            name: "Xcode",
            bundleIDs: ["com.apple.dt.Xcode"],
            fallbackPaths: ["/Applications/Xcode.app"],
            systemImage: "wrench.and.screwdriver"
        ),
        Candidate(
            id: "sublime",
            name: "Sublime Text",
            bundleIDs: ["com.sublimetext.4", "com.sublimetext.3"],
            fallbackPaths: ["/Applications/Sublime Text.app"],
            systemImage: "doc.plaintext"
        )
    ]

    static func installedEditors() -> [ExternalEditor] {
        let workspace = NSWorkspace.shared
        let fm = FileManager.default
        var found: [ExternalEditor] = []

        for candidate in candidates {
            var resolvedURL: URL?
            for bundleID in candidate.bundleIDs {
                if let url = workspace.urlForApplication(withBundleIdentifier: bundleID) {
                    resolvedURL = url
                    break
                }
            }
            if resolvedURL == nil {
                for path in candidate.fallbackPaths where fm.fileExists(atPath: path) {
                    resolvedURL = URL(fileURLWithPath: path)
                    break
                }
            }
            if let appURL = resolvedURL {
                found.append(ExternalEditor(
                    id: candidate.id,
                    name: candidate.name,
                    appURL: appURL,
                    systemImage: candidate.systemImage
                ))
            }
        }

        found.append(.systemDefault)
        return found
    }

    static var defaultEditorID: String {
        get {
            UserDefaults.standard.string(forKey: defaultEditorKey) ?? ExternalEditor.systemDefault.id
        }
        set {
            UserDefaults.standard.set(newValue, forKey: defaultEditorKey)
        }
    }

    static var doubleClickOpensExternal: Bool {
        get {
            UserDefaults.standard.bool(forKey: doubleClickExternalKey)
        }
        set {
            UserDefaults.standard.set(newValue, forKey: doubleClickExternalKey)
        }
    }

    static func resolvedDefaultEditor(from editors: [ExternalEditor]? = nil) -> ExternalEditor {
        let list = editors ?? installedEditors()
        let savedID = defaultEditorID
        if let match = list.first(where: { $0.id == savedID }) {
            return match
        }
        // Prefer first detected IDE over system default if user hasn't picked one yet
        if savedID == ExternalEditor.systemDefault.id {
            return .systemDefault
        }
        return list.first ?? .systemDefault
    }

    @discardableResult
    static func open(fileURL: URL, with editor: ExternalEditor? = nil) -> String? {
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            return "文件在当前工作区已不存在：\(fileURL.lastPathComponent)"
        }

        let targetEditor = editor ?? resolvedDefaultEditor()
        if let appURL = targetEditor.appURL {
            let config = NSWorkspace.OpenConfiguration()
            config.activates = true
            NSWorkspace.shared.open([fileURL], withApplicationAt: appURL, configuration: config)
        } else {
            NSWorkspace.shared.open(fileURL)
        }
        return nil
    }

    @discardableResult
    static func revealInFinder(fileURL: URL) -> String? {
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            return "文件在当前工作区已不存在：\(fileURL.lastPathComponent)"
        }
        NSWorkspace.shared.activateFileViewerSelecting([fileURL])
        return nil
    }

    static func copyRelativePath(_ relativePath: String) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(relativePath, forType: .string)
    }
}
