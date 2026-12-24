import SwiftUI
import AppKit

/// Centralized native macOS Xcode typography & Default (Dark) / Default (Light) color system.
enum XcodeTheme {
    // MARK: - Code Font Size Bounds

    static let defaultCodeFontSize: CGFloat = 12.5
    static let minCodeFontSize: CGFloat = 11.0
    static let maxCodeFontSize: CGFloat = 16.0
    static let codeFontStep: CGFloat = 0.5

    // MARK: - SwiftUI Typography Scale (Aligned with Xcode Navigator / Inspector / Toolbar)

    static let panelHeader: Font = .system(size: 12, weight: .semibold)
    static let sidebarPrimary: Font = .system(size: 13, weight: .regular)
    static let sidebarFolder: Font = .system(size: 12.5, weight: .medium)
    static let sidebarSecondary: Font = .system(size: 11, weight: .regular)
    static let sidebarBranchMono: Font = .system(size: 11, weight: .regular, design: .monospaced)
    static let monoBadge: Font = .system(size: 11, weight: .regular, design: .monospaced)
    static let monoBadgeBold: Font = .system(size: 11, weight: .semibold, design: .monospaced)
    static let commitDetailSubject: Font = .system(size: 13.5, weight: .semibold)
    static let commitDetailBody: Font = .system(size: 12.5, weight: .regular, design: .monospaced)
    static let commitDetailMeta: Font = .system(size: 11.5, weight: .regular)
    static let commitDetailMetaMono: Font = .system(size: 11.5, weight: .regular, design: .monospaced)
    static let toolbarControl: Font = .system(size: 12, weight: .regular)
    static let toolbarTitle: Font = .system(size: 13, weight: .semibold)

    static func commitInputFont(codeFontSize: CGFloat) -> Font {
        .system(size: codeFontSize, weight: .regular, design: .monospaced)
    }

    // MARK: - AppKit Log Table Fonts

    static var logSubjectNSFont: NSFont { .systemFont(ofSize: 12.5, weight: .regular) }
    static var logMetaNSFont: NSFont { .systemFont(ofSize: 11.5, weight: .regular) }
    static var logHashNSFont: NSFont { .monospacedSystemFont(ofSize: 11.5, weight: .regular) }
    static let logRowHeight: CGFloat = 26

    // MARK: - AppKit Code Editor Fonts & Paragraph Style

    static func isDarkAppearance(_ appearance: NSAppearance? = nil) -> Bool {
        let effective = appearance ?? NSAppearance.currentDrawing()
        return effective.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    }

    /// SF Mono body font: Medium in Dark mode (crisp like Xcode), Regular in Light mode.
    static func codeFont(size: CGFloat = defaultCodeFontSize, isDark: Bool) -> NSFont {
        NSFont.monospacedSystemFont(ofSize: size, weight: isDark ? .medium : .regular)
    }

    /// SF Mono keyword font: Bold in Dark mode, Semibold in Light mode.
    static func codeKeywordFont(size: CGFloat = defaultCodeFontSize, isDark: Bool) -> NSFont {
        NSFont.monospacedSystemFont(ofSize: size, weight: isDark ? .bold : .semibold)
    }

    /// SF Mono MARK/TODO comment font: always Bold in both appearances.
    static func codeMarkFont(size: CGFloat = defaultCodeFontSize) -> NSFont {
        NSFont.monospacedSystemFont(ofSize: size, weight: .bold)
    }

    static func gutterLineNumberFont(codeFontSize: CGFloat = defaultCodeFontSize) -> NSFont {
        let size = max(10.5, min(12.5, codeFontSize - 1.5))
        return NSFont.monospacedDigitSystemFont(ofSize: size, weight: .regular)
    }

    static func codeParagraphStyle(fontSize: CGFloat = defaultCodeFontSize) -> NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.lineHeightMultiple = 1.28
        style.minimumLineHeight = ceil(fontSize * 1.48)
        return style
    }

    static func codeTypingAttributes(size: CGFloat = defaultCodeFontSize, isDark: Bool) -> [NSAttributedString.Key: Any] {
        [
            .font: codeFont(size: size, isDark: isDark),
            .foregroundColor: plainText(isDark: isDark),
            .paragraphStyle: codeParagraphStyle(fontSize: size)
        ]
    }

    // MARK: - Dynamic Color Builder

    private static func hex(_ rgb: UInt32, alpha: CGFloat = 1.0) -> NSColor {
        let r = CGFloat((rgb >> 16) & 0xFF) / 255.0
        let g = CGFloat((rgb >> 8) & 0xFF) / 255.0
        let b = CGFloat(rgb & 0xFF) / 255.0
        return NSColor(srgbRed: r, green: g, blue: b, alpha: alpha)
    }

    private static func dynamic(
        name: String,
        darkHex: UInt32,
        darkAlpha: CGFloat = 1.0,
        lightHex: UInt32,
        lightAlpha: CGFloat = 1.0
    ) -> NSColor {
        NSColor(name: NSColor.Name(name)) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            return isDark ? hex(darkHex, alpha: darkAlpha) : hex(lightHex, alpha: lightAlpha)
        }
    }

    // MARK: - Xcode Editor Chrome Colors (Dynamic)

    static let editorBackground = dynamic(name: "xcode.editorBackground", darkHex: 0x1F1F24, lightHex: 0xFFFFFF)
    static let editorGutterBackground = dynamic(name: "xcode.editorGutterBackground", darkHex: 0x1F1F24, lightHex: 0xFFFFFF)
    static let editorGutterSeparator = dynamic(name: "xcode.editorGutterSeparator", darkHex: 0xFFFFFF, darkAlpha: 0.08, lightHex: 0x000000, lightAlpha: 0.08)
    static let editorLineNumber = dynamic(name: "xcode.editorLineNumber", darkHex: 0x6C7986, darkAlpha: 0.78, lightHex: 0x8E8E93, lightAlpha: 1.0)
    static let editorCurrentLineNumber = dynamic(name: "xcode.editorCurrentLineNumber", darkHex: 0xFFFFFF, darkAlpha: 0.85, lightHex: 0x1D1D1F, lightAlpha: 0.90)
    static let editorCurrentLine = dynamic(name: "xcode.editorCurrentLine", darkHex: 0x23252B, lightHex: 0xE8F2FF)
    static let editorSelection = dynamic(name: "xcode.editorSelection", darkHex: 0x515B70, lightHex: 0xA4CDFF)

    static func editorBackgroundColor(isDark: Bool) -> NSColor {
        isDark ? hex(0x1F1F24) : hex(0xFFFFFF)
    }

    static func editorGutterBackgroundColor(isDark: Bool) -> NSColor {
        isDark ? hex(0x1F1F24) : hex(0xFFFFFF)
    }

    static func editorGutterSeparatorColor(isDark: Bool) -> NSColor {
        isDark ? hex(0xFFFFFF, alpha: 0.08) : hex(0x000000, alpha: 0.08)
    }

    static func editorLineNumberColor(isDark: Bool) -> NSColor {
        isDark ? hex(0x6C7986, alpha: 0.78) : hex(0x8E8E93)
    }

    static func editorCurrentLineNumberColor(isDark: Bool) -> NSColor {
        isDark ? hex(0xFFFFFF, alpha: 0.85) : hex(0x1D1D1F, alpha: 0.90)
    }

    static func editorCurrentLineColor(isDark: Bool) -> NSColor {
        isDark ? hex(0x23252B) : hex(0xE8F2FF)
    }

    static func editorSelectionColor(isDark: Bool) -> NSColor {
        isDark ? hex(0x515B70) : hex(0xA4CDFF)
    }

    static var editorBackgroundColor: Color {
        Color(nsColor: editorBackground)
    }

    // MARK: - Xcode Syntax Colors (Exact Default Dark / Default Light RGB)

    static func plainText(isDark: Bool) -> NSColor {
        isDark ? hex(0xFFFFFF, alpha: 0.85) : hex(0x000000, alpha: 0.85)
    }

    static func keyword(isDark: Bool) -> NSColor {
        isDark ? hex(0xFC5FA3) : hex(0x9B2393)
    }

    static func string(isDark: Bool) -> NSColor {
        isDark ? hex(0xFC6A5D) : hex(0xC41A16)
    }

    static func number(isDark: Bool) -> NSColor {
        isDark ? hex(0xD0BF69) : hex(0x1C00CF)
    }

    static func comment(isDark: Bool) -> NSColor {
        isDark ? hex(0x6C7986) : hex(0x5D6C79)
    }

    static func markComment(isDark: Bool) -> NSColor {
        isDark ? hex(0x92A1B1) : hex(0x4A5560)
    }

    static func preprocessor(isDark: Bool) -> NSColor {
        isDark ? hex(0xFD8F3F) : hex(0x643820)
    }

    static func attribute(isDark: Bool) -> NSColor {
        isDark ? hex(0xBF8555) : hex(0x815F03)
    }

    static func typeDeclaration(isDark: Bool) -> NSColor {
        isDark ? hex(0x5DD8FF) : hex(0x0B4F79)
    }

    static func funcDeclaration(isDark: Bool) -> NSColor {
        isDark ? hex(0x41A1C0) : hex(0x0F68A0)
    }

    static func systemType(isDark: Bool) -> NSColor {
        isDark ? hex(0xD0A8FF) : hex(0x3900A0)
    }

    static func typeReference(isDark: Bool) -> NSColor {
        isDark ? hex(0x9EF1DD) : hex(0x1C464A)
    }

    static func functionOrProperty(isDark: Bool) -> NSColor {
        isDark ? hex(0x67B7A4) : hex(0x326D74)
    }

    static func url(isDark: Bool) -> NSColor {
        isDark ? hex(0x5482FF) : hex(0x0E0EFF)
    }

    // MARK: - Soft Diff Line Backgrounds

    static func diffAddedBackground(isDark: Bool) -> NSColor {
        isDark ? hex(0x2EA043, alpha: 0.16) : hex(0x28A745, alpha: 0.13)
    }

    static func diffDeletedBackground(isDark: Bool) -> NSColor {
        isDark ? hex(0xF85149, alpha: 0.17) : hex(0xD73A49, alpha: 0.13)
    }

    static func diffModifiedBackground(isDark: Bool) -> NSColor {
        isDark ? hex(0xD29922, alpha: 0.16) : hex(0xDBAB09, alpha: 0.15)
    }

    static func diffBackground(for highlight: SideLineHighlight, isDark: Bool) -> NSColor {
        switch highlight {
        case .added: return diffAddedBackground(isDark: isDark)
        case .deleted: return diffDeletedBackground(isDark: isDark)
        case .modified: return diffModifiedBackground(isDark: isDark)
        case .unchanged: return .clear
        }
    }

    // MARK: - Inline Word-Level Diff Highlights (Higher Contrast Local Accents)

    static func diffAddedInline(isDark: Bool) -> NSColor {
        isDark ? hex(0x2EA043, alpha: 0.38) : hex(0x28A745, alpha: 0.30)
    }

    static func diffDeletedInline(isDark: Bool) -> NSColor {
        isDark ? hex(0xF85149, alpha: 0.40) : hex(0xD73A49, alpha: 0.30)
    }

    static func diffModifiedInline(isDark: Bool) -> NSColor {
        isDark ? hex(0xD29922, alpha: 0.38) : hex(0xDBAB09, alpha: 0.34)
    }

    // MARK: - Commit Log Pushed / Unpushed Row Backgrounds

    static func logUnpushedRowBackground(isDark: Bool) -> NSColor {
        isDark ? hex(0xD29922, alpha: 0.16) : hex(0xDBAB09, alpha: 0.14)
    }

    static func logPushedRowBackground(isDark: Bool) -> NSColor {
        isDark ? hex(0x2EA043, alpha: 0.07) : hex(0x28A745, alpha: 0.06)
    }

    static var logUnpushedLegendColor: Color {
        Color(nsColor: dynamic(
            name: "xcode.logUnpushedLegend",
            darkHex: 0xD29922,
            darkAlpha: 0.55,
            lightHex: 0xDBAB09,
            lightAlpha: 0.55
        ))
    }

    static var logPushedLegendColor: Color {
        Color(nsColor: dynamic(
            name: "xcode.logPushedLegend",
            darkHex: 0x2EA043,
            darkAlpha: 0.45,
            lightHex: 0x28A745,
            lightAlpha: 0.40
        ))
    }
}
