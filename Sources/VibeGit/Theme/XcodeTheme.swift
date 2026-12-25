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

    // MARK: - Islands Visual Language Tokens (Canvas, Floating Cards & Unified Brand Accent)

    static let islandCornerRadius: CGFloat = 10
    static let islandGap: CGFloat = 6
    static let controlCornerRadius: CGFloat = 6
    static let rowCornerRadius: CGFloat = 6

    /// Unified brand accent color (refined indigo-blue across Light & Dark appearances).
    static let brandAccentNS = dynamic(name: "vibegit.brandAccent", darkHex: 0x5B9BFF, lightHex: 0x2F6FED)
    static var brandAccent: Color { Color(nsColor: brandAccentNS) }

    /// Window canvas background (cool light gray in Light mode, deep charcoal in Dark mode).
    static let canvasBackgroundNS = dynamic(name: "vibegit.canvasBackground", darkHex: 0x15161A, lightHex: 0xF0F2F6)
    static var canvasBackground: Color { Color(nsColor: canvasBackgroundNS) }

    /// Floating island card surface (pure white in Light mode, elevated dark surface in Dark mode).
    static let islandSurfaceNS = dynamic(name: "vibegit.islandSurface", darkHex: 0x1F2026, lightHex: 0xFFFFFF)
    static var islandSurface: Color { Color(nsColor: islandSurfaceNS) }

    /// Subtle header bar background inside an island card.
    static let islandHeaderSurfaceNS = dynamic(name: "vibegit.islandHeaderSurface", darkHex: 0x24262D, lightHex: 0xFAFBFD)
    static var islandHeaderSurface: Color { Color(nsColor: islandHeaderSurfaceNS) }

    /// Crisp, whisper-thin border around each floating island card.
    static let islandBorderNS = dynamic(
        name: "vibegit.islandBorder",
        darkHex: 0xFFFFFF, darkAlpha: 0.09,
        lightHex: 0x0F172A, lightAlpha: 0.08
    )
    static var islandBorder: Color { Color(nsColor: islandBorderNS) }

    /// Subtle hairline divider inside an island card.
    static let islandDividerNS = dynamic(
        name: "vibegit.islandDivider",
        darkHex: 0xFFFFFF, darkAlpha: 0.07,
        lightHex: 0x0F172A, lightAlpha: 0.065
    )
    static var islandDivider: Color { Color(nsColor: islandDividerNS) }

    /// Subtle control fill (for toolbar pills, hover states, secondary badges).
    static let controlFillNS = dynamic(
        name: "vibegit.controlFill",
        darkHex: 0xFFFFFF, darkAlpha: 0.06,
        lightHex: 0x0F172A, lightAlpha: 0.045
    )
    static var controlFill: Color { Color(nsColor: controlFillNS) }

    static let controlHoverFillNS = dynamic(
        name: "vibegit.controlHoverFill",
        darkHex: 0xFFFFFF, darkAlpha: 0.11,
        lightHex: 0x0F172A, lightAlpha: 0.08
    )
    static var controlHoverFill: Color { Color(nsColor: controlHoverFillNS) }

    static let controlBorderNS = dynamic(
        name: "vibegit.controlBorder",
        darkHex: 0xFFFFFF, darkAlpha: 0.10,
        lightHex: 0x0F172A, lightAlpha: 0.09
    )
    static var controlBorder: Color { Color(nsColor: controlBorderNS) }

    /// Unified selection fill & border for lists, file trees, and commit log rows.
    static func selectionFillNSColor(isDark: Bool) -> NSColor {
        isDark ? hex(0x5B9BFF, alpha: 0.22) : hex(0x2F6FED, alpha: 0.12)
    }

    static func selectionBorderNSColor(isDark: Bool) -> NSColor {
        isDark ? hex(0x5B9BFF, alpha: 0.36) : hex(0x2F6FED, alpha: 0.22)
    }

    static var selectionFill: Color {
        Color(nsColor: dynamic(
            name: "vibegit.selectionFill",
            darkHex: 0x5B9BFF, darkAlpha: 0.22,
            lightHex: 0x2F6FED, lightAlpha: 0.12
        ))
    }

    static var selectionBorder: Color {
        Color(nsColor: dynamic(
            name: "vibegit.selectionBorder",
            darkHex: 0x5B9BFF, darkAlpha: 0.36,
            lightHex: 0x2F6FED, lightAlpha: 0.22
        ))
    }

    static var rowHoverFill: Color {
        Color(nsColor: dynamic(
            name: "vibegit.rowHoverFill",
            darkHex: 0xFFFFFF, darkAlpha: 0.05,
            lightHex: 0x0F172A, lightAlpha: 0.04
        ))
    }

    // MARK: - Commit Log Pushed / Unpushed Row Backgrounds

    static func logUnpushedRowBackground(isDark: Bool) -> NSColor {
        isDark ? hex(0xD29922, alpha: 0.08) : hex(0xDBAB09, alpha: 0.06)
    }

    static func logPushedRowBackground(isDark: Bool) -> NSColor {
        .clear
    }

    static func logUnpushedIndicatorColor(isDark: Bool) -> NSColor {
        isDark ? hex(0xE3B341, alpha: 0.90) : hex(0xD99B00, alpha: 0.85)
    }

    static func logPushedIndicatorColor(isDark: Bool) -> NSColor {
        isDark ? hex(0x3FB950, alpha: 0.55) : hex(0x2DA44E, alpha: 0.45)
    }

    static var logUnpushedLegendColor: Color {
        Color(nsColor: dynamic(
            name: "xcode.logUnpushedLegend",
            darkHex: 0xE3B341,
            darkAlpha: 0.85,
            lightHex: 0xD99B00,
            lightAlpha: 0.85
        ))
    }

    static var logPushedLegendColor: Color {
        Color(nsColor: dynamic(
            name: "xcode.logPushedLegend",
            darkHex: 0x3FB950,
            darkAlpha: 0.60,
            lightHex: 0x2DA44E,
            lightAlpha: 0.50
        ))
    }
}

// MARK: - Islands Card & Shared Chrome Components

struct IslandCardModifier: ViewModifier {
    var cornerRadius: CGFloat = XcodeTheme.islandCornerRadius

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        content
            .background(XcodeTheme.islandSurface)
            .clipShape(shape)
            .overlay(
                shape
                    .strokeBorder(XcodeTheme.islandBorder, lineWidth: 1)
                    .allowsHitTesting(false)
            )
            .shadow(color: Color.black.opacity(0.035), radius: 2, x: 0, y: 1)
    }
}

struct IslandDivider: View {
    var body: some View {
        Rectangle()
            .fill(XcodeTheme.islandDivider)
            .frame(height: 1)
    }
}

struct IslandIconButton: View {
    let systemImage: String
    var label: String? = nil
    var badgeCount: Int = 0
    var tint: Color = .secondary
    var isActive: Bool = false
    var helpText: String = ""
    let action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 3) {
                Image(systemName: systemImage)
                    .font(.system(size: 11, weight: isActive ? .semibold : .medium))
                if let label {
                    Text(label)
                        .font(.system(size: 11, weight: .medium))
                        .lineLimit(1)
                }
                if badgeCount > 0 {
                    Text("\(badgeCount)")
                        .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                        .padding(.horizontal, 4)
                        .padding(.vertical, 0.5)
                        .background(XcodeTheme.brandAccent.opacity(0.16))
                        .foregroundStyle(XcodeTheme.brandAccent)
                        .clipShape(Capsule())
                }
            }
            .foregroundStyle(isActive ? XcodeTheme.brandAccent : (isHovering ? Color.primary : tint))
            .padding(.horizontal, label == nil && badgeCount == 0 ? 5 : 7)
            .padding(.vertical, 4)
            .background(
                RoundedRectangle(cornerRadius: XcodeTheme.controlCornerRadius, style: .continuous)
                    .fill(isActive ? XcodeTheme.selectionFill : (isHovering ? XcodeTheme.controlHoverFill : Color.clear))
            )
            .contentShape(RoundedRectangle(cornerRadius: XcodeTheme.controlCornerRadius, style: .continuous))
        }
        .buttonStyle(.plain)
        .fixedSize(horizontal: true, vertical: false)
        .onHover { isHovering = $0 }
        .instantTooltip(helpText)
    }
}

extension View {
    func islandCard(cornerRadius: CGFloat = XcodeTheme.islandCornerRadius) -> some View {
        modifier(IslandCardModifier(cornerRadius: cornerRadius))
    }
}
