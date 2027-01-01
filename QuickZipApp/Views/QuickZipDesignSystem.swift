import AppKit
import Observation
import SwiftUI

// MARK: - Single-Source Token Aliases (Quick Suite Design System v2.0)

enum QuickSuiteRadii {
    /// Floating shell cards (sidebar, unified main workbench container) — 14 pt
    static let shell: CGFloat = QuickDesignTokens.Radii.shell
    /// Popovers, panels, settings cards, Bento cards — 12 pt
    static let panel: CGFloat = QuickDesignTokens.Radii.panel
    /// Sidebar nav items, file rows, list rows, custom input containers — 8 pt
    static let item: CGFloat = QuickDesignTokens.Radii.item
    /// Small controls, shortcut caps, mini thumbnail frames — 6 pt
    static let sm: CGFloat = QuickDesignTokens.Radii.sm
    /// Capsules, segmented controls, Dynamic Island — 999 pt
    static let pill: CGFloat = QuickDesignTokens.Radii.pill
}

enum QuickSuiteTypography {
    /// Auxiliary caption / metadata — 11 pt
    static let captionSize: CGFloat = QuickDesignTokens.Typography.caption
    /// Standard body / form labels / buttons — 13 pt
    static let bodySize: CGFloat = QuickDesignTokens.Typography.body
    /// Section / card / sheet title — 15 pt
    static let titleSize: CGFloat = QuickDesignTokens.Typography.title
    /// Primary page title — 20 pt
    static let pageTitleSize: CGFloat = QuickDesignTokens.Typography.pageTitle
    /// Monospaced paths / versions / counters — 12 pt
    static let monoSize: CGFloat = QuickDesignTokens.Typography.mono

    static var caption: Font { QuickDesignTokens.Typography.captionFont }
    static var body: Font { QuickDesignTokens.Typography.bodyFont }
    static var bodyMedium: Font { QuickDesignTokens.Typography.bodyMediumFont }
    static var title: Font { QuickDesignTokens.Typography.titleFont }
    static var pageTitle: Font { QuickDesignTokens.Typography.pageTitleFont }
    static var mono: Font { QuickDesignTokens.Typography.monoFont }
}

enum QuickSuiteGeometry {
    static let titlebarHeight: CGFloat = QuickDesignTokens.Geometry.titlebarHeight
    static let trafficLightCenterY: CGFloat = QuickDesignTokens.Geometry.trafficLightCenterY
    static let trafficLightSafeLeading: CGFloat = QuickDesignTokens.Geometry.trafficLightSafeLeading
    static let capsuleHeight: CGFloat = QuickDesignTokens.Geometry.capsuleHeight
    static let capsuleButtonSize: CGFloat = QuickDesignTokens.Geometry.capsuleButtonSize
    static let sidebarInset: CGFloat = QuickDesignTokens.Geometry.sidebarInset
    /// Unified form left label column width across all workspaces & sheets — 96 pt
    static let formLabelWidth: CGFloat = QuickDesignTokens.Geometry.formLabelWidth
    /// Unified height for text fields, path pickers, and segmented controls — 32 pt
    static let formControlHeight: CGFloat = QuickDesignTokens.Geometry.formControlHeight
}

enum QuickSuiteSprings {
    /// Fast tactile spring (`0.22 / 0.10`) for button press, hover reveals, field validation recovery
    static let snappy = QuickDesignTokens.Springs.snappy
    /// Smooth sliding spring (`0.35 / 0.14`) for segmented slider, sidebar indicator, anchor scroll
    static let gentle = QuickDesignTokens.Springs.gentle
    /// Expressive spring (`0.42 / 0.22`) for Dynamic Island expansion, drop bounce, checkmark pop
    static let bouncy = QuickDesignTokens.Springs.bouncy
}

// MARK: - Color Hex Helper

extension Color {
    init(hex: UInt32, opacity: Double = 1.0) {
        let r = Double((hex >> 16) & 0xFF) / 255.0
        let g = Double((hex >> 8) & 0xFF) / 255.0
        let b = Double(hex & 0xFF) / 255.0
        self.init(.sRGB, red: r, green: g, blue: b, opacity: opacity)
    }
}

// MARK: - Appearance Mode & 4 Paired AAA Natural Palettes

enum QuickSuiteAppearanceMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case light
    case system
    case dark

    var id: String { rawValue }

    var displayTitle: String {
        switch self {
        case .light: return "白日"
        case .system: return "跟随系统"
        case .dark: return "夜晚"
        }
    }

    var systemImage: String {
        switch self {
        case .light: return "sun.max"
        case .system: return "circle.lefthalf.filled"
        case .dark: return "moon.stars"
        }
    }

    var preferredColorScheme: ColorScheme? {
        switch self {
        case .light: return .light
        case .system: return nil
        case .dark: return .dark
        }
    }
}

struct QuickSuitePalette: Equatable, Sendable {
    let preset: QuickSuiteThemePreset
    let tokens: QuickDesignTokens.Palette

    var isDark: Bool { tokens.isDark }

    // Canonical hex values (single-source from `QuickDesignTokens`)
    var canvasHex: UInt32 { tokens.canvasHexValue }
    var surfaceHex: UInt32 { tokens.surfaceHexValue }
    var elevatedHex: UInt32 { tokens.elevatedHexValue }
    var sidebarHex: UInt32 { tokens.sidebarHexValue }
    var accentHex: UInt32 { tokens.accentHexValue }
    var textHex: UInt32 { tokens.textHexValue }

    // Core surface & ink colors
    var canvas: Color { tokens.canvas }
    var surface: Color { tokens.surface }
    var elevated: Color { tokens.elevated }
    var sidebar: Color { tokens.sidebar }
    var accent: Color { tokens.accent }
    var accentHover: Color { tokens.accentHover }
    var onAccent: Color { tokens.onAccent }
    var text: Color { tokens.text }
    var secondaryText: Color { tokens.textSecondary }
    var tertiaryText: Color { tokens.muted }

    /// Translucent elevated content surface layered over system Material so content cards
    /// and the floating sidebar belong to the same airy Liquid Glass system.
    /// Daytime opacity is tuned to 82% (within the 78–85% v2.0 spec) with solid fallback under Reduce Transparency.
    var elevatedSurface: Color {
        isDark
            ? tokens.elevatedRGB.color(opacity: 0.86)
            : tokens.elevatedRGB.color(opacity: 0.82)
    }

    // Dual-hue ambient backdrop tones
    var ambientPrimary: Color { tokens.ambientPrimary }
    var ambientSecondary: Color { tokens.ambientSecondary }
    var ambientOpacityPrimary: Double { tokens.ambientOpacityPrimary }
    var ambientOpacitySecondary: Double { tokens.ambientOpacitySecondary }

    // Unified selection contract (accent 12% bg + accent text + 3pt left bar)
    var selectionBg: Color { tokens.selectionBg }
    var selectionFg: Color { tokens.selectionFg }
    var selectionIndicator: Color { tokens.selectionIndicator }

    // Derived semantic colors harmonized per palette
    var semantic: QuickDesignTokens.SemanticColors { tokens.semantic }
    var success: QuickDesignTokens.SemanticColor { tokens.semantic.success }
    var warning: QuickDesignTokens.SemanticColor { tokens.semantic.warning }
    var danger: QuickDesignTokens.SemanticColor { tokens.semantic.danger }
    var info: QuickDesignTokens.SemanticColor { tokens.semantic.info }

    // Hairline borders, dividers & interactive fills
    var border: Color {
        tokens.borderBaseRGB.color(opacity: isDark ? 0.12 : 0.105)
    }

    var controlBorder: Color { tokens.borderControl }
    var subtleFill: Color { tokens.subtleFill }
    var hoverFill: Color { tokens.hoverFill }
    var divider: Color { tokens.divider }

    // Dynamic Island tokens
    var islandBg: Color { tokens.islandBg }
    var islandSolidBg: Color { tokens.islandSolidBg }
    var islandBorder: Color { tokens.islandBorder }
    var islandHighlight: Color { tokens.islandHighlight }
    var islandText: Color { tokens.islandText }

    var topHighlightOpacity: Double {
        isDark ? 0.18 : 0.85
    }
}

enum QuickSuiteThemePreset: String, Codable, CaseIterable, Identifiable, Sendable {
    case classic
    case paperBasalt = "paper-basalt"
    case mossPine = "moss-pine"
    case glacierTide = "glacier-tide"

    var id: String { rawValue }

    var tokenPresetID: QuickDesignTokens.PresetID {
        switch self {
        case .classic: return .classic
        case .paperBasalt: return .paperBasalt
        case .mossPine: return .mossPine
        case .glacierTide: return .glacierTide
        }
    }

    var displayName: String { tokenPresetID.displayName }

    var subtitle: String {
        switch self {
        case .classic: return "柔灰纸感与双层炭灰"
        case .paperBasalt: return "护眼暖纸与玄武深夜"
        case .mossPine: return "青苔笔记与松林深夜"
        case .glacierTide: return "冰岩浅蓝与深海暗潮"
        }
    }

    func palette(for colorScheme: ColorScheme) -> QuickSuitePalette {
        palette(isDark: colorScheme == .dark)
    }

    func palette(isDark: Bool) -> QuickSuitePalette {
        QuickSuitePalette(
            preset: self,
            tokens: QuickDesignTokens.palette(for: tokenPresetID, isDark: isDark)
        )
    }
}

/// Persisted dual-mode appearance & natural palette store for QuickZip.
/// Stored in UserDefaults so QuickZipFinder.appex and existing `settings.json` stay untouched.
@MainActor
@Observable
final class QuickSuiteThemeStore {
    static let shared = QuickSuiteThemeStore()

    static let appearanceModeKey = "quicksuite.appearanceMode"
    static let themePresetKey = "quicksuite.themePreset"

    @ObservationIgnored private let defaults: UserDefaults

    var appearanceMode: QuickSuiteAppearanceMode {
        didSet {
            defaults.set(appearanceMode.rawValue, forKey: Self.appearanceModeKey)
        }
    }

    var preset: QuickSuiteThemePreset {
        didSet {
            defaults.set(preset.rawValue, forKey: Self.themePresetKey)
        }
    }

    init(userDefaults: UserDefaults = .standard) {
        self.defaults = userDefaults
        let rawMode = userDefaults.string(forKey: Self.appearanceModeKey)
        self.appearanceMode = rawMode.flatMap(QuickSuiteAppearanceMode.init(rawValue:)) ?? .system
        let rawPreset = userDefaults.string(forKey: Self.themePresetKey)
        self.preset = rawPreset.flatMap(QuickSuiteThemePreset.init(rawValue:)) ?? .classic
    }

    /// Priority: `debugOverride` (P3 screenshot driver) > explicit user mode > system appearance.
    func preferredColorScheme(debugOverride: ColorScheme? = nil) -> ColorScheme? {
        debugOverride ?? appearanceMode.preferredColorScheme
    }

    func resolvedColorScheme(systemScheme: ColorScheme, debugOverride: ColorScheme? = nil) -> ColorScheme {
        if let debugOverride {
            return debugOverride
        }
        return appearanceMode.preferredColorScheme ?? systemScheme
    }

    func palette(for colorScheme: ColorScheme) -> QuickSuitePalette {
        preset.palette(for: colorScheme)
    }

    /// Single-click shortcut on topbar sun/moon button: flips directly between Light and Dark.
    func toggleLightDark(currentScheme: ColorScheme) {
        appearanceMode = currentScheme == .dark ? .light : .dark
    }

    /// Right-click shortcut on topbar sun/moon button: restores Follow System mode.
    func resetToSystemAppearance() {
        appearanceMode = .system
    }
}

private struct QuickSuitePaletteKey: EnvironmentKey {
    static let defaultValue: QuickSuitePalette = QuickSuiteThemePreset.classic.palette(for: .light)
}

extension EnvironmentValues {
    var quickSuitePalette: QuickSuitePalette {
        get { self[QuickSuitePaletteKey.self] }
        set { self[QuickSuitePaletteKey.self] = newValue }
    }
}

/// Keeps the hosting `NSWindow`'s AppKit appearance synchronized with the chosen color scheme
/// so native scrollbars, table headers, sheets, and titlebar chrome never mismatch.
struct WindowAppearanceSyncView: NSViewRepresentable {
    let colorScheme: ColorScheme?

    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        DispatchQueue.main.async {
            apply(to: view.window)
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        DispatchQueue.main.async {
            apply(to: nsView.window)
        }
    }

    private func apply(to window: NSWindow?) {
        guard let window else { return }
        let target: NSAppearance?
        switch colorScheme {
        case .dark: target = NSAppearance(named: .darkAqua)
        case .light: target = NSAppearance(named: .aqua)
        case nil: target = nil
        @unknown default: target = nil
        }
        if window.appearance?.name != target?.name {
            window.appearance = target
        }
    }
}

// MARK: - Exception-Only Status Pill (Palette-Derived Semantic Colors)

enum QuickZipPillTone {
    case accent
    case green
    case orange
    case neutral
    case red
    case info

    func foreground(palette: QuickSuitePalette) -> Color {
        switch self {
        case .accent: return palette.accent
        case .green: return palette.success.fg
        case .orange: return palette.warning.fg
        case .neutral: return palette.secondaryText
        case .red: return palette.danger.fg
        case .info: return palette.info.fg
        }
    }

    func background(palette: QuickSuitePalette) -> Color {
        switch self {
        case .accent: return palette.selectionBg
        case .green: return palette.success.bg
        case .orange: return palette.warning.bg
        case .neutral: return palette.subtleFill
        case .red: return palette.danger.bg
        case .info: return palette.info.bg
        }
    }

    func border(palette: QuickSuitePalette) -> Color {
        switch self {
        case .accent: return palette.accent.opacity(palette.isDark ? 0.24 : 0.18)
        case .green: return palette.success.border
        case .orange: return palette.warning.border
        case .neutral: return palette.border
        case .red: return palette.danger.border
        case .info: return palette.info.border
        }
    }
}

/// Compact pill reserved strictly for actionable anomalies / security alerts (Badge Contract §5.2).
struct QuickZipStatusPill: View {
    let text: String
    var tone: QuickZipPillTone = .accent

    @Environment(\.quickSuitePalette) private var palette

    var body: some View {
        Text(text)
            .font(QuickSuiteTypography.caption)
            .monospacedDigit()
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .foregroundStyle(tone.foreground(palette: palette))
            .padding(.horizontal, 9)
            .padding(.vertical, 3.5)
            .background(tone.background(palette: palette), in: Capsule())
            .overlay(
                Capsule()
                    .strokeBorder(tone.border(palette: palette), lineWidth: 0.75)
            )
    }
}

// MARK: - Three-Tier Liquid Glass Modifiers (capsule / sidebar / popover)

/// Unified three-tier Liquid Glass surface backed by `QuickDesignTokens.Glass`.
/// - `capsule` (most transparent, ultraThin)
/// - `sidebar` (medium, thin)
/// - `popover` (most solid, regular)
/// Respects macOS 26 `.glassEffect` when available, calibrates material on macOS 14–15,
/// and degrades cleanly to opaque high-contrast surfaces under `accessibilityReduceTransparency`.
struct QuickGlassTierModifier: ViewModifier {
    let tier: QuickDesignTokens.GlassTier
    let cornerRadius: CGFloat
    var isCapsuleShape: Bool = false
    var interactive: Bool = false

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.quickSuitePalette) private var palette

    func body(content: Content) -> some View {
        let isDark = colorScheme == .dark
        let highContrast = contrast == .increased
        let spec = tier.spec
        let borderOpacity = spec.borderOpacity(
            isDark: isDark,
            highContrast: highContrast,
            reducedTransparency: reduceTransparency
        )
        let highlightOpacity = spec.topHighlightOpacity(
            isDark: isDark,
            reducedTransparency: reduceTransparency || highContrast
        )
        let rimHighlightOpacity = spec.rimHighlightOpacity(
            isDark: isDark,
            reducedTransparency: reduceTransparency || highContrast
        )

        if isCapsuleShape {
            capsuleBody(
                content: content,
                spec: spec,
                isDark: isDark,
                highContrast: highContrast,
                borderOpacity: borderOpacity,
                highlightOpacity: highlightOpacity,
                rimHighlightOpacity: rimHighlightOpacity
            )
        } else {
            roundedRectBody(
                content: content,
                spec: spec,
                isDark: isDark,
                highContrast: highContrast,
                borderOpacity: borderOpacity,
                highlightOpacity: highlightOpacity,
                rimHighlightOpacity: rimHighlightOpacity
            )
        }
    }

    @ViewBuilder
    private func capsuleBody(
        content: Content,
        spec: QuickDesignTokens.GlassTierSpec,
        isDark: Bool,
        highContrast: Bool,
        borderOpacity: Double,
        highlightOpacity: Double,
        rimHighlightOpacity: Double
    ) -> some View {
        let borderWidth = spec.innerBorderWidth
        if reduceTransparency || highContrast {
            content
                .background(spec.reducedTransparencyFill(palette: palette.tokens), in: Capsule())
                .overlay(
                    Capsule().strokeBorder(
                        palette.tokens.borderBaseRGB.color(opacity: borderOpacity),
                        lineWidth: borderWidth
                    )
                )
        } else if #available(macOS 26.0, *) {
            content
                .glassEffect(interactive ? .regular.interactive() : .regular, in: .capsule)
                .overlay(
                    Capsule().strokeBorder(
                        palette.tokens.borderBaseRGB.color(opacity: borderOpacity),
                        lineWidth: borderWidth
                    )
                )
                .overlay(
                    Capsule()
                        .inset(by: borderWidth)
                        .strokeBorder(
                            Color.white.opacity(rimHighlightOpacity),
                            lineWidth: borderWidth
                        )
                )
                .overlay(
                    Capsule()
                        .inset(by: borderWidth)
                        .strokeBorder(
                            LinearGradient(
                                colors: [Color.white.opacity(highlightOpacity), .clear],
                                startPoint: .top,
                                endPoint: .center
                            ),
                            lineWidth: borderWidth
                        )
                )
        } else {
            content
                .background {
                    Capsule()
                        .fill(spec.material(isDark: isDark))
                        .overlay(
                            Capsule().fill(
                                palette.tokens.tintColor(
                                    for: spec.tintRole,
                                    opacity: spec.tintOpacity(isDark: isDark)
                                )
                            )
                        )
                        .overlay(
                            Capsule().fill(sheenGradient(isDark: isDark, tier: spec.tier))
                        )
                }
                .overlay(
                    Capsule().strokeBorder(
                        palette.tokens.borderBaseRGB.color(opacity: borderOpacity),
                        lineWidth: borderWidth
                    )
                )
                .overlay(
                    Capsule()
                        .inset(by: borderWidth)
                        .strokeBorder(
                            Color.white.opacity(rimHighlightOpacity),
                            lineWidth: borderWidth
                        )
                )
                .overlay(
                    Capsule()
                        .inset(by: borderWidth)
                        .strokeBorder(
                            LinearGradient(
                                colors: [Color.white.opacity(highlightOpacity), .clear],
                                startPoint: .top,
                                endPoint: .center
                            ),
                            lineWidth: borderWidth
                        )
                )
                .shadow(
                    color: Color.black.opacity(spec.shadowOpacity(isDark: isDark)),
                    radius: spec.shadowRadius,
                    x: 0,
                    y: spec.shadowY
                )
        }
    }

    @ViewBuilder
    private func roundedRectBody(
        content: Content,
        spec: QuickDesignTokens.GlassTierSpec,
        isDark: Bool,
        highContrast: Bool,
        borderOpacity: Double,
        highlightOpacity: Double,
        rimHighlightOpacity: Double
    ) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let innerShape = RoundedRectangle(cornerRadius: max(0, cornerRadius - spec.innerBorderWidth), style: .continuous)
        let borderWidth = spec.innerBorderWidth

        if reduceTransparency || highContrast {
            content
                .background(spec.reducedTransparencyFill(palette: palette.tokens), in: shape)
                .overlay(
                    shape.strokeBorder(
                        palette.tokens.borderBaseRGB.color(opacity: borderOpacity),
                        lineWidth: borderWidth
                    )
                )
        } else if #available(macOS 26.0, *), tier == .sidebar {
            content
                .glassEffect(.regular, in: .rect(cornerRadius: cornerRadius, style: .continuous))
                .overlay(
                    shape.strokeBorder(
                        palette.tokens.borderBaseRGB.color(opacity: borderOpacity),
                        lineWidth: borderWidth
                    )
                )
                .overlay(
                    innerShape
                        .strokeBorder(
                            Color.white.opacity(rimHighlightOpacity),
                            lineWidth: borderWidth
                        )
                        .padding(borderWidth)
                )
                .overlay(
                    innerShape
                        .strokeBorder(
                            LinearGradient(
                                colors: [Color.white.opacity(highlightOpacity), .clear],
                                startPoint: .top,
                                endPoint: .center
                            ),
                            lineWidth: borderWidth
                        )
                        .padding(borderWidth)
                )
        } else {
            content
                .background {
                    shape
                        .fill(spec.material(isDark: isDark))
                        .overlay(
                            shape.fill(
                                palette.tokens.tintColor(
                                    for: spec.tintRole,
                                    opacity: spec.tintOpacity(isDark: isDark)
                                )
                            )
                        )
                        .overlay(
                            shape.fill(sheenGradient(isDark: isDark, tier: spec.tier))
                        )
                }
                .overlay(
                    shape.strokeBorder(
                        palette.tokens.borderBaseRGB.color(opacity: borderOpacity),
                        lineWidth: borderWidth
                    )
                )
                .overlay(
                    innerShape
                        .strokeBorder(
                            Color.white.opacity(rimHighlightOpacity),
                            lineWidth: borderWidth
                        )
                        .padding(borderWidth)
                )
                .overlay(
                    innerShape
                        .strokeBorder(
                            LinearGradient(
                                colors: [Color.white.opacity(highlightOpacity), .clear],
                                startPoint: .top,
                                endPoint: .center
                            ),
                            lineWidth: borderWidth
                        )
                        .padding(borderWidth)
                )
                .shadow(
                    color: Color.black.opacity(spec.shadowOpacity(isDark: isDark)),
                    radius: spec.shadowRadius,
                    x: 0,
                    y: spec.shadowY
                )
        }
    }

    private func sheenGradient(isDark: Bool, tier: QuickDesignTokens.GlassTier) -> LinearGradient {
        let lightTop: Double
        let darkTop: Double
        switch tier {
        case .capsule:
            lightTop = 0.68
            darkTop = 0.16
        case .sidebar:
            lightTop = 0.62
            darkTop = 0.12
        case .popover:
            lightTop = 0.56
            darkTop = 0.10
        }
        return LinearGradient(
            colors: isDark
                ? [.white.opacity(darkTop), .white.opacity(0.03), .clear]
                : [.white.opacity(lightTop), .white.opacity(0.11), palette.tokens.borderBaseRGB.color(opacity: 0.02)],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }
}

/// Unified translucent content card (Bento / Settings / Workspace) layered over system material
/// with 82% daytime elevated tint (86% dark elevated tint), 1px outer dark edge & top highlight.
struct QuickZipBentoCardModifier: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.quickSuitePalette) private var palette

    let cornerRadius: CGFloat

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let isDark = colorScheme == .dark
        let highContrast = contrast == .increased
        let borderOpacity: Double = highContrast
            ? 0.35
            : (isDark ? 0.12 : 0.10)

        content
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .background {
                if reduceTransparency || highContrast {
                    shape.fill(palette.elevated)
                } else {
                    shape
                        .fill(isDark ? .ultraThinMaterial : .regularMaterial)
                        .overlay(
                            shape.fill(palette.elevatedSurface)
                        )
                        .overlay(
                            shape.fill(
                                LinearGradient(
                                    colors: isDark
                                        ? [.white.opacity(0.05), .clear]
                                        : [.white.opacity(0.46), palette.tokens.borderBaseRGB.color(opacity: 0.014)],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                )
                            )
                        )
                }
            }
            .overlay(
                shape.strokeBorder(
                    palette.tokens.borderBaseRGB.color(opacity: borderOpacity),
                    lineWidth: 1
                )
            )
            .overlay(
                shape.strokeBorder(
                    LinearGradient(
                        colors: [
                            Color.white.opacity((reduceTransparency || highContrast) ? 0 : (isDark ? 0.14 : 0.86)),
                            .clear,
                        ],
                        startPoint: .top,
                        endPoint: .center
                    ),
                    lineWidth: 1
                )
            )
            .shadow(color: Color.black.opacity(isDark ? 0.24 : 0.055), radius: 10, x: 0, y: 3)
    }
}

/// True glass backdrop for macOS modal sheets (`ExtractSheet`, `PasswordSheet`, `NewArchiveSheet`)
/// and popover windows (`MenuBarPanelView`), mapped to the `popover` glass tier.
struct QuickSheetGlassBackdropModifier: ViewModifier {
    var cornerRadius: CGFloat = 0

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.quickSuitePalette) private var palette

    func body(content: Content) -> some View {
        let isDark = colorScheme == .dark
        let highContrast = contrast == .increased
        let spec = QuickDesignTokens.Glass.popover
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)

        content
            .background {
                if reduceTransparency || highContrast {
                    shape.fill(spec.reducedTransparencyFill(palette: palette.tokens))
                } else {
                    ZStack {
                        shape.fill(spec.material(isDark: isDark))
                        shape.fill(
                            palette.tokens.tintColor(
                                for: spec.tintRole,
                                opacity: isDark ? 0.62 : 0.58
                            )
                        )
                        shape.fill(
                            LinearGradient(
                                colors: [
                                    palette.ambientPrimary.opacity(isDark ? 0.10 : 0.06),
                                    .clear,
                                    palette.ambientSecondary.opacity(isDark ? 0.08 : 0.045),
                                ],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        shape.fill(
                            LinearGradient(
                                colors: isDark
                                    ? [.white.opacity(0.06), .clear]
                                    : [.white.opacity(0.45), .clear],
                                startPoint: .top,
                                endPoint: .center
                            )
                        )
                    }
                }
            }
            .overlay(
                shape.strokeBorder(
                    LinearGradient(
                        colors: [
                            Color.white.opacity((reduceTransparency || highContrast) ? 0 : spec.topHighlightOpacity(isDark: isDark)),
                            .clear,
                        ],
                        startPoint: .top,
                        endPoint: .center
                    ),
                    lineWidth: cornerRadius > 0 ? 1 : 0.75
                )
            )
    }
}

/// Topbar capsule action group (`height: 32pt`, `padding: 2pt`, coaxial with traffic lights at `y = 24pt`).
struct QuickGlassCapsuleGroupModifier: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(2)
            .frame(height: QuickSuiteGeometry.capsuleHeight)
            .modifier(
                QuickGlassTierModifier(
                    tier: .capsule,
                    cornerRadius: QuickSuiteRadii.pill,
                    isCapsuleShape: true,
                    interactive: true
                )
            )
    }
}

/// Deep ink / charcoal ink liquid glass Dynamic Island capsule (shared by TaskStatusCapsuleView & Toast).
struct QuickDynamicIslandModifier: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.quickSuitePalette) private var palette

    func body(content: Content) -> some View {
        let isDark = colorScheme == .dark
        let highContrast = contrast == .increased

        content
            .foregroundStyle(palette.islandText)
            .background {
                if reduceTransparency || highContrast {
                    Capsule().fill(palette.islandSolidBg)
                } else {
                    Capsule()
                        .fill(.ultraThinMaterial)
                        .overlay(Capsule().fill(palette.islandBg))
                        .overlay(
                            Capsule().fill(
                                LinearGradient(
                                    colors: [.white.opacity(0.11), .white.opacity(0.02), .clear],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                )
                            )
                        )
                }
            }
            .overlay(
                Capsule().strokeBorder(
                    Color.white.opacity(highContrast ? 0.42 : (isDark ? 0.16 : 0.14)),
                    lineWidth: 1
                )
            )
            .overlay(
                Capsule().strokeBorder(
                    LinearGradient(
                        colors: [palette.islandHighlight.opacity(reduceTransparency ? 0 : 1.0), .clear],
                        startPoint: .top,
                        endPoint: .center
                    ),
                    lineWidth: 0.75
                )
            )
            .shadow(color: Color.black.opacity(isDark ? 0.45 : 0.24), radius: 16, x: 0, y: 6)
    }
}

// MARK: - Horizontal Shake Effect (Form Validation & Failure Capsule)

/// Damped horizontal shake effect respecting `accessibilityReduceMotion` at call sites.
/// - Form field validation error: `amplitude: 4, shakes: 1`
/// - Task failure capsule: `amplitude: 4, shakes: 2`
struct QuickZipHorizontalShakeEffect: GeometryEffect {
    var amplitude: CGFloat = QuickDesignTokens.Motion.errorShakeOffset
    var shakes: CGFloat = 1
    var animatableData: CGFloat

    func effectValue(size: CGSize) -> ProjectionTransform {
        let fraction = animatableData - floor(animatableData)
        guard fraction > 0.0001 && fraction < 0.9999 else {
            return ProjectionTransform(.identity)
        }
        let decay = 1.0 - fraction * 0.25
        let xOffset = amplitude * decay * sin(fraction * .pi * 2.0 * shakes)
        return ProjectionTransform(CGAffineTransform(translationX: xOffset, y: 0))
    }
}

// MARK: - Unified Form Controls (96 pt Label / 32 pt Control Height)

/// Unified `32 pt` custom rounded input field replacing raw `.roundedBorder` text boxes.
/// Supports optional secure mode, trailing accessory, focus accent border, red error border,
/// and 1× horizontal shake when `shakeTrigger` increments.
struct QuickZipInputField: View {
    let placeholder: String
    @Binding var text: String
    var isSecure: Bool = false
    var isError: Bool = false
    var shakeTrigger: Int = 0
    var monospaced: Bool = false
    var isDisabled: Bool = false
    var autoFocus: Bool = false
    var onSubmit: (() -> Void)? = nil

    @FocusState private var isFocused: Bool
    @Environment(\.quickSuitePalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: QuickSuiteRadii.item, style: .continuous)
        let strokeColor: Color = isError
            ? palette.danger.fg
            : (isFocused ? palette.accent : palette.controlBorder)
        let lineWidth: CGFloat = (isError || isFocused) ? 1.5 : 1.0

        Group {
            if isSecure {
                SecureField(placeholder, text: $text)
            } else {
                TextField(placeholder, text: $text)
            }
        }
        .textFieldStyle(.plain)
        .font(monospaced ? QuickSuiteTypography.mono : QuickSuiteTypography.body)
        .foregroundStyle(isDisabled ? palette.tertiaryText : palette.text)
        .focused($isFocused)
        .disabled(isDisabled)
        .onSubmit {
            onSubmit?()
        }
        .onAppear {
            if autoFocus {
                DispatchQueue.main.async {
                    isFocused = true
                }
            }
        }
        .padding(.horizontal, 11)
        .frame(height: QuickSuiteGeometry.formControlHeight)
        .background(
            isError ? palette.danger.bg.opacity(0.6) : palette.subtleFill,
            in: shape
        )
        .overlay(
            shape.strokeBorder(strokeColor, lineWidth: lineWidth)
        )
        .modifier(
            QuickZipHorizontalShakeEffect(
                amplitude: 4,
                shakes: 1,
                animatableData: reduceMotion ? 0 : CGFloat(shakeTrigger)
            )
        )
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.24), value: shakeTrigger)
        .animation(QuickSuiteSprings.snappy.animation(reduceMotion: reduceMotion), value: isError)
        .animation(QuickSuiteSprings.snappy.animation(reduceMotion: reduceMotion), value: isFocused)
    }
}

/// Unified `32 pt` numeric input box (e.g. custom split MB) matching `QuickZipInputField`.
struct QuickZipNumberField: View {
    let placeholder: String
    @Binding var value: Int
    var isError: Bool = false
    var shakeTrigger: Int = 0

    @FocusState private var isFocused: Bool
    @Environment(\.quickSuitePalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: QuickSuiteRadii.item, style: .continuous)
        let strokeColor: Color = isError
            ? palette.danger.fg
            : (isFocused ? palette.accent : palette.controlBorder)

        TextField(placeholder, value: $value, format: .number)
            .textFieldStyle(.plain)
            .font(QuickSuiteTypography.body.monospacedDigit())
            .foregroundStyle(palette.text)
            .focused($isFocused)
            .padding(.horizontal, 10)
            .frame(height: QuickSuiteGeometry.formControlHeight)
            .background(
                isError ? palette.danger.bg.opacity(0.6) : palette.subtleFill,
                in: shape
            )
            .overlay(
                shape.strokeBorder(strokeColor, lineWidth: (isError || isFocused) ? 1.5 : 1.0)
            )
            .modifier(
                QuickZipHorizontalShakeEffect(
                    amplitude: 4,
                    shakes: 1,
                    animatableData: reduceMotion ? 0 : CGFloat(shakeTrigger)
                )
            )
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.24), value: shakeTrigger)
            .animation(QuickSuiteSprings.snappy.animation(reduceMotion: reduceMotion), value: isFocused)
    }
}

/// Unified `32 pt` custom path display bar paired with a `32 pt` button.
struct QuickZipPathPickerBar: View {
    let displayPath: String
    let isSelected: Bool
    var isError: Bool = false
    var shakeTrigger: Int = 0
    let buttonTitle: String
    let onChoose: () -> Void

    @Environment(\.quickSuitePalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: QuickSuiteRadii.item, style: .continuous)
        HStack(spacing: 8) {
            HStack(spacing: 7) {
                Image(systemName: "folder.fill")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(isError ? palette.danger.fg : (isSelected ? palette.accent : palette.secondaryText))
                Text(displayPath)
                    .font(QuickSuiteTypography.body)
                    .foregroundStyle(isSelected ? palette.text : palette.secondaryText)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .padding(.horizontal, 11)
            .frame(maxWidth: .infinity, minHeight: QuickSuiteGeometry.formControlHeight, maxHeight: QuickSuiteGeometry.formControlHeight, alignment: .leading)
            .background(
                isError ? palette.danger.bg.opacity(0.6) : palette.subtleFill,
                in: shape
            )
            .overlay(
                shape.strokeBorder(
                    isError ? palette.danger.fg : palette.controlBorder,
                    lineWidth: isError ? 1.5 : 1.0
                )
            )
            .modifier(
                QuickZipHorizontalShakeEffect(
                    amplitude: 4,
                    shakes: 1,
                    animatableData: reduceMotion ? 0 : CGFloat(shakeTrigger)
                )
            )
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.24), value: shakeTrigger)
            .animation(QuickSuiteSprings.snappy.animation(reduceMotion: reduceMotion), value: isError)

            Button(buttonTitle) {
                onChoose()
            }
            .buttonStyle(QuickZipSecondaryPillButtonStyle(fixedHeight: QuickSuiteGeometry.formControlHeight))
        }
    }
}

/// Restrained 4-segment password strength indicator bar using palette-derived semantic colors.
struct QuickZipPasswordStrengthBar: View {
    let password: String

    @Environment(\.quickSuitePalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    enum StrengthLevel: Int {
        case empty = 0
        case weak = 1
        case fair = 2
        case good = 3
        case strong = 4

        var label: String {
            switch self {
            case .empty: return "未输入"
            case .weak: return "弱"
            case .fair: return "一般"
            case .good: return "良好"
            case .strong: return "强"
            }
        }

        func color(in palette: QuickSuitePalette) -> Color {
            switch self {
            case .empty: return palette.tertiaryText
            case .weak: return palette.danger.fg
            case .fair: return palette.warning.fg
            case .good: return palette.info.fg
            case .strong: return palette.success.fg
            }
        }
    }

    static func evaluate(_ password: String) -> StrengthLevel {
        guard !password.isEmpty else { return .empty }
        var score = 0
        if password.count >= 6 { score += 1 }
        if password.count >= 10 { score += 1 }
        let hasLower = password.rangeOfCharacter(from: .lowercaseLetters) != nil
        let hasUpper = password.rangeOfCharacter(from: .uppercaseLetters) != nil
        let hasDigit = password.rangeOfCharacter(from: .decimalDigits) != nil
        let hasSymbol = password.rangeOfCharacter(from: CharacterSet.alphanumerics.inverted) != nil
        let classes = [hasLower, hasUpper, hasDigit, hasSymbol].filter { $0 }.count
        if classes >= 2 { score += 1 }
        if classes >= 3 && password.count >= 8 { score += 1 }
        if password.count < 6 { return .weak }
        switch score {
        case 0...1: return .weak
        case 2: return .fair
        case 3: return .good
        default: return .strong
        }
    }

    var body: some View {
        let level = Self.evaluate(password)
        let activeColor = level.color(in: palette)

        HStack(spacing: 8) {
            HStack(spacing: 4) {
                ForEach(1...4, id: \.self) { idx in
                    Capsule()
                        .fill(idx <= level.rawValue ? activeColor : palette.subtleFill)
                        .frame(height: 3.5)
                }
            }
            .frame(maxWidth: 148)

            Text(level == .empty ? "密码强度：未输入" : "密码强度：\(level.label)")
                .font(QuickSuiteTypography.caption)
                .foregroundStyle(level == .empty ? palette.tertiaryText : activeColor)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
        }
        .animation(QuickSuiteSprings.snappy.animation(reduceMotion: reduceMotion), value: level.rawValue)
    }
}

// MARK: - Pressable Pill & Icon Button Styles

struct QuickZipPrimaryPillButtonStyle: ButtonStyle {
    var fixedHeight: CGFloat? = nil

    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.quickSuitePalette) private var palette

    func makeBody(configuration: Configuration) -> some View {
        let pressed = configuration.isPressed && isEnabled
        configuration.label
            .font(QuickSuiteTypography.bodyMedium)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .foregroundStyle(palette.onAccent.opacity(isEnabled ? 1.0 : 0.72))
            .padding(.horizontal, 15)
            .padding(.vertical, fixedHeight == nil ? 7 : 0)
            .frame(height: fixedHeight)
            .background(
                (pressed ? palette.accentHover : palette.accent)
                    .opacity(isEnabled ? 1.0 : 0.42),
                in: Capsule()
            )
            .overlay(
                Capsule().strokeBorder(
                    LinearGradient(
                        colors: [.white.opacity(isEnabled ? 0.28 : 0.08), .clear],
                        startPoint: .top,
                        endPoint: .center
                    ),
                    lineWidth: 0.75
                )
            )
            .scaleEffect(pressed && !reduceMotion ? QuickDesignTokens.Motion.pressScale : 1.0)
            .animation(QuickSuiteSprings.snappy.animation(reduceMotion: reduceMotion), value: configuration.isPressed)
    }
}

struct QuickZipSecondaryPillButtonStyle: ButtonStyle {
    var fixedHeight: CGFloat? = nil

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.quickSuitePalette) private var palette

    func makeBody(configuration: Configuration) -> some View {
        let pressed = configuration.isPressed && isEnabled
        let isDark = colorScheme == .dark
        configuration.label
            .font(QuickSuiteTypography.bodyMedium)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .foregroundStyle(isEnabled ? palette.text : palette.tertiaryText)
            .padding(.horizontal, 14)
            .padding(.vertical, fixedHeight == nil ? 7 : 0)
            .frame(height: fixedHeight)
            .background(
                (pressed ? palette.hoverFill : palette.subtleFill),
                in: Capsule()
            )
            .overlay(
                Capsule().strokeBorder(palette.controlBorder, lineWidth: 1)
            )
            .overlay(
                Capsule().strokeBorder(
                    LinearGradient(
                        colors: [Color.white.opacity(isDark ? 0.12 : 0.65), .clear],
                        startPoint: .top,
                        endPoint: .center
                    ),
                    lineWidth: 0.75
                )
            )
            .scaleEffect(pressed && !reduceMotion ? QuickDesignTokens.Motion.pressScale : 1.0)
            .animation(QuickSuiteSprings.snappy.animation(reduceMotion: reduceMotion), value: configuration.isPressed)
    }
}

struct QuickTopBarIconButtonStyle: ButtonStyle {
    var isActive: Bool = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.quickSuitePalette) private var palette
    @State private var isHovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 14, weight: .medium))
            .foregroundStyle(isActive ? palette.accent : palette.text.opacity(isHovered ? 1.0 : 0.80))
            .frame(width: QuickSuiteGeometry.capsuleButtonSize, height: QuickSuiteGeometry.capsuleButtonSize)
            .background(
                Circle().fill(
                    isActive
                        ? palette.selectionBg
                        : (isHovered ? palette.hoverFill : Color.clear)
                )
            )
            .contentShape(Circle())
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.94 : 1.0)
            .animation(QuickSuiteSprings.snappy.animation(reduceMotion: reduceMotion), value: configuration.isPressed)
            .onHover { isHovered = $0 }
    }
}

/// Interactive row style for MenuBarPanelView and popovers with smooth hover highlight & tactile press.
struct QuickPopoverRowButtonStyle: ButtonStyle {
    var bordered: Bool = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.quickSuitePalette) private var palette
    @Environment(\.isEnabled) private var isEnabled
    @State private var isHovered = false

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: QuickSuiteRadii.item, style: .continuous)
        let activeFill: Color = {
            if !isEnabled { return bordered ? palette.subtleFill.opacity(0.6) : Color.clear }
            if configuration.isPressed { return palette.selectionBg }
            if isHovered { return palette.hoverFill }
            return bordered ? palette.subtleFill : Color.clear
        }()

        configuration.label
            .background(activeFill, in: shape)
            .overlay(
                shape.strokeBorder(
                    bordered ? (isHovered && isEnabled ? palette.controlBorder : palette.border) : Color.clear,
                    lineWidth: bordered ? 0.75 : 0
                )
            )
            .contentShape(shape)
            .opacity(isEnabled ? 1.0 : 0.55)
            .scaleEffect(configuration.isPressed && isEnabled && !reduceMotion ? 0.98 : 1.0)
            .animation(QuickSuiteSprings.snappy.animation(reduceMotion: reduceMotion), value: configuration.isPressed)
            .animation(QuickSuiteSprings.snappy.animation(reduceMotion: reduceMotion), value: isHovered)
            .onHover { isHovered = $0 }
    }
}

// MARK: - Interruptible Spring Segmented Capsule (Strict 32 pt Height)

struct QuickSpringSegmentItem<Value: Hashable>: Identifiable {
    let value: Value
    let title: String
    var systemImage: String? = nil

    var id: Value { value }
}

struct QuickSpringSegmentedControl<Value: Hashable>: View {
    let items: [QuickSpringSegmentItem<Value>]
    @Binding var selection: Value
    var expandFullWidth: Bool = false
    var isDisabled: Bool = false

    @Namespace private var thumbNamespace
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.quickSuitePalette) private var palette

    var body: some View {
        let isDark = colorScheme == .dark
        HStack(spacing: 2) {
            ForEach(items) { item in
                let isSelected = selection == item.value
                Button {
                    guard !isDisabled, selection != item.value else { return }
                    withAnimation(QuickSuiteSprings.gentle.animation(reduceMotion: reduceMotion)) {
                        selection = item.value
                    }
                } label: {
                    HStack(spacing: 5) {
                        if let icon = item.systemImage {
                            Image(systemName: icon)
                                .font(.system(size: 11.5, weight: .medium))
                        }
                        Text(item.title)
                            .font(.system(size: 12.5, weight: isSelected ? .semibold : .medium))
                            .lineLimit(1)
                            .fixedSize(horizontal: !expandFullWidth, vertical: false)
                    }
                    .foregroundStyle(
                        isDisabled
                            ? palette.tertiaryText
                            : (isSelected ? palette.text : palette.secondaryText)
                    )
                    .padding(.horizontal, 12)
                    .frame(maxWidth: expandFullWidth ? .infinity : nil, maxHeight: .infinity)
                    .background {
                        if isSelected {
                            Capsule()
                                .fill(isDark ? Color.white.opacity(0.16) : palette.elevated)
                                .overlay(
                                    Capsule().strokeBorder(
                                        palette.tokens.borderBaseRGB.color(opacity: isDark ? 0.14 : 0.08),
                                        lineWidth: 0.75
                                    )
                                )
                                .overlay(
                                    Capsule().strokeBorder(
                                        LinearGradient(
                                            colors: [Color.white.opacity(isDark ? 0.22 : 0.90), .clear],
                                            startPoint: .top,
                                            endPoint: .center
                                        ),
                                        lineWidth: 0.75
                                    )
                                )
                                .shadow(color: Color.black.opacity(isDark ? 0.26 : 0.09), radius: 4, x: 0, y: 1.5)
                                .matchedGeometryEffect(id: "springSegmentThumb", in: thumbNamespace)
                        }
                    }
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .disabled(isDisabled)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .padding(2.5)
        .frame(height: QuickSuiteGeometry.formControlHeight)
        .background(palette.subtleFill, in: Capsule())
        .overlay(
            Capsule().strokeBorder(palette.controlBorder, lineWidth: 1)
        )
        .accessibilityElement(children: .contain)
        .opacity(isDisabled ? 0.65 : 1.0)
    }
}

// MARK: - View Extensions

extension View {
    func quickZipCard(cornerRadius: CGFloat = QuickSuiteRadii.panel) -> some View {
        modifier(QuickZipBentoCardModifier(cornerRadius: cornerRadius))
    }

    func quickZipGlassSurface(
        tier: QuickDesignTokens.GlassTier = .sidebar,
        cornerRadius: CGFloat = QuickSuiteRadii.shell
    ) -> some View {
        modifier(QuickGlassTierModifier(tier: tier, cornerRadius: cornerRadius, isCapsuleShape: false, interactive: false))
    }

    func quickZipGlassCapsule(interactive: Bool = false) -> some View {
        modifier(QuickGlassTierModifier(tier: .capsule, cornerRadius: QuickSuiteRadii.pill, isCapsuleShape: true, interactive: interactive))
    }

    func quickZipGlassCapsuleGroup() -> some View {
        modifier(QuickGlassCapsuleGroupModifier())
    }

    func quickZipSheetGlass(cornerRadius: CGFloat = 0) -> some View {
        modifier(QuickSheetGlassBackdropModifier(cornerRadius: cornerRadius))
    }

    func quickZipDynamicIsland() -> some View {
        modifier(QuickDynamicIslandModifier())
    }
}

enum QuickZipByteFormat {
    static func string(_ bytes: UInt64) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(clamping: bytes), countStyle: .file)
    }

    static func fileOrDirectorySize(at url: URL) -> UInt64 {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else { return 0 }
        if !isDir.boolValue {
            let attrs = try? fm.attributesOfItem(atPath: url.path)
            return (attrs?[.size] as? NSNumber)?.uint64Value ?? 0
        }
        var total: UInt64 = 0
        if let enumerator = fm.enumerator(
            at: url,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
            options: [.skipsPackageDescendants]
        ) {
            var visited = 0
            for case let fileURL as URL in enumerator {
                visited += 1
                if visited > 8_000 { break } // Keep UI instant on huge trees
                if let vals = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                   vals.isRegularFile == true,
                   let sz = vals.fileSize, sz > 0 {
                    total += UInt64(sz)
                }
            }
        }
        return total
    }
}
