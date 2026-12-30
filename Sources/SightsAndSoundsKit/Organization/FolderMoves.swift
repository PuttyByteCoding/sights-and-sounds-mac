import Foundation
import GRDB

/// A folder of a source, and how many of the library's items sit
/// directly in it.
public struct FolderCount: Codable, Equatable, Sendable {
    public var path: String
    public var count: Int

    public init(path: String, count: Int) {
        self.path = path
        self.count = count
    }
}

/// What moving a set of files into a folder came to.
public struct FolderMoveOutcome: Codable, Equatable, Sendable {
    public var moved = 0
    /// Of those moved, how many took a new name because the folder
    /// already held one like theirs.
    public var renamed = 0
    public var alreadyThere = 0
    public var failures: [String] = []

    public init(moved: Int = 0, renamed: Int = 0, alreadyThere: Int = 0, failures: [String] = []) {
        self.moved = moved
        self.renamed = renamed
        self.alreadyThere = alreadyThere
        self.failures = failures
    }

    /// Take in what a later part of the same run came to.
    public mutating func add(_ other: FolderMoveOutcome) {
        moved += other.moved
        renamed += other.renamed
        alreadyThere += other.alreadyThere
        failures += other.failures
    }
}

/// Where a moved folder is now, and how many of the library's items
/// went with it.
public struct MovedFolder: Codable, Equatable, Sendable {
    public var path: String
    public var items: Int

    public init(path: String, items: Int) {
        self.path = path
        self.items = items
    }
}

public enum FolderError: Error, CustomStringConvertible, Equatable {
    case badName(String)
    case reserved(String)
    case exists(String)
    case outsideSource
    case intoItself(String)
    case alreadyThere(String)
    case missing(String)
    case moveFailed(String)

    public var description: String {
        switch self {
        case .badName(let name): "“\(name)” cannot be a folder name"
        case .reserved(let name): "\(name) is a folder the app keeps for itself"
        case .exists(let path): "there is already something called \(path)"
        case .outsideSource: "that folder is not inside the source"
        case .intoItself(let path): "\(path) cannot go inside itself"
        case .alreadyThere(let path): "\(path) is already there"
        case .missing(let path): "\(path) is not on the drive"
        case .moveFailed(let reason): "the drive would not move it: \(reason)"
        }
    }
}

/// Moving files between a source's folders by hand. The moves are the
/// same ones a template makes: logged, never overwriting, and one entry
/// in Move history to put back.
extension LibraryDatabase {
    /// The staging folders and the archive hold files for a reason the
    /// app keeps track of; nothing is moved into or out of them by hand.
    public static func isReservedFolder(_ path: String) -> Bool {
        let first = String(path.prefix { $0 != "/" })
        return [StagingFolder.toDelete.rawValue, StagingFolder.playbackIssue.rawValue, MediaPath.archiveFolder]
            .contains { $0.caseInsensitiveCompare(first) == .orderedSame }
    }

    /// The source's folders with the library's items counted. With
    /// `readingDisk`, the empty ones as well, which only the disk knows:
    /// that walks the whole source.
    public func folderCounts(
        sourceID: UUID, readingDisk: Bool, fileAccess: any FileAccess = LiveFileAccess()
    ) throws -> [FolderCount] {
        guard let source = try writer.read({ try Source.fetchOne($0, key: sourceID) }) else {
            throw ServiceError.noSuchSource
        }
        // A segment has its show's path, not a file of its own.
        var counts = try writer.read { db in
            try Row.fetchAll(
                db, sql: """
                    SELECT folderPath, COUNT(*) AS n FROM mediaItem \
                    WHERE sourceID = ? AND parentMediaItemID IS NULL GROUP BY folderPath
                    """, arguments: [sourceID])
                .map { FolderCount(path: $0["folderPath"], count: $0["n"]) }
        }
        if readingDisk, source.isOnline(using: fileAccess) {
            // Library paths ignore case, so a folder is one folder
            // however each side spells it.
            var seen = Set(counts.map { $0.path.lowercased() })
            let root = URL(fileURLWithPath: source.rootPath, isDirectory: true)
            let rootPath = root.standardizedFileURL.path
            for folder in try fileAccess.allFolders(under: root) {
                let full = folder.standardizedFileURL.path
                guard full.hasPrefix(rootPath + "/") else { continue }
                let path = MediaPath.normalize(String(full.dropFirst(rootPath.count + 1)))
                if seen.insert(path.lowercased()).inserted { counts.append(FolderCount(path: path, count: 0)) }
            }
        }
        return counts.filter { !Self.isReservedFolder($0.path) }
            .sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }

    /// The items whose files sit directly in a folder, by name.
    public func items(inFolder path: String, sourceID: UUID) throws -> [MediaItem] {
        try writer.read { db in
            try MediaItem
                .filter(sql: "sourceID = ? AND folderPath = ? COLLATE NOCASE AND parentMediaItemID IS NULL",
                        arguments: [sourceID, path])
                .fetchAll(db)
        }
        .sorted { $0.fileName.localizedStandardCompare($1.fileName) == .orderedAscending }
    }

    /// Make a folder inside another ("" is the source itself). Returns
    /// its path.
    public func createFolder(
        named name: String, in parent: String, sourceID: UUID,
        fileAccess: any FileAccess = LiveFileAccess()
    ) throws -> String {
        let name = try Self.usableName(name)
        let parent = MediaPath.normalize(parent)
        let path = parent.isEmpty ? name : "\(parent)/\(name)"
        guard !Self.isReservedFolder(path) else {
            throw FolderError.reserved(String(path.prefix { $0 != "/" }))
        }
        let folder = try root(ofSource: sourceID, holding: path, fileAccess: fileAccess)
        guard !fileAccess.isReachable(folder) else { throw FolderError.exists(path) }
        try fileAccess.createFolder(at: folder)
        AppLog.shared.info("moves", "created folder \(path)")
        return path
    }

    /// A name for a folder or a file, as typed. One that starts with a dot
    /// is hidden, and no scan would ever list it or what was put in it.
    private static func usableName(_ typed: String) throws -> String {
        let name = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !name.hasPrefix("."), name.utf8.count <= 255,
              !name.contains(where: { "/\\:".contains($0) || $0.isNewline })
        else { throw FolderError.badName(name) }
        return name
    }

    /// Give a file another name in the folder it is in, logged as a run of
    /// its own. The extension stays: it says what the file is, and one
    /// left off or changed is put back on. Returns its new path.
    public func renameFile(
        _ itemID: UUID, to typed: String, fileAccess: any FileAccess = LiveFileAccess()
    ) throws -> String {
        guard let item = try writer.read({ try MediaItem.fetchOne($0, key: itemID) }) else {
            throw MoveError.itemNotFound
        }
        if let refusal = Self.refusal(of: item, sourceID: item.sourceID) { throw FolderError.moveFailed(refusal) }
        var name = try Self.usableName(typed)
        let kept = (item.fileName as NSString).pathExtension
        if !kept.isEmpty, (name as NSString).pathExtension.caseInsensitiveCompare(kept) != .orderedSame {
            name = try Self.usableName("\(name).\(kept)")
        }
        let wanted = item.folderPath.isEmpty ? name : "\(item.folderPath)/\(name)"
        guard wanted != item.relativePath else { return wanted }
        let place = try root(ofSource: item.sourceID, holding: wanted, fileAccess: fileAccess)
        if wanted.caseInsensitiveCompare(item.relativePath) != .orderedSame {
            // A row whose file is missing holds its path too.
            let taken = try writer.read { db in
                try MediaItem.filter(
                    sql: "sourceID = ? AND relativePath = ? COLLATE NOCASE AND parentMediaItemID IS NULL",
                    arguments: [item.sourceID, wanted]).fetchCount(db) > 0
            }
            guard !taken, !fileAccess.isReachable(place) else { throw FolderError.exists(wanted) }
        }
        return try moveFile(itemID: itemID, to: wanted, sessionID: UUID(), fileAccess: fileAccess).toPath
    }

    /// Move items' files into a folder of their own source, as one run in
    /// Move history. One that cannot be moved is said, and the rest are
    /// still done. One asked for more than once is moved once.
    public func moveItems(
        _ itemIDs: [UUID], toFolder requested: String, sourceID: UUID, sessionID: UUID = UUID(),
        fileAccess: any FileAccess = LiveFileAccess()
    ) throws -> FolderMoveOutcome {
        let folder = MediaPath.normalize(requested)
        guard !Self.isReservedFolder(folder) else {
            throw FolderError.reserved(String(folder.prefix { $0 != "/" }))
        }
        _ = try root(ofSource: sourceID, holding: folder, fileAccess: fileAccess)
        var outcome = FolderMoveOutcome()
        var seen: Set<UUID> = []
        for itemID in itemIDs where seen.insert(itemID).inserted {
            guard let item = try writer.read({ try MediaItem.fetchOne($0, key: itemID) }) else {
                outcome.failures.append("\(MoveError.itemNotFound)")
                continue
            }
            if let refusal = Self.refusal(of: item, sourceID: sourceID) {
                outcome.failures.append("\(item.fileName): \(refusal)")
                continue
            }
            guard item.folderPath.caseInsensitiveCompare(folder) != .orderedSame else {
                outcome.alreadyThere += 1
                continue
            }
            let wanted = folder.isEmpty ? item.fileName : "\(folder)/\(item.fileName)"
            do {
                let log = try moveFile(
                    itemID: itemID, to: wanted, sessionID: sessionID, fileAccess: fileAccess)
                outcome.moved += 1
                if log.toPath != wanted { outcome.renamed += 1 }
            } catch {
                outcome.failures.append("\(item.fileName): \(error)")
            }
        }
        return outcome
    }

    /// Move a folder into another of its source, with everything in it:
    /// one rename on the drive, however many files it holds, so nothing
    /// is copied. Each of the library's items is logged, in one run.
    ///
    /// Every item's move is written down before the folder is touched, as
    /// one file's is. If the app stops in between, the next launch settles
    /// each by where its file is (`reconcileInterruptedMoves`).
    public func moveFolder(
        _ requested: String, into requestedParent: String, sourceID: UUID,
        fileAccess: any FileAccess = LiveFileAccess()
    ) throws -> MovedFolder {
        let from = MediaPath.normalize(requested)
        let parent = MediaPath.normalize(requestedParent)
        // The source's own folder is not one to move.
        guard !from.isEmpty else { throw FolderError.badName(requested) }
        for path in [from, parent] where Self.isReservedFolder(path) {
            throw FolderError.reserved(String(path.prefix { $0 != "/" }))
        }
        let name = (from as NSString).lastPathComponent
        guard !Self.isFolder(parent, orInside: from) else { throw FolderError.intoItself(from) }
        let to = parent.isEmpty ? name : "\(parent)/\(name)"
        guard to.caseInsensitiveCompare(from) != .orderedSame else { throw FolderError.alreadyThere(from) }
        _ = try root(ofSource: sourceID, holding: parent, fileAccess: fileAccess)
        return try relocateFolder(from, to: to, sourceID: sourceID, fileAccess: fileAccess)
    }

    /// Give a folder another name where it is. A move like any other, so
    /// it is logged and can be put back.
    public func renameFolder(
        _ requested: String, to typed: String, sourceID: UUID, fileAccess: any FileAccess = LiveFileAccess()
    ) throws -> MovedFolder {
        let from = MediaPath.normalize(requested)
        guard !from.isEmpty else { throw FolderError.badName(requested) }
        let name = try Self.usableName(typed)
        let parent = MediaPath.folder(of: from)
        let to = parent.isEmpty ? name : "\(parent)/\(name)"
        for path in [from, to] where Self.isReservedFolder(path) {
            throw FolderError.reserved(String(path.prefix { $0 != "/" }))
        }
        guard to != from else { throw FolderError.alreadyThere(from) }
        return try relocateFolder(from, to: to, sourceID: sourceID, fileAccess: fileAccess)
    }

    private func relocateFolder(
        _ from: String, to: String, sourceID: UUID, fileAccess: any FileAccess
    ) throws -> MovedFolder {
        // Only letters change case: the folder is found under both names on
        // most drives, and is in its own way.
        let caseOnly = to.caseInsensitiveCompare(from) == .orderedSame
        let fromURL = try root(ofSource: sourceID, holding: from, fileAccess: fileAccess)
        let toURL = try root(ofSource: sourceID, holding: to, fileAccess: fileAccess)
        guard fileAccess.isReachable(fromURL) else { throw FolderError.missing(from) }
        guard caseOnly || !fileAccess.isReachable(toURL) else { throw FolderError.exists(to) }

        let sessionID = UUID()
        let intents = try writer.write { db -> [PendingMove] in
            let items = try MediaItem
                .filter(sql: "sourceID = ? AND parentMediaItemID IS NULL", arguments: [sourceID])
                .filter(sql: "folderPath LIKE ? ESCAPE '\\' OR folderPath LIKE ? ESCAPE '\\'",
                        arguments: [Self.likeLiteral(from), Self.likeLiteral(from) + "/%"])
                .fetchAll(db)
            // An item whose file is missing can still hold a path the
            // folder is about to give another.
            let taken = try MediaItem
                .filter(sql: "sourceID = ? AND parentMediaItemID IS NULL", arguments: [sourceID])
                .filter(sql: "folderPath LIKE ? ESCAPE '\\' OR folderPath LIKE ? ESCAPE '\\'",
                        arguments: [Self.likeLiteral(to), Self.likeLiteral(to) + "/%"])
                .fetchCount(db)
            guard caseOnly || taken == 0 else { throw FolderError.exists(to) }
            let depth = from.split(separator: "/").count
            return try items.map { item in
                let rest = item.relativePath.split(separator: "/").dropFirst(depth).joined(separator: "/")
                let intent = PendingMove(
                    mediaItemID: item.id, sourceID: sourceID, fileName: item.fileName,
                    fromPath: item.relativePath, toPath: "\(to)/\(rest)", sessionID: sessionID)
                try intent.insert(db)
                return intent
            }
        }
        do {
            try fileAccess.createFolder(at: toURL.deletingLastPathComponent())
            try fileAccess.moveFolder(at: fromURL, to: toURL)
        } catch {
            // Nothing moved: there is nothing to recover.
            _ = try? writer.write { try PendingMove.deleteAll($0, keys: intents.map(\.id)) }
            if (error as? CocoaError)?.code == .fileWriteFileExists { throw FolderError.exists(to) }
            throw FolderError.moveFailed((error as NSError).localizedDescription)
        }
        AppLog.shared.info("moves", "moved folder \(from) → \(to)")
        try writer.write { db in
            for intent in intents { _ = try Self.finish(intent, db) }
        }
        return MovedFolder(path: to, items: intents.count)
    }

    private static func isFolder(_ path: String, orInside folder: String) -> Bool {
        (path.lowercased() + "/").hasPrefix(folder.lowercased() + "/")
    }

    private static func likeLiteral(_ path: String) -> String {
        path.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "%", with: "\\%")
            .replacingOccurrences(of: "_", with: "\\_")
    }

    private static func refusal(of item: MediaItem, sourceID: UUID) -> String? {
        if item.sourceID != sourceID { return "it is in another source" }
        if item.parentMediaItemID != nil { return "it is a segment, and moves with its show" }
        if isReservedFolder(item.folderPath) { return "it is waiting in \(item.folderPath)" }
        return nil
    }

    /// Where a path of an online source is, once it is known to be
    /// inside it with every link on the way followed.
    private func root(
        ofSource sourceID: UUID, holding path: String, fileAccess: any FileAccess
    ) throws -> URL {
        guard let source = try writer.read({ try Source.fetchOne($0, key: sourceID) }),
              source.enabled, source.isOnline(using: fileAccess)
        else { throw MoveError.sourceUnavailable }
        let root = URL(fileURLWithPath: source.rootPath, isDirectory: true)
        guard !path.isEmpty else { return root }
        let place = root.appendingPathComponent(path, isDirectory: true)
        guard MediaPath.isReallyInside(root, file: place) else { throw FolderError.outsideSource }
        return place
    }
}
