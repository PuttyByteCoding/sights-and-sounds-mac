import AppKit
import SightsAndSoundsKit
import SwiftUI

/// One line of a right-click menu in the Organise window.
struct OrganiseMenuEntry {
    let title: String
    var isEnabled = true
    /// A rule is drawn above it.
    var startsGroup = false
    let action: @MainActor () -> Void
}

/// The folders of a source, in Apple's own outline: the control Finder's
/// list is made of. The arrow keys move and fold, typing a name goes to
/// it, a drag held over a closed folder opens it.
struct OrganiseTree: NSViewRepresentable {
    /// The source itself, its folders inside it.
    let root: FolderNode
    let openFolder: String
    let collapsed: Set<String>
    /// What a drag of this folder carries, or nil when it stays put.
    let drag: (String) -> OrganiseFilesDrag?
    let canDrop: ([OrganiseFilesDrag], String) -> Bool
    let onDrop: ([OrganiseFilesDrag], String) -> Bool
    let onOpen: (String) -> Void
    let onFold: (String, Bool) -> Void
    let onRename: (String) -> Void
    /// The menu for a folder, or for the space below them all.
    let menu: (String?) -> [OrganiseMenuEntry]

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let outline = OrganiseOutlineView()
        let column = NSTableColumn(identifier: .init("folder"))
        column.resizingMask = .autoresizingMask
        outline.addTableColumn(column)
        outline.outlineTableColumn = column
        outline.headerView = nil
        outline.indentationPerLevel = 14
        outline.allowsEmptySelection = true
        outline.takesFocusFirst = true
        outline.dressForOrganise(rowHeight: 26)
        outline.registerForDraggedTypes([.organiseDrag])
        outline.setDraggingSourceOperationMask(.move, forLocal: true)
        outline.setDraggingSourceOperationMask([], forLocal: false)
        outline.setAccessibilityLabel("Folders")
        outline.dataSource = context.coordinator
        outline.delegate = context.coordinator
        outline.menu = NSMenu()
        outline.menu?.delegate = context.coordinator
        outline.onReturn = { [weak coordinator = context.coordinator] in coordinator?.renameSelected() }
        context.coordinator.outline = outline
        context.coordinator.show()
        return .around(outline)
    }

    func updateNSView(_ view: NSScrollView, context: Context) {
        context.coordinator.parent = self
        context.coordinator.show()
    }

    /// A folder as the outline holds it. The outline knows its rows by
    /// object, so a folder keeps its object while its path stays.
    final class Item: NSObject {
        let path: String
        var name = ""
        var count = 0
        var children: [Item] = []

        init(path: String) { self.path = path }
    }

    @MainActor final class Coordinator: NSObject, NSOutlineViewDataSource, NSOutlineViewDelegate, NSMenuDelegate {
        var parent: OrganiseTree
        weak var outline: NSOutlineView?
        private var items: [String: Item] = [:]
        private var shown: FolderNode?
        private var folded: Set<String> = []
        /// The outline is being told what is so, and is not telling us.
        private var isShowing = false

        init(_ parent: OrganiseTree) { self.parent = parent }

        func show() {
            guard let outline else { return }
            isShowing = true
            defer { isShowing = false }
            if shown != parent.root || folded != parent.collapsed {
                if shown != parent.root {
                    var kept: [String: Item] = [:]
                    _ = item(for: parent.root, into: &kept)
                    items = kept
                    shown = parent.root
                    outline.reloadData()
                }
                folded = parent.collapsed
                outline.expandItem(nil, expandChildren: true)
                // The deepest first, so that each is still a row when it
                // is its turn.
                for path in folded.sorted(by: { $0.count > $1.count }) {
                    if let item = items[path] { outline.collapseItem(item) }
                }
            }
            let row = items[parent.openFolder].map { outline.row(forItem: $0) } ?? -1
            guard row != outline.selectedRow else { return }
            if row >= 0 {
                outline.selectRowIndexes([row], byExtendingSelection: false)
                outline.scrollRowToVisible(row)
            } else {
                outline.deselectAll(nil)
            }
        }

        private func item(for node: FolderNode, into kept: inout [String: Item]) -> Item {
            let item = items[node.path] ?? Item(path: node.path)
            item.name = node.name
            item.count = node.directCount
            item.children = node.children.map { self.item(for: $0, into: &kept) }
            kept[node.path] = item
            return item
        }

        func renameSelected() {
            guard let outline, let item = outline.item(atRow: outline.selectedRow) as? Item else { return }
            parent.onRename(item.path)
        }

        // MARK: Rows

        func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
            guard let item = item as? Item else { return items[""] == nil ? 0 : 1 }
            return item.children.count
        }

        func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
            guard let item = item as? Item else { return items[""] ?? Item(path: "") }
            return item.children[index]
        }

        func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
            (item as? Item)?.children.isEmpty == false
        }

        func outlineView(_ outlineView: NSOutlineView, viewFor column: NSTableColumn?, item: Any) -> NSView? {
            guard let item = item as? Item else { return nil }
            let cell = outlineView.organiseCell("folder") { OrganiseFolderLabel(name: "", count: 0, isSource: false) }
            cell.rootView = OrganiseFolderLabel(name: item.name, count: item.count, isSource: item.path.isEmpty)
            cell.toolTip = item.path.isEmpty ? item.name : item.path
            return cell
        }

        func outlineView(_ outlineView: NSOutlineView, rowViewForItem item: Any) -> NSTableRowView? {
            OrganiseRowView()
        }

        func outlineView(
            _ outlineView: NSOutlineView, typeSelectStringFor column: NSTableColumn?, item: Any
        ) -> String? {
            (item as? Item)?.name
        }

        // MARK: Opening and folding

        func outlineViewSelectionDidChange(_ notification: Notification) {
            guard !isShowing, let outline, let item = outline.item(atRow: outline.selectedRow) as? Item else { return }
            parent.onOpen(item.path)
        }

        /// The source is always open: it is the whole tree.
        func outlineView(_ outlineView: NSOutlineView, shouldCollapseItem item: Any) -> Bool {
            (item as? Item)?.path.isEmpty == false
        }

        func outlineViewItemDidExpand(_ notification: Notification) { fold(notification, false) }
        func outlineViewItemDidCollapse(_ notification: Notification) { fold(notification, true) }

        private func fold(_ notification: Notification, _ isFolded: Bool) {
            guard !isShowing, let outline, let item = notification.userInfo?["NSObject"] as? Item else { return }
            if isFolded { folded.insert(item.path) } else { folded.remove(item.path) }
            parent.onFold(item.path, isFolded)
            // The open folder went out of sight: the one it went into is
            // the open one now, so the keys still have a place to be.
            if isFolded, parent.openFolder.hasPrefix(item.path + "/") {
                outline.selectRowIndexes([outline.row(forItem: item)], byExtendingSelection: false)
            }
        }

        // MARK: Dragging

        func outlineView(_ outlineView: NSOutlineView, pasteboardWriterForItem item: Any) -> (any NSPasteboardWriting)? {
            (item as? Item).flatMap { parent.drag($0.path) }?.pasteboardItem
        }

        func outlineView(
            _ outlineView: NSOutlineView, validateDrop info: any NSDraggingInfo, proposedItem item: Any?,
            proposedChildIndex index: Int
        ) -> NSDragOperation {
            // Between two rows is inside the folder that holds them.
            guard let item = item as? Item,
                  parent.canDrop(OrganiseFilesDrag.read(from: info.draggingPasteboard), item.path)
            else { return [] }
            outlineView.setDropItem(item, dropChildIndex: NSOutlineViewDropOnItemIndex)
            return .move
        }

        func outlineView(
            _ outlineView: NSOutlineView, acceptDrop info: any NSDraggingInfo, item: Any?, childIndex index: Int
        ) -> Bool {
            guard let item = item as? Item else { return false }
            return parent.onDrop(OrganiseFilesDrag.read(from: info.draggingPasteboard), item.path)
        }

        // MARK: Menu

        func menuNeedsUpdate(_ menu: NSMenu) {
            let clicked = outline.flatMap { $0.item(atRow: $0.clickedRow) as? Item }
            menu.show(parent.menu(clicked?.path))
        }
    }
}

/// The files of the open folder. Several can be selected, and all of
/// them go when one is dragged.
struct OrganiseFileList: NSViewRepresentable {
    let items: [MediaItem]
    let selection: Set<UUID>
    let onSelect: (Set<UUID>) -> Void
    let onRename: (MediaItem) -> Void
    /// The menu for a file, or for the space below them all.
    let menu: (MediaItem?) -> [OrganiseMenuEntry]

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let table = OrganiseTableView()
        for (id, title, width) in [("name", "Name", 420.0), ("size", "Size", 90.0)] {
            let column = NSTableColumn(identifier: .init(id))
            column.title = title
            column.width = width
            column.minWidth = 60
            column.resizingMask = id == "name" ? [.autoresizingMask, .userResizingMask] : .userResizingMask
            table.addTableColumn(column)
        }
        table.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        table.allowsMultipleSelection = true
        table.dressForOrganise(rowHeight: 26)
        table.setDraggingSourceOperationMask(.move, forLocal: true)
        table.setDraggingSourceOperationMask([], forLocal: false)
        table.setAccessibilityLabel("Files")
        table.dataSource = context.coordinator
        table.delegate = context.coordinator
        table.menu = NSMenu()
        table.menu?.delegate = context.coordinator
        table.onReturn = { [weak coordinator = context.coordinator] in coordinator?.renameSelected() }
        context.coordinator.table = table
        context.coordinator.show()
        return .around(table)
    }

    func updateNSView(_ view: NSScrollView, context: Context) {
        context.coordinator.parent = self
        context.coordinator.show()
    }

    @MainActor final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate {
        var parent: OrganiseFileList
        weak var table: NSTableView?
        private var items: [MediaItem] = []
        private var isShowing = false

        init(_ parent: OrganiseFileList) { self.parent = parent }

        func show() {
            guard let table else { return }
            isShowing = true
            defer { isShowing = false }
            if items != parent.items {
                items = parent.items
                table.reloadData()
            }
            let rows = IndexSet(items.indices.filter { parent.selection.contains(items[$0].id) })
            if rows != table.selectedRowIndexes { table.selectRowIndexes(rows, byExtendingSelection: false) }
        }

        func renameSelected() {
            guard let table, table.numberOfSelectedRows == 1 else { return }
            parent.onRename(items[table.selectedRow])
        }

        func numberOfRows(in tableView: NSTableView) -> Int { items.count }

        func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
            let item = items[row]
            let isName = column?.identifier.rawValue == "name"
            let cell = tableView.organiseCell(isName ? "name" : "size") { OrganiseFileLabel(text: "", isName: isName) }
            cell.rootView = OrganiseFileLabel(
                text: isName ? item.fileName : ByteCountFormatter.string(
                    fromByteCount: item.fileSize, countStyle: .file),
                isName: isName)
            cell.toolTip = isName ? item.fileName : nil
            return cell
        }

        func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { OrganiseRowView() }

        func tableView(_ tableView: NSTableView, typeSelectStringFor column: NSTableColumn?, row: Int) -> String? {
            column?.identifier.rawValue == "name" ? items[row].fileName : nil
        }

        func tableViewSelectionDidChange(_ notification: Notification) {
            guard !isShowing, let table else { return }
            parent.onSelect(Set(table.selectedRowIndexes.map { items[$0].id }))
        }

        /// One for each selected row: a payload names its own file.
        func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> (any NSPasteboardWriting)? {
            OrganiseFilesDrag(organiseItemIDs: [items[row].id]).pasteboardItem
        }

        func menuNeedsUpdate(_ menu: NSMenu) {
            let row = table?.clickedRow ?? -1
            menu.show(parent.menu(items.indices.contains(row) ? items[row] : nil))
        }
    }
}

// MARK: - What the two share

private struct OrganiseFolderLabel: View {
    let name: String
    let count: Int
    let isSource: Bool

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: isSource ? "externaldrive" : "folder")
                .font(Theme.ui(11))
                .foregroundStyle(Theme.Text.quaternary)
            Text(name)
                .font(Theme.ui(12.5))
                .foregroundStyle(Theme.Text.primary)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 6)
            Text("\(count)")
                .font(Theme.mono(10.5))
                .foregroundStyle(Theme.Text.meta)
        }
        .padding(.trailing, 8)
        .frame(maxHeight: .infinity)
    }
}

private struct OrganiseFileLabel: View {
    let text: String
    let isName: Bool

    var body: some View {
        Text(text)
            .font(Theme.mono(isName ? 11.5 : 10.5))
            .foregroundStyle(isName ? Theme.Text.primary : Theme.Text.meta)
            .lineLimit(1)
            .truncationMode(.middle)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: isName ? .leading : .trailing)
            .padding(isName ? .leading : .trailing, isName ? 6 : 12)
    }
}

/// A row's text, drawn by SwiftUI in the app's fonts. The mouse goes to
/// the row under it: a click selects, and a drag drags.
private final class OrganiseCell<Label: View>: NSHostingView<Label> {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// The selected row in the app's colours, with a bar on it in the list
/// the keys go to.
private final class OrganiseRowView: NSTableRowView {
    override func drawSelection(in dirtyRect: NSRect) {
        NSColor(Theme.Surface.selectedRow).setFill()
        bounds.fill()
        guard isEmphasized else { return }
        NSColor(Theme.Accent.amber).setFill()
        NSRect(x: 0, y: 0, width: 2, height: bounds.height).fill()
    }

    override func drawDraggingDestinationFeedback(in dirtyRect: NSRect) {
        NSColor(Theme.Accent.amber).setStroke()
        let ring = NSBezierPath(
            roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: Theme.Radius.chip, yRadius: Theme.Radius.chip)
        ring.lineWidth = 2
        ring.stroke()
    }
}

private func isReturn(_ event: NSEvent) -> Bool {
    (event.keyCode == 36 || event.keyCode == 76)
        && event.modifierFlags.isDisjoint(with: [.command, .option, .control, .shift])
}

final class OrganiseOutlineView: NSOutlineView {
    var onReturn: (() -> Void)?
    var takesFocusFirst = false

    override func keyDown(with event: NSEvent) {
        if isReturn(event) { onReturn?() } else { super.keyDown(with: event) }
    }

    /// The keys work as soon as the window is there, unless something
    /// else already has them.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard takesFocusFirst, let window, window.firstResponder === window else { return }
        window.makeFirstResponder(self)
    }
}

final class OrganiseTableView: NSTableView {
    var onReturn: (() -> Void)?

    override func keyDown(with event: NSEvent) {
        if isReturn(event) { onReturn?() } else { super.keyDown(with: event) }
    }
}

private extension NSTableView {
    func dressForOrganise(rowHeight: CGFloat) {
        style = .plain
        self.rowHeight = rowHeight
        intercellSpacing = NSSize(width: 0, height: 1)
        backgroundColor = .clear
        focusRingType = .none
        allowsTypeSelect = true
        allowsColumnReordering = false
    }

    func organiseCell<Label: View>(_ id: String, _ make: () -> Label) -> NSHostingView<Label> {
        let identifier = NSUserInterfaceItemIdentifier(id)
        if let used = makeView(withIdentifier: identifier, owner: nil) as? OrganiseCell<Label> { return used }
        let cell = OrganiseCell(rootView: make())
        cell.sizingOptions = []
        cell.identifier = identifier
        return cell
    }
}

private extension NSScrollView {
    static func around(_ list: NSTableView) -> NSScrollView {
        let view = NSScrollView()
        view.documentView = list
        view.hasVerticalScroller = true
        view.autohidesScrollers = true
        view.drawsBackground = false
        return view
    }
}

/// What a menu line does, held by the line.
@MainActor private final class OrganiseMenuAction: NSObject {
    private let run: @MainActor () -> Void

    init(_ run: @escaping @MainActor () -> Void) { self.run = run }

    @objc func chosen() { run() }
}

@MainActor private extension NSMenu {
    func show(_ entries: [OrganiseMenuEntry]) {
        autoenablesItems = false
        removeAllItems()
        for entry in entries {
            if entry.startsGroup, !items.isEmpty { addItem(.separator()) }
            let action = OrganiseMenuAction(entry.action)
            let line = addItem(
                withTitle: entry.title, action: #selector(OrganiseMenuAction.chosen), keyEquivalent: "")
            line.target = action
            line.representedObject = action
            line.isEnabled = entry.isEnabled
        }
    }
}
