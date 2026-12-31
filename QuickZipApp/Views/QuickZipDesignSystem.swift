import AppKit
import Observation
import SwiftUI

// MARK: - Concentric Radii Hierarchy (Quick Suite Design System §2.2)

enum QuickSuiteRadii {
    /// Floating shell cards (sidebar, main workbench frames)
    static let shell: CGFloat = 14
    /// Popovers, panels, settings cards, Bento cards
    static let panel: CGFloat = 12
    /// Sidebar nav items, file rows, list rows
    static let item: CGFloat = 8
    /// Input boxes, small badges, shortcut caps
    static let sm: CGFloat = 6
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
    let isDark: Bool
    let canvasHex: UInt32
    let surfaceHex: UInt32
    let accentHex: UInt32
    let textHex: UInt32

    var canvas: Color { Color(hex: canvasHex) }
    var surface: Color { Color(hex: surfaceHex) }
    var accent: Color { Color(hex: accentHex) }
    var text: Color { Color(hex: textHex) }

    /// High-contrast content surface for Bento cards so text stays crisp over ambient chrome.
    var elevatedSurface: Color {
        isDark ? Color(hex: surfaceHex, opacity: 0.94) : Color(hex: 0xFFFFFF, opacity: 0.92)
    }

    /// Readable ink on solid accent fills (dark ink on bright dark-mode accents for AAA contrast).
    var onAccent: Color {
        isDark ? Color(hex: 0x0B1218) : Color.white
    }

    var secondaryText: Color {
        Color(hex: textHex, opacity: isDark ? 0.72 : 0.65)
    }

    var tertiaryText: Color {
        Color(hex: textHex, opacity: isDark ? 0.50 : 0.45)
    }

    var border: Color {
        isDark ? Color.white.opacity(0.11) : Color(hex: 0x0F172A, opacity: 0.105)
    }

    var subtleFill: Color {
        isDark ? Color.white.opacity(0.065) : Color(hex: 0x0F172A, opacity: 0.042)
    }

    var hoverFill: Color {
        isDark ? Color.white.opacity(0.10) : Color(hex: 0x0F172A, opacity: 0.065)
    }

    var divider: Color {
        isDark ? Color.white.opacity(0.09) : Color(hex: 0x0F172A, opacity: 0.08)
    }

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

    var displayName: String {
        switch self {
        case .classic: return "经典极简"
        case .paperBasalt: return "暖纸玄武"
        case .mossPine: return "青苔松夜"
        case .glacierTide: return "冰岩深潮"
        }
    }

    var subtitle: String {
        switch self {
        case .classic: return "苹果纸感与深邃炭灰"
        case .paperBasalt: return "护眼长文写作阅读"
        case .mossPine: return "笔记与代码开发"
        case .glacierTide: return "冷静克制工具台"
        }
    }

    func palette(for colorScheme: ColorScheme) -> QuickSuitePalette {
        palette(isDark: colorScheme == .dark)
    }

    func palette(isDark: Bool) -> QuickSuitePalette {
        switch (self, isDark) {
        case (.classic, false):
            return QuickSuitePalette(preset: self, isDark: false, canvasHex: 0xFFFFFF, surfaceHex: 0xF3F4F6, accentHex: 0x007AFF, textHex: 0x1D1D1F)
        case (.classic, true):
            return QuickSuitePalette(preset: self, isDark: true, canvasHex: 0x181A1E, surfaceHex: 0x22252C, accentHex: 0x4DA3FF, textHex: 0xE7EAF0)
        case (.paperBasalt, false):
            return QuickSuitePalette(preset: self, isDark: false, canvasHex: 0xFAF8F2, surfaceHex: 0xEFEADC, accentHex: 0x7A5D0F, textHex: 0x23211B)
        case (.paperBasalt, true):
            return QuickSuitePalette(preset: self, isDark: true, canvasHex: 0x15171A, surfaceHex: 0x1F2328, accentHex: 0xF0915A, textHex: 0xE8EAED)
        case (.mossPine, false):
            return QuickSuitePalette(preset: self, isDark: false, canvasHex: 0xF3F6EE, surfaceHex: 0xE4EBDA, accentHex: 0x386C2E, textHex: 0x1C2B1A)
        case (.mossPine, true):
            return QuickSuitePalette(preset: self, isDark: true, canvasHex: 0x0E1714, surfaceHex: 0x172420, accentHex: 0x5FC79A, textHex: 0xE3EEE8)
        case (.glacierTide, false):
            return QuickSuitePalette(preset: self, isDark: false, canvasHex: 0xF2F6F9, surfaceHex: 0xE1EAF0, accentHex: 0x1F6F8B, textHex: 0x142A36)
        case (.glacierTide, true):
            return QuickSuitePalette(preset: self, isDark: true, canvasHex: 0x0B1622, surfaceHex: 0x132434, accentHex: 0x4FB3D9, textHex: 0xE2EDF4)
        }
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

// MARK: - Status Pill

enum QuickZipPillTone {
    case accent
    case green
    case orange
    case neutral
    case red

    func foreground(isDark: Bool, palette: QuickSuitePalette) -> Color {
        switch self {
        case .accent: return palette.accent
        case .green: return isDark ? Color(hex: 0x6EE7B7) : Color(red: 0.05, green: 0.46, blue: 0.28)
        case .orange: return isDark ? Color(hex: 0xFBBF24) : Color(red: 0.68, green: 0.35, blue: 0.02)
        case .neutral: return palette.secondaryText
        case .red: return isDark ? Color(hex: 0xFCA5A5) : Color(red: 0.72, green: 0.14, blue: 0.18)
        }
    }

    func background(isDark: Bool, palette: QuickSuitePalette) -> Color {
        switch self {
        case .accent: return palette.accent.opacity(isDark ? 0.18 : 0.12)
        case .green: return isDark ? Color(hex: 0x10B981, opacity: 0.20) : Color(red: 0.84, green: 0.96, blue: 0.90)
        case .orange: return isDark ? Color(hex: 0xF59E0B, opacity: 0.20) : Color(red: 1.00, green: 0.93, blue: 0.82)
        case .neutral: return palette.subtleFill
        case .red: return isDark ? Color(hex: 0xEF4444, opacity: 0.22) : Color(red: 1.00, green: 0.87, blue: 0.88)
        }
    }
}

struct QuickZipStatusPill: View {
    let text: String
    var tone: QuickZipPillTone = .accent

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.quickSuitePalette) private var palette

    var body: some View {
        let isDark = colorScheme == .dark
        Text(text)
            .font(.caption.weight(.medium))
            .monospacedDigit()
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .foregroundStyle(tone.foreground(isDark: isDark, palette: palette))
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(tone.background(isDark: isDark, palette: palette), in: Capsule())
            .overlay(
                Capsule()
                    .strokeBorder(
                        (isDark ? Color.white : Color.black).opacity(tone == .neutral ? 0.06 : 0.04),
                        lineWidth: 0.5
                    )
            )
    }
}

// MARK: - Multi-Layer Liquid Glass Modifiers

/// True multi-layer liquid glass floating surface (used sparingly for sidebar & floating chrome, <= 5 on screen).
struct QuickGlassCardModifier: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.quickSuitePalette) private var palette

    var cornerRadius: CGFloat = QuickSuiteRadii.shell

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let isDark = colorScheme == .dark
        let borderOpacity: Double = contrast == .increased
            ? 0.35
            : (isDark ? 0.12 : 0.105)

        content
            .background {
                if reduceTransparency {
                    shape.fill(isDark ? palette.surface : palette.canvas)
                } else {
                    shape
                        .fill(isDark ? .ultraThinMaterial : .regularMaterial)
                        .overlay(
                            shape.fill(palette.surface.opacity(isDark ? 0.52 : 0.44))
                        )
                        .overlay(
                            shape.fill(
                                LinearGradient(
                                    colors: isDark
                                        ? [.white.opacity(0.08), .white.opacity(0.02), .clear]
                                        : [.white.opacity(0.54), .white.opacity(0.10), Color(hex: 0x0F172A, opacity: 0.025)],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                )
                            )
                        )
                }
            }
            .overlay(
                shape.strokeBorder(
                    (isDark ? Color.white : Color(hex: 0x0F172A)).opacity(borderOpacity),
                    lineWidth: 1
                )
            )
            .overlay(
                shape.strokeBorder(
                    LinearGradient(
                        colors: [
                            Color.white.opacity(reduceTransparency ? 0 : (isDark ? 0.18 : 0.85)),
                            .clear,
                        ],
                        startPoint: .top,
                        endPoint: .center
                    ),
                    lineWidth: 1
                )
            )
            .shadow(
                color: Color.black.opacity(isDark ? 0.32 : 0.08),
                radius: 12, x: 0, y: 5
            )
    }
}

/// Crisp high-contrast inner Bento card with concentric radius, 1px diagonal top highlight,
/// and outer dark edge — keeps body content legible with zero heavy stacked blur.
struct QuickZipBentoCardModifier: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.quickSuitePalette) private var palette

    let cornerRadius: CGFloat

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let isDark = colorScheme == .dark
        let borderOpacity: Double = contrast == .increased
            ? 0.35
            : (isDark ? 0.115 : 0.10)

        content
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .background {
                if reduceTransparency {
                    shape.fill(isDark ? palette.surface : Color.white)
                } else {
                    shape
                        .fill(palette.elevatedSurface)
                        .overlay(
                            shape.fill(
                                LinearGradient(
                                    colors: isDark
                                        ? [.white.opacity(0.045), .clear]
                                        : [.white.opacity(0.55), Color(hex: 0x0F172A, opacity: 0.015)],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                )
                            )
                        )
                }
            }
            .overlay(
                shape.strokeBorder(
                    (isDark ? Color.white : Color(hex: 0x0F172A)).opacity(borderOpacity),
                    lineWidth: 1
                )
            )
            .overlay(
                shape.strokeBorder(
                    LinearGradient(
                        colors: [
                            Color.white.opacity(reduceTransparency ? 0 : (isDark ? 0.14 : 0.88)),
                            .clear,
                        ],
                        startPoint: .top,
                        endPoint: .center
                    ),
                    lineWidth: 1
                )
            )
            .shadow(color: Color.black.opacity(isDark ? 0.22 : 0.055), radius: 10, x: 0, y: 3)
    }
}

/// Topbar capsule action group (`height: 32pt`, `padding: 2pt`, coaxial with traffic lights at `y = 24pt`).
struct QuickGlassCapsuleGroupModifier: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.quickSuitePalette) private var palette

    func body(content: Content) -> some View {
        let isDark = colorScheme == .dark
        let highContrast = contrast == .increased
        let base = content
            .padding(2)
            .frame(height: 32)

        if reduceTransparency || highContrast {
            base
                .background(isDark ? palette.surface : Color.white, in: Capsule())
                .overlay(
                    Capsule().strokeBorder(
                        (isDark ? Color.white : Color.black).opacity(highContrast ? 0.35 : 0.16),
                        lineWidth: 1
                    )
                )
        } else if #available(macOS 26.0, *) {
            base
                .glassEffect(.regular.interactive(), in: .capsule)
                .overlay(
                    Capsule().strokeBorder(
                        LinearGradient(
                            colors: [
                                Color.white.opacity(isDark ? 0.18 : 0.82),
                                .clear,
                            ],
                            startPoint: .top,
                            endPoint: .center
                        ),
                        lineWidth: 0.75
                    )
                )
        } else {
            base
                .background {
                    Capsule()
                        .fill(isDark ? .ultraThinMaterial : .regularMaterial)
                        .overlay(
                            Capsule().fill(
                                isDark
                                    ? Color(red: 36 / 255, green: 39 / 255, blue: 48 / 255, opacity: 0.74)
                                    : Color.white.opacity(0.72)
                            )
                        )
                }
                .overlay(
                    Capsule().strokeBorder(
                        (isDark ? Color.white : Color(hex: 0x0F172A)).opacity(isDark ? 0.11 : 0.105),
                        lineWidth: 1
                    )
                )
                .overlay(
                    Capsule().strokeBorder(
                        LinearGradient(
                            colors: [
                                Color.white.opacity(isDark ? 0.14 : 0.88),
                                .clear,
                            ],
                            startPoint: .top,
                            endPoint: .center
                        ),
                        lineWidth: 1
                    )
                )
                .shadow(color: Color.black.opacity(isDark ? 0.28 : 0.08), radius: 8, x: 0, y: 3)
        }
    }
}

/// Deep ink / charcoal ink liquid glass Dynamic Island capsule (shared by TaskStatusCapsuleView & Toast).
struct QuickDynamicIslandModifier: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        let isDark = colorScheme == .dark
        let highContrast = contrast == .increased
        let inkFill = isDark
            ? Color(red: 18 / 255, green: 20 / 255, blue: 26 / 255, opacity: reduceTransparency ? 1.0 : 0.90)
            : Color(red: 23 / 255, green: 25 / 255, blue: 31 / 255, opacity: reduceTransparency ? 1.0 : 0.88)

        content
            .foregroundStyle(Color.white.opacity(0.95))
            .background {
                if reduceTransparency || highContrast {
                    Capsule().fill(Color(red: 20 / 255, green: 22 / 255, blue: 28 / 255))
                } else {
                    Capsule()
                        .fill(.ultraThinMaterial)
                        .overlay(Capsule().fill(inkFill))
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
                        colors: [Color.white.opacity(reduceTransparency ? 0 : 0.24), .clear],
                        startPoint: .top,
                        endPoint: .center
                    ),
                    lineWidth: 0.75
                )
            )
            .shadow(color: Color.black.opacity(isDark ? 0.45 : 0.24), radius: 16, x: 0, y: 6)
    }
}

// MARK: - Pressable Pill & Icon Button Styles

struct QuickZipPrimaryPillButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.quickSuitePalette) private var palette

    func makeBody(configuration: Configuration) -> some View {
        let pressed = configuration.isPressed && isEnabled
        configuration.label
            .font(.callout.weight(.medium))
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .foregroundStyle(palette.onAccent.opacity(isEnabled ? 1.0 : 0.72))
            .padding(.horizontal, 15)
            .padding(.vertical, 7)
            .background(
                palette.accent
                    .opacity(isEnabled ? (pressed ? 0.84 : 1.0) : 0.42),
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
            .scaleEffect(pressed && !reduceMotion ? 0.96 : 1.0)
            .animation(reduceMotion ? nil : .spring(duration: 0.18, bounce: 0.15), value: configuration.isPressed)
    }
}

struct QuickZipSecondaryPillButtonStyle: ButtonStyle {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.quickSuitePalette) private var palette

    func makeBody(configuration: Configuration) -> some View {
        let pressed = configuration.isPressed && isEnabled
        let isDark = colorScheme == .dark
        configuration.label
            .font(.callout.weight(.medium))
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .foregroundStyle(isEnabled ? palette.text : palette.tertiaryText)
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
            .background(
                palette.subtleFill.opacity(pressed ? 1.6 : 1.0),
                in: Capsule()
            )
            .overlay(
                Capsule().strokeBorder(palette.border, lineWidth: 1)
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
            .scaleEffect(pressed && !reduceMotion ? 0.96 : 1.0)
            .animation(reduceMotion ? nil : .spring(duration: 0.18, bounce: 0.15), value: configuration.isPressed)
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
            .frame(width: 28, height: 28)
            .background(
                Circle().fill(
                    isActive
                        ? palette.accent.opacity(0.14)
                        : (isHovered ? palette.hoverFill : Color.clear)
                )
            )
            .contentShape(Circle())
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.94 : 1.0)
            .animation(reduceMotion ? nil : .spring(duration: 0.18, bounce: 0.15), value: configuration.isPressed)
            .onHover { isHovered = $0 }
    }
}

// MARK: - Interruptible Spring Segmented Capsule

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
                    withAnimation(reduceMotion ? nil : .spring(duration: 0.35, bounce: 0.14)) {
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
                    .padding(.vertical, 5)
                    .frame(maxWidth: expandFullWidth ? .infinity : nil)
                    .background {
                        if isSelected {
                            Capsule()
                                .fill(isDark ? Color.white.opacity(0.16) : Color.white)
                                .overlay(
                                    Capsule().strokeBorder(
                                        (isDark ? Color.white : Color(hex: 0x0F172A)).opacity(isDark ? 0.14 : 0.08),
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
        .background(palette.subtleFill, in: Capsule())
        .overlay(
            Capsule().strokeBorder(palette.border, lineWidth: 1)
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

    func quickZipGlassSurface(cornerRadius: CGFloat = QuickSuiteRadii.shell) -> some View {
        modifier(QuickGlassCardModifier(cornerRadius: cornerRadius))
    }

    func quickZipGlassCapsuleGroup() -> some View {
        modifier(QuickGlassCapsuleGroupModifier())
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
