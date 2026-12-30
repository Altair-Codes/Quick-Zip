import SwiftUI

struct EmptyDropView: View {
    let isDropTargeted: Bool
    let isEngineBusy: Bool
    let loadErrorMessage: String?
    let onOpen: () -> Void
    let onNewArchive: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            Color(nsColor: .textBackgroundColor)
                .ignoresSafeArea()

            VStack(spacing: 16) {
                Image(systemName: "archivebox")
                    .font(.system(size: 40, weight: .light))
                    .foregroundStyle(isDropTargeted ? Color.accentColor : Color.secondary)

                Text(isDropTargeted ? L10n.text("empty.drop_hint_archive") : L10n.text("empty.prompt"))
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(.primary)
                    .multilineTextAlignment(.center)

                if let error = loadErrorMessage, !error.isEmpty {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .font(.callout)
                        .foregroundStyle(.red)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(Color.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                }

                HStack(spacing: 12) {
                    Button(L10n.text("empty.open_button")) {
                        onOpen()
                    }
                    .controlSize(.large)

                    Button(L10n.text("toolbar.new_archive")) {
                        onNewArchive()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .disabled(isEngineBusy)
                }
                .padding(.top, 4)
            }
            .padding(36)
            .frame(maxWidth: 460)
            .background {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(isDropTargeted ? Color.accentColor.opacity(0.07) : Color.clear)
                    .overlay(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .strokeBorder(
                                isDropTargeted ? Color.accentColor.opacity(0.55) : Color.clear,
                                style: StrokeStyle(lineWidth: 2, dash: [6, 5])
                            )
                    )
            }
            .animation(reduceMotion ? nil : .easeInOut(duration: isDropTargeted ? 0.14 : 0.10), value: isDropTargeted)
        }
    }
}
