import Foundation
import AppKit

enum SyntaxTokenKind: Equatable, Sendable {
    case keyword
    case type
    case number
    case string
    case comment
    case property
    case heading
}

struct SyntaxToken: Equatable, Sendable {
    let range: NSRange
    let kind: SyntaxTokenKind
}

private struct CompiledRegex: @unchecked Sendable {
    let regex: NSRegularExpression

    init(_ pattern: String, options: NSRegularExpression.Options = []) {
        // Patterns are static literals verified at compile/test time.
        self.regex = try! NSRegularExpression(pattern: pattern, options: options)
    }

    func matches(in text: String) -> [NSRange] {
        let fullRange = NSRange(location: 0, length: (text as NSString).length)
        return regex.matches(in: text, options: [], range: fullRange).map(\.range)
    }
}

enum SyntaxHighlighter {
    /// Skip syntax coloring for files larger than 250 KB to keep memory flat.
    static let maxHighlightBytes = 250_000

    private static let swiftKeywords = CompiledRegex(#"\b(import|struct|class|enum|protocol|extension|func|let|var|if|else|guard|switch|case|default|for|while|repeat|return|throw|throws|rethrows|try|catch|async|await|actor|nonisolated|isolated|some|any|where|in|as|is|nil|true|false|self|Self|super|init|deinit|private|fileprivate|internal|public|open|static|final|override|mutating|weak|unowned|defer|do|break|continue|fallthrough|typealias|associatedtype|inout|borrowing|consuming)\b"#)
    private static let jsKeywords = CompiledRegex(#"\b(import|export|from|default|const|let|var|function|async|await|return|if|else|switch|case|break|continue|for|while|do|try|catch|finally|throw|new|class|extends|super|this|typeof|instanceof|in|of|true|false|null|undefined|yield|delete|void)\b"#)
    private static let tsKeywords = CompiledRegex(#"\b(import|export|from|default|const|let|var|function|async|await|return|if|else|switch|case|break|continue|for|while|do|try|catch|finally|throw|new|class|extends|implements|interface|type|enum|namespace|declare|readonly|abstract|private|protected|public|static|super|this|typeof|keyof|infer|is|as|in|of|true|false|null|undefined|never|unknown|any|void)\b"#)
    private static let pythonKeywords = CompiledRegex(#"\b(import|from|as|def|class|return|yield|if|elif|else|for|while|break|continue|pass|try|except|finally|raise|with|async|await|lambda|in|is|not|and|or|None|True|False|global|nonlocal|assert|del)\b"#)
    private static let rustKeywords = CompiledRegex(#"\b(use|mod|pub|crate|super|self|Self|fn|let|mut|const|static|struct|enum|trait|impl|for|in|while|loop|if|else|match|return|break|continue|async|await|move|ref|where|type|unsafe|extern|dyn|true|false|as)\b"#)
    private static let goKeywords = CompiledRegex(#"\b(package|import|func|var|const|type|struct|interface|map|chan|go|select|defer|return|if|else|switch|case|default|for|range|break|continue|fallthrough|goto|true|false|nil|iota)\b"#)
    private static let cKeywords = CompiledRegex(#"\b(include|define|ifdef|ifndef|endif|pragma|struct|union|enum|typedef|class|namespace|template|typename|public|private|protected|virtual|override|const|constexpr|static|extern|inline|volatile|return|if|else|switch|case|default|for|while|do|break|continue|sizeof|nullptr|NULL|true|false|void|int|long|short|char|float|double|bool|unsigned|signed|auto|using|new|delete)\b"#)
    private static let javaKeywords = CompiledRegex(#"\b(package|import|class|interface|enum|object|fun|val|var|public|private|protected|internal|abstract|final|open|override|static|void|return|if|else|when|switch|case|default|for|while|do|break|continue|try|catch|finally|throw|throws|new|this|super|extends|implements|true|false|null|suspend|data|sealed|companion)\b"#)
    private static let shellKeywords = CompiledRegex(#"\b(if|then|else|elif|fi|for|in|do|done|while|until|case|esac|function|return|local|export|readonly|unset|shift|exit|echo|printf|cd|pwd|true|false)\b"#)
    private static let sqlKeywords = CompiledRegex(#"\b(SELECT|FROM|WHERE|INSERT|INTO|VALUES|UPDATE|SET|DELETE|CREATE|ALTER|DROP|TABLE|INDEX|VIEW|JOIN|INNER|LEFT|RIGHT|OUTER|ON|GROUP|BY|ORDER|ASC|DESC|HAVING|LIMIT|OFFSET|AS|AND|OR|NOT|IN|IS|NULL|TRUE|FALSE|DISTINCT|UNION|ALL|CASE|WHEN|THEN|ELSE|END|PRIMARY|KEY|FOREIGN|REFERENCES)\b"#, options: [.caseInsensitive])

    private static let typeAndAttrRegex = CompiledRegex(#"@[A-Za-z_][A-Za-z0-9_]*|\b[A-Z][A-Za-z0-9_]*\b"#)
    private static let numberRegex = CompiledRegex(#"\b0[xXbBoO][0-9A-Fa-f_]+\b|\b\d+(?:\.\d+)?\b"#)
    private static let stringDoubleSingleRegex = CompiledRegex(#""(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*'"#)
    private static let stringWithBacktickRegex = CompiledRegex(#""(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*'|`(?:\\.|[^`\\])*`"#)
    private static let cStyleCommentRegex = CompiledRegex(#"//[^\n]*|/\*[\s\S]*?\*/"#)
    private static let hashCommentRegex = CompiledRegex(#"#[^\n]*"#)
    private static let sqlCommentRegex = CompiledRegex(#"--[^\n]*|/\*[\s\S]*?\*/"#)

    private static let jsonKeyRegex = CompiledRegex(#""(?:\\.|[^"\\])*"(?=\s*:)"#)
    private static let jsonBoolNullRegex = CompiledRegex(#"\b(true|false|null)\b"#)

    private static let yamlKeyRegex = CompiledRegex(#"^\s*[\w.-]+(?=\s*:)"#, options: [.anchorsMatchLines])

    private static let markdownHeadingRegex = CompiledRegex(#"^#{1,6}\s+.*$"#, options: [.anchorsMatchLines])
    private static let markdownInlineCodeRegex = CompiledRegex(#"`[^`\n]+`"#)
    private static let markdownMarkerRegex = CompiledRegex(#"^```.*$|^\s*[-*+]\s+|^\s*\d+\.\s+"#, options: [.anchorsMatchLines])

    private static let htmlTagRegex = CompiledRegex(#"</?[A-Za-z0-9:_-]+|/?>"#)
    private static let htmlAttrRegex = CompiledRegex(#"\b[A-Za-z_:][A-Za-z0-9:._-]*(?=\s*=)"#)
    private static let htmlCommentRegex = CompiledRegex(#"<!--[\s\S]*?-->"#)

    private static let cssPropertyRegex = CompiledRegex(#"\b[a-z-]+(?=\s*:)"#)
    private static let cssNumberColorRegex = CompiledRegex(#"#[0-9A-Fa-f]{3,8}\b|\b\d+(?:\.\d+)?(?:px|em|rem|%|vh|vw|s|ms)?\b"#)
    private static let cssCommentRegex = CompiledRegex(#"/\*[\s\S]*?\*/"#)

    static func color(for kind: SyntaxTokenKind) -> NSColor {
        switch kind {
        case .keyword: return .systemPink
        case .type: return .systemTeal
        case .number: return .systemBlue
        case .string: return .systemOrange
        case .comment: return .secondaryLabelColor
        case .property: return .systemPurple
        case .heading: return .systemBlue
        }
    }

    static func tokenize(text: String, language: SyntaxLanguage) -> [SyntaxToken] {
        guard language != .plain, !text.isEmpty, text.utf8.count <= maxHighlightBytes else {
            return []
        }

        var tokens: [SyntaxToken] = []

        func append(_ regex: CompiledRegex, kind: SyntaxTokenKind) {
            for range in regex.matches(in: text) {
                tokens.append(SyntaxToken(range: range, kind: kind))
            }
        }

        switch language {
        case .swift:
            append(swiftKeywords, kind: .keyword)
            append(typeAndAttrRegex, kind: .type)
            append(numberRegex, kind: .number)
            append(stringDoubleSingleRegex, kind: .string)
            append(cStyleCommentRegex, kind: .comment)
        case .javascript:
            append(jsKeywords, kind: .keyword)
            append(typeAndAttrRegex, kind: .type)
            append(numberRegex, kind: .number)
            append(stringWithBacktickRegex, kind: .string)
            append(cStyleCommentRegex, kind: .comment)
        case .typescript:
            append(tsKeywords, kind: .keyword)
            append(typeAndAttrRegex, kind: .type)
            append(numberRegex, kind: .number)
            append(stringWithBacktickRegex, kind: .string)
            append(cStyleCommentRegex, kind: .comment)
        case .python:
            append(pythonKeywords, kind: .keyword)
            append(typeAndAttrRegex, kind: .type)
            append(numberRegex, kind: .number)
            append(stringDoubleSingleRegex, kind: .string)
            append(hashCommentRegex, kind: .comment)
        case .rust:
            append(rustKeywords, kind: .keyword)
            append(typeAndAttrRegex, kind: .type)
            append(numberRegex, kind: .number)
            append(stringDoubleSingleRegex, kind: .string)
            append(cStyleCommentRegex, kind: .comment)
        case .go:
            append(goKeywords, kind: .keyword)
            append(typeAndAttrRegex, kind: .type)
            append(numberRegex, kind: .number)
            append(stringWithBacktickRegex, kind: .string)
            append(cStyleCommentRegex, kind: .comment)
        case .cFamily:
            append(cKeywords, kind: .keyword)
            append(typeAndAttrRegex, kind: .type)
            append(numberRegex, kind: .number)
            append(stringDoubleSingleRegex, kind: .string)
            append(cStyleCommentRegex, kind: .comment)
        case .javaKotlin:
            append(javaKeywords, kind: .keyword)
            append(typeAndAttrRegex, kind: .type)
            append(numberRegex, kind: .number)
            append(stringDoubleSingleRegex, kind: .string)
            append(cStyleCommentRegex, kind: .comment)
        case .shell:
            append(shellKeywords, kind: .keyword)
            append(numberRegex, kind: .number)
            append(stringWithBacktickRegex, kind: .string)
            append(hashCommentRegex, kind: .comment)
        case .sql:
            append(sqlKeywords, kind: .keyword)
            append(numberRegex, kind: .number)
            append(stringDoubleSingleRegex, kind: .string)
            append(sqlCommentRegex, kind: .comment)
        case .json:
            append(jsonBoolNullRegex, kind: .keyword)
            append(numberRegex, kind: .number)
            append(stringDoubleSingleRegex, kind: .string)
            append(jsonKeyRegex, kind: .property)
        case .yaml:
            append(jsonBoolNullRegex, kind: .keyword)
            append(numberRegex, kind: .number)
            append(stringDoubleSingleRegex, kind: .string)
            append(yamlKeyRegex, kind: .property)
            append(hashCommentRegex, kind: .comment)
        case .markdown:
            append(markdownMarkerRegex, kind: .keyword)
            append(markdownInlineCodeRegex, kind: .string)
            append(markdownHeadingRegex, kind: .heading)
        case .htmlXml:
            append(htmlAttrRegex, kind: .property)
            append(htmlTagRegex, kind: .keyword)
            append(stringDoubleSingleRegex, kind: .string)
            append(htmlCommentRegex, kind: .comment)
        case .css:
            append(cssPropertyRegex, kind: .property)
            append(cssNumberColorRegex, kind: .number)
            append(stringDoubleSingleRegex, kind: .string)
            append(cssCommentRegex, kind: .comment)
        case .plain:
            break
        }

        return tokens
    }

    static func applyHighlighting(to attributed: NSMutableAttributedString, language: SyntaxLanguage) {
        let tokens = tokenize(text: attributed.string, language: language)
        guard !tokens.isEmpty else { return }
        for token in tokens {
            attributed.addAttribute(.foregroundColor, value: color(for: token.kind), range: token.range)
        }
    }

    static func applyHighlighting(to textStorage: NSTextStorage, in range: NSRange, language: SyntaxLanguage) {
        guard language != .plain else { return }
        let fullNSString = textStorage.string as NSString
        guard range.location >= 0, NSMaxRange(range) <= fullNSString.length, range.length > 0 else { return }

        let subText = fullNSString.substring(with: range)
        let tokens = tokenize(text: subText, language: language)

        textStorage.beginEditing()
        textStorage.addAttribute(.foregroundColor, value: NSColor.textColor, range: range)
        for token in tokens {
            let shifted = NSRange(location: range.location + token.range.location, length: token.range.length)
            if NSMaxRange(shifted) <= fullNSString.length {
                textStorage.addAttribute(.foregroundColor, value: color(for: token.kind), range: shifted)
            }
        }
        textStorage.endEditing()
    }
}
