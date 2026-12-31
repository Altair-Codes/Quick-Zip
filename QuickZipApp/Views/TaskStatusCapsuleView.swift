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

/// Fixed 48 pt bottom status bar (when browsing) or floating bottom-centered Dynamic Island container.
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

    @Environment(\.quickSuitePalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        if hasOpenArchive {
            VStack(spacing: 0) {
                Rectangle()
                    .fill(palette.divider)
                    .frame(height: 1)
                ZStack {
                    HStack {
                        leftStatusSummary
                        Spacer(minLength: 8)
                    }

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
                            .foregroundStyle(Color.white.opacity(0.85))
                            .padding(.horizontal, 14)
                            .frame(height: 34)
                            .quickZipDynamicIsland()
                            .transition(capsuleTransition)
                    }
                }
                .padding(.horizontal, 18)
                .frame(height: 48)
                .background(palette.canvas)
                .animation(
                    reduceMotion ? nil : .spring(duration: 0.42, bounce: 0.22),
                    value: capsuleState?.id
                )
            }
        } else if let capsuleState {
            TaskStatusCapsuleView(
                state: capsuleState,
                reduceTransparency: reduceTransparency,
                highContrast: contrast == .increased,
                reduceMotion: reduceMotion,
                onCancel: onCancelTask,
                onDismiss: onDismissCapsule
            )
            .transition(capsuleTransition)
            .animation(
                reduceMotion ? nil : .spring(duration: 0.42, bounce: 0.22),
                value: capsuleState.id
            )
        } else if isOtherWindowBusy {
            Label(L10n.text("status.other_window_busy"), systemImage: "hourglass")
                .font(.system(size: 12))
                .foregroundStyle(Color.white.opacity(0.88))
                .padding(.horizontal, 14)
                .frame(height: 34)
                .quickZipDynamicIsland()
                .transition(capsuleTransition)
        }
    }

    private var capsuleTransition: AnyTransition {
        if reduceMotion {
            return .identity
        }
        return .asymmetric(
            insertion: .scale(scale: 0.90).combined(with: .opacity).combined(with: .offset(y: 10)),
            removal: .scale(scale: 0.94).combined(with: .opacity)
        )
    }

    @ViewBuilder
    private var leftStatusSummary: some View {
        if hasOpenArchive {
            HStack(spacing: 10) {
                Text(countLabel)
                    .font(.system(size: 12))
                    .foregroundStyle(palette.secondaryText)
                    .monospacedDigit()

                if selectedCount > 0 {
                    Rectangle()
                        .fill(palette.divider)
                        .frame(width: 1, height: 12)

                    Text(L10n.format("status.selected_count", Int64(selectedCount)))
                        .font(.system(size: 12))
                        .foregroundStyle(palette.secondaryText)
                        .monospacedDigit()
                }
            }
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

/// Deep-ink Dynamic Island Liquid Glass task capsule shared harmoniously with status toasts.
/// Adapts to Reduce Transparency and Increase Contrast automatically.
struct TaskStatusCapsuleView: View {
    let state: TaskCapsuleState
    let reduceTransparency: Bool
    let highContrast: Bool
    let reduceMotion: Bool
    let onCancel: () -> Void
    let onDismiss: () -> Void

    @Environment(\.quickSuitePalette) private var palette

    var body: some View {
        capsuleContent
            .padding(.horizontal, 14)
            .frame(height: 36)
            .quickZipDynamicIsland()
            .animation(reduceMotion ? nil : .spring(duration: 0.42, bounce: 0.22), value: state.phase)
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
                    .foregroundStyle(Color.white.opacity(0.92))

                Text(phaseLabel)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.95))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)

                if state.phase == .running, let fraction = state.fractionCompleted {
                    ProgressBarTrack(fraction: fraction, tint: palette.accent, reduceMotion: reduceMotion)
                        .frame(minWidth: 56, idealWidth: 128, maxWidth: 156, maxHeight: 5.5)

                    Text("\(Int((fraction * 100).rounded()))%")
                        .font(.system(size: 12).monospacedDigit())
                        .foregroundStyle(Color.white.opacity(0.78))
                        .fixedSize(horizontal: true, vertical: false)
                } else if state.phase == .running || state.phase == .preparing || state.phase == .finalizing {
                    if !reduceMotion {
                        ProgressView()
                            .controlSize(.small)
                            .scaleEffect(0.72)
                            .environment(\.colorScheme, .dark)
                    }
                    if state.processedBytes > 0 {
                        Text(ByteCountFormatter.string(fromByteCount: Int64(clamping: state.processedBytes), countStyle: .file))
                            .font(.system(size: 12).monospacedDigit())
                            .foregroundStyle(Color.white.opacity(0.78))
                            .fixedSize(horizontal: true, vertical: false)
                    }
                }

                if state.phase != .finalizing {
                    Button {
                        onCancel()
                    } label: {
                        Text(L10n.text("common.cancel"))
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(Color.white.opacity(state.phase == .cancelling ? 0.45 : 0.92))
                            .padding(.horizontal, 9)
                            .padding(.vertical, 3)
                            .background(Color.white.opacity(0.14), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(state.phase == .cancelling)
                }
            }

        case .succeeded:
            HStack(spacing: 10) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 13))
                    .foregroundStyle(Color(hex: 0x6EE7B7))

                Text(state.kind == .extract ? L10n.text("task.succeeded.extract") : L10n.text("task.succeeded.create"))
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.95))
                    .lineLimit(1)

                if let summary = state.compressionSummaryText {
                    Text(summary)
                        .font(.system(size: 11.5).monospacedDigit())
                        .foregroundStyle(Color.white.opacity(0.72))
                        .lineLimit(1)
                }

                if let url = state.outputURL {
                    Button {
                        NSWorkspace.shared.activateFileViewerSelecting([url])
                    } label: {
                        Text(L10n.text("common.reveal_in_finder"))
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(Color.white.opacity(0.95))
                            .padding(.horizontal, 9)
                            .padding(.vertical, 3)
                            .background(Color.white.opacity(0.16), in: Capsule())
                    }
                    .buttonStyle(.plain)
                }

                Button {
                    onDismiss()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Color.white.opacity(0.65))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L10n.text("common.cancel"))
            }

        case .cancelled:
            HStack(spacing: 8) {
                Image(systemName: "minus.circle")
                    .font(.system(size: 13))
                    .foregroundStyle(Color.white.opacity(0.70))

                Text(L10n.text("task.cancelled"))
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.92))

                Button {
                    onDismiss()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Color.white.opacity(0.65))
                }
                .buttonStyle(.plain)
            }

        case .failed:
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 13))
                    .foregroundStyle(Color(hex: 0xFCA5A5))

                Text(state.errorMessage ?? L10n.text("task.failed"))
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.95))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: 280, alignment: .leading)

                Button {
                    onDismiss()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Color.white.opacity(0.65))
                }
                .buttonStyle(.plain)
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
    let tint: Color
    let reduceMotion: Bool

    var body: some View {
        GeometryReader { geo in
            let clamped = min(1.0, max(0.0, fraction))
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.white.opacity(0.18))
                Capsule()
                    .fill(tint)
                    .frame(width: max(4, geo.size.width * clamped))
                    .animation(reduceMotion ? nil : .linear(duration: 0.18), value: clamped)
            }
        }
    }
}
