import AppKit
import ArchiveCore
import SwiftUI
import UniformTypeIdentifiers

/// Caches system file & folder icons by extension to avoid per-row AppKit overhead during fast scrolling.
@MainActor
final class SystemIconCache {
    static let shared = SystemIconCache()

    private let folderIcon: NSImage
    private var extensionCache: [String: NSImage] = [:]

    private init() {
        let f = NSWorkspace.shared.icon(for: .folder)
        f.size = NSSize(width: 18, height: 18)
        self.folderIcon = f
    }

    func icon(for row: ArchiveTableRow) -> NSImage {
        if row.kind == .directory {
            return folderIcon
        }
        let ext = URL(fileURLWithPath: row.displayName).pathExtension.lowercased()
        if let cached = extensionCache[ext] {
            return cached
        }
        let utType = UTType(filenameExtension: ext) ?? .data
        let img = NSWorkspace.shared.icon(for: utType)
        img.size = NSSize(width: 18, height: 18)
        if extensionCache.count < 256 {
            extensionCache[ext] = img
        }
        return img
    }

    func icon(forFileURL url: URL) -> NSImage {
        let img = NSWorkspace.shared.icon(forFile: url.path)
        img.size = NSSize(width: 18, height: 18)
        return img
    }
}

/// Crisp document-style archive format icon matching the mockup header (e.g., `7z`, `ZIP`, `RAR`, `TAR`).
struct ArchiveFormatBadgeIcon: View {
    let format: ArchiveFormat

    @Environment(\.quickSuitePalette) private var palette

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: QuickSuiteRadii.item, style: .continuous)
                .fill(palette.subtleFill)
                .overlay(
                    RoundedRectangle(cornerRadius: QuickSuiteRadii.item, style: .continuous)
                        .strokeBorder(palette.border, lineWidth: 1)
                )
            VStack(spacing: 2) {
                Image(systemName: "doc.zipper")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(palette.accent)
                Text(shortBadgeText)
                    .font(.system(size: 10, weight: .semibold, design: .rounded))
                    .foregroundStyle(palette.text.opacity(0.88))
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }
            .padding(.horizontal, 3)
        }
        .frame(width: 36, height: 42)
        .accessibilityHidden(true)
    }

    private var shortBadgeText: String {
        switch format {
        case .zip: return "ZIP"
        case .sevenZip: return "7z"
        case .rar4, .rar5: return "RAR"
        case .tar: return "TAR"
        case .tarGz: return "TGZ"
        case .tarXz: return "TXZ"
        case .tarBz2: return "TBZ"
        case .singleGz: return "GZ"
        case .singleXz: return "XZ"
        case .singleBz2: return "BZ2"
        }
    }
}
