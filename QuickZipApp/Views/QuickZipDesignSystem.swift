import AppKit
import SwiftUI

enum QuickZipPillTone {
    case accent
    case green
    case orange
    case neutral
    case red

    var foreground: Color {
        switch self {
        case .accent: return Color(red: 0.06, green: 0.38, blue: 0.78)
        case .green: return Color(red: 0.06, green: 0.52, blue: 0.34)
        case .orange: return Color(red: 0.76, green: 0.41, blue: 0.04)
        case .neutral: return Color.secondary
        case .red: return Color(red: 0.80, green: 0.16, blue: 0.22)
        }
    }

    var background: Color {
        switch self {
        case .accent: return Color(red: 0.86, green: 0.93, blue: 1.00)
        case .green: return Color(red: 0.84, green: 0.96, blue: 0.90)
        case .orange: return Color(red: 1.00, green: 0.93, blue: 0.82)
        case .neutral: return Color.secondary.opacity(0.12)
        case .red: return Color(red: 1.00, green: 0.87, blue: 0.88)
        }
    }
}

struct QuickZipStatusPill: View {
    let text: String
    var tone: QuickZipPillTone = .accent

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Text(text)
            .font(.caption.weight(.medium))
            .monospacedDigit()
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .foregroundStyle(colorScheme == .dark && tone != .neutral ? Color.white.opacity(0.92) : tone.foreground)
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(tone.background.opacity(colorScheme == .dark ? 0.26 : 1.0), in: Capsule())
    }
}

/// Crisp Apple-native Bento card harmonized with QuickExtensions (`16 pt` outer corner radius,
/// concentric inner spacing, high-contrast border adaptation, zero expensive per-card blur).
struct QuickZipBentoCardModifier: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    let cornerRadius: CGFloat

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let cardFill: Color = colorScheme == .dark
            ? Color(nsColor: .controlBackgroundColor).opacity(0.78)
            : Color.white
        let borderOpacity: Double = contrast == .increased ? 0.35 : 0.08

        content
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .background(cardFill, in: shape)
            .overlay(
                shape.strokeBorder(Color.primary.opacity(borderOpacity), lineWidth: 1)
            )
            .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.16 : 0.04), radius: 8, y: 2)
    }
}

struct QuickZipPrimaryPillButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.callout.weight(.medium))
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .foregroundStyle(.white.opacity(isEnabled ? 1.0 : 0.72))
            .padding(.horizontal, 15)
            .padding(.vertical, 7)
            .background(
                Color.accentColor
                    .opacity(isEnabled ? (configuration.isPressed ? 0.80 : 1.0) : 0.42),
                in: Capsule()
            )
    }
}

struct QuickZipSecondaryPillButtonStyle: ButtonStyle {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.callout.weight(.medium))
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .foregroundStyle(isEnabled ? Color.primary : Color.secondary)
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
            .background(
                (colorScheme == .dark ? Color.white.opacity(0.08) : Color.black.opacity(0.045))
                    .opacity(configuration.isPressed ? 0.65 : 1.0),
                in: Capsule()
            )
            .overlay(
                Capsule().strokeBorder(Color.primary.opacity(0.12), lineWidth: 1)
            )
    }
}

extension View {
    func quickZipCard(cornerRadius: CGFloat = 16) -> some View {
        modifier(QuickZipBentoCardModifier(cornerRadius: cornerRadius))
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
