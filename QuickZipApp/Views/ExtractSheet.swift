import AppKit
import ArchiveCore
import SwiftUI

struct ExtractSheet: View {
    let windowID: UUID
    let archiveURL: URL
    let inspection: ArchiveInspection
    let selectedEntryIDs: Set<UInt64>
    var selectedDirectoryPaths: Set<String> = []
    let preferSelected: Bool
    let encoding: FilenameEncoding
    @Bindable var coordinator: GlobalArchiveTaskCoordinator

    @Environment(\.dismiss) private var dismiss
    @Environment(\.quickSuitePalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private enum ExtractScope: Hashable {
        case all
        case selected
    }

    @State private var scope: ExtractScope = .all
    @State private var outputMode: ExtractOutputMode = .smartIntoDestination
    @State private var confirmedDestinationURL: URL?
    @State private var suggestedUnconfirmedDirectory: URL?
    @State private var hasAttemptedSubmit: Bool = false
    @State private var destinationShake: Int = 0

    private let labelWidth: CGFloat = QuickSuiteGeometry.formLabelWidth

    private var totalSelectedCount: Int {
        selectedEntryIDs.count + selectedDirectoryPaths.count
    }

    private var scopeItems: [QuickSpringSegmentItem<ExtractScope>] {
        [
            QuickSpringSegmentItem(value: .all, title: L10n.text("extract_sheet.scope.all")),
            QuickSpringSegmentItem(value: .selected, title: L10n.format("extract_sheet.scope.selected", Int64(totalSelectedCount))),
        ]
    }

    private var outputModeItems: [QuickSpringSegmentItem<ExtractOutputMode>] {
        [
            QuickSpringSegmentItem(value: .smartIntoDestination, title: "智能防套娃"),
            QuickSpringSegmentItem(value: .intoSubfolder, title: "同名文件夹"),
            QuickSpringSegmentItem(value: .directIntoDestination, title: "直接解压"),
        ]
    }

    private var canChooseSelected: Bool {
        inspection.canExtractSelected && totalSelectedCount > 0
    }

    private var previewOutputName: String {
        if inspection.isSingleFileStream {
            return inspection.suggestedSingleFileName ?? (archiveURL.lastPathComponent + ".out")
        }
        return ArchiveEngine.suggestExtractDirectoryName(for: archiveURL)
    }

    private var destinationError: String? {
        guard hasAttemptedSubmit && confirmedDestinationURL == nil else { return nil }
        if suggestedUnconfirmedDirectory != nil {
            return L10n.text("new_sheet.needs_confirm")
        }
        return L10n.text("new_sheet.validation.no_destination")
    }

    /// Real-time resolved target path preview updated immediately on mode / destination / scope change.
    private var liveOutputPathPreview: String {
        let baseDir = confirmedDestinationURL ?? suggestedUnconfirmedDirectory
        let basePath = abbreviatedPath(baseDir?.path) ?? "<未选择目标目录>"

        if inspection.isSingleFileStream {
            return "\(basePath)/\(previewOutputName)"
        }

        switch outputMode {
        case .intoSubfolder:
            return "\(basePath)/\(previewOutputName)/"
        case .smartIntoDestination:
            if scope == .selected && canChooseSelected {
                return "\(basePath)/\(previewOutputName)/（选中单项则直出）"
            }
            return "\(basePath)/\(previewOutputName)/（单根文件夹自动防套娃）"
        case .directIntoDestination:
            return "\(basePath)/"
        }
    }

    private var liveOutputModeCaption: String {
        if inspection.isSingleFileStream {
            return "单文件压缩流将直接还原到目标目录，遇重名自动顺延编号。"
        }
        switch outputMode {
        case .smartIntoDestination:
            return "若包内仅含单个顶层目录或单文件，则直接放入目标目录；多散项自动创建同名目录。"
        case .intoSubfolder:
            return "始终创建「\(previewOutputName)」子文件夹并解压至其中，不污染目标目录。"
        case .directIntoDestination:
            return "将顶层条目直接展开至目标目录，所有重名条目均原子顺延，绝不覆盖已有文件。"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(L10n.text("extract_sheet.title"))
                .font(QuickSuiteTypography.title)
                .foregroundStyle(palette.text)

            HStack(spacing: 10) {
                ArchiveFormatBadgeIcon(format: inspection.format)
                VStack(alignment: .leading, spacing: 2) {
                    Text(archiveURL.lastPathComponent)
                        .font(QuickSuiteTypography.bodyMedium)
                        .foregroundStyle(palette.text)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(L10n.format("extract_sheet.output_preview", previewOutputName))
                        .font(QuickSuiteTypography.caption)
                        .foregroundStyle(palette.secondaryText)
                        .lineLimit(2)
                }
            }

            if canChooseSelected {
                HStack(alignment: .center, spacing: 12) {
                    Text(L10n.text("extract_sheet.scope"))
                        .font(QuickSuiteTypography.body)
                        .foregroundStyle(palette.secondaryText)
                        .frame(width: labelWidth, alignment: .trailing)

                    QuickSpringSegmentedControl(
                        items: scopeItems,
                        selection: $scope,
                        expandFullWidth: true
                    )
                }
            }

            if !inspection.isSingleFileStream {
                HStack(alignment: .center, spacing: 12) {
                    Text("解压方式")
                        .font(QuickSuiteTypography.body)
                        .foregroundStyle(palette.secondaryText)
                        .frame(width: labelWidth, alignment: .trailing)

                    QuickSpringSegmentedControl(
                        items: outputModeItems,
                        selection: $outputMode,
                        expandFullWidth: true
                    )
                }
            }

            // Live output target path preview directly below extraction mode
            HStack(alignment: .top, spacing: 12) {
                Text("输出路径预览")
                    .font(QuickSuiteTypography.body)
                    .foregroundStyle(palette.secondaryText)
                    .frame(width: labelWidth, alignment: .trailing)
                    .padding(.top, 7)

                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 6) {
                        Image(systemName: outputMode == .directIntoDestination ? "arrow.down.to.line.compact" : "folder.badge.plus")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(palette.accent)
                        Text(liveOutputPathPreview)
                            .font(QuickSuiteTypography.mono)
                            .foregroundStyle(palette.text)
                            .lineLimit(2)
                            .truncationMode(.middle)
                            .textSelection(.enabled)
                    }
                    Text(liveOutputModeCaption)
                        .font(QuickSuiteTypography.caption)
                        .foregroundStyle(palette.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 11)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(palette.subtleFill, in: RoundedRectangle(cornerRadius: QuickSuiteRadii.item, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: QuickSuiteRadii.item, style: .continuous)
                        .strokeBorder(palette.border, lineWidth: 1)
                )
                .animation(QuickSuiteSprings.snappy.animation(reduceMotion: reduceMotion), value: liveOutputPathPreview)
            }

            HStack(alignment: .top, spacing: 12) {
                Text(L10n.text("new_sheet.save_to"))
                    .font(QuickSuiteTypography.body)
                    .foregroundStyle(palette.secondaryText)
                    .frame(width: labelWidth, height: QuickSuiteGeometry.formControlHeight, alignment: .trailing)

                VStack(alignment: .leading, spacing: 4) {
                    QuickZipPathPickerBar(
                        displayPath: displayedDestinationName,
                        isSelected: confirmedDestinationURL != nil,
                        isError: destinationError != nil,
                        shakeTrigger: destinationShake,
                        buttonTitle: L10n.text("new_sheet.choose"),
                        onChoose: { chooseDestination() }
                    )

                    if let err = destinationError {
                        Text(err)
                            .font(QuickSuiteTypography.caption)
                            .foregroundStyle(palette.danger.fg)
                    }
                }
            }

            HStack(alignment: .center, spacing: 12) {
                if coordinator.isEngineBusy {
                    Label(L10n.text("new_sheet.validation.engine_busy"), systemImage: "hourglass")
                        .font(QuickSuiteTypography.caption)
                        .foregroundStyle(palette.warning.fg)
                        .lineLimit(2)
                }

                Spacer(minLength: 8)

                Button(L10n.text("common.cancel")) {
                    dismiss()
                }
                .buttonStyle(QuickZipSecondaryPillButtonStyle(fixedHeight: QuickSuiteGeometry.formControlHeight))
                .keyboardShortcut(.cancelAction)

                Button(L10n.text("extract_sheet.extract_button")) {
                    submitExtract()
                }
                .buttonStyle(QuickZipPrimaryPillButtonStyle(fixedHeight: QuickSuiteGeometry.formControlHeight))
                .keyboardShortcut(.defaultAction)
                .disabled(coordinator.isEngineBusy)
            }
            .padding(.top, 4)
        }
        .padding(22)
        .frame(width: 560)
        .quickZipSheetGlass()
        .onAppear {
            scope = (preferSelected && canChooseSelected) ? .selected : .all
            outputMode = QuickZipSettingsStore.shared.preferences.smartAntiNesting ? .smartIntoDestination : .intoSubfolder
            let parentDir = archiveURL.deletingLastPathComponent().standardizedFileURL
            let bookmarked = SecurityScopedBookmarkStore.shared.resolveLastDestination()
            if let bookmarked, bookmarked.standardizedFileURL == parentDir {
                confirmedDestinationURL = bookmarked
            } else if FileManager.default.isWritableFile(atPath: parentDir.path) {
                confirmedDestinationURL = parentDir
            } else {
                suggestedUnconfirmedDirectory = parentDir
                confirmedDestinationURL = nil
            }
        }
    }

    private var displayedDestinationName: String {
        if let confirmed = confirmedDestinationURL {
            return confirmed.lastPathComponent
        }
        if let suggested = suggestedUnconfirmedDirectory {
            return suggested.lastPathComponent
        }
        return L10n.text("new_sheet.not_selected")
    }

    private func abbreviatedPath(_ path: String?) -> String? {
        guard let path, !path.isEmpty else { return nil }
        let home = QuickZipSharedStore.realUserHomeURL().path
        if path == home {
            return "~"
        }
        if path.hasPrefix(home + "/") {
            return "~" + path.dropFirst(home.count)
        }
        return path
    }

    private func chooseDestination() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = L10n.text("new_sheet.choose")
        if let hint = confirmedDestinationURL ?? suggestedUnconfirmedDirectory {
            panel.directoryURL = hint
        }
        if panel.runModal() == .OK, let dir = panel.url {
            confirmedDestinationURL = dir
            suggestedUnconfirmedDirectory = nil
            SecurityScopedBookmarkStore.shared.saveConfirmedDestination(dir)
        }
    }

    private func submitExtract() {
        guard !coordinator.isEngineBusy else { return }
        hasAttemptedSubmit = true
        guard let destination = confirmedDestinationURL else {
            destinationShake += 1
            return
        }
        let ids: Set<UInt64>? = (scope == .selected && canChooseSelected && !selectedEntryIDs.isEmpty) ? selectedEntryIDs : nil
        let dirPaths: Set<String>? = (scope == .selected && canChooseSelected && !selectedDirectoryPaths.isEmpty) ? selectedDirectoryPaths : nil
        let started = coordinator.startExtract(
            ownerWindowID: windowID,
            archiveURL: archiveURL,
            destinationDirectory: destination,
            selectedEntryIDs: ids,
            selectedDirectoryPaths: dirPaths,
            encoding: encoding,
            password: nil,
            outputMode: outputMode
        )
        if started {
            dismiss()
        }
    }
}
