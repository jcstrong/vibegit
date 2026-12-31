import Foundation
import AppKit

enum SyntaxTokenKind: Equatable, Sendable {
    case keyword
    case string
    case number
    case comment
    case markComment
    case preprocessor
    case attribute
    case typeDeclaration
    case funcDeclaration
    case systemType
    case typeReference
    case functionOrProperty
    case url
    case heading
}

struct SyntaxToken: Equatable, Sendable {
    let range: NSRange
    let kind: SyntaxTokenKind
}

private struct CompiledRegex: @unchecked Sendable {
    let regex: NSRegularExpression

    init(_ pattern: String, options: NSRegularExpression.Options = []) {
        self.regex = try! NSRegularExpression(pattern: pattern, options: options)
    }

    func rawMatches(in text: String) -> [NSTextCheckingResult] {
        let fullRange = NSRange(location: 0, length: (text as NSString).length)
        return regex.matches(in: text, options: [], range: fullRange)
    }
}

/// Compact bitmap tracking UTF-16 ranges already claimed by higher-priority tokens
/// (such as comments and string literals) so inner words are never mis-highlighted.
private struct OccupiedMask {
    private var occupied: [Bool]

    init(length: Int) {
        self.occupied = Array(repeating: false, count: max(0, length))
    }

    func isFree(_ range: NSRange) -> Bool {
        let start = range.location
        let end = NSMaxRange(range)
        guard start >= 0, end <= occupied.count, start < end else { return false }
        for i in start..<end where occupied[i] {
            return false
        }
        return true
    }

    mutating func claim(_ range: NSRange) {
        let start = max(0, range.location)
        let end = min(occupied.count, NSMaxRange(range))
        guard start < end else { return }
        for i in start..<end {
            occupied[i] = true
        }
    }
}

enum SyntaxHighlighter {
    /// Skip syntax coloring for files larger than 250 KB to keep memory flat.
    static let maxHighlightBytes = 250_000

    // MARK: - Combined Comment + String Lexers (Single Pass Prevents Cross-Contamination)

    /// C-style comments (`//`, `/* */`) + double/single quoted strings (including Swift triple-quote `"""..."""`)
    private static let cStyleCommentAndString = CompiledRegex(
        #"(//[^\n]*|/\*[\s\S]*?\*/)|("""[\s\S]*?"""|"(?:\\.|[^"\\\n])*"|'(?:\\.|[^'\\\n])*')"#
    )

    /// JS/TS/Go comments + double/single/backtick strings
    private static let jsStyleCommentAndString = CompiledRegex(
        #"(//[^\n]*|/\*[\s\S]*?\*/)|(`(?:\\.|[^`\\])*`|"(?:\\.|[^"\\\n])*"|'(?:\\.|[^'\\\n])*')"#
    )

    /// Hash comments (`#`) + triple/double/single strings (Python / Shell / YAML)
    private static let hashCommentAndString = CompiledRegex(
        #"(#[^\n]*)|("""[\s\S]*?"""|'''[\s\S]*?'''|"(?:\\.|[^"\\\n])*"|'(?:\\.|[^'\\\n])*')"#
    )

    /// SQL comments (`--`, `/* */`) + single/double strings
    private static let sqlCommentAndString = CompiledRegex(
        #"(--[^\n]*|/\*[\s\S]*?\*/)|('(?:''|[^'])*'|"(?:\\.|[^"\\\n])*")"#
    )

    /// HTML/XML comments + double/single strings
    private static let htmlCommentAndString = CompiledRegex(
        #"(<!--[\s\S]*?-->)|("(?:\\.|[^"\\\n])*"|'(?:\\.|[^'\\\n])*')"#
    )

    // MARK: - Keywords

    private static let swiftKeywords = CompiledRegex(#"\b(import|struct|class|enum|protocol|extension|func|let|var|if|else|guard|switch|case|default|for|while|repeat|return|throw|throws|rethrows|try|catch|async|await|actor|nonisolated|isolated|some|any|where|in|as|is|nil|true|false|self|Self|super|init|deinit|private|fileprivate|internal|public|open|static|final|override|mutating|weak|unowned|defer|do|break|continue|fallthrough|typealias|associatedtype|inout|borrowing|consuming|get|set|willSet|didSet)\b"#)
    private static let jsKeywords = CompiledRegex(#"\b(import|export|from|default|const|let|var|function|async|await|return|if|else|switch|case|break|continue|for|while|do|try|catch|finally|throw|new|class|extends|super|this|typeof|instanceof|in|of|true|false|null|undefined|yield|delete|void)\b"#)
    private static let tsKeywords = CompiledRegex(#"\b(import|export|from|default|const|let|var|function|async|await|return|if|else|switch|case|break|continue|for|while|do|try|catch|finally|throw|new|class|extends|implements|interface|type|enum|namespace|declare|readonly|abstract|private|protected|public|static|super|this|typeof|keyof|infer|is|as|in|of|true|false|null|undefined|never|unknown|any|void)\b"#)
    private static let pythonKeywords = CompiledRegex(#"\b(import|from|as|def|class|return|yield|if|elif|else|for|while|break|continue|pass|try|except|finally|raise|with|async|await|lambda|in|is|not|and|or|None|True|False|global|nonlocal|assert|del)\b"#)
    private static let rustKeywords = CompiledRegex(#"\b(use|mod|pub|crate|super|self|Self|fn|let|mut|const|static|struct|enum|trait|impl|for|in|while|loop|if|else|match|return|break|continue|async|await|move|ref|where|type|unsafe|extern|dyn|true|false|as)\b"#)
    private static let goKeywords = CompiledRegex(#"\b(package|import|func|var|const|type|struct|interface|map|chan|go|select|defer|return|if|else|switch|case|default|for|range|break|continue|fallthrough|goto|true|false|nil|iota)\b"#)
    private static let cKeywords = CompiledRegex(#"\b(struct|union|enum|typedef|class|namespace|template|typename|public|private|protected|virtual|override|const|constexpr|static|extern|inline|volatile|return|if|else|switch|case|default|for|while|do|break|continue|sizeof|nullptr|NULL|true|false|void|int|long|short|char|float|double|bool|unsigned|signed|auto|using|new|delete)\b"#)
    private static let javaKeywords = CompiledRegex(#"\b(package|import|class|interface|enum|object|fun|val|var|public|private|protected|internal|abstract|final|open|override|static|void|return|if|else|when|switch|case|default|for|while|do|break|continue|try|catch|finally|throw|throws|new|this|super|extends|implements|true|false|null|suspend|data|sealed|companion)\b"#)
    private static let shellKeywords = CompiledRegex(#"\b(if|then|else|elif|fi|for|in|do|done|while|until|case|esac|function|return|local|export|readonly|unset|shift|exit|echo|printf|cd|pwd|true|false)\b"#)
    private static let sqlKeywords = CompiledRegex(#"\b(SELECT|FROM|WHERE|INSERT|INTO|VALUES|UPDATE|SET|DELETE|CREATE|ALTER|DROP|TABLE|INDEX|VIEW|JOIN|INNER|LEFT|RIGHT|OUTER|ON|GROUP|BY|ORDER|ASC|DESC|HAVING|LIMIT|OFFSET|AS|AND|OR|NOT|IN|IS|NULL|TRUE|FALSE|DISTINCT|UNION|ALL|CASE|WHEN|THEN|ELSE|END|PRIMARY|KEY|FOREIGN|REFERENCES)\b"#, options: [.caseInsensitive])

    // MARK: - Semantic Patterns

    private static let preprocessorRegex = CompiledRegex(
        #"(?:^\s*#(?:if|elseif|else|endif|include|import|define|undef|ifdef|ifndef|pragma|warning|error)\b[^\n]*|#(available|unavailable|selector|keyPath|file|fileID|line|function|expect|require)\b)"#,
        options: [.anchorsMatchLines]
    )
    private static let attributeRegex = CompiledRegex(#"@[A-Za-z_][A-Za-z0-9_]*"#)
    private static let typeDeclRegex = CompiledRegex(#"\b(?:struct|class|enum|protocol|actor|interface|trait|typealias|type)\s+([A-Za-z_][A-Za-z0-9_]*)"#)
    private static let funcDeclRegex = CompiledRegex(#"\b(?:func|fn|def|function|fun)\s+([A-Za-z_][A-Za-z0-9_]*)"#)
    private static let pascalCaseTypeRegex = CompiledRegex(#"\b[A-Z][A-Za-z0-9_]*\b"#)
    private static let memberOrCallRegex = CompiledRegex(#"(?:\.([A-Za-z_][A-Za-z0-9_]*)|\b([a-z_][A-Za-z0-9_]*)(?=\s*\())"#)
    private static let numberRegex = CompiledRegex(#"\b0[xXbBoO][0-9A-Fa-f_]+\b|\b\d+(?:[._]\d+)*\b"#)
    private static let urlRegex = CompiledRegex(#"https?://[^\s\)\]>\"'`]+"#)

    private static let jsonKeyRegex = CompiledRegex(#""(?:\\.|[^"\\\n])*"(?=\s*:)"#)
    private static let jsonStringRegex = CompiledRegex(#""(?:\\.|[^"\\\n])*""#)
    private static let jsonBoolNullRegex = CompiledRegex(#"\b(true|false|null)\b"#)

    private static let yamlKeyRegex = CompiledRegex(#"^\s*[\w.-]+(?=\s*:)"#, options: [.anchorsMatchLines])

    private static let markdownHeadingRegex = CompiledRegex(#"^#{1,6}\s+.*$"#, options: [.anchorsMatchLines])
    private static let markdownInlineCodeRegex = CompiledRegex(#"`[^`\n]+`"#)
    private static let markdownMarkerRegex = CompiledRegex(#"^```.*$|^\s*[-*+]\s+|^\s*\d+\.\s+"#, options: [.anchorsMatchLines])

    private static let htmlTagRegex = CompiledRegex(#"</?[A-Za-z0-9:_-]+|/?>"#)
    private static let htmlAttrRegex = CompiledRegex(#"\b[A-Za-z_:][A-Za-z0-9:._-]*(?=\s*=)"#)

    private static let cssPropertyRegex = CompiledRegex(#"\b[a-z-]+(?=\s*:)"#)
    private static let cssNumberColorRegex = CompiledRegex(#"#[0-9A-Fa-f]{3,8}\b|\b\d+(?:\.\d+)?(?:px|em|rem|%|vh|vw|s|ms)?\b"#)
    private static let cssCommentAndString = CompiledRegex(#"(/\*[\s\S]*?\*/)|("(?:\\.|[^"\\\n])*"|'(?:\\.|[^'\\\n])*')"#)

    private static let systemTypeNames: Set<String> = [
        // Swift & Foundation / Apple Frameworks
        "String", "Substring", "Character", "Int", "Int8", "Int16", "Int32", "Int64",
        "UInt", "UInt8", "UInt16", "UInt32", "UInt64", "Double", "Float", "Bool",
        "Array", "Dictionary", "Set", "Optional", "Result", "Error", "NSError",
        "URL", "URLRequest", "URLSession", "Data", "Date", "UUID", "TimeInterval",
        "Task", "MainActor", "Sendable", "Equatable", "Hashable", "Comparable",
        "Identifiable", "Codable", "Decodable", "Encodable", "CaseIterable",
        "LocalizedError", "CustomStringConvertible", "Any", "AnyObject", "Void", "Never",
        "View", "Color", "Font", "Text", "Image", "Button", "HStack", "VStack", "ZStack",
        "ScrollView", "List", "Form", "Picker", "Toggle", "Binding", "State", "Environment",
        "Observable", "Published", "ObservedObject", "StateObject", "NSViewRepresentable",
        "NSView", "NSColor", "NSFont", "NSTextView", "NSScrollView", "NSSplitView",
        "NSTableView", "NSTextField", "NSWindow", "NSApplication", "NSWorkspace",
        "NSPasteboard", "NSString", "NSAttributedString", "NSMutableAttributedString",
        "NSTextStorage", "NSLayoutManager", "NSTextContainer", "NSParagraphStyle",
        "NSMutableParagraphStyle", "NSRegularExpression", "NSObject", "NSAppearance",
        "NSRulerView", "NSRect", "NSPoint", "NSSize", "NSRange", "NSLayoutConstraint",
        "CGFloat", "CGRect", "CGSize", "CGPoint", "DispatchQueue", "DispatchGroup",
        "DispatchTime", "FileManager", "UserDefaults", "NotificationCenter", "Notification",
        "Process", "Pipe", "Timer", "RunLoop", "FileHandle", "IndexSet",
        // JS / TS / Rust / Python / Java common built-ins
        "Promise", "Map", "WeakMap", "Record", "Partial", "Required", "Readonly",
        "Option", "Vec", "Box", "Arc", "Rc", "HashMap", "HashSet", "List", "Dict", "Tuple"
    ]

    // MARK: - Xcode Color & Font Resolution

    static func color(for kind: SyntaxTokenKind, isDark: Bool) -> NSColor {
        switch kind {
        case .keyword: return XcodeTheme.keyword(isDark: isDark)
        case .string: return XcodeTheme.string(isDark: isDark)
        case .number: return XcodeTheme.number(isDark: isDark)
        case .comment: return XcodeTheme.comment(isDark: isDark)
        case .markComment: return XcodeTheme.markComment(isDark: isDark)
        case .preprocessor: return XcodeTheme.preprocessor(isDark: isDark)
        case .attribute: return XcodeTheme.attribute(isDark: isDark)
        case .typeDeclaration: return XcodeTheme.typeDeclaration(isDark: isDark)
        case .funcDeclaration: return XcodeTheme.funcDeclaration(isDark: isDark)
        case .systemType: return XcodeTheme.systemType(isDark: isDark)
        case .typeReference: return XcodeTheme.typeReference(isDark: isDark)
        case .functionOrProperty: return XcodeTheme.functionOrProperty(isDark: isDark)
        case .url: return XcodeTheme.url(isDark: isDark)
        case .heading: return XcodeTheme.typeDeclaration(isDark: isDark)
        }
    }

    static func font(for kind: SyntaxTokenKind, fontSize: CGFloat, isDark: Bool) -> NSFont? {
        switch kind {
        case .keyword, .heading:
            return XcodeTheme.codeKeywordFont(size: fontSize, isDark: isDark)
        case .markComment:
            return XcodeTheme.codeMarkFont(size: fontSize)
        default:
            return nil
        }
    }

    // MARK: - Tokenizer

    static func tokenize(text: String, language: SyntaxLanguage) -> [SyntaxToken] {
        guard language != .plain, !text.isEmpty, text.utf8.count <= maxHighlightBytes else {
            return []
        }

        let nsText = text as NSString
        var mask = OccupiedMask(length: nsText.length)
        var tokens: [SyntaxToken] = []
        tokens.reserveCapacity(max(32, nsText.length / 20))

        func addToken(_ range: NSRange, kind: SyntaxTokenKind) {
            guard range.location != NSNotFound, range.length > 0, mask.isFree(range) else { return }
            mask.claim(range)
            tokens.append(SyntaxToken(range: range, kind: kind))
        }

        func lexCommentsAndStrings(with regex: CompiledRegex) {
            for match in regex.rawMatches(in: text) {
                let commentRange = match.range(at: 1)
                if commentRange.location != NSNotFound && commentRange.length > 0 {
                    let snippet = nsText.substring(with: commentRange)
                    let isMark = snippet.contains("MARK:") || snippet.contains("TODO:") || snippet.contains("FIXME:")
                    addToken(commentRange, kind: isMark ? .markComment : .comment)
                    continue
                }
                let stringRange = match.range(at: 2)
                if stringRange.location != NSNotFound && stringRange.length > 0 {
                    addToken(stringRange, kind: .string)
                }
            }
        }

        func lexCodeLanguage(
            commentStringRegex: CompiledRegex,
            keywords: CompiledRegex,
            supportsPreprocessor: Bool = false,
            supportsAttributes: Bool = false,
            supportsTypeDecls: Bool = true
        ) {
            // 1. Comments & strings first (strictly protected)
            lexCommentsAndStrings(with: commentStringRegex)

            // 2. Preprocessor directives
            if supportsPreprocessor {
                for m in preprocessorRegex.rawMatches(in: text) {
                    addToken(m.range, kind: .preprocessor)
                }
            }

            // 3. @Attributes
            if supportsAttributes {
                for m in attributeRegex.rawMatches(in: text) {
                    addToken(m.range, kind: .attribute)
                }
            }

            // 4. Type & Function declaration names (before generic type/call matching)
            if supportsTypeDecls {
                for m in typeDeclRegex.rawMatches(in: text) {
                    addToken(m.range(at: 1), kind: .typeDeclaration)
                }
            }
            for m in funcDeclRegex.rawMatches(in: text) {
                addToken(m.range(at: 1), kind: .funcDeclaration)
            }

            // 5. Keywords
            for m in keywords.rawMatches(in: text) {
                addToken(m.range, kind: .keyword)
            }

            // 6. System types vs ordinary PascalCase types
            for m in pascalCaseTypeRegex.rawMatches(in: text) {
                guard mask.isFree(m.range) else { continue }
                let word = nsText.substring(with: m.range)
                let kind: SyntaxTokenKind = systemTypeNames.contains(word) ? .systemType : .typeReference
                addToken(m.range, kind: kind)
            }

            // 7. Member properties (.foo) and function calls (foo()
            for m in memberOrCallRegex.rawMatches(in: text) {
                let propRange = m.range(at: 1)
                if propRange.location != NSNotFound && propRange.length > 0 {
                    addToken(propRange, kind: .functionOrProperty)
                } else {
                    let callRange = m.range(at: 2)
                    if callRange.location != NSNotFound && callRange.length > 0 {
                        addToken(callRange, kind: .functionOrProperty)
                    }
                }
            }

            // 8. Numbers
            for m in numberRegex.rawMatches(in: text) {
                addToken(m.range, kind: .number)
            }
        }

        switch language {
        case .swift:
            lexCodeLanguage(
                commentStringRegex: cStyleCommentAndString,
                keywords: swiftKeywords,
                supportsPreprocessor: true,
                supportsAttributes: true
            )
        case .javascript:
            lexCodeLanguage(
                commentStringRegex: jsStyleCommentAndString,
                keywords: jsKeywords,
                supportsAttributes: true
            )
        case .typescript:
            lexCodeLanguage(
                commentStringRegex: jsStyleCommentAndString,
                keywords: tsKeywords,
                supportsAttributes: true
            )
        case .python:
            lexCodeLanguage(
                commentStringRegex: hashCommentAndString,
                keywords: pythonKeywords,
                supportsAttributes: true
            )
        case .rust:
            lexCodeLanguage(
                commentStringRegex: cStyleCommentAndString,
                keywords: rustKeywords,
                supportsPreprocessor: true
            )
        case .go:
            lexCodeLanguage(
                commentStringRegex: jsStyleCommentAndString,
                keywords: goKeywords
            )
        case .cFamily:
            lexCodeLanguage(
                commentStringRegex: cStyleCommentAndString,
                keywords: cKeywords,
                supportsPreprocessor: true
            )
        case .javaKotlin:
            lexCodeLanguage(
                commentStringRegex: cStyleCommentAndString,
                keywords: javaKeywords,
                supportsAttributes: true
            )
        case .shell:
            lexCodeLanguage(
                commentStringRegex: hashCommentAndString,
                keywords: shellKeywords,
                supportsTypeDecls: false
            )
        case .sql:
            lexCodeLanguage(
                commentStringRegex: sqlCommentAndString,
                keywords: sqlKeywords,
                supportsTypeDecls: false
            )
        case .json:
            for m in jsonKeyRegex.rawMatches(in: text) {
                addToken(m.range, kind: .functionOrProperty)
            }
            for m in jsonStringRegex.rawMatches(in: text) {
                addToken(m.range, kind: .string)
            }
            for m in jsonBoolNullRegex.rawMatches(in: text) {
                addToken(m.range, kind: .keyword)
            }
            for m in numberRegex.rawMatches(in: text) {
                addToken(m.range, kind: .number)
            }
        case .yaml:
            lexCommentsAndStrings(with: hashCommentAndString)
            for m in yamlKeyRegex.rawMatches(in: text) {
                addToken(m.range, kind: .functionOrProperty)
            }
            for m in jsonBoolNullRegex.rawMatches(in: text) {
                addToken(m.range, kind: .keyword)
            }
            for m in numberRegex.rawMatches(in: text) {
                addToken(m.range, kind: .number)
            }
        case .markdown:
            for m in markdownHeadingRegex.rawMatches(in: text) {
                addToken(m.range, kind: .heading)
            }
            for m in markdownInlineCodeRegex.rawMatches(in: text) {
                addToken(m.range, kind: .string)
            }
            for m in urlRegex.rawMatches(in: text) {
                addToken(m.range, kind: .url)
            }
            for m in markdownMarkerRegex.rawMatches(in: text) {
                addToken(m.range, kind: .keyword)
            }
        case .htmlXml:
            lexCommentsAndStrings(with: htmlCommentAndString)
            for m in htmlTagRegex.rawMatches(in: text) {
                addToken(m.range, kind: .keyword)
            }
            for m in htmlAttrRegex.rawMatches(in: text) {
                addToken(m.range, kind: .attribute)
            }
        case .css:
            lexCommentsAndStrings(with: cssCommentAndString)
            for m in cssPropertyRegex.rawMatches(in: text) {
                addToken(m.range, kind: .functionOrProperty)
            }
            for m in cssNumberColorRegex.rawMatches(in: text) {
                addToken(m.range, kind: .number)
            }
        case .plain:
            break
        }

        return tokens
    }

    // MARK: - Attribute Application

    static func applyHighlighting(
        to attributed: NSMutableAttributedString,
        language: SyntaxLanguage,
        fontSize: CGFloat = XcodeTheme.defaultCodeFontSize,
        isDark: Bool = XcodeTheme.isDarkAppearance()
    ) {
        let tokens = tokenize(text: attributed.string, language: language)
        guard !tokens.isEmpty else { return }
        for token in tokens {
            attributed.addAttribute(.foregroundColor, value: color(for: token.kind, isDark: isDark), range: token.range)
            if let tokenFont = font(for: token.kind, fontSize: fontSize, isDark: isDark) {
                attributed.addAttribute(.font, value: tokenFont, range: token.range)
            }
        }
    }

    static func applyHighlighting(
        to textStorage: NSTextStorage,
        in range: NSRange,
        language: SyntaxLanguage,
        fontSize: CGFloat = XcodeTheme.defaultCodeFontSize,
        isDark: Bool = XcodeTheme.isDarkAppearance()
    ) {
        guard language != .plain else { return }
        let fullNSString = textStorage.string as NSString
        guard range.location >= 0, NSMaxRange(range) <= fullNSString.length, range.length > 0 else { return }

        let subText = fullNSString.substring(with: range)
        let tokens = tokenize(text: subText, language: language)

        let baseFont = XcodeTheme.codeFont(size: fontSize, isDark: isDark)
        let baseColor = XcodeTheme.plainText(isDark: isDark)

        textStorage.beginEditing()
        textStorage.addAttribute(.foregroundColor, value: baseColor, range: range)
        textStorage.addAttribute(.font, value: baseFont, range: range)
        for token in tokens {
            let shifted = NSRange(location: range.location + token.range.location, length: token.range.length)
            if NSMaxRange(shifted) <= fullNSString.length {
                textStorage.addAttribute(.foregroundColor, value: color(for: token.kind, isDark: isDark), range: shifted)
                if let tokenFont = font(for: token.kind, fontSize: fontSize, isDark: isDark) {
                    textStorage.addAttribute(.font, value: tokenFont, range: shifted)
                }
            }
        }
        textStorage.endEditing()
    }
}
