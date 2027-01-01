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
            onRetryTask: { _ = coordinator.retryLastFailedDragOut(for: windowID) },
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
    let onRetryTask: () -> Void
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
                            onRetry: onRetryTask,
                            onDismiss: onDismissCapsule
                        )
                        .transition(capsuleTransition)
                    } else if isOtherWindowBusy {
                        Label(L10n.text("status.other_window_busy"), systemImage: "hourglass")
                            .font(QuickSuiteTypography.caption)
                            .foregroundStyle(palette.islandText.opacity(0.88))
                            .padding(.horizontal, 14)
                            .frame(height: 34)
                            .quickZipDynamicIsland()
                            .transition(capsuleTransition)
                    }
                }
                .padding(.horizontal, 18)
                .frame(height: 48)
                .background(reduceTransparency ? palette.canvas : palette.elevated.opacity(palette.isDark ? 0.42 : 0.52))
                .animation(
                    QuickSuiteSprings.bouncy.animation(reduceMotion: reduceMotion),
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
                onRetry: onRetryTask,
                onDismiss: onDismissCapsule
            )
            .transition(capsuleTransition)
            .animation(
                QuickSuiteSprings.bouncy.animation(reduceMotion: reduceMotion),
                value: capsuleState.id
            )
        } else if isOtherWindowBusy {
            Label(L10n.text("status.other_window_busy"), systemImage: "hourglass")
                .font(QuickSuiteTypography.caption)
                .foregroundStyle(palette.islandText.opacity(0.88))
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
                    .font(QuickSuiteTypography.caption)
                    .foregroundStyle(palette.secondaryText)
                    .monospacedDigit()

                if selectedCount > 0 {
                    Rectangle()
                        .fill(palette.divider)
                        .frame(width: 1, height: 12)

                    Text(L10n.format("status.selected_count", Int64(selectedCount)))
                        .font(QuickSuiteTypography.caption)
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

/// Deep-ink Dynamic Island Liquid Glass task capsule:
/// - Smooth spring width expansion on task completion (`QuickSuiteSprings.bouncy`)
/// - Horizontal failure shake (`4pt × 2`) on `.failed`
/// - Subtle specular shimmer across the progress bar while running
/// - Full `accessibilityReduceMotion`, `accessibilityReduceTransparency`, and high-contrast support.
struct TaskStatusCapsuleView: View {
    let state: TaskCapsuleState
    let reduceTransparency: Bool
    let highContrast: Bool
    let reduceMotion: Bool
    let onCancel: () -> Void
    var onRetry: (() -> Void)? = nil
    let onDismiss: () -> Void

    @State private var failureShakeTrigger: Int = 0
    @State private var successBadgeExpanded: Bool = false

    @Environment(\.quickSuitePalette) private var palette

    private var darkSemantic: QuickSuitePalette {
        palette.preset.palette(isDark: true)
    }

    var body: some View {
        capsuleContent
            .padding(.horizontal, state.phase == .succeeded ? 16 : 14)
            .frame(minWidth: state.phase == .succeeded ? 248 : 196, minHeight: 36, maxHeight: 36)
            .fixedSize(horizontal: true, vertical: false)
            .quickZipDynamicIsland()
            .modifier(
                QuickZipHorizontalShakeEffect(
                    amplitude: QuickDesignTokens.Motion.errorShakeOffset,
                    shakes: CGFloat(QuickDesignTokens.Motion.errorShakeCount),
                    animatableData: reduceMotion ? 0 : CGFloat(failureShakeTrigger)
                )
            )
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.36), value: failureShakeTrigger)
            .animation(QuickSuiteSprings.bouncy.animation(reduceMotion: reduceMotion), value: state.phase)
            .onAppear {
                if state.phase == .failed {
                    DispatchQueue.main.async {
                        failureShakeTrigger += 1
                    }
                } else if state.phase == .succeeded {
                    successBadgeExpanded = true
                }
            }
            .onChange(of: state.phase) { _, newPhase in
                if newPhase == .failed {
                    failureShakeTrigger += 1
                    successBadgeExpanded = false
                } else if newPhase == .succeeded {
                    successBadgeExpanded = false
                    withAnimation(QuickSuiteSprings.bouncy.animation(reduceMotion: reduceMotion)) {
                        successBadgeExpanded = true
                    }
                } else {
                    successBadgeExpanded = false
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(accessibilityAnnouncement)
    }

    @ViewBuilder
    private var capsuleContent: some View {
        switch state.phase {
        case .preparing, .waitingForPassword, .running, .cancelling, .finalizing:
            HStack(spacing: 10) {
                Image(systemName: state.kind == .create ? "archivebox" : "arrow.down.to.line")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(palette.islandText.opacity(0.92))

                Text(phaseLabel)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(palette.islandText)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)

                if state.phase == .running, let fraction = state.fractionCompleted {
                    ProgressBarTrack(
                        fraction: fraction,
                        tint: darkSemantic.accent,
                        isRunning: true,
                        reduceMotion: reduceMotion
                    )
                    .frame(width: 122, height: 5.5)

                    Text("\(Int((fraction * 100).rounded()))%")
                        .font(.system(size: 12).monospacedDigit())
                        .foregroundStyle(palette.islandText.opacity(0.78))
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
                            .foregroundStyle(palette.islandText.opacity(0.78))
                            .fixedSize(horizontal: true, vertical: false)
                    }
                }

                if state.phase != .finalizing {
                    Button {
                        onCancel()
                    } label: {
                        Text(L10n.text("common.cancel"))
                            .font(.system(size: QuickSuiteTypography.captionSize, weight: .medium))
                            .foregroundStyle(palette.islandText.opacity(state.phase == .cancelling ? 0.45 : 0.92))
                            .padding(.horizontal, 9)
                            .padding(.vertical, 3)
                            .background(Color.white.opacity(0.14), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(state.phase == .cancelling)
                }
            }
            .transition(reduceMotion ? .identity : .opacity.combined(with: .scale(scale: 0.96)))

        case .succeeded:
            HStack(spacing: 10) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(darkSemantic.success.fg)
                    .scaleEffect((successBadgeExpanded || reduceMotion) ? 1.0 : 0.72)
                    .animation(QuickSuiteSprings.bouncy.animation(reduceMotion: reduceMotion), value: successBadgeExpanded)

                Text(
                    state.kind == .dragOutExtract
                        ? "已拖出解压"
                        : (state.kind == .extract ? L10n.text("task.succeeded.extract") : L10n.text("task.succeeded.create"))
                )
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(palette.islandText)
                    .lineLimit(1)

                if let summary = state.compressionSummaryText {
                    Text(summary)
                        .font(.system(size: QuickSuiteTypography.captionSize).monospacedDigit())
                        .foregroundStyle(palette.islandText.opacity(0.74))
                        .lineLimit(1)
                }

                if let url = state.outputURL {
                    Button {
                        NSWorkspace.shared.activateFileViewerSelecting([url])
                    } label: {
                        Text(L10n.text("common.reveal_in_finder"))
                            .font(.system(size: QuickSuiteTypography.captionSize, weight: .medium))
                            .foregroundStyle(palette.islandText)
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
                        .foregroundStyle(palette.islandText.opacity(0.65))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L10n.text("common.cancel"))
            }
            .transition(reduceMotion ? .identity : .opacity.combined(with: .scale(scale: 0.94)))

        case .cancelled:
            HStack(spacing: 8) {
                Image(systemName: "minus.circle")
                    .font(.system(size: 13))
                    .foregroundStyle(palette.islandText.opacity(0.70))

                Text(state.kind == .dragOutExtract ? "已取消拖出解压" : L10n.text("task.cancelled"))
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(palette.islandText.opacity(0.92))

                if state.canRetry, let onRetry {
                    Button {
                        onRetry()
                    } label: {
                        Label("重试", systemImage: "arrow.clockwise")
                            .font(.system(size: QuickSuiteTypography.captionSize, weight: .semibold))
                            .foregroundStyle(palette.islandText)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 3)
                            .background(darkSemantic.accent.opacity(0.32), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("重试拖出解压")
                }

                Button {
                    onDismiss()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(palette.islandText.opacity(0.65))
                }
                .buttonStyle(.plain)
            }
            .transition(reduceMotion ? .identity : .opacity)

        case .failed:
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 13))
                    .foregroundStyle(darkSemantic.danger.fg)

                Text(state.errorMessage ?? L10n.text("task.failed"))
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(palette.islandText)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: state.canRetry ? 230 : 280, alignment: .leading)

                if state.canRetry, let onRetry {
                    Button {
                        onRetry()
                    } label: {
                        Label("重试", systemImage: "arrow.clockwise")
                            .font(.system(size: QuickSuiteTypography.captionSize, weight: .semibold))
                            .foregroundStyle(palette.islandText)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 3)
                            .background(darkSemantic.accent.opacity(0.34), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("重试拖出解压")
                }

                Button {
                    onDismiss()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(palette.islandText.opacity(0.65))
                }
                .buttonStyle(.plain)
            }
            .transition(reduceMotion ? .identity : .opacity)
        }
    }

    private var phaseLabel: String {
        switch state.phase {
        case .preparing:
            return state.kind == .dragOutExtract ? "正在准备拖出…" : L10n.text("task.preparing")
        case .waitingForPassword: return L10n.text("password_sheet.title")
        case .running:
            switch state.kind {
            case .dragOutExtract: return "正在拖出解压…"
            case .extract: return L10n.text("task.extracting")
            case .create: return L10n.text("task.compressing")
            }
        case .finalizing: return L10n.text("task.finalizing")
        case .cancelling: return L10n.text("task.cancelling")
        case .succeeded:
            switch state.kind {
            case .dragOutExtract: return "已拖出解压"
            case .extract: return L10n.text("task.succeeded.extract")
            case .create: return L10n.text("task.succeeded.create")
            }
        case .cancelled: return state.kind == .dragOutExtract ? "已取消拖出解压" : L10n.text("task.cancelled")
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

/// Progress track with subtle moving specular shimmer while running (paused when idle or under Reduce Motion).
private struct ProgressBarTrack: View {
    let fraction: Double
    let tint: Color
    let isRunning: Bool
    let reduceMotion: Bool

    var body: some View {
        GeometryReader { geo in
            let clamped = min(1.0, max(0.0, fraction))
            let fillWidth = max(4, geo.size.width * clamped)
            let shimmerActive = isRunning && !reduceMotion && clamped > 0.01 && clamped < 0.999

            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.white.opacity(0.18))

                Capsule()
                    .fill(tint)
                    .overlay {
                        if shimmerActive {
                            TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !shimmerActive)) { context in
                                let phase = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.6) / 1.6
                                let travel = fillWidth + 44
                                let xOffset = -22 + CGFloat(phase) * travel
                                LinearGradient(
                                    colors: [.clear, Color.white.opacity(0.42), .clear],
                                    startPoint: .leading,
                                    endPoint: .trailing
                                )
                                .frame(width: 34)
                                .offset(x: xOffset - fillWidth / 2)
                            }
                        }
                    }
                    .clipShape(Capsule())
                    .frame(width: fillWidth)
                    .animation(reduceMotion ? nil : .linear(duration: 0.18), value: clamped)
            }
        }
    }
}
