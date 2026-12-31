import Foundation
import cmark_gfm
import cmark_gfm_extensions

public enum MarkdownBlockKind: String, Codable, Sendable, Equatable {
    case heading1
    case heading2
    case heading3
    case heading4
    case heading5
    case heading6
    case paragraph
    case list
    case blockquote
    case alert
    case codeBlock
    case table
    case thematicBreak
    case htmlBlock
    case htmlGroup
    case footnotes
    case meta
}

public enum MarkdownBlockGitChange: String, Codable, Sendable, Equatable {
    case none
    case added
    case modified
    case deleted
}

public struct MarkdownRenderedBlock: Codable, Sendable, Equatable, Identifiable {
    public var id: String { blockID }
    public let blockID: String
    public let startLine: Int
    public let endLine: Int
    public let kind: MarkdownBlockKind
    public let htmlHash: String
    public let html: String
    public let gitChange: MarkdownBlockGitChange
    public let isReadOnlyHTML: Bool

    public init(
        blockID: String,
        startLine: Int,
        endLine: Int,
        kind: MarkdownBlockKind,
        htmlHash: String,
        html: String,
        gitChange: MarkdownBlockGitChange = .none,
        isReadOnlyHTML: Bool = false
    ) {
        self.blockID = blockID
        self.startLine = startLine
        self.endLine = endLine
        self.kind = kind
        self.htmlHash = htmlHash
        self.html = html
        self.gitChange = gitChange
        self.isReadOnlyHTML = isReadOnlyHTML
    }
}

public struct MarkdownHeadingItem: Codable, Sendable, Equatable, Identifiable {
    public var id: String { anchorID }
    public let level: Int
    public let text: String
    public let anchorID: String
    public let line: Int

    public init(level: Int, text: String, anchorID: String, line: Int) {
        self.level = level
        self.text = text
        self.anchorID = anchorID
        self.line = line
    }
}

public struct MarkdownRenderDocument: Codable, Sendable, Equatable {
    public let version: Int
    public let lineCount: Int
    public let blocks: [MarkdownRenderedBlock]
    public let headings: [MarkdownHeadingItem]

    public init(
        version: Int,
        lineCount: Int,
        blocks: [MarkdownRenderedBlock],
        headings: [MarkdownHeadingItem]
    ) {
        self.version = version
        self.lineCount = lineCount
        self.blocks = blocks
        self.headings = headings
    }
}

/// Thread-safe, value-in / value-out GitHub Flavored Markdown renderer backed by `swift-cmark` (`cmark-gfm`).
/// Produces top-level full-line blocks (`startLine...endLine`) with balanced HTML container grouping,
/// gap metadata blocks (preserving `[id]: url` link reference definitions & standalone comments),
/// GitHub Alerts, Emoji shortcodes, heading slugs/TOC, and rendered-HTML hashes for Keyed DOM diffing.
public enum MarkdownRenderService {
    /// Maximum UTF-8 byte size allowed in rendered Markdown preview before degrading to source mode.
    public static let previewMaxBytes = 512 * 1024

    /// Process-wide one-time registration of cmark-gfm core extensions.
    /// `cmark_gfm_core_extensions_ensure_registered()` uses a non-atomic C static flag internally,
    /// so wrapping it in a Swift `static let` guarantees thread-safe single execution under Swift 6.
    private static let registerExtensionsOnce: Void = {
        cmark_gfm_core_extensions_ensure_registered()
    }()

    private static let renderOptions: Int32 =
        CMARK_OPT_UNSAFE |
        CMARK_OPT_SOURCEPOS |
        CMARK_OPT_FOOTNOTES |
        CMARK_OPT_GITHUB_PRE_LANG

    private static let extensionNames: [String] = [
        "table",
        "strikethrough",
        "autolink",
        "tagfilter",
        "tasklist"
    ]

    /// Renders a `FaithfulTextFile` into top-level blocks covering every non-blank line in `1...file.lines.count`.
    public static func render(
        file: FaithfulTextFile,
        version: Int = 1,
        gitChangedLines: [Int: MarkdownBlockGitChange] = [:]
    ) -> MarkdownRenderDocument {
        _ = registerExtensionsOnce

        let normalized = file.normalizedText
        let lineCount = file.lines.count

        if lineCount == 0 {
            return MarkdownRenderDocument(version: version, lineCount: 0, blocks: [], headings: [])
        }

        guard let parser = cmark_parser_new(renderOptions) else {
            return fallbackSingleBlock(file: file, version: version, gitChangedLines: gitChangedLines)
        }
        defer { cmark_parser_free(parser) }

        for extName in extensionNames {
            extName.withCString { cName in
                if let ext = cmark_find_syntax_extension(cName) {
                    cmark_parser_attach_syntax_extension(parser, ext)
                }
            }
        }

        normalized.withCString { cStr in
            cmark_parser_feed(parser, cStr, strlen(cStr))
        }

        guard let doc = cmark_parser_finish(parser) else {
            return fallbackSingleBlock(file: file, version: version, gitChangedLines: gitChangedLines)
        }
        defer { cmark_node_free(doc) }

        // 1. AST post-processing: replace :emoji: in plain text nodes (skips code/code_block).
        applyEmojiShortcodes(in: doc)

        // 2. Walk top-level AST nodes and collect raw units + heading TOC.
        var slugCounts: [String: Int] = [:]
        var headings: [MarkdownHeadingItem] = []
        var rawUnits: [RawTopLevelUnit] = []

        var current = cmark_node_first_child(doc)
        while let node = current {
            let next = cmark_node_next(node)
            let rawStart = Int(cmark_node_get_start_line(node))
            let rawEnd = Int(cmark_node_get_end_line(node))

            if rawStart > 0 && rawEnd >= rawStart {
                let startLine = min(rawStart, lineCount)
                let endLine = min(max(rawEnd, startLine), lineCount)
                let (kind, html) = renderTopLevelNode(
                    node,
                    startLine: startLine,
                    endLine: endLine,
                    headings: &headings,
                    slugCounts: &slugCounts
                )
                rawUnits.append(RawTopLevelUnit(
                    startLine: startLine,
                    endLine: endLine,
                    kind: kind,
                    html: html,
                    isHTMLBlock: cmark_node_get_type(node) == CMARK_NODE_HTML_BLOCK,
                    isFootnoteDef: cmark_node_get_type(node) == CMARK_NODE_FOOTNOTE_DEFINITION,
                    rawSourceSlice: sliceLines(file.lines, start: startLine, end: endLine),
                    isReadOnlyHTML: false
                ))
            }
            current = next
        }

        // 3. Merge balanced top-level HTML container groups (with EOF safety valve) and adjacent footnotes.
        let groupedUnits = groupTopLevelUnits(rawUnits)

        // 4. Sort and reconcile against 1...lineCount to emit non-blank gap metadata blocks
        //    (such as `[id]: url` reference link definitions stripped by cmark, or standalone comments).
        let sortedUnits = groupedUnits.sorted {
            if $0.startLine != $1.startLine { return $0.startLine < $1.startLine }
            return $0.endLine < $1.endLine
        }

        var finalBlocks: [MarkdownRenderedBlock] = []
        var cursor = 1
        var slotIndex = 0

        func appendMetaBlocksInGap(from gapStart: Int, to gapEnd: Int) {
            guard gapStart <= gapEnd else { return }
            var runStart: Int? = nil
            for lineNum in gapStart...gapEnd {
                let isBlank = file.lines[lineNum - 1].text.trimmingCharacters(in: .whitespaces).isEmpty
                if !isBlank {
                    if runStart == nil { runStart = lineNum }
                } else if let start = runStart {
                    let metaBlock = makeMetaBlock(
                        slotIndex: slotIndex,
                        startLine: start,
                        endLine: lineNum - 1,
                        lines: file.lines,
                        gitChangedLines: gitChangedLines
                    )
                    finalBlocks.append(metaBlock)
                    slotIndex += 1
                    runStart = nil
                }
            }
            if let start = runStart {
                let metaBlock = makeMetaBlock(
                    slotIndex: slotIndex,
                    startLine: start,
                    endLine: gapEnd,
                    lines: file.lines,
                    gitChangedLines: gitChangedLines
                )
                finalBlocks.append(metaBlock)
                slotIndex += 1
            }
        }

        for unit in sortedUnits {
            // Skip degenerate completely overlapped units to guarantee non-overlapping invariant
            if unit.endLine < cursor {
                continue
            }
            let effectiveStart = max(unit.startLine, cursor)
            if effectiveStart > cursor {
                appendMetaBlocksInGap(from: cursor, to: effectiveStart - 1)
            }
            let gitChange = resolveGitChange(
                startLine: effectiveStart,
                endLine: unit.endLine,
                gitChangedLines: gitChangedLines
            )
            let blockID = "b-\(slotIndex)-\(unit.kind.rawValue)"
            let htmlHash = computeHTMLHash(
                html: unit.html,
                kind: unit.kind,
                gitChange: gitChange
            )
            finalBlocks.append(MarkdownRenderedBlock(
                blockID: blockID,
                startLine: effectiveStart,
                endLine: unit.endLine,
                kind: unit.kind,
                htmlHash: htmlHash,
                html: unit.html,
                gitChange: gitChange,
                isReadOnlyHTML: unit.isReadOnlyHTML
            ))
            slotIndex += 1
            cursor = unit.endLine + 1
        }

        if cursor <= lineCount {
            appendMetaBlocksInGap(from: cursor, to: lineCount)
        }

        return MarkdownRenderDocument(
            version: version,
            lineCount: lineCount,
            blocks: finalBlocks,
            headings: headings
        )
    }

    // MARK: - AST Post-Processing

    private static func applyEmojiShortcodes(in root: UnsafeMutablePointer<cmark_node>) {
        guard let iter = cmark_iter_new(root) else { return }
        defer { cmark_iter_free(iter) }

        while true {
            let evType = cmark_iter_next(iter)
            if evType == CMARK_EVENT_DONE { break }
            guard evType == CMARK_EVENT_ENTER,
                  let node = cmark_iter_get_node(iter) else { continue }

            let nodeType = cmark_node_get_type(node)
            if nodeType == CMARK_NODE_TEXT,
               let cLiteral = cmark_node_get_literal(node) {
                let original = String(cString: cLiteral)
                let replaced = GemojiTable.replaceShortcodes(in: original)
                if replaced != original {
                    _ = replaced.withCString { cNew in
                        cmark_node_set_literal(node, cNew)
                    }
                }
            }
        }
    }

    private struct RawTopLevelUnit {
        let startLine: Int
        let endLine: Int
        let kind: MarkdownBlockKind
        let html: String
        let isHTMLBlock: Bool
        let isFootnoteDef: Bool
        let rawSourceSlice: String
        let isReadOnlyHTML: Bool
    }

    private static func renderTopLevelNode(
        _ node: UnsafeMutablePointer<cmark_node>,
        startLine: Int,
        endLine: Int,
        headings: inout [MarkdownHeadingItem],
        slugCounts: inout [String: Int]
    ) -> (MarkdownBlockKind, String) {
        let nodeType = cmark_node_get_type(node)

        // Check GitHub Alert syntax inside top-level blockquote: > [!NOTE] / TIP / IMPORTANT / WARNING / CAUTION
        if nodeType == CMARK_NODE_BLOCK_QUOTE,
           let alertHTML = tryRenderGitHubAlert(node, startLine: startLine, endLine: endLine) {
            return (.alert, alertHTML)
        }

        // Heading: compute GitHub slug & inject id="user-content-..."
        if nodeType == CMARK_NODE_HEADING {
            let level = max(1, min(6, Int(cmark_node_get_heading_level(node))))
            let plainText = extractPlainText(from: node).trimmingCharacters(in: .whitespacesAndNewlines)
            let slug = makeUniqueGitHubSlug(for: plainText, counts: &slugCounts)
            let anchorID = "user-content-\(slug)"
            headings.append(MarkdownHeadingItem(
                level: level,
                text: plainText.isEmpty ? "Heading \(level)" : plainText,
                anchorID: anchorID,
                line: startLine
            ))
            var html = renderNodeHTML(node)
            html = injectHeadingID(anchorID, level: level, into: html)
            return (headingKind(for: level), html)
        }

        // Footnote definition: render inner children cleanly
        if nodeType == CMARK_NODE_FOOTNOTE_DEFINITION {
            let label = cmark_node_get_literal(node).map { String(cString: $0) } ?? ""
            var innerHTML = ""
            var child = cmark_node_first_child(node)
            while let c = child {
                innerHTML.append(renderNodeHTML(c))
                child = cmark_node_next(c)
            }
            let escapedLabel = escapeHTML(label)
            let html = "<li id=\"user-content-fn-\(escapedLabel)\" data-sourcepos=\"\(startLine):1-\(endLine):1\">\(innerHTML)</li>"
            return (.footnotes, html)
        }

        let html = renderNodeHTML(node)
        let kind = classifyBlockKind(node: node, nodeType: nodeType)
        return (kind, html)
    }

    private static func renderNodeHTML(_ node: UnsafeMutablePointer<cmark_node>) -> String {
        guard let cHTML = cmark_render_html(node, renderOptions, nil) else {
            return ""
        }
        defer { free(cHTML) }
        return String(cString: cHTML)
    }

    private static func classifyBlockKind(
        node: UnsafeMutablePointer<cmark_node>,
        nodeType: cmark_node_type
    ) -> MarkdownBlockKind {
        switch nodeType {
        case CMARK_NODE_HEADING:
            return headingKind(for: Int(cmark_node_get_heading_level(node)))
        case CMARK_NODE_PARAGRAPH:
            return .paragraph
        case CMARK_NODE_LIST:
            return .list
        case CMARK_NODE_BLOCK_QUOTE:
            return .blockquote
        case CMARK_NODE_CODE_BLOCK:
            return .codeBlock
        case CMARK_NODE_THEMATIC_BREAK:
            return .thematicBreak
        case CMARK_NODE_HTML_BLOCK:
            return .htmlBlock
        case CMARK_NODE_FOOTNOTE_DEFINITION:
            return .footnotes
        default:
            // Table extension uses a custom node type whose type string is "table"
            if let typeCStr = cmark_node_get_type_string(node),
               String(cString: typeCStr) == "table" {
                return .table
            }
            return .paragraph
        }
    }

    private static func headingKind(for level: Int) -> MarkdownBlockKind {
        switch level {
        case 1: return .heading1
        case 2: return .heading2
        case 3: return .heading3
        case 4: return .heading4
        case 5: return .heading5
        default: return .heading6
        }
    }

    // MARK: - GitHub Alerts (> [!NOTE], TIP, IMPORTANT, WARNING, CAUTION)

    private struct AlertMeta {
        let cssClass: String
        let title: String
        let svgPath: String
    }

    private static let alertTable: [String: AlertMeta] = [
        "NOTE": AlertMeta(
            cssClass: "markdown-alert-note",
            title: "Note",
            svgPath: "<path d=\"M0 8a8 8 0 1 1 16 0A8 8 0 0 1 0 8Zm8-6.5a6.5 6.5 0 1 0 0 13 6.5 6.5 0 0 0 0-13ZM6.5 7.75A.75.75 0 0 1 7.25 7h1a.75.75 0 0 1 .75.75v2.75h.25a.75.75 0 0 1 0 1.5h-2a.75.75 0 0 1 0-1.5h.25v-2h-.25a.75.75 0 0 1-.75-.75ZM8 6a1 1 0 1 1 0-2 1 1 0 0 1 0 2Z\"></path>"
        ),
        "TIP": AlertMeta(
            cssClass: "markdown-alert-tip",
            title: "Tip",
            svgPath: "<path d=\"M8 1.5c-2.363 0-4 1.69-4 3.75 0 .984.424 1.625.984 2.304l.214.253c.223.264.47.556.673.848.284.411.537.896.621 1.49a.75.75 0 0 1-1.484.211c-.04-.282-.163-.547-.37-.847a8.456 8.456 0 0 0-.542-.68c-.084-.1-.173-.205-.268-.32C3.201 7.75 2.5 6.766 2.5 5.25 2.5 2.31 4.863 0 8 0s5.5 2.31 5.5 5.25c0 1.516-.701 2.5-1.328 3.259-.095.115-.184.22-.268.319-.207.245-.383.453-.541.681-.208.3-.33.565-.37.847a.751.751 0 0 1-1.485-.212c.084-.593.337-1.078.621-1.489.203-.292.45-.584.673-.848.075-.088.147-.173.213-.253.561-.679.985-1.32.985-2.304 0-2.06-1.637-3.75-4-3.75ZM5.75 12h4.5a.75.75 0 0 1 0 1.5h-4.5a.75.75 0 0 1 0-1.5ZM6 15.25a.75.75 0 0 1 .75-.75h2.5a.75.75 0 0 1 0 1.5h-2.5a.75.75 0 0 1-.75-.75Z\"></path>"
        ),
        "IMPORTANT": AlertMeta(
            cssClass: "markdown-alert-important",
            title: "Important",
            svgPath: "<path d=\"M0 1.75C0 .784.784 0 1.75 0h12.5C15.216 0 16 .784 16 1.75v9.5A1.75 1.75 0 0 1 14.25 13H8.06l-2.573 2.573A1.458 1.458 0 0 1 3 14.543V13H1.75A1.75 1.75 0 0 1 0 11.25Zm1.75-.25a.25.25 0 0 0-.25.25v9.5c0 .138.112.25.25.25h2a.75.75 0 0 1 .75.75v2.19l2.72-2.72a.749.749 0 0 1 .53-.22h6.5a.25.25 0 0 0 .25-.25v-9.5a.25.25 0 0 0-.25-.25Zm7 2.25v2.5a.75.75 0 0 1-1.5 0v-2.5a.75.75 0 0 1 1.5 0ZM9 9a1 1 0 1 1-2 0 1 1 0 0 1 2 0Z\"></path>"
        ),
        "WARNING": AlertMeta(
            cssClass: "markdown-alert-warning",
            title: "Warning",
            svgPath: "<path d=\"M6.457 1.047c.659-1.234 2.427-1.234 3.086 0l6.082 11.378A1.75 1.75 0 0 1 14.082 15H1.918a1.75 1.75 0 0 1-1.543-2.575Zm1.763.707a.25.25 0 0 0-.44 0L1.698 13.132a.25.25 0 0 0 .22.368h12.164a.25.25 0 0 0 .22-.368Zm.53 3.996v2.5a.75.75 0 0 1-1.5 0v-2.5a.75.75 0 0 1 1.5 0ZM9 11a1 1 0 1 1-2 0 1 1 0 0 1 2 0Z\"></path>"
        ),
        "CAUTION": AlertMeta(
            cssClass: "markdown-alert-caution",
            title: "Caution",
            svgPath: "<path d=\"M4.47.22A.749.749 0 0 1 5 0h6c.199 0 .389.079.53.22l4.25 4.25c.141.14.22.331.22.53v6a.749.749 0 0 1-.22.53l-4.25 4.25A.749.749 0 0 1 11 16H5a.749.749 0 0 1-.53-.22L.22 11.53A.749.749 0 0 1 0 11V5c0-.199.079-.389.22-.53Zm.84 1.28L1.5 5.31v5.38l3.81 3.81h5.38l3.81-3.81V5.31L10.69 1.5ZM8 4a.75.75 0 0 1 .75.75v3.5a.75.75 0 0 1-1.5 0v-3.5A.75.75 0 0 1 8 4Zm0 8a1 1 0 1 1 0-2 1 1 0 0 1 0 2Z\"></path>"
        )
    ]

    private static func tryRenderGitHubAlert(
        _ blockquote: UnsafeMutablePointer<cmark_node>,
        startLine: Int,
        endLine: Int
    ) -> String? {
        guard let firstChild = cmark_node_first_child(blockquote),
              cmark_node_get_type(firstChild) == CMARK_NODE_PARAGRAPH,
              let firstInline = cmark_node_first_child(firstChild),
              cmark_node_get_type(firstInline) == CMARK_NODE_TEXT,
              let cLit = cmark_node_get_literal(firstInline) else {
            return nil
        }

        let markerText = String(cString: cLit).trimmingCharacters(in: .whitespaces)
        guard markerText.hasPrefix("[!"), markerText.hasSuffix("]") else { return nil }
        let key = String(markerText.dropFirst(2).dropLast(1)).uppercased()
        guard let meta = alertTable[key] else { return nil }

        // Next inline sibling must be softbreak, linebreak, or nil (alert marker on its own line)
        let secondInline = cmark_node_next(firstInline)
        if let secondInline {
            let t = cmark_node_get_type(secondInline)
            guard t == CMARK_NODE_SOFTBREAK || t == CMARK_NODE_LINEBREAK else {
                return nil
            }
        }

        // Remove marker node (and its trailing break) from AST before rendering body children
        cmark_node_unlink(firstInline)
        cmark_node_free(firstInline)
        if let secondInline {
            cmark_node_unlink(secondInline)
            cmark_node_free(secondInline)
        }
        let firstParagraphHasBody = (cmark_node_first_child(firstChild) != nil)
        if !firstParagraphHasBody {
            cmark_node_unlink(firstChild)
            cmark_node_free(firstChild)
        }

        var bodyHTML = ""
        var child = cmark_node_first_child(blockquote)
        while let c = child {
            bodyHTML.append(renderNodeHTML(c))
            child = cmark_node_next(c)
        }

        return """
        <div class="markdown-alert \(meta.cssClass)" dir="auto" data-sourcepos="\(startLine):1-\(endLine):1">
        <p class="markdown-alert-title"><svg class="octicon" viewBox="0 0 16 16" width="16" height="16" aria-hidden="true">\(meta.svgPath)</svg>\(meta.title)</p>
        \(bodyHTML)
        </div>
        """
    }

    // MARK: - Top-Level HTML Container Balancing & Footnote Grouping

    private static let voidHTMLTags: Set<String> = [
        "area", "base", "br", "col", "embed", "hr", "img", "input",
        "link", "meta", "param", "source", "track", "wbr"
    ]

    private static let unsafeHTMLTags: Set<String> = [
        "script", "style", "iframe", "object", "embed", "form", "textarea", "select", "button"
    ]

    static func containsUnsafeRawHTML(_ html: String) -> Bool {
        let chars = Array(html)
        let count = chars.count
        var i = 0
        while i < count {
            if chars[i] != "<" {
                i += 1
                continue
            }
            if i + 3 < count, chars[i + 1] == "!", chars[i + 2] == "-", chars[i + 3] == "-" {
                i += 4
                while i + 2 < count {
                    if chars[i] == "-" && chars[i + 1] == "-" && chars[i + 2] == ">" {
                        i += 3
                        break
                    }
                    i += 1
                }
                continue
            }
            var j = i + 1
            if j < count && chars[j] == "/" { j += 1 }
            let nameStart = j
            while j < count && (chars[j].isLetter || chars[j].isNumber || chars[j] == "-") {
                j += 1
            }
            if j > nameStart {
                let tagName = String(chars[nameStart..<j]).lowercased()
                if unsafeHTMLTags.contains(tagName) {
                    return true
                }
            }
            i = j
        }
        return false
    }

    private static func groupTopLevelUnits(_ units: [RawTopLevelUnit]) -> [RawTopLevelUnit] {
        var result: [RawTopLevelUnit] = []
        var i = 0

        while i < units.count {
            let unit = units[i]

            // 1. Group consecutive footnote definitions into a single <section class="footnotes"><ol>...</ol></section>
            if unit.isFootnoteDef {
                var j = i
                var combinedHTML = "<section class=\"footnotes\" data-footnotes><ol>"
                var combinedSrc: [String] = []
                while j < units.count && units[j].isFootnoteDef {
                    combinedHTML.append(units[j].html)
                    combinedSrc.append(units[j].rawSourceSlice)
                    j += 1
                }
                combinedHTML.append("</ol></section>")
                result.append(RawTopLevelUnit(
                    startLine: unit.startLine,
                    endLine: units[j - 1].endLine,
                    kind: .footnotes,
                    html: combinedHTML,
                    isHTMLBlock: false,
                    isFootnoteDef: true,
                    rawSourceSlice: combinedSrc.joined(separator: "\n"),
                    isReadOnlyHTML: false
                ))
                i = j
                continue
            }

            // 2. Balance unclosed top-level HTML containers (e.g., <div align="center"> ... # Title ... </div>)
            //    with an EOF safety valve: if unclosed tags never balance by EOF, mark read-only and do NOT swallow the document.
            if unit.isHTMLBlock {
                var openStack: [String] = []
                let hasStrayClosing = updateHTMLTagStack(&openStack, scanning: unit.rawSourceSlice)
                let hasUnsafe = containsUnsafeRawHTML(unit.rawSourceSlice)

                if !openStack.isEmpty {
                    var j = i + 1
                    var matchedEnd: Int? = nil
                    var groupHasMalformedOrUnsafe = hasStrayClosing || hasUnsafe
                    while j < units.count {
                        if units[j].isHTMLBlock {
                            if updateHTMLTagStack(&openStack, scanning: units[j].rawSourceSlice) {
                                groupHasMalformedOrUnsafe = true
                            }
                            if containsUnsafeRawHTML(units[j].rawSourceSlice) {
                                groupHasMalformedOrUnsafe = true
                            }
                        }
                        if openStack.isEmpty {
                            matchedEnd = j
                            break
                        }
                        j += 1
                    }

                    if let endIdx = matchedEnd {
                        let slice = units[i...endIdx]
                        let combinedHTML = slice.map(\.html).joined(separator: "\n")
                        let combinedSrc = slice.map(\.rawSourceSlice).joined(separator: "\n")
                        result.append(RawTopLevelUnit(
                            startLine: unit.startLine,
                            endLine: units[endIdx].endLine,
                            kind: .htmlGroup,
                            html: combinedHTML,
                            isHTMLBlock: true,
                            isFootnoteDef: false,
                            rawSourceSlice: combinedSrc,
                            isReadOnlyHTML: groupHasMalformedOrUnsafe
                        ))
                        i = endIdx + 1
                        continue
                    } else {
                        // EOF safety valve triggered: unclosed HTML block cannot be edited safely in-place.
                        result.append(RawTopLevelUnit(
                            startLine: unit.startLine,
                            endLine: unit.endLine,
                            kind: unit.kind,
                            html: unit.html,
                            isHTMLBlock: true,
                            isFootnoteDef: false,
                            rawSourceSlice: unit.rawSourceSlice,
                            isReadOnlyHTML: true
                        ))
                        i += 1
                        continue
                    }
                } else if hasStrayClosing || hasUnsafe {
                    result.append(RawTopLevelUnit(
                        startLine: unit.startLine,
                        endLine: unit.endLine,
                        kind: unit.kind,
                        html: unit.html,
                        isHTMLBlock: true,
                        isFootnoteDef: false,
                        rawSourceSlice: unit.rawSourceSlice,
                        isReadOnlyHTML: true
                    ))
                    i += 1
                    continue
                }
            }

            result.append(unit)
            i += 1
        }

        return result
    }

    /// Lightweight HTML container tag stack tracker.
    /// Ignores HTML comments (`<!-- ... -->`), DOCTYPE/processing instructions, void elements, and self-closing tags.
    /// Returns `true` if a stray/mismatched closing tag was encountered.
    @discardableResult
    static func updateHTMLTagStack(_ stack: inout [String], scanning html: String) -> Bool {
        let chars = Array(html)
        let count = chars.count
        var i = 0
        var hasStrayClosing = false

        while i < count {
            if chars[i] != "<" {
                i += 1
                continue
            }

            // HTML comment <!-- ... -->
            if i + 3 < count, chars[i + 1] == "!", chars[i + 2] == "-", chars[i + 3] == "-" {
                i += 4
                while i + 2 < count {
                    if chars[i] == "-" && chars[i + 1] == "-" && chars[i + 2] == ">" {
                        i += 3
                        break
                    }
                    i += 1
                }
                continue
            }

            // Declaration / processing instruction <! ... > or <? ... >
            if i + 1 < count && (chars[i + 1] == "!" || chars[i + 1] == "?") {
                i += 2
                while i < count && chars[i] != ">" { i += 1 }
                if i < count { i += 1 }
                continue
            }

            // Closing or opening tag
            var isClosing = false
            var j = i + 1
            if j < count && chars[j] == "/" {
                isClosing = true
                j += 1
            }

            let nameStart = j
            while j < count && (chars[j].isLetter || chars[j].isNumber || chars[j] == "-") {
                j += 1
            }
            guard j > nameStart else {
                i += 1
                continue
            }
            let tagName = String(chars[nameStart..<j]).lowercased()

            // Advance to closing `>`, respecting quoted attribute values
            var inSingleQuote = false
            var inDoubleQuote = false
            var selfClosing = false
            while j < count {
                let ch = chars[j]
                if inSingleQuote {
                    if ch == "'" { inSingleQuote = false }
                } else if inDoubleQuote {
                    if ch == "\"" { inDoubleQuote = false }
                } else {
                    if ch == "'" {
                        inSingleQuote = true
                    } else if ch == "\"" {
                        inDoubleQuote = true
                    } else if ch == ">" {
                        if j > nameStart && chars[j - 1] == "/" {
                            selfClosing = true
                        }
                        j += 1
                        break
                    }
                }
                j += 1
            }
            i = j

            if voidHTMLTags.contains(tagName) || selfClosing {
                continue
            }

            if isClosing {
                if let matchIdx = stack.lastIndex(of: tagName) {
                    if matchIdx != stack.count - 1 {
                        hasStrayClosing = true
                    }
                    stack.removeSubrange(matchIdx..<stack.count)
                } else {
                    hasStrayClosing = true
                }
            } else {
                stack.append(tagName)
            }
        }
        return hasStrayClosing
    }

    // MARK: - Helpers (Metadata Gap Blocks, Slugs, Hashes)

    private static func makeMetaBlock(
        slotIndex: Int,
        startLine: Int,
        endLine: Int,
        lines: [FaithfulLine],
        gitChangedLines: [Int: MarkdownBlockGitChange]
    ) -> MarkdownRenderedBlock {
        let sliceLinesArray = (startLine...endLine).map { lines[$0 - 1].text }
        let lineCount = sliceLinesArray.count
        let refLinkCount = sliceLinesArray.filter { line in
            let t = line.trimmingCharacters(in: .whitespaces)
            return t.hasPrefix("[") && t.contains("]:")
        }.count
        let commentCount = sliceLinesArray.filter { line in
            line.trimmingCharacters(in: .whitespaces).hasPrefix("<!--")
        }.count

        let label: String
        if refLinkCount > 0 {
            label = "引用链接定义 (\(refLinkCount) 条 · L\(startLine)–L\(endLine))"
        } else if commentCount > 0 {
            label = "HTML 注释 (\(lineCount) 行 · L\(startLine)–L\(endLine))"
        } else {
            label = "文档元数据 / 隐藏语法 (\(lineCount) 行 · L\(startLine)–L\(endLine))"
        }

        let preview = sliceLinesArray.first?.trimmingCharacters(in: .whitespaces) ?? ""
        let escapedLabel = escapeHTML(label)
        let escapedPreview = escapeHTML(String(preview.prefix(80)))
        let html = """
        <div class="vg-meta-capsule" data-sourcepos="\(startLine):1-\(endLine):1"><span class="vg-meta-badge">META</span><span class="vg-meta-label">\(escapedLabel)</span><code class="vg-meta-preview">\(escapedPreview)</code></div>
        """

        let gitChange = resolveGitChange(
            startLine: startLine,
            endLine: endLine,
            gitChangedLines: gitChangedLines
        )
        let blockID = "b-\(slotIndex)-meta"
        let htmlHash = computeHTMLHash(
            html: html + "\n" + sliceLinesArray.joined(separator: "\n"),
            kind: .meta,
            gitChange: gitChange
        )
        return MarkdownRenderedBlock(
            blockID: blockID,
            startLine: startLine,
            endLine: endLine,
            kind: .meta,
            htmlHash: htmlHash,
            html: html,
            gitChange: gitChange,
            isReadOnlyHTML: false
        )
    }

    private static func extractPlainText(from node: UnsafeMutablePointer<cmark_node>) -> String {
        guard let iter = cmark_iter_new(node) else { return "" }
        defer { cmark_iter_free(iter) }
        var output = ""
        while true {
            let ev = cmark_iter_next(iter)
            if ev == CMARK_EVENT_DONE { break }
            guard ev == CMARK_EVENT_ENTER, let cur = cmark_iter_get_node(iter) else { continue }
            let t = cmark_node_get_type(cur)
            if t == CMARK_NODE_TEXT || t == CMARK_NODE_CODE,
               let cLit = cmark_node_get_literal(cur) {
                output.append(String(cString: cLit))
            } else if t == CMARK_NODE_SOFTBREAK || t == CMARK_NODE_LINEBREAK {
                output.append(" ")
            }
        }
        return output
    }

    /// Computes GitHub-compatible heading anchor slug (preserving Unicode letters/CJK, digits, hyphens).
    public static func githubSlug(for headingText: String) -> String {
        let lower = headingText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var slug = ""
        for scalar in lower.unicodeScalars {
            if scalar == " " {
                slug.append("-")
            } else if scalar == "-" || scalar == "_" {
                slug.append(Character(scalar))
            } else if CharacterSet.alphanumerics.contains(scalar) {
                slug.append(Character(scalar))
            }
        }
        return slug.isEmpty ? "section" : slug
    }

    private static func makeUniqueGitHubSlug(for text: String, counts: inout [String: Int]) -> String {
        let base = githubSlug(for: text)
        let count = counts[base, default: 0]
        counts[base] = count + 1
        return count == 0 ? base : "\(base)-\(count)"
    }

    private static func injectHeadingID(_ anchorID: String, level: Int, into html: String) -> String {
        let openPrefix = "<h\(level)"
        guard let range = html.range(of: openPrefix) else { return html }
        var copy = html
        copy.insert(contentsOf: " id=\"\(escapeHTML(anchorID))\"", at: range.upperBound)
        return copy
    }

    private static func resolveGitChange(
        startLine: Int,
        endLine: Int,
        gitChangedLines: [Int: MarkdownBlockGitChange]
    ) -> MarkdownBlockGitChange {
        guard !gitChangedLines.isEmpty, startLine <= endLine else { return .none }
        var hasAdded = false
        var hasModified = false
        var hasDeleted = false
        for line in startLine...endLine {
            switch gitChangedLines[line] {
            case .some(.modified): hasModified = true
            case .some(.added): hasAdded = true
            case .some(.deleted): hasDeleted = true
            case .some(.none), nil: break
            }
        }
        if hasModified || (hasAdded && hasDeleted) { return .modified }
        if hasAdded { return .added }
        if hasDeleted { return .deleted }
        return .none
    }

    private static func computeHTMLHash(
        html: String,
        kind: MarkdownBlockKind,
        gitChange: MarkdownBlockGitChange
    ) -> String {
        let keyMaterial = "\(kind.rawValue)|\(gitChange.rawValue)|\(html)"
        return String(FaithfulTextFile.sha256Hex(of: Data(keyMaterial.utf8)).prefix(16))
    }

    private static func sliceLines(_ lines: [FaithfulLine], start: Int, end: Int) -> String {
        guard start >= 1, end >= start, end <= lines.count else { return "" }
        return lines[(start - 1)..<end].map(\.text).joined(separator: "\n")
    }

    private static func escapeHTML(_ raw: String) -> String {
        raw
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }

    private static func fallbackSingleBlock(
        file: FaithfulTextFile,
        version: Int,
        gitChangedLines: [Int: MarkdownBlockGitChange]
    ) -> MarkdownRenderDocument {
        let escaped = escapeHTML(file.normalizedText)
        let html = "<pre><code>\(escaped)</code></pre>"
        let end = max(1, file.lines.count)
        let gitChange = resolveGitChange(startLine: 1, endLine: end, gitChangedLines: gitChangedLines)
        return MarkdownRenderDocument(
            version: version,
            lineCount: file.lines.count,
            blocks: [
                MarkdownRenderedBlock(
                    blockID: "b-0-fallback",
                    startLine: 1,
                    endLine: end,
                    kind: .codeBlock,
                    htmlHash: computeHTMLHash(html: html, kind: .codeBlock, gitChange: gitChange),
                    html: html,
                    gitChange: gitChange
                )
            ],
            headings: []
        )
    }
}
