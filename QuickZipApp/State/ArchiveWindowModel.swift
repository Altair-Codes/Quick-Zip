import AppKit
import ArchiveCore
import Foundation
import Observation
import SwiftUI

struct FolderNode: Identifiable, Hashable, Sendable {
    /// Empty string `""` represents the archive root (`归档 / Archive`).
    let id: String
    let name: String
    let children: [FolderNode]?
}

struct ArchiveTableRow: Identifiable, Hashable, Sendable {
    let id: UInt64
    let displayName: String
    let relativePath: String
    let parentDirectory: String
    let kind: ArchiveEntryKind
    let size: Int64?
    let modificationDate: Date?
    let sizeText: String
    let modifiedText: String
    let isEncrypted: Bool

    /// Sort key placing folders first or alphabetical cleanly
    var sortableSize: Int64 {
        kind == .directory ? -1 : (size ?? -1)
    }

    var sortableDate: TimeInterval {
        modificationDate?.timeIntervalSince1970 ?? 0
    }
}

enum ActiveSheet: Identifiable, Equatable {
    case newArchive(initialInputs: [URL])
    case extract(preferSelected: Bool)

    var id: String {
        switch self {
        case .newArchive(let urls): return "new:\(urls.map(\.path).joined(separator: "|"))"
        case .extract(let sel): return "extract:\(sel)"
        }
    }
}

@MainActor
@Observable
final class ArchiveWindowModel {
    let windowID = UUID()

    // Opened archive state
    private(set) var archiveURL: URL?
    private(set) var archiveFileSize: Int64 = 0
    private(set) var inspection: ArchiveInspection?
    private(set) var allEntries: [ArchiveEntry] = []
    private(set) var isLoadingArchive = false
    private(set) var loadErrorMessage: String?

    // Directory tree & browsing state
    private(set) var rootFolderNodes: [FolderNode] = []
    var selectedFolderPath: String = "" {
        didSet {
            if selectedFolderPath != oldValue {
                selectedEntryIDs.removeAll()
                rebuildVisibleRows()
            }
        }
    }
    var selectedEntryIDs: Set<UInt64> = []
    var sortOrder: [KeyPathComparator<ArchiveTableRow>] = [
        KeyPathComparator(\.displayName, order: .forward)
    ] {
        didSet { rebuildVisibleRows() }
    }

    // Search state (150 ms debounced background filtering)
    var searchQuery: String = "" {
        didSet { scheduleSearchFilter() }
    }
    private(set) var visibleRows: [ArchiveTableRow] = []

    // Legacy ZIP filename encoding
    var selectedEncoding: FilenameEncoding = .auto
    private(set) var userOverrodeEncoding = false

    // Active sheet & alert
    var activeSheet: ActiveSheet?
    var alertMessage: String?
    /// Used exclusively by P3 screenshot verification to inspect Light vs Dark rendering cleanly.
    var debugColorSchemeOverride: ColorScheme? = nil

    // Pre-indexed folder map for O(1) folder switching
    private var entriesByParentFolder: [String: [ArchiveTableRow]] = [:]
    private var allSearchableRows: [ArchiveTableRow] = []

    private var loadTask: Task<Void, Never>?
    private var searchTask: Task<Void, Never>?
    private var securityScopedURL: URL?

    var hasOpenArchive: Bool {
        archiveURL != nil && inspection != nil
    }

    var isSearching: Bool {
        !searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var shouldShowInlineEncodingControl: Bool {
        guard let inspection, inspection.format == .zip else { return false }
        return inspection.hasLegacyNonUTF8Names || userOverrodeEncoding
    }

    var canChangeEncoding: Bool {
        inspection?.format == .zip
    }

    var canExtract: Bool {
        guard let inspection else { return false }
        return inspection.canExtractAll && !isLoadingArchive
    }

    var canExtractSelected: Bool {
        guard let inspection else { return false }
        return inspection.canExtractSelected && inspection.canExtractAll && !selectedEntryIDs.isEmpty && !isLoadingArchive
    }

    var headerSubtitle: String {
        guard let inspection else { return "" }
        let sizeText = ByteCountFormatter.string(fromByteCount: archiveFileSize, countStyle: .file)
        return "\(inspection.format.displayName) · \(sizeText)"
    }

    // MARK: - Open & Routing

    /// Routes dropped or opened URLs according to product rules:
    /// - Single recognized archive -> opens directly in this window
    /// - Multiple items or non-archive files/folders -> opens New Archive sheet prefilled
    func handleIncomingURLs(_ urls: [URL], forceCreateArchive: Bool = false) {
        let cleaned = urls.map(\.standardizedFileURL)
        guard !cleaned.isEmpty else { return }

        if forceCreateArchive || cleaned.count > 1 {
            activeSheet = .newArchive(initialInputs: cleaned)
            return
        }

        let single = cleaned[0]
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: single.path, isDirectory: &isDir), isDir.boolValue {
            activeSheet = .newArchive(initialInputs: [single])
            return
        }

        // Content-based format probe (authoritative over file extension)
        let scoped = single.startAccessingSecurityScopedResource()
        let probeResult = try? ArchiveEngine().inspect(url: single)
        if scoped { single.stopAccessingSecurityScopedResource() }

        if probeResult != nil {
            openArchive(at: single)
        } else {
            activeSheet = .newArchive(initialInputs: [single])
        }
    }

    func openArchive(at url: URL, encoding: FilenameEncoding = .auto, isEncodingSwitch: Bool = false) {
        loadTask?.cancel()
        searchTask?.cancel()

        // Release previous archive's security scope if opening a different file
        if securityScopedURL != url {
            if let old = securityScopedURL {
                old.stopAccessingSecurityScopedResource()
                securityScopedURL = nil
            }
            if url.startAccessingSecurityScopedResource() {
                securityScopedURL = url
            }
        }

        archiveURL = url
        selectedEncoding = encoding
        if !isEncodingSwitch {
            userOverrodeEncoding = false
            searchQuery = ""
            selectedFolderPath = ""
            selectedEntryIDs.removeAll()
        } else {
            userOverrodeEncoding = (encoding != .auto)
            selectedEntryIDs.removeAll()
        }

        isLoadingArchive = true
        loadErrorMessage = nil

        let targetEncoding = encoding
        loadTask = Task.detached(priority: .userInitiated) {
            let engine = ArchiveEngine()
            do {
                let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
                let fileSize = (attrs[.size] as? NSNumber)?.int64Value ?? 0
                let inspected = try engine.inspect(url: url)

                var entries: [ArchiveEntry] = []
                if inspected.canBrowseEntries {
                    entries = try engine.list(url: url, encoding: targetEncoding)
                }

                if Task.isCancelled { return }
                let index = Self.buildDirectoryIndex(from: entries)

                await MainActor.run { [weak self] in
                    guard let self else { return }
                    self.archiveFileSize = fileSize
                    self.inspection = inspected
                    self.allEntries = entries
                    self.rootFolderNodes = index.tree
                    self.entriesByParentFolder = index.byParent
                    self.allSearchableRows = index.allRows
                    self.isLoadingArchive = false
                    if inspected.hasEncryptedHeaders {
                        self.loadErrorMessage = L10n.text("error.unsupported_format")
                    }
                    self.rebuildVisibleRows()
                }
            } catch {
                if Task.isCancelled { return }
                await MainActor.run { [weak self] in
                    guard let self else { return }
                    self.isLoadingArchive = false
                    self.inspection = nil
                    self.allEntries = []
                    self.rootFolderNodes = []
                    self.entriesByParentFolder = [:]
                    self.allSearchableRows = []
                    self.visibleRows = []
                    self.loadErrorMessage = L10n.userMessage(for: error)
                }
            }
        }
    }

    func switchEncoding(_ encoding: FilenameEncoding) {
        guard let url = archiveURL, canChangeEncoding, encoding != selectedEncoding else { return }
        openArchive(at: url, encoding: encoding, isEncodingSwitch: true)
    }

    func navigateIntoFolder(row: ArchiveTableRow) {
        guard row.kind == .directory else { return }
        if isSearching {
            searchQuery = ""
        }
        selectedFolderPath = row.relativePath
    }

    func presentOpenPanel() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.prompt = L10n.text("toolbar.open")
        if panel.runModal() == .OK, let url = panel.url {
            openArchive(at: url)
        }
    }

    func presentNewArchiveSheet(initialInputs: [URL] = []) {
        activeSheet = .newArchive(initialInputs: initialInputs)
    }

    func presentExtractSheet(preferSelected: Bool = false) {
        guard canExtract else { return }
        activeSheet = .extract(preferSelected: preferSelected && canExtractSelected)
    }

    func closeArchiveSession() {
        loadTask?.cancel()
        searchTask?.cancel()
        loadTask = nil
        searchTask = nil

        if let scoped = securityScopedURL {
            scoped.stopAccessingSecurityScopedResource()
            securityScopedURL = nil
        }

        archiveURL = nil
        archiveFileSize = 0
        inspection = nil
        allEntries = []
        rootFolderNodes = []
        entriesByParentFolder = [:]
        allSearchableRows = []
        visibleRows = []
        selectedEntryIDs = []
        selectedFolderPath = ""
        searchQuery = ""
        loadErrorMessage = nil
        isLoadingArchive = false
    }

    // MARK: - Search & Indexing

    private func scheduleSearchFilter() {
        searchTask?.cancel()
        let rawQuery = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        if rawQuery.isEmpty {
            rebuildVisibleRows()
            return
        }

        let sourceRows = allSearchableRows
        let order = sortOrder

        searchTask = Task {
            try? await Task.sleep(for: .milliseconds(150))
            if Task.isCancelled { return }
            let filtered = await Task.detached(priority: .userInitiated) {
                let matches = sourceRows.filter {
                    $0.relativePath.localizedCaseInsensitiveContains(rawQuery)
                }
                return Self.sortedRows(matches, by: order)
            }.value
            if Task.isCancelled { return }
            self.visibleRows = filtered
        }
    }

    private func rebuildVisibleRows() {
        if isSearching {
            scheduleSearchFilter()
            return
        }
        let base = entriesByParentFolder[selectedFolderPath] ?? []
        visibleRows = Self.sortedRows(base, by: sortOrder)
    }

    private nonisolated static func sortedRows(
        _ rows: [ArchiveTableRow],
        by order: [KeyPathComparator<ArchiveTableRow>]
    ) -> [ArchiveTableRow] {
        guard !order.isEmpty else { return rows }
        // Keep folders grouped first when using the default ascending name sort, matching Finder & mockups
        let isDefaultNameSort = (order.count == 1 && order[0].keyPath == \ArchiveTableRow.displayName && order[0].order == .forward)
        if isDefaultNameSort {
            return rows.sorted { lhs, rhs in
                let lDir = lhs.kind == .directory
                let rDir = rhs.kind == .directory
                if lDir != rDir { return lDir }
                return lhs.displayName.localizedStandardCompare(rhs.displayName) == .orderedAscending
            }
        }
        return rows.sorted(using: order)
    }

    private struct DirectoryIndex: Sendable {
        let tree: [FolderNode]
        let byParent: [String: [ArchiveTableRow]]
        let allRows: [ArchiveTableRow]
    }

    private nonisolated static func buildDirectoryIndex(from entries: [ArchiveEntry]) -> DirectoryIndex {
        var byParent: [String: [ArchiveTableRow]] = [:]
        var allRows: [ArchiveTableRow] = []
        allRows.reserveCapacity(entries.count)

        let byteFormatter = ByteCountFormatter()
        byteFormatter.countStyle = .file
        let dateFormatter = DateFormatter()
        dateFormatter.dateStyle = .medium
        dateFormatter.timeStyle = .short

        var explicitDirPaths: Set<String> = []
        var childFolderNamesByParent: [String: Set<String>] = ["" : []]
        var syntheticID: UInt64 = UInt64.max - 1

        // 1. Collect explicit entries and infer implicit parent directories (pre-formatting display strings off main thread)
        for entry in entries {
            let trimmed = entry.path
                .replacingOccurrences(of: "\\", with: "/")
                .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            guard !trimmed.isEmpty else { continue }

            let parts = trimmed.split(separator: "/").map(String.init)
            guard let leafName = parts.last else { continue }
            let parentPath = parts.dropLast().joined(separator: "/")

            let sizeText: String
            if entry.kind == .directory {
                sizeText = "--"
            } else if let sz = entry.size {
                sizeText = byteFormatter.string(fromByteCount: sz)
            } else {
                sizeText = "--"
            }
            let modText = entry.modificationDate.map { dateFormatter.string(from: $0) } ?? "--"

            let row = ArchiveTableRow(
                id: entry.id,
                displayName: leafName,
                relativePath: trimmed,
                parentDirectory: parentPath,
                kind: entry.kind,
                size: entry.size,
                modificationDate: entry.modificationDate,
                sizeText: sizeText,
                modifiedText: modText,
                isEncrypted: entry.isEncrypted
            )
            byParent[parentPath, default: []].append(row)
            allRows.append(row)

            if entry.kind == .directory {
                explicitDirPaths.insert(trimmed)
                childFolderNamesByParent[parentPath, default: []].insert(leafName)
            }

            // Record all ancestor directories
            if parts.count > 1 {
                for depth in 1..<parts.count {
                    let ancParent = parts.prefix(depth - 1).joined(separator: "/")
                    let ancName = parts[depth - 1]
                    childFolderNamesByParent[ancParent, default: []].insert(ancName)
                }
            }
        }

        // 2. Synthesize directory rows for implicit directories (common in ZIPs that omit dir records)
        for (parent, childNames) in childFolderNamesByParent {
            for name in childNames {
                let fullPath = parent.isEmpty ? name : "\(parent)/\(name)"
                if !explicitDirPaths.contains(fullPath) {
                    explicitDirPaths.insert(fullPath)
                    let syntheticRow = ArchiveTableRow(
                        id: syntheticID,
                        displayName: name,
                        relativePath: fullPath,
                        parentDirectory: parent,
                        kind: .directory,
                        size: nil,
                        modificationDate: nil,
                        sizeText: "--",
                        modifiedText: "--",
                        isEncrypted: false
                    )
                    syntheticID &-= 1
                    byParent[parent, default: []].append(syntheticRow)
                }
            }
        }

        // 3. Build recursive sidebar tree rooted at single `Archive / 归档` node
        func buildChildren(for parentPath: String) -> [FolderNode]? {
            guard let names = childFolderNamesByParent[parentPath], !names.isEmpty else {
                return nil
            }
            return names.sorted { $0.localizedStandardCompare($1) == .orderedAscending }.map { name in
                let full = parentPath.isEmpty ? name : "\(parentPath)/\(name)"
                return FolderNode(id: full, name: name, children: buildChildren(for: full))
            }
        }

        let rootNode = FolderNode(
            id: "",
            name: L10n.text("sidebar.archive_root"),
            children: buildChildren(for: "")
        )
        return DirectoryIndex(tree: [rootNode], byParent: byParent, allRows: allRows)
    }
}
