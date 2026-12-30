import ArchiveCore
import SwiftUI

struct AboutQuickZipView: View {
    @State private var showLicenses = false

    private var appVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0"
    }

    private var engineVersions: EngineVersions {
        ArchiveEngine.versions()
    }

    private var licenseText: String {
        if let url = Bundle.main.url(forResource: "THIRD_PARTY_LICENSES", withExtension: "txt"),
           let text = try? String(contentsOf: url, encoding: .utf8) {
            return text
        }
        return "libarchive \(engineVersions.libarchive) (BSD-2-Clause)\nXZ Utils / liblzma \(engineVersions.liblzma) (0BSD / Public Domain)"
    }

    var body: some View {
        VStack(spacing: 14) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 64, height: 64)

            VStack(spacing: 4) {
                Text(L10n.text("app.name"))
                    .font(.system(size: 18, weight: .semibold))
                Text("v\(appVersion)")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }

            Text(L10n.text("about.tagline"))
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 320)

            VStack(spacing: 3) {
                Text("\(engineVersions.libarchive) · liblzma \(engineVersions.liblzma)")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
            .padding(.top, 2)

            DisclosureGroup(L10n.text("about.licenses"), isExpanded: $showLicenses) {
                ScrollView {
                    Text(licenseText)
                        .font(.system(size: 10.5, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(8)
                }
                .frame(height: 170)
                .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
                .overlay(
                    RoundedRectangle(cornerRadius: 6)
                        .strokeBorder(Color.primary.opacity(0.12), lineWidth: 1)
                )
            }
            .frame(width: 380)
        }
        .padding(24)
        .frame(minWidth: 420)
    }
}
