import AppKit
import ArchiveCore
import SwiftUI

/// Isolated host view that subscribes to high-frequency progress updates (`coordinator.activeTask`)
/// so ONLY the 48 pt bottom status bar re-renders during archive operations — never the file Table.
struct BottomStatusBarHostView: View {
    let windowID: UUID
    let visibleItemCount: Int
    let selectedCount: Int
    let isSearching: Bool
    let hasOpenArchive: Bool
    @Bindable var coordinator: GlobalArchiveTaskCoordinator

    var body: some View {
        BottomStatusBarView(
            windowID: windowID,
            visibleItemCount: visibleItemCount,
            selectedCount: selectedCount,
            isSearching: isSearching,
            hasOpenArchive: hasOpenArchive,
            capsuleState: coordinator.capsuleState(for: windowID),
            isOtherWindowBusy: coordinator.isBusyForOtherWindow(windowID),
            onCancelTask: { coordinator.cancelActiveTask() },
            onDismissCapsule: { coordinator.dismissCompletedCapsule(for: windowID) }
        )
    }
}

/// Fixed 48 pt bottom status bar reserving space so the Liquid Glass task capsule never covers table rows.
struct BottomStatusBarView: View {
    let windowID: UUID
    let visibleItemCount: Int
    let selectedCount: Int
    let isSearching: Bool
    let hasOpenArchive: Bool
    let capsuleState: TaskCapsuleState?
    let isOtherWindowBusy: Bool
    let onCancelTask: () -> Void
    let onDismissCapsule: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        if hasOpenArchive || capsuleState != nil || isOtherWindowBusy {
            VStack(spacing: 0) {
                Divider()
                HStack(spacing: 12) {
                    leftStatusSummary
                    Spacer(minLength: 8)
                    if let capsuleState {
                        TaskStatusCapsuleView(
                            state: capsuleState,
                            reduceTransparency: reduceTransparency,
                            highContrast: contrast == .increased,
                            reduceMotion: reduceMotion,
                            onCancel: onCancelTask,
                            onDismiss: onDismissCapsule
                        )
                        .transition(capsuleTransition)
                    } else if isOtherWindowBusy {
                        Label(L10n.text("status.other_window_busy"), systemImage: "hourglass")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.leading, 20)
                .padding(.trailing, 14)
                .frame(height: 48)
                .background(Color(nsColor: .textBackgroundColor))
                .animation(
                    reduceMotion ? nil : (capsuleState != nil
                        ? .spring(duration: 0.22, bounce: 0.08)
                        : .easeOut(duration: 0.14)),
                    value: capsuleState?.id
                )
            }
        }
    }

    private var capsuleTransition: AnyTransition {
        if reduceMotion {
            return .identity
        }
        return .asymmetric(
            insertion: .opacity.combined(with: .offset(y: 4)),
            removal: .opacity
        )
    }

    @ViewBuilder
    private var leftStatusSummary: some View {
        if hasOpenArchive {
            HStack(spacing: 10) {
                Text(countLabel)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()

                if selectedCount > 0 {
                    Rectangle()
                        .fill(Color.secondary.opacity(0.3))
                        .frame(width: 1, height: 12)

                    Text(L10n.format("status.selected_count", Int64(selectedCount)))
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }
        } else {
            EmptyView()
        }
    }

    private var countLabel: String {
        if isSearching {
            return L10n.format("status.search_matches", Int64(visibleItemCount))
        }
        if visibleItemCount == 1 {
            return L10n.text("status.item_single")
        }
        return L10n.format("status.items_count", Int64(visibleItemCount))
    }
}

/// The single custom Liquid Glass surface in the app (macOS 26+ when transparency is enabled);
/// cleanly falls back to opaque semantic surface on macOS 14–15, Reduce Transparency, or Increase Contrast.
struct TaskStatusCapsuleView: View {
    let state: TaskCapsuleState
    let reduceTransparency: Bool
    let highContrast: Bool
    let reduceMotion: Bool
    let onCancel: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        capsuleContent
            .padding(.horizontal, 12)
            .frame(height: 36)
            .modifier(CapsuleGlassSurfaceModifier(useLiquidGlass: !reduceTransparency && !highContrast))
            .accessibilityElement(children: .contain)
            .accessibilityLabel(accessibilityAnnouncement)
    }

    @ViewBuilder
    private var capsuleContent: some View {
        switch state.phase {
        case .preparing, .waitingForPassword, .running, .cancelling, .finalizing:
            HStack(spacing: 10) {
                Image(systemName: state.kind == .extract ? "arrow.down.to.line" : "archivebox")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.primary)

                Text(phaseLabel)
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)

                if state.phase == .running, let fraction = state.fractionCompleted {
                    ProgressBarTrack(fraction: fraction, reduceMotion: reduceMotion)
                        .frame(minWidth: 56, idealWidth: 132, maxWidth: 164, maxHeight: 6)

                    Text("\(Int((fraction * 100).rounded()))%")
                        .font(.system(size: 12).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: true, vertical: false)
                } else if state.phase == .running || state.phase == .preparing || state.phase == .finalizing {
                    if !reduceMotion {
                        ProgressView()
                            .controlSize(.small)
                            .scaleEffect(0.75)
                    }
                    if state.processedBytes > 0 {
                        Text(ByteCountFormatter.string(fromByteCount: Int64(clamping: state.processedBytes), countStyle: .file))
                            .font(.system(size: 12).monospacedDigit())
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                }

                if state.phase != .finalizing {
                    Button(L10n.text("common.cancel")) {
                        onCancel()
                    }
                    .controlSize(.small)
                    .disabled(state.phase == .cancelling)
                }
            }

        case .succeeded:
            HStack(spacing: 10) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 13))
                    .foregroundStyle(.green)

                Text(state.kind == .extract ? L10n.text("task.succeeded.extract") : L10n.text("task.succeeded.create"))
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(1)

                if let summary = state.compressionSummaryText {
                    Text(summary)
                        .font(.system(size: 11.5).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                if let url = state.outputURL {
                    Button(L10n.text("common.reveal_in_finder")) {
                        NSWorkspace.shared.activateFileViewerSelecting([url])
                    }
                    .controlSize(.small)
                }

                Button {
                    onDismiss()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .semibold))
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .accessibilityLabel(L10n.text("common.cancel"))
            }

        case .cancelled:
            HStack(spacing: 8) {
                Image(systemName: "minus.circle")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)

                Text(L10n.text("task.cancelled"))
                    .font(.system(size: 12, weight: .medium))

                Button {
                    onDismiss()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .semibold))
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
            }

        case .failed:
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 13))
                    .foregroundStyle(.red)

                Text(state.errorMessage ?? L10n.text("task.failed"))
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: 320, alignment: .leading)

                Button {
                    onDismiss()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .semibold))
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
            }
        }
    }

    private var phaseLabel: String {
        switch state.phase {
        case .preparing: return L10n.text("task.preparing")
        case .waitingForPassword: return L10n.text("password_sheet.title")
        case .running:
            return state.kind == .extract ? L10n.text("task.extracting") : L10n.text("task.compressing")
        case .finalizing: return L10n.text("task.finalizing")
        case .cancelling: return L10n.text("task.cancelling")
        case .succeeded:
            return state.kind == .extract ? L10n.text("task.succeeded.extract") : L10n.text("task.succeeded.create")
        case .cancelled: return L10n.text("task.cancelled")
        case .failed: return L10n.text("task.failed")
        }
    }

    private var accessibilityAnnouncement: String {
        if let fraction = state.fractionCompleted, state.phase == .running {
            return "\(phaseLabel) \(Int((fraction * 100).rounded()))%"
        }
        return phaseLabel
    }
}

private struct ProgressBarTrack: View {
    let fraction: Double
    let reduceMotion: Bool

    var body: some View {
        GeometryReader { geo in
            let clamped = min(1.0, max(0.0, fraction))
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.primary.opacity(0.12))
                Capsule()
                    .fill(Color.accentColor)
                    .frame(width: max(4, geo.size.width * clamped))
                    .animation(reduceMotion ? nil : .linear(duration: 0.18), value: clamped)
            }
        }
    }
}

private struct CapsuleGlassSurfaceModifier: ViewModifier {
    let useLiquidGlass: Bool

    func body(content: Content) -> some View {
        if useLiquidGlass {
            if #available(macOS 26.0, *) {
                content
                    .glassEffect(.regular, in: .capsule)
            } else {
                fallbackOpaqueSurface(content)
            }
        } else {
            fallbackOpaqueSurface(content)
        }
    }

    private func fallbackOpaqueSurface(_ content: Content) -> some View {
        content
            .background(Color(nsColor: .controlBackgroundColor), in: Capsule())
            .overlay(
                Capsule()
                    .strokeBorder(Color.primary.opacity(0.14), lineWidth: 1)
            )
            .shadow(color: Color.black.opacity(0.08), radius: 4, y: 1)
    }
}
