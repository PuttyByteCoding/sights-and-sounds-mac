import CoreTransferable
import SightsAndSoundsKit
import SwiftUI

/// What a drag in the Organise window carries: one row's file, as the
/// list adds a payload for every other selected row, or a folder. Data
/// with its own shape, so a row dragged from another window is not taken
/// for either.
struct OrganiseFilesDrag: Codable, Transferable, Equatable {
    var organiseItemIDs: [UUID]
    var folder: OrganiseFolderDrag?

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(contentType: .data) { payload in
            try JSONEncoder().encode(payload)
        } importing: { data in
            try JSONDecoder().decode(OrganiseFilesDrag.self, from: data)
        }
    }
}

/// A dragged folder, and the source it is a folder of.
struct OrganiseFolderDrag: Codable, Equatable {
    var path: String
    var sourceID: UUID
}

/// Organise ▸ Move files: a source's folders on the left, the open
/// folder's files on the right, and files dragged from one to the other.
struct OrganiseFoldersView: View {
    @Environment(BrowseModel.self) private var model
    @Bindable var folders: OrganiseFolders
    /// Moves by template are waiting or running; hand moves wait for them.
    let movesPending: Bool

    @State private var targeted: String?
    @State private var newFolderParent: String?
    @State private var newFolderName = ""
    @State private var treeWidth = AppSettingsStore.shared.current.organiseFoldersWidth

    var body: some View {
        OrganiseSplit(
            side: .leading, width: $treeWidth,
            standardWidth: AppSettings.standardOrganiseFoldersWidth,
            onSettled: { AppSettingsStore.shared.update { $0.organiseFoldersWidth = treeWidth } }
        ) {
            VStack(spacing: 0) {
                treeHeader
                tree
            }
        } rest: {
            VStack(spacing: 0) {
                filesHeader
                files
            }
        }
        .task { await openFirstSource() }
        .onChange(of: model.sources) { Task { await openFirstSource() } }
        .followsLibraryChanges(model, [.items]) {
            Task { await folders.reload(readingDisk: false) }
        }
        .alert("New Folder", isPresented: askingForName) {
            TextField("Name", text: $newFolderName)
            Button("Create") { create() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Made inside \(newFolderParent.flatMap { $0.isEmpty ? nil : $0 } ?? sourceName).")
        }
    }

    // MARK: - Folders

    private var sourceName: String {
        model.sources.first { $0.id == folders.sourceID }?.name ?? "Source"
    }

    private var sourceChoice: Binding<UUID?> {
        Binding(get: { folders.sourceID }, set: { id in
            guard let id else { return }
            Task { await folders.open(source: id) }
        })
    }

    private var treeHeader: some View {
        HStack(spacing: 8) {
            Picker("Source", selection: sourceChoice) {
                ForEach(model.sources) { source in
                    Text(source.name).tag(Optional(source.id))
                }
            }
            .labelsHidden()
            Button("New Folder…") { ask(in: folders.openFolder) }
                .buttonStyle(SecondaryButtonStyle(compact: true))
                .disabled(folders.sourceID == nil)
                .help("Make a folder inside the one that is open")
            Button {
                Task { await folders.reload(readingDisk: true) }
            } label: {
                Image(systemName: "arrow.clockwise")
            }
            .buttonStyle(SecondaryButtonStyle(compact: true))
            .accessibilityLabel("Read the folders again")
            .help("Read the folders from the disk again")
        }
        .padding(.horizontal, 12)
        .frame(height: 44)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.Border.standard).frame(height: 1) }
    }

    private var tree: some View {
        ScrollView {
            LazyVStack(spacing: 1) {
                ForEach(folders.rows(sourceName: sourceName)) { row in
                    folderRow(row)
                }
            }
            .padding(.vertical, 6)
        }
    }

    /// The source's own row is only dropped on; the folders the app keeps
    /// for itself stay where they are.
    @ViewBuilder private func folderRow(_ row: OrganiseFolders.Row) -> some View {
        if let sourceID = folders.sourceID, Self.canDrag(row.path) {
            folderTarget(row).draggable(OrganiseFilesDrag(
                organiseItemIDs: [], folder: OrganiseFolderDrag(path: row.path, sourceID: sourceID))) {
                dragPreview(1, row.name)
            }
        } else {
            folderTarget(row)
        }
    }

    static func canDrag(_ path: String) -> Bool {
        !path.isEmpty && !LibraryDatabase.isReservedFolder(path)
    }

    private func take(_ dropped: [OrganiseFilesDrag], into parent: String) -> Bool {
        guard canMove else { return false }
        if let folder = dropped.lazy.compactMap(\.folder).first {
            guard folder.sourceID == folders.sourceID, folder.path != parent else { return false }
            Task { await folders.moveFolder(folder.path, into: parent) }
            return true
        }
        let ids = folders.dropped(dropped.flatMap(\.organiseItemIDs))
        guard !ids.isEmpty else { return false }
        Task { await folders.move(ids, to: parent) }
        return true
    }

    private func folderTarget(_ row: OrganiseFolders.Row) -> some View {
        OrganiseFolderRow(
            row: row, isOpen: folders.openFolder == row.path,
            isCollapsed: folders.collapsed.contains(row.path), isTargeted: targeted == row.path,
            onToggle: { toggle(row.path) },
            onOpen: { Task { await folders.open(folder: row.path) } })
            .dropDestination(for: OrganiseFilesDrag.self) { dropped, _ in
                targeted = nil
                return take(dropped, into: row.path)
            } isTargeted: { inside in
                if inside { targeted = row.path } else if targeted == row.path { targeted = nil }
            }
            .contextMenu {
                Button("Move Selected Files Here") { moveSelection(to: row.path) }
                    .disabled(folders.selection.isEmpty || !canMove)
                // The same move without a drag: open one folder, then
                // choose where it goes.
                Button("Move “\((folders.openFolder as NSString).lastPathComponent)” Here") {
                    let open = folders.openFolder
                    Task { await folders.moveFolder(open, into: row.path) }
                }
                .disabled(!Self.canDrag(folders.openFolder) || folders.openFolder == row.path || !canMove)
                Button("New Folder Inside…") { ask(in: row.path) }
            }
    }

    private var canMove: Bool { !movesPending && !folders.isMoving }

    private func toggle(_ path: String) {
        if folders.collapsed.remove(path) == nil { folders.collapsed.insert(path) }
    }

    // MARK: - Files

    private var filesHeader: some View {
        HStack(spacing: 10) {
            Text(folders.openFolder.isEmpty ? sourceName : folders.openFolder)
                .font(Theme.mono(11.5))
                .foregroundStyle(Theme.Text.primary)
                .lineLimit(1)
                .truncationMode(.middle)
            Text(filesHeadline)
                .font(Theme.mono(11))
                .foregroundStyle(Theme.Text.meta)
            Spacer()
            if folders.isReading || folders.isMoving { ProgressView().controlSize(.small) }
            if folders.isMovingFiles {
                Button(folders.isCancelling ? "Cancelling…" : "Cancel Move") { folders.cancelMove() }
                    .buttonStyle(SecondaryButtonStyle(compact: true))
                    .disabled(folders.isCancelling)
                    .help("Stop after the files being moved now. What has moved stays moved; Move history can put it back")
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 44)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.Border.standard).frame(height: 1) }
    }

    private var filesHeadline: String {
        if movesPending { return "waiting for the queued moves" }
        let count = "\(folders.items.count) file\(folders.items.count == 1 ? "" : "s")"
        return folders.selection.isEmpty ? count : "\(count) · \(folders.selection.count) selected"
    }

    @ViewBuilder private var files: some View {
        if folders.items.isEmpty {
            Text(folders.isReading ? "Reading…" : "No library files directly in this folder.")
                .font(Theme.ui(12.5))
                .foregroundStyle(Theme.Text.meta)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            List(selection: $folders.selection) {
                ForEach(folders.items) { item in
                    fileRow(item)
                }
            }
            .scrollContentBackground(.hidden)
        }
    }

    private func fileRow(_ item: MediaItem) -> some View {
        HStack(spacing: 10) {
            Text(item.fileName)
                .font(Theme.mono(11.5))
                .foregroundStyle(Theme.Text.primary)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 8)
            Text(ByteCountFormatter.string(fromByteCount: item.fileSize, countStyle: .file))
                .font(Theme.mono(10.5))
                .foregroundStyle(Theme.Text.meta)
        }
        .contentShape(Rectangle())
        .draggable(OrganiseFilesDrag(organiseItemIDs: [item.id])) {
            dragPreview(folders.draggedCount(from: item), item.fileName)
        }
    }

    private func dragPreview(_ count: Int, _ name: String) -> some View {
        Text(count == 1 ? name : "\(count) files")
            .font(Theme.ui(12, .semibold))
            .foregroundStyle(Theme.Text.primary)
            .padding(.vertical, 5)
            .padding(.horizontal, 10)
            .background(RoundedRectangle(cornerRadius: Theme.Radius.control).fill(Theme.Surface.raised))
    }

    // MARK: - Actions

    private func openFirstSource() async {
        guard folders.sourceID == nil else { return }
        let first = model.sources.first { model.onlineSourceIDs.contains($0.id) } ?? model.sources.first
        if let first { await folders.open(source: first.id) }
    }

    private func moveSelection(to folder: String) {
        let ids = folders.items.map(\.id).filter(folders.selection.contains)
        Task { await folders.move(ids, to: folder) }
    }

    private var askingForName: Binding<Bool> {
        Binding(get: { newFolderParent != nil }, set: { if !$0 { newFolderParent = nil } })
    }

    private func ask(in parent: String) {
        newFolderName = ""
        newFolderParent = parent
    }

    private func create() {
        guard let parent = newFolderParent else { return }
        let name = newFolderName
        Task { await folders.createFolder(named: name, in: parent) }
    }
}

private struct OrganiseFolderRow: View {
    let row: OrganiseFolders.Row
    let isOpen: Bool
    let isCollapsed: Bool
    let isTargeted: Bool
    let onToggle: () -> Void
    let onOpen: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            Button(action: onToggle) {
                Image(systemName: isCollapsed ? "chevron.right" : "chevron.down")
                    .font(Theme.ui(9))
                    .foregroundStyle(Theme.Text.meta)
                    .frame(width: 12)
            }
            .buttonStyle(.plain)
            .opacity(row.hasChildren ? 1 : 0)
            .disabled(!row.hasChildren)
            .accessibilityLabel(isCollapsed ? "Show folders inside" : "Hide folders inside")
            Image(systemName: row.depth == 0 ? "externaldrive" : "folder")
                .font(Theme.ui(11))
                .foregroundStyle(Theme.Text.quaternary)
            Text(row.name)
                .font(Theme.ui(12.5))
                .foregroundStyle(isOpen ? Theme.Text.primary : Theme.Text.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 6)
            Text("\(row.count)")
                .font(Theme.mono(10.5))
                .foregroundStyle(Theme.Text.meta)
        }
        .padding(.leading, 8 + CGFloat(row.depth) * 14)
        .padding(.trailing, 12)
        .padding(.vertical, 5)
        .background(isOpen ? Theme.Surface.selectedRow : .clear)
        .overlay {
            if isTargeted {
                RoundedRectangle(cornerRadius: Theme.Radius.chip)
                    .stroke(Theme.Accent.amber, lineWidth: 2)
            }
        }
        .contentShape(Rectangle())
        .onTapAsButton(perform: onOpen)
        .help(row.path.isEmpty ? row.name : row.path)
    }
}
