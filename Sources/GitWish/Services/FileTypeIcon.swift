import SwiftUI

enum SyntaxLanguage: String, Equatable, Sendable, CaseIterable {
    case swift
    case javascript
    case typescript
    case python
    case rust
    case go
    case cFamily
    case javaKotlin
    case json
    case yaml
    case markdown
    case shell
    case htmlXml
    case css
    case sql
    case plain

    var displayName: String {
        switch self {
        case .swift: return "Swift"
        case .javascript: return "JavaScript"
        case .typescript: return "TypeScript"
        case .python: return "Python"
        case .rust: return "Rust"
        case .go: return "Go"
        case .cFamily: return "C/C++"
        case .javaKotlin: return "Java/Kotlin"
        case .json: return "JSON"
        case .yaml: return "YAML"
        case .markdown: return "Markdown"
        case .shell: return "Shell"
        case .htmlXml: return "HTML/XML"
        case .css: return "CSS"
        case .sql: return "SQL"
        case .plain: return "Plain Text"
        }
    }
}

enum FileTypeColor: Equatable, Sendable {
    case orange
    case blue
    case yellow
    case green
    case purple
    case pink
    case cyan
    case teal
    case red
    case indigo
    case gray
    case secondary

    var swiftUIColor: Color {
        switch self {
        case .orange: return .orange
        case .blue: return .blue
        case .yellow: return .yellow
        case .green: return .green
        case .purple: return .purple
        case .pink: return .pink
        case .cyan: return .cyan
        case .teal: return .teal
        case .red: return .red
        case .indigo: return .indigo
        case .gray: return .gray
        case .secondary: return .secondary
        }
    }
}

struct FileTypeDescriptor: Equatable, Sendable {
    let symbolName: String
    let color: FileTypeColor
    let language: SyntaxLanguage
    let typeLabel: String
}

enum FileTypeIcon {
    static func descriptor(for path: String) -> FileTypeDescriptor {
        let url = URL(fileURLWithPath: path)
        let fileName = url.lastPathComponent.lowercased()
        let ext = url.pathExtension.lowercased()

        if let exact = exactFilenameDescriptor(fileName) {
            return exact
        }
        return extensionDescriptor(ext)
    }

    private static func exactFilenameDescriptor(_ fileName: String) -> FileTypeDescriptor? {
        if fileName == ".env" || fileName.hasPrefix(".env.") {
            return FileTypeDescriptor(symbolName: "key.fill", color: .yellow, language: .shell, typeLabel: "Environment Config")
        }

        switch fileName {
        case "package.swift":
            return FileTypeDescriptor(symbolName: "swift", color: .orange, language: .swift, typeLabel: "Swift Package")
        case "dockerfile", "containerfile":
            return FileTypeDescriptor(symbolName: "shippingbox.fill", color: .cyan, language: .shell, typeLabel: "Dockerfile")
        case "makefile", "cmakelists.txt":
            return FileTypeDescriptor(symbolName: "hammer.fill", color: .gray, language: .shell, typeLabel: "Build Script")
        case ".gitignore", ".gitattributes", ".gitmodules":
            return FileTypeDescriptor(symbolName: "arrow.triangle.branch", color: .orange, language: .plain, typeLabel: "Git Config")
        case "readme.md":
            return FileTypeDescriptor(symbolName: "doc.richtext.fill", color: .blue, language: .markdown, typeLabel: "README")
        case "license", "license.md", "license.txt":
            return FileTypeDescriptor(symbolName: "checkmark.seal.fill", color: .secondary, language: .plain, typeLabel: "License")
        case "package.json", "tsconfig.json":
            return FileTypeDescriptor(symbolName: "curlybraces", color: .yellow, language: .json, typeLabel: "JSON Config")
        case "package-lock.json", "pnpm-lock.yaml", "yarn.lock", "cargo.lock", "podfile.lock", "go.sum":
            return FileTypeDescriptor(symbolName: "lock.doc.fill", color: .gray, language: .plain, typeLabel: "Lockfile")
        case "cargo.toml", "pyproject.toml":
            return FileTypeDescriptor(symbolName: "gearshape.fill", color: .orange, language: .yaml, typeLabel: "TOML Manifest")
        case "podfile", "gemfile":
            return FileTypeDescriptor(symbolName: "diamond.fill", color: .red, language: .plain, typeLabel: "Dependency Manifest")
        case "go.mod":
            return FileTypeDescriptor(symbolName: "cube.fill", color: .cyan, language: .go, typeLabel: "Go Module")
        case "build.gradle", "build.gradle.kts", "pom.xml":
            return FileTypeDescriptor(symbolName: "wrench.and.screwdriver.fill", color: .teal, language: fileName.hasSuffix(".xml") ? .htmlXml : .javaKotlin, typeLabel: "Build Manifest")
        default:
            return nil
        }
    }

    private static func extensionDescriptor(_ ext: String) -> FileTypeDescriptor {
        switch ext {
        case "swift":
            return FileTypeDescriptor(symbolName: "swift", color: .orange, language: .swift, typeLabel: "Swift")
        case "js", "jsx", "mjs", "cjs":
            return FileTypeDescriptor(symbolName: "curlybraces", color: .yellow, language: .javascript, typeLabel: "JavaScript")
        case "ts", "tsx", "mts", "cts":
            return FileTypeDescriptor(symbolName: "t.square.fill", color: .blue, language: .typescript, typeLabel: "TypeScript")
        case "py", "pyi", "pyw":
            return FileTypeDescriptor(symbolName: "chevron.left.forwardslash.chevron.right", color: .green, language: .python, typeLabel: "Python")
        case "rs":
            return FileTypeDescriptor(symbolName: "gearshape.2.fill", color: .orange, language: .rust, typeLabel: "Rust")
        case "go":
            return FileTypeDescriptor(symbolName: "cube.fill", color: .cyan, language: .go, typeLabel: "Go")
        case "c", "h", "cpp", "cc", "cxx", "hpp", "hh", "m", "mm":
            return FileTypeDescriptor(symbolName: "c.square.fill", color: .indigo, language: .cFamily, typeLabel: "C / C++ / ObjC")
        case "java", "kt", "kts":
            return FileTypeDescriptor(symbolName: "cup.and.saucer.fill", color: .red, language: .javaKotlin, typeLabel: "Java / Kotlin")
        case "html", "htm", "xml", "svg", "plist", "xib", "storyboard", "entitlements":
            return FileTypeDescriptor(symbolName: "chevron.left.slash.chevron.right", color: .pink, language: .htmlXml, typeLabel: "HTML / XML")
        case "css", "scss", "sass", "less":
            return FileTypeDescriptor(symbolName: "paintbrush.fill", color: .purple, language: .css, typeLabel: "Stylesheet")
        case "json", "jsonc", "json5":
            return FileTypeDescriptor(symbolName: "curlybraces.square.fill", color: .yellow, language: .json, typeLabel: "JSON")
        case "yml", "yaml":
            return FileTypeDescriptor(symbolName: "list.bullet.indent", color: .purple, language: .yaml, typeLabel: "YAML")
        case "toml", "ini", "conf", "cfg":
            return FileTypeDescriptor(symbolName: "slider.horizontal.3", color: .gray, language: .yaml, typeLabel: "Config")
        case "md", "markdown", "mdx":
            return FileTypeDescriptor(symbolName: "doc.richtext", color: .blue, language: .markdown, typeLabel: "Markdown")
        case "txt", "log", "rtf":
            return FileTypeDescriptor(symbolName: "doc.text", color: .secondary, language: .plain, typeLabel: "Text")
        case "sh", "zsh", "bash", "fish":
            return FileTypeDescriptor(symbolName: "terminal.fill", color: .green, language: .shell, typeLabel: "Shell Script")
        case "sql":
            return FileTypeDescriptor(symbolName: "cylinder.split.1x2.fill", color: .teal, language: .sql, typeLabel: "SQL")
        case "png", "jpg", "jpeg", "gif", "webp", "icns", "ico":
            return FileTypeDescriptor(symbolName: "photo.fill", color: .teal, language: .plain, typeLabel: "Image")
        case "pdf":
            return FileTypeDescriptor(symbolName: "doc.fill", color: .red, language: .plain, typeLabel: "PDF")
        case "zip", "tar", "gz", "tgz", "bz2", "xz", "dmg", "pkg", "dylib", "a", "o":
            return FileTypeDescriptor(symbolName: "archivebox.fill", color: .gray, language: .plain, typeLabel: "Binary / Archive")
        case "lock":
            return FileTypeDescriptor(symbolName: "lock.doc.fill", color: .gray, language: .plain, typeLabel: "Lockfile")
        default:
            return FileTypeDescriptor(symbolName: "doc", color: .secondary, language: .plain, typeLabel: "File")
        }
    }
}

struct FileIconView: View {
    let path: String

    var body: some View {
        let desc = FileTypeIcon.descriptor(for: path)
        Image(systemName: desc.symbolName)
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(desc.color.swiftUIColor)
            .frame(width: 14, height: 14)
            .help(desc.typeLabel)
    }
}
