import AppKit
import SightsAndSoundsKit
import SwiftUI

/// What a drag in the Organise window carries: one row's file, as the
/// list adds a payload for every other selected row, or a folder. A kind
/// of its own, so a row dragged from another window is not taken for
/// either.
struct OrganiseFilesDrag: Codable, Equatable {
    var organiseItemIDs: [UUID]
    var folder: OrganiseFolderDrag?

    @MainActor var pasteboardItem: NSPasteboardItem? {
        guard let data = try? JSONEncoder().encode(self) else { return nil }
        let item = NSPasteboardItem()
        item.setData(data, forType: .organiseDrag)
        return item
    }

    @MainActor static func read(from pasteboard: NSPasteboard) -> [OrganiseFilesDrag] {
        (pasteboard.pasteboardItems ?? []).compactMap { item in
            item.data(forType: .organiseDrag).flatMap { try? JSONDecoder().decode(OrganiseFilesDrag.self, from: $0) }
        }
    }
}

extension NSPasteboard.PasteboardType {
    static let organiseDrag = NSPasteboard.PasteboardType("com.puttybyte.sights-and-sounds.organise-drag")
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

    @State private var asking: Question?
    @State private var typedName = ""

    /// What a name is being asked for.
    enum Question: Equatable {
        case newFolder(parent: String)
        case folder(String)
        case file(MediaItem)

        var title: String {
            switch self {
            case .newFolder: "New Folder"
            case .folder: "Rename Folder"
            case .file: "Rename File"
            }
        }

        /// What the field starts with. A file's extension is not offered:
        /// it stays whatever is typed.
        var suggestion: String {
            switch self {
            case .newFolder: ""
            case .folder(let path): MediaPath.fileName(of: path)
            case .file(let item): (item.fileName as NSString).deletingPathExtension
            }
        }
    }

    var body: some View {
        SidePanelSplit(.organiseFolders, side: .leading) {
            VStack(spacing: 0) {
                treeHeader
                tree
            }
            .background(Theme.Surface.raised)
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
        .alert(asking?.title ?? "", isPresented: isAsking, presenting: asking) { question in
            TextField("Name", text: $typedName)
            Button(isNewFolder(question) ? "Create" : "Rename") { answer(question) }
            Button("Cancel", role: .cancel) {}
        } message: { question in
            Text(explanation(of: question))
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
            Button("New Folder…") { ask(.newFolder(parent: folders.openFolder)) }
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
        OrganiseTree(
            root: folders.root(sourceName: sourceName), openFolder: folders.openFolder,
            collapsed: folders.collapsed,
            drag: { path in
                guard let sourceID = folders.sourceID, Self.canDrag(path) else { return nil }
                return OrganiseFilesDrag(
                    organiseItemIDs: [], folder: OrganiseFolderDrag(path: path, sourceID: sourceID))
            },
            canDrop: canTake, onDrop: take,
            onOpen: { folders.show(folder: $0) },
            onFold: { path, isFolded in
                if isFolded { folders.collapsed.insert(path) } else { folders.collapsed.remove(path) }
            },
            onRename: { if canRename($0) { ask(.folder($0)) } },
            menu: folderMenu)
    }

    /// The source's own row is only dropped on; the folders the app keeps
    /// for itself stay where they are.
    static func canDrag(_ path: String) -> Bool {
        !path.isEmpty && !LibraryDatabase.isReservedFolder(path)
    }

    private func canTake(_ dropped: [OrganiseFilesDrag], into parent: String) -> Bool {
        guard canMove, !dropped.isEmpty else { return false }
        guard let folder = dropped.lazy.compactMap(\.folder).first else { return true }
        return folder.sourceID == folders.sourceID && folder.path != parent && !parent.hasPrefix(folder.path + "/")
    }

    private func take(_ dropped: [OrganiseFilesDrag], into parent: String) -> Bool {
        guard canTake(dropped, into: parent) else { return false }
        if let folder = dropped.lazy.compactMap(\.folder).first {
            Task { await folders.moveFolder(folder.path, into: parent) }
            return true
        }
        let ids = folders.dropped(dropped.flatMap(\.organiseItemIDs))
        guard !ids.isEmpty else { return false }
        Task { await folders.move(ids, to: parent) }
        return true
    }

    /// Right-click on a folder, or on the space below them.
    private func folderMenu(_ path: String?) -> [OrganiseMenuEntry] {
        guard let path else { return [newFolderEntry(in: folders.openFolder)] }
        let open = folders.openFolder
        return [
            newFolderEntry(in: path),
            OrganiseMenuEntry(title: "Rename…", isEnabled: canRename(path)) { ask(.folder(path)) },
            OrganiseMenuEntry(
                title: "Move Selected Files Here", isEnabled: !folders.selection.isEmpty && canMove,
                startsGroup: true
            ) { moveSelection(to: path) },
            // The same move without a drag: open one folder, then choose
            // where it goes.
            OrganiseMenuEntry(
                title: "Move “\(open.isEmpty ? sourceName : MediaPath.fileName(of: open))” Here",
                isEnabled: Self.canDrag(open) && open != path && canMove
            ) { Task { await folders.moveFolder(open, into: path) } },
        ]
    }

    private func newFolderEntry(in parent: String) -> OrganiseMenuEntry {
        let place = parent.isEmpty ? sourceName : MediaPath.fileName(of: parent)
        return OrganiseMenuEntry(title: "New Folder in “\(place)”…", isEnabled: folders.sourceID != nil) {
            ask(.newFolder(parent: parent))
        }
    }

    private func canRename(_ path: String) -> Bool { Self.canDrag(path) && canMove }

    private var canMove: Bool { !movesPending && !folders.isMoving }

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

    private var files: some View {
        OrganiseFileList(
            items: folders.items, selection: folders.selection,
            onSelect: { folders.selection = $0 },
            onRename: { if canMove { ask(.file($0)) } },
            menu: fileMenu)
            .overlay {
                if folders.items.isEmpty {
                    Text(folders.isReading ? "Reading…" : "No library files directly in this folder.")
                        .font(Theme.ui(12.5))
                        .foregroundStyle(Theme.Text.meta)
                        .allowsHitTesting(false)
                }
            }
    }

    private func fileMenu(_ item: MediaItem?) -> [OrganiseMenuEntry] {
        let newFolder = newFolderEntry(in: folders.openFolder)
        guard let item else { return [newFolder] }
        return [OrganiseMenuEntry(title: "Rename…", isEnabled: canMove) { ask(.file(item)) }, newFolder]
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

    private var isAsking: Binding<Bool> {
        Binding(get: { asking != nil }, set: { if !$0 { asking = nil } })
    }

    private func isNewFolder(_ question: Question) -> Bool {
        if case .newFolder = question { true } else { false }
    }

    private func explanation(of question: Question) -> String {
        switch question {
        case .newFolder(let parent): "Made inside \(parent.isEmpty ? sourceName : parent)."
        case .folder(let path): "\(path) and everything in it. Move history can put it back."
        case .file(let item): "\(item.fileName) keeps its extension. Move history can put it back."
        }
    }

    private func ask(_ question: Question) {
        typedName = question.suggestion
        asking = question
    }

    private func answer(_ question: Question) {
        let name = typedName
        Task {
            switch question {
            case .newFolder(let parent): await folders.createFolder(named: name, in: parent)
            case .folder(let path): await folders.renameFolder(path, to: name)
            case .file(let item): await folders.renameFile(item, to: name)
            }
        }
    }
}
