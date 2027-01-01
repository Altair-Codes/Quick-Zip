import AppKit
import ArchiveCore
import SwiftUI

/// Native AppKit `NSTableView` bridge for archive contents so QuickZip delivers rock-solid macOS
/// file-browser ergonomics:
/// - **QuickLook Preview**: Spacebar (while table has focus), double-click on a file row, or context menu
/// - **Drag-Out to Finder / Apps**: true `NSFilePromiseProvider` drag-out for single or multi-selected rows
/// - **Sorting, multi-selection, folder double-click drill-in, and zero SwiftUI Table drag glitches**.
struct ArchiveBrowserTableView: NSViewRepresentable {
    let rows: [ArchiveTableRow]
    let isSearching: Bool
    @Binding var selectedEntryIDs: Set<UInt64>
    let canExtract: Bool
    let isEngineBusy: Bool
    let palette: QuickSuitePalette
    let onNavigateFolder: (ArchiveTableRow) -> Void
    let onQuickLookRow: (ArchiveTableRow, Bool) -> Void
    let onExtractSelected: (Set<UInt64>) -> Void
    let onExtractAll: () -> Void
    let onSortOrderChanged: ([KeyPathComparator<ArchiveTableRow>]) -> Void
    let onMakeDragOutPromises: (UInt64) -> [NSFilePromiseProvider]

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder

        let tableView = QuickZipArchiveNSTableView()
        tableView.backgroundColor = .clear
        tableView.usesAlternatingRowBackgroundColors = false
        tableView.allowsMultipleSelection = true
        tableView.allowsEmptySelection = true
        tableView.allowsColumnReordering = false
        tableView.allowsColumnResizing = true
        tableView.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        tableView.rowHeight = 30
        tableView.intercellSpacing = NSSize(width: 8, height: 0)
        tableView.style = .inset
        tableView.setDraggingSourceOperationMask(.copy, forLocal: false)

        let nameCol = NSTableColumn(identifier: Coordinator.ColumnID.name)
        nameCol.title = L10n.text("table.column.name")
        nameCol.minWidth = 220
        nameCol.width = 380
        nameCol.resizingMask = [.autoresizingMask, .userResizingMask]
        nameCol.sortDescriptorPrototype = NSSortDescriptor(key: "displayName", ascending: true)

        let sizeCol = NSTableColumn(identifier: Coordinator.ColumnID.size)
        sizeCol.title = L10n.text("table.column.size")
        sizeCol.minWidth = 84
        sizeCol.width = 104
        sizeCol.maxWidth = 148
        sizeCol.headerCell.alignment = .right
        sizeCol.resizingMask = [.userResizingMask]
        sizeCol.sortDescriptorPrototype = NSSortDescriptor(key: "sortableSize", ascending: true)

        let modCol = NSTableColumn(identifier: Coordinator.ColumnID.modified)
        modCol.title = L10n.text("table.column.modified")
        modCol.minWidth = 140
        modCol.width = 185
        modCol.maxWidth = 240
        modCol.resizingMask = [.userResizingMask]
        modCol.sortDescriptorPrototype = NSSortDescriptor(key: "sortableDate", ascending: true)

        tableView.addTableColumn(nameCol)
        tableView.addTableColumn(sizeCol)
        tableView.addTableColumn(modCol)

        let coordinator = context.coordinator
        tableView.dataSource = coordinator
        tableView.delegate = coordinator
        tableView.target = coordinator
        tableView.doubleAction = #selector(Coordinator.handleDoubleClick(_:))
        tableView.onSpaceKeyPressed = { [weak coordinator] in
            coordinator?.handleSpacebarPreview()
        }
        tableView.menu = coordinator.makeContextMenu()

        coordinator.tableView = tableView
        coordinator.update(from: self)

        scrollView.documentView = tableView
        return scrollView
    }

    func updateNSView(_ nsView: NSScrollView, context: Context) {
        context.coordinator.update(from: self)
    }

    // MARK: - Coordinator

    @MainActor
    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate {
        enum ColumnID {
            static let name = NSUserInterfaceItemIdentifier("QuickZipColName")
            static let size = NSUserInterfaceItemIdentifier("QuickZipColSize")
            static let modified = NSUserInterfaceItemIdentifier("QuickZipColModified")
        }

        private enum CellID {
            static let name = NSUserInterfaceItemIdentifier("QuickZipCellName")
            static let size = NSUserInterfaceItemIdentifier("QuickZipCellSize")
            static let modified = NSUserInterfaceItemIdentifier("QuickZipCellModified")
        }

        var parent: ArchiveBrowserTableView
        weak var tableView: NSTableView?
        private var currentRows: [ArchiveTableRow] = []
        private var currentIsSearching: Bool = false
        private var currentPalette: QuickSuitePalette
        private var isSyncingSelection = false

        init(parent: ArchiveBrowserTableView) {
            self.parent = parent
            self.currentPalette = parent.palette
            super.init()
        }

        func update(from newParent: ArchiveBrowserTableView) {
            let rowsChanged = newParent.rows != currentRows
            let searchChanged = newParent.isSearching != currentIsSearching
            let paletteChanged = newParent.palette != currentPalette

            self.parent = newParent
            self.currentRows = newParent.rows
            self.currentIsSearching = newParent.isSearching
            self.currentPalette = newParent.palette

            guard let tableView else { return }

            if rowsChanged || searchChanged || paletteChanged {
                isSyncingSelection = true
                tableView.reloadData()
                applySelection(newParent.selectedEntryIDs, to: tableView)
                isSyncingSelection = false
            } else {
                let tableSelectedIDs = selectedIDs(in: tableView)
                if tableSelectedIDs != newParent.selectedEntryIDs {
                    isSyncingSelection = true
                    applySelection(newParent.selectedEntryIDs, to: tableView)
                    isSyncingSelection = false
                }
            }
        }

        private func applySelection(_ ids: Set<UInt64>, to tableView: NSTableView) {
            let indexSet = NSMutableIndexSet()
            for (idx, row) in currentRows.enumerated() where ids.contains(row.id) {
                indexSet.add(idx)
            }
            tableView.selectRowIndexes(indexSet as IndexSet, byExtendingSelection: false)
        }

        private func selectedIDs(in tableView: NSTableView) -> Set<UInt64> {
            var ids: Set<UInt64> = []
            for idx in tableView.selectedRowIndexes where idx >= 0 && idx < currentRows.count {
                ids.insert(currentRows[idx].id)
            }
            return ids
        }

        // MARK: - NSTableViewDataSource

        func numberOfRows(in tableView: NSTableView) -> Int {
            currentRows.count
        }

        func tableView(_ tableView: NSTableView, pasteboardWriterForRow rowIndex: Int) -> (any NSPasteboardWriting)? {
            guard rowIndex >= 0 && rowIndex < currentRows.count else { return nil }
            guard parent.canExtract, !parent.isEngineBusy else { return nil }

            // If dragging an unselected row, use only that row; if dragging part of a multi-selection,
            // return a promise provider for this row while the shared batch extracts the full selection.
            let draggedRow = currentRows[rowIndex]
            let isPartOfSelection = tableView.selectedRowIndexes.contains(rowIndex)

            if isPartOfSelection && tableView.selectedRowIndexes.count > 1 {
                // Only construct the shared batch once per drag initiation (first row in selection)
                let firstSelected = tableView.selectedRowIndexes.first
                if rowIndex == firstSelected {
                    let providers = parent.onMakeDragOutPromises(draggedRow.id)
                    cachedDragProvidersByRowIndex.removeAll()
                    let orderedSelected = tableView.selectedRowIndexes.sorted()
                    for (offset, idx) in orderedSelected.enumerated() where offset < providers.count {
                        cachedDragProvidersByRowIndex[idx] = providers[offset]
                    }
                }
                return cachedDragProvidersByRowIndex.removeValue(forKey: rowIndex)
            } else {
                return parent.onMakeDragOutPromises(draggedRow.id).first
            }
        }

        private var cachedDragProvidersByRowIndex: [Int: NSFilePromiseProvider] = [:]

        func tableView(_ tableView: NSTableView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
            guard let first = tableView.sortDescriptors.first else { return }
            let order: SortOrder = first.ascending ? .forward : .reverse
            let comparators: [KeyPathComparator<ArchiveTableRow>]
            switch first.key {
            case "sortableSize":
                comparators = [KeyPathComparator(\.sortableSize, order: order)]
            case "sortableDate":
                comparators = [KeyPathComparator(\.sortableDate, order: order)]
            default:
                comparators = [KeyPathComparator(\.displayName, order: order)]
            }
            parent.onSortOrderChanged(comparators)
        }

        // MARK: - NSTableViewDelegate

        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row rowIndex: Int) -> NSView? {
            guard rowIndex >= 0 && rowIndex < currentRows.count, let colID = tableColumn?.identifier else {
                return nil
            }
            let item = currentRows[rowIndex]
            let primaryColor = NSColor(currentPalette.text)
            let secondaryColor = NSColor(currentPalette.secondaryText)

            switch colID {
            case ColumnID.name:
                let cell = makeNameCell(in: tableView)
                cell.iconView.image = SystemIconCache.shared.icon(for: item)
                cell.titleField.stringValue = currentIsSearching ? item.relativePath : item.displayName
                cell.titleField.textColor = primaryColor
                cell.lockIconView.isHidden = !item.isEncrypted
                cell.lockIconView.contentTintColor = secondaryColor
                return cell

            case ColumnID.size:
                let cell = makeTextCell(in: tableView, identifier: CellID.size, alignment: .right, monospacedDigits: true)
                cell.textField?.stringValue = item.sizeText
                cell.textField?.textColor = item.kind == .directory ? secondaryColor : primaryColor
                return cell

            case ColumnID.modified:
                let cell = makeTextCell(in: tableView, identifier: CellID.modified, alignment: .left, monospacedDigits: true)
                cell.textField?.stringValue = item.modifiedText
                cell.textField?.textColor = secondaryColor
                return cell

            default:
                return nil
            }
        }

        func tableViewSelectionDidChange(_ notification: Notification) {
            guard !isSyncingSelection, let tableView else { return }
            let newIDs = selectedIDs(in: tableView)
            if parent.selectedEntryIDs != newIDs {
                parent.selectedEntryIDs = newIDs
            }
        }

        // MARK: - Actions: Double-Click, Spacebar, Context Menu

        @objc func handleDoubleClick(_ sender: NSTableView) {
            let clicked = sender.clickedRow
            guard clicked >= 0 && clicked < currentRows.count else { return }
            let row = currentRows[clicked]
            if row.kind == .directory {
                parent.onNavigateFolder(row)
            } else {
                parent.onQuickLookRow(row, false)
            }
        }

        func handleSpacebarPreview() {
            guard let tableView else { return }
            let selected = tableView.selectedRowIndexes
            guard selected.count == 1, let idx = selected.first, idx >= 0, idx < currentRows.count else { return }
            parent.onQuickLookRow(currentRows[idx], true)
        }

        func makeContextMenu() -> NSMenu {
            let menu = NSMenu()
            menu.delegate = self
            return menu
        }

        func menuNeedsUpdate(_ menu: NSMenu) {
            menu.removeAllItems()
            guard let tableView else { return }

            let clicked = tableView.clickedRow
            var targetIDs = selectedIDs(in: tableView)
            var clickedRowItem: ArchiveTableRow? = nil

            if clicked >= 0 && clicked < currentRows.count {
                let row = currentRows[clicked]
                clickedRowItem = row
                if !targetIDs.contains(row.id) {
                    targetIDs = [row.id]
                    isSyncingSelection = true
                    tableView.selectRowIndexes(IndexSet(integer: clicked), byExtendingSelection: false)
                    isSyncingSelection = false
                    parent.selectedEntryIDs = targetIDs
                }
            }

            if targetIDs.count == 1, let row = clickedRowItem ?? currentRows.first(where: { $0.id == targetIDs.first }) {
                if row.kind == .directory {
                    let openFolder = NSMenuItem(
                        title: "打开文件夹",
                        action: #selector(contextOpenFolder(_:)),
                        keyEquivalent: ""
                    )
                    openFolder.target = self
                    openFolder.representedObject = row
                    menu.addItem(openFolder)
                } else {
                    let qlItem = NSMenuItem(
                        title: "快速预览",
                        action: #selector(contextQuickLook(_:)),
                        keyEquivalent: " "
                    )
                    qlItem.keyEquivalentModifierMask = []
                    qlItem.target = self
                    qlItem.representedObject = row
                    qlItem.isEnabled = parent.canExtract
                    menu.addItem(qlItem)
                }
                menu.addItem(.separator())
            }

            if !targetIDs.isEmpty {
                let extractSel = NSMenuItem(
                    title: L10n.text("toolbar.extract_selected"),
                    action: #selector(contextExtractSelected(_:)),
                    keyEquivalent: ""
                )
                extractSel.target = self
                extractSel.representedObject = targetIDs
                extractSel.isEnabled = parent.canExtract && !parent.isEngineBusy
                menu.addItem(extractSel)
            }

            let extractAll = NSMenuItem(
                title: L10n.text("toolbar.extract_all"),
                action: #selector(contextExtractAll(_:)),
                keyEquivalent: ""
            )
            extractAll.target = self
            extractAll.isEnabled = parent.canExtract && !parent.isEngineBusy
            menu.addItem(extractAll)
        }

        @objc private func contextQuickLook(_ sender: NSMenuItem) {
            guard let row = sender.representedObject as? ArchiveTableRow else { return }
            parent.onQuickLookRow(row, false)
        }

        @objc private func contextOpenFolder(_ sender: NSMenuItem) {
            guard let row = sender.representedObject as? ArchiveTableRow else { return }
            parent.onNavigateFolder(row)
        }

        @objc private func contextExtractSelected(_ sender: NSMenuItem) {
            guard let ids = sender.representedObject as? Set<UInt64> else { return }
            parent.onExtractSelected(ids)
        }

        @objc private func contextExtractAll(_ sender: NSMenuItem) {
            parent.onExtractAll()
        }

        // MARK: - Cell Factories

        private func makeNameCell(in tableView: NSTableView) -> NameRowCellView {
            if let reused = tableView.makeView(withIdentifier: CellID.name, owner: self) as? NameRowCellView {
                return reused
            }
            let cell = NameRowCellView()
            cell.identifier = CellID.name
            return cell
        }

        private func makeTextCell(
            in tableView: NSTableView,
            identifier: NSUserInterfaceItemIdentifier,
            alignment: NSTextAlignment,
            monospacedDigits: Bool
        ) -> NSTableCellView {
            if let reused = tableView.makeView(withIdentifier: identifier, owner: self) as? NSTableCellView {
                return reused
            }
            let cell = NSTableCellView()
            cell.identifier = identifier
            let label = NSTextField(labelWithString: "")
            label.translatesAutoresizingMaskIntoConstraints = false
            label.lineBreakMode = .byTruncatingTail
            label.alignment = alignment
            label.font = monospacedDigits
                ? NSFont.monospacedDigitSystemFont(ofSize: QuickSuiteTypography.bodySize, weight: .regular)
                : NSFont.systemFont(ofSize: QuickSuiteTypography.bodySize, weight: .regular)
            cell.textField = label
            cell.addSubview(label)
            NSLayoutConstraint.activate([
                label.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2),
                label.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -2),
                label.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            ])
            return cell
        }
    }
}

/// Custom `NSTableView` subclass that intercepts Spacebar (`keyCode == 49`) to trigger QuickLook
/// without stealing spacebar input from search fields or modal sheets.
private final class QuickZipArchiveNSTableView: NSTableView {
    var onSpaceKeyPressed: (() -> Void)?

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 49, event.modifierFlags.intersection([.command, .option, .control]).isEmpty {
            onSpaceKeyPressed?()
            return
        }
        super.keyDown(with: event)
    }
}

private final class NameRowCellView: NSTableCellView {
    let iconView = NSImageView()
    let titleField = NSTextField(labelWithString: "")
    let lockIconView = NSImageView()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.imageScaling = .scaleProportionallyDown

        titleField.translatesAutoresizingMaskIntoConstraints = false
        titleField.lineBreakMode = .byTruncatingMiddle
        titleField.font = NSFont.systemFont(ofSize: QuickSuiteTypography.bodySize, weight: .regular)
        titleField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        lockIconView.translatesAutoresizingMaskIntoConstraints = false
        lockIconView.image = NSImage(systemSymbolName: "lock.fill", accessibilityDescription: "已加密")
        lockIconView.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 10, weight: .medium)
        lockIconView.isHidden = true

        textField = titleField
        addSubview(iconView)
        addSubview(titleField)
        addSubview(lockIconView)

        NSLayoutConstraint.activate([
            iconView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 18),
            iconView.heightAnchor.constraint(equalToConstant: 18),

            titleField.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 8),
            titleField.centerYAnchor.constraint(equalTo: centerYAnchor),

            lockIconView.leadingAnchor.constraint(equalTo: titleField.trailingAnchor, constant: 6),
            lockIconView.centerYAnchor.constraint(equalTo: centerYAnchor),
            lockIconView.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -4),
            lockIconView.widthAnchor.constraint(equalToConstant: 12),
            lockIconView.heightAnchor.constraint(equalToConstant: 12),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}
