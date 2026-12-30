import Foundation
import Observation
import SightsAndSoundsKit

/// One source's folders and the files of the one that is open, for
/// moving files by hand.
@Observable @MainActor
final class OrganiseFolders {
    struct Row: Identifiable, Equatable {
        let path: String
        let name: String
        let depth: Int
        let count: Int
        let hasChildren: Bool
        var id: String { path }
    }

    private(set) var sourceID: UUID?
    /// The folder whose files are listed; "" is the source itself.
    private(set) var openFolder = ""
    private(set) var items: [MediaItem] = []
    private(set) var isReading = false
    /// Files are being moved, or a folder is, or one of either renamed.
    var isMoving: Bool { isMovingFiles || isMovingFolder }
    private(set) var isMovingFiles = false
    private(set) var isMovingFolder = false
    /// Cancel was pressed, and the files in hand are being finished.
    private(set) var isCancelling = false
    /// Few enough that Cancel is quick on a slow drive.
    static let batchSize = 10
    var selection: Set<UUID> = []
    var collapsed: Set<String> = []
    var status: StatusLineState?

    /// The folders inside the source, each with those inside it.
    private(set) var tree: [FolderNode] = []
    private var opening: Task<Void, Never>?
    private var counts: [FolderCount] = [] {
        didSet { if counts != oldValue { buildTree() } }
    }
    /// What the last walk of the disk found, empty folders included.
    /// Kept, so that following the library's changes need not walk again.
    private var onDisk: Set<String> = [] {
        didSet { if onDisk != oldValue { buildTree() } }
    }
    private var generation = 0
    private let service: any LibraryService

    init(service: any LibraryService) {
        self.service = service
    }

    func open(source: UUID) async {
        guard source != sourceID else { return }
        sourceID = source
        openFolder = ""
        selection = []
        collapsed = []
        items = []
        counts = []
        onDisk = []
        await reload(readingDisk: true)
    }

    func open(folder: String) async {
        openFolder = folder
        selection = []
        await reload(readingDisk: false)
    }

    /// The same, for a key held down: the folder is the open one at once,
    /// and its files are asked for when the keys rest on it.
    func show(folder: String) {
        guard folder != openFolder else { return }
        openFolder = folder
        selection = []
        opening?.cancel()
        opening = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(80))
            guard !Task.isCancelled else { return }
            await self?.reload(readingDisk: false)
        }
    }

    /// The folders and the open one's files, as they are now.
    func reload(readingDisk: Bool) async {
        guard let sourceID else { return }
        generation += 1
        let mine = generation
        isReading = true
        defer { if mine == generation { isReading = false } }
        do {
            let folder = openFolder
            // The library's own answer first: the disk's can be slow.
            async let listed = service.itemsInFolder(folder, sourceID: sourceID)
            let quick = try await service.folderCounts(sourceID: sourceID, readingDisk: false)
            let files = try await listed
            guard mine == generation else { return }
            counts = quick
            items = files
            selection.formIntersection(Set(files.map(\.id)))
            guard readingDisk else { return }
            let full = try await service.folderCounts(sourceID: sourceID, readingDisk: true)
            guard mine == generation else { return }
            counts = full
            onDisk = Set(full.map(\.path))
        } catch {
            guard mine == generation else { return }
            status = .error("Could not read the folders: \(error)")
        }
    }

    private func buildTree() {
        let known = Set(counts.map { $0.path.lowercased() })
        let empty = onDisk.filter { !known.contains($0.lowercased()) }
        let all = counts.map { (path: $0.path, count: $0.count) } + empty.map { (path: $0, count: 0) }
        tree = FolderTreeBuilder.build(from: all)
    }

    /// The source itself, with its folders inside it.
    func root(sourceName: String) -> FolderNode {
        FolderNode(
            path: "", name: sourceName, directCount: counts.first { $0.path.isEmpty }?.count ?? 0, children: tree)
    }

    /// The tree as the rows it shows, the source's own first.
    func rows(sourceName: String) -> [Row] {
        let root = root(sourceName: sourceName)
        var rows = [Row(path: "", name: root.name, depth: 0, count: root.directCount, hasChildren: false)]
        func add(_ nodes: [FolderNode], depth: Int) {
            for node in nodes {
                rows.append(Row(
                    path: node.path, name: node.name, depth: depth, count: node.directCount,
                    hasChildren: !node.children.isEmpty))
                if !collapsed.contains(node.path) { add(node.children, depth: depth + 1) }
            }
        }
        add(root.children, depth: 1)
        return rows
    }

    /// The files a drop moves, once each: every selected file when a
    /// dragged one is among them, and only what was dragged when none is.
    /// The list hands over a payload for each selected row, so a payload
    /// names its own row and the selection is worked out here.
    func dropped(_ ids: [UUID]) -> [UUID] {
        var files = Set(ids)
        if !files.isDisjoint(with: selection) { files.formUnion(selection) }
        let listed = items.map(\.id).filter(files.contains)
        files.subtract(listed)
        // What another folder's list held, in the order it came.
        return listed + Self.once(ids.filter(files.contains))
    }

    private static func once(_ ids: [UUID]) -> [UUID] {
        var seen: Set<UUID> = []
        return ids.filter { seen.insert($0).inserted }
    }

    func move(_ requested: [UUID], to folder: String) async {
        let ids = Self.once(requested)
        guard let sourceID, !ids.isEmpty, !isMoving else { return }
        isMovingFiles = true
        isCancelling = false
        defer {
            isMovingFiles = false
            isCancelling = false
        }
        let place = folder.isEmpty ? "the source's own folder" : folder
        let files = "\(ids.count) file\(ids.count == 1 ? "" : "s")"
        var total = FolderMoveOutcome()
        var asked = 0
        var stopped: (any Error)?
        // One run in Move history, asked for a few files at a time: that
        // is what lets it be counted, and cancelled.
        let sessionID = UUID()
        while asked < ids.count, !isCancelling {
            status = .notice("Moving \(files) to \(place)… \(asked) done")
            let batch = Array(ids[asked..<min(asked + Self.batchSize, ids.count)])
            do {
                total.add(try await service.moveItems(
                    batch, toFolder: folder, sourceID: sourceID, sessionID: sessionID))
                asked += batch.count
            } catch {
                stopped = error
                break
            }
        }
        if let stopped {
            let before = total.moved == 0 ? "" : " (\(total.moved) moved before that)"
            status = .error("Could not move to \(place): \(stopped)\(before)")
        } else {
            status = Self.status(of: total, place: place, notReached: ids.count - asked)
        }
        await reload(readingDisk: false)
    }

    /// Move a folder into another. One step on the drive, so there is
    /// nothing to count and no moment to cancel in.
    func moveFolder(_ path: String, into parent: String) async {
        guard let sourceID, !path.isEmpty, !isMoving else { return }
        isMovingFolder = true
        defer { isMovingFolder = false }
        let place = parent.isEmpty ? "the source's own folder" : parent
        status = .notice("Moving \(path) to \(place)…")
        do {
            let moved = try await service.moveFolder(path, into: parent, sourceID: sourceID)
            follow(path, to: moved.path)
            collapsed.remove(parent)
            status = .notice(
                "Moved \(path) to \(place), with \(moved.items) library file\(moved.items == 1 ? "" : "s")")
        } catch {
            status = .error("Could not move \(path): \(error)")
        }
        await reload(readingDisk: false)
    }

    /// Give a folder another name where it is.
    func renameFolder(_ path: String, to name: String) async {
        guard let sourceID, !path.isEmpty, !isMoving else { return }
        isMovingFolder = true
        defer { isMovingFolder = false }
        do {
            let now = try await service.renameFolder(path, to: name, sourceID: sourceID)
            follow(path, to: now.path)
            status = .notice("Renamed \(path) to \(MediaPath.fileName(of: now.path))")
        } catch {
            status = .error("Could not rename \(path): \(error)")
        }
        await reload(readingDisk: false)
    }

    /// Give a file another name in its folder. It keeps its extension.
    func renameFile(_ item: MediaItem, to name: String) async {
        guard !isMoving else { return }
        isMovingFolder = true
        defer { isMovingFolder = false }
        do {
            let path = try await service.renameFile(item.id, to: name)
            status = .notice("Renamed \(item.fileName) to \(MediaPath.fileName(of: path))")
        } catch {
            status = .error("Could not rename \(item.fileName): \(error)")
        }
        await reload(readingDisk: false)
    }

    /// The same folders under their new path, so the tree is right
    /// without walking the disk again.
    private func follow(_ old: String, to new: String) {
        openFolder = Self.renamed(openFolder, from: old, to: new)
        onDisk = Set(onDisk.map { Self.renamed($0, from: old, to: new) }).union([new])
        collapsed = Set(collapsed.map { Self.renamed($0, from: old, to: new) })
    }

    private static func renamed(_ path: String, from old: String, to new: String) -> String {
        if path == old { return new }
        return path.hasPrefix(old + "/") ? new + path.dropFirst(old.count) : path
    }

    /// Stop after the few files being moved now. What has moved stays
    /// moved, as one run that Move history can put back.
    func cancelMove() {
        if isMovingFiles { isCancelling = true }
    }

    /// True when it was made, so the sheet asking for a name can close.
    @discardableResult
    func createFolder(named name: String, in parent: String) async -> Bool {
        guard let sourceID else { return false }
        do {
            let path = try await service.createFolder(named: name, in: parent, sourceID: sourceID)
            onDisk.insert(path)
            collapsed.remove(parent)
            status = .notice("Made \(path)")
            return true
        } catch {
            status = .error("Could not make the folder: \(error)")
            return false
        }
    }

    static func status(of outcome: FolderMoveOutcome, place: String, notReached: Int = 0) -> StatusLineState {
        var parts = ["\(outcome.moved) moved to \(place)"]
        if notReached > 0 { parts = ["Cancelled"] + parts + ["\(notReached) left where they were"] }
        if outcome.renamed > 0 { parts.append("\(outcome.renamed) renamed, as the name was taken") }
        if outcome.alreadyThere > 0 { parts.append("\(outcome.alreadyThere) already there") }
        guard !outcome.failures.isEmpty else { return .notice(parts.joined(separator: " · ")) }
        // The first few: a hundred lines would not be read.
        parts += outcome.failures.prefix(3)
        if outcome.failures.count > 3 { parts.append("and \(outcome.failures.count - 3) more not moved") }
        return .error(parts.joined(separator: " · "))
    }
}
