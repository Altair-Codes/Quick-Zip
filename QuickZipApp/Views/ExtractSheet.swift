import AppKit
import ArchiveCore
import SwiftUI

struct ExtractSheet: View {
    let windowID: UUID
    let archiveURL: URL
    let inspection: ArchiveInspection
    let selectedEntryIDs: Set<UInt64>
    let preferSelected: Bool
    let encoding: FilenameEncoding
    @Bindable var coordinator: GlobalArchiveTaskCoordinator

    @Environment(\.dismiss) private var dismiss

    private enum ExtractScope: Hashable {
        case all
        case selected
    }

    @State private var scope: ExtractScope = .all
    @State private var outputMode: ExtractOutputMode = .smartIntoDestination
    @State private var confirmedDestinationURL: URL?
    @State private var suggestedUnconfirmedDirectory: URL?

    private let labelWidth: CGFloat = 78

    private var canChooseSelected: Bool {
        inspection.canExtractSelected && !selectedEntryIDs.isEmpty
    }

    private var previewOutputName: String {
        if inspection.isSingleFileStream {
            return inspection.suggestedSingleFileName ?? (archiveURL.lastPathComponent + ".out")
        }
        return ArchiveEngine.suggestExtractDirectoryName(for: archiveURL)
    }

    private var validationReason: String? {
        if coordinator.isEngineBusy {
            return L10n.text("new_sheet.validation.engine_busy")
        }
        if confirmedDestinationURL == nil {
            if suggestedUnconfirmedDirectory != nil {
                return L10n.text("new_sheet.needs_confirm")
            }
            return L10n.text("new_sheet.validation.no_destination")
        }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(L10n.text("extract_sheet.title"))
                .font(.system(size: 18, weight: .semibold))

            HStack(spacing: 10) {
                ArchiveFormatBadgeIcon(format: inspection.format)
                VStack(alignment: .leading, spacing: 2) {
                    Text(archiveURL.lastPathComponent)
                        .font(.system(size: 14, weight: .medium))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(L10n.format("extract_sheet.output_preview", previewOutputName))
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }

            if canChooseSelected {
                HStack(alignment: .center, spacing: 12) {
                    Text(L10n.text("extract_sheet.scope"))
                        .frame(width: labelWidth, alignment: .trailing)

                    Picker(L10n.text("extract_sheet.scope"), selection: $scope) {
                        Text(L10n.text("extract_sheet.scope.all")).tag(ExtractScope.all)
                        Text(L10n.format("extract_sheet.scope.selected", Int64(selectedEntryIDs.count))).tag(ExtractScope.selected)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                }
            }

            if !inspection.isSingleFileStream {
                HStack(alignment: .center, spacing: 12) {
                    Text("解压方式")
                        .frame(width: labelWidth, alignment: .trailing)

                    Picker("解压方式", selection: $outputMode) {
                        Text("智能防套娃").tag(ExtractOutputMode.smartIntoDestination)
                        Text("同名文件夹").tag(ExtractOutputMode.intoSubfolder)
                        Text("直接解压").tag(ExtractOutputMode.directIntoDestination)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                }
            }

            HStack(alignment: .center, spacing: 12) {
                Text(L10n.text("new_sheet.save_to"))
                    .frame(width: labelWidth, alignment: .trailing)

                HStack(spacing: 8) {
                    HStack(spacing: 6) {
                        Image(systemName: "folder.fill")
                            .foregroundStyle(confirmedDestinationURL != nil ? Color.accentColor : Color.secondary)
                        Text(displayedDestinationName)
                            .font(.system(size: 13))
                            .foregroundStyle(confirmedDestinationURL != nil ? .primary : .secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.14), lineWidth: 1)
                    )

                    Button(L10n.text("new_sheet.choose")) {
                        chooseDestination()
                    }
                }
            }

            HStack(alignment: .center, spacing: 12) {
                if let reason = validationReason {
                    Label(reason, systemImage: "info.circle")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }

                Spacer(minLength: 8)

                Button(L10n.text("common.cancel")) {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)

                Button(L10n.text("extract_sheet.extract_button")) {
                    submitExtract()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(validationReason != nil)
            }
            .padding(.top, 4)
        }
        .padding(22)
        .frame(width: 520)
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
        guard validationReason == nil, let destination = confirmedDestinationURL else { return }
        let ids: Set<UInt64>? = (scope == .selected && canChooseSelected) ? selectedEntryIDs : nil
        let started = coordinator.startExtract(
            ownerWindowID: windowID,
            archiveURL: archiveURL,
            destinationDirectory: destination,
            selectedEntryIDs: ids,
            encoding: encoding,
            password: nil,
            outputMode: outputMode
        )
        if started {
            dismiss()
        }
    }
}
