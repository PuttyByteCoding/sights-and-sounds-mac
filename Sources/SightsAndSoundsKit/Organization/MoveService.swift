import Foundation
import GRDB

public enum MoveError: Error, CustomStringConvertible {
    case itemNotFound
    case sourceUnavailable
    case moveFailed(String)
    case logNotFound
    case alreadyReverted
    case movedSince

    public var description: String {
        switch self {
        case .itemNotFound: "the item no longer exists"
        case .sourceUnavailable: "the item's source is offline or disabled"
        case .moveFailed(let message): "move failed: \(message)"
        case .logNotFound: "no such move-log entry"
        case .alreadyReverted: "this move has already been reverted"
        case .movedSince: "the file has moved again since — put the later move back first"
        }
    }
}

/// The staging folders. Named with a leading underscore so they sort
/// apart and read as machinery, exactly as in the old app.
public enum StagingFolder: String, Sendable, Codable {
    case toDelete = "_ToDelete"
    case playbackIssue = "_PlaybackIssue"
}

/// File moves with a paper trail — the reversibility backbone of Phase 7.
///
/// Every physical move: goes through the `FileAccess` boundary, never
/// overwrites (collisions get a timestamp suffix), retries transient IO
/// (6 attempts), updates the item's path triplet, and writes a
/// `fileMoveLog` row that stays revertible until reverted.
/// The file's own `.txt` and `.json` go with it; see `carrySidecars`.
///
/// Staging (mark-for-deletion / playback-issue) ports the old
/// `MarkAndMoveAsync` semantics:
///   - embedded clips (a `parentMediaItemID`) flag WITHOUT moving — they
///     share the parent's file;
///   - a file already under the staging folder just flags;
///   - a missing file flags anyway (the file is gone; the row's state
///     should still be honest);
///   - the flag flip and the physical move are SEPARATE steps by design —
///     a failed move must never roll back the user's decision. The flag
///     commits first; a move failure is reported on top of it.
extension LibraryDatabase {
    // MARK: - Core move

    /// Move an item's file to a new source-relative path, logging it.
    @discardableResult
    public func moveFile(
        itemID: UUID, to requestedPath: String,
        sessionID: UUID? = nil,
        fileAccess: any FileAccess = LiveFileAccess()
    ) throws -> FileMoveLog {
        guard let item = try writer.read({ try MediaItem.fetchOne($0, key: itemID) }) else {
            throw MoveError.itemNotFound
        }
        guard let source = try writer.read({ try Source.fetchOne($0, key: item.sourceID) }),
              source.enabled, source.isOnline(using: fileAccess)
        else { throw MoveError.sourceUnavailable }

        let fromPath = item.relativePath
        let root = URL(fileURLWithPath: source.rootPath, isDirectory: true)
        let fromURL = root.appendingPathComponent(fromPath)

        var toPath = MediaPath.normalize(requestedPath)
        var toURL = root.appendingPathComponent(toPath)
        // The API's own promise, not its callers': a move lands inside
        // the source it started in.
        guard !toPath.isEmpty,
              toURL.standardizedFileURL.path.hasPrefix(root.standardizedFileURL.path + "/")
        else { throw MoveError.moveFailed("the destination is outside the source") }
        // Never overwrite: collision → timestamp suffix, old behavior.
        // A path that differs only in case is not a collision: on a
        // case-insensitive volume it IS the file being moved.
        let caseOnly = fromPath.caseInsensitiveCompare(toPath) == .orderedSame
        if !caseOnly, FileManager.default.fileExists(atPath: toURL.path) {
            let stamp = Self.collisionStamp()
            let ext = (toPath as NSString).pathExtension
            let stem = (toPath as NSString).deletingPathExtension
            toPath = ext.isEmpty ? "\(stem)-\(stamp)" : "\(stem)-\(stamp).\(ext)"
            toURL = root.appendingPathComponent(toPath)
        }

        // The disk and the database cannot change together, so the intent
        // is written down first. If the app stops between the two steps
        // below, the next launch finds this row and finishes or forgets
        // the move by where the file is (`reconcileInterruptedMoves`).
        let intent = PendingMove(
            mediaItemID: item.id, sourceID: source.id, fileName: item.fileName,
            fromPath: fromPath, toPath: toPath, sessionID: sessionID)
        try writer.write { try intent.insert($0) }

        do {
            try Self.moveWithRetries(fileAccess: fileAccess, from: fromURL, to: toURL)
        } catch {
            // Nothing moved: there is nothing to recover.
            _ = try? writer.write { try PendingMove.deleteOne($0, key: intent.id) }
            throw error
        }

        let tookText = carrySidecars(
            of: item.id, sourceID: source.id, root: root, from: fromPath, to: toPath, fileAccess: fileAccess)
        AppLog.shared.info("moves", "moved \(fromPath) → \(toPath)")
        // A plain move always logs; only a revert's finish returns nil.
        let log = try writer.write { db in try Self.finish(intent, db)! }
        if !tookText { recheckTextFile(of: item.id, fileAccess: fileAccess) }
        return log
    }

    /// Undo a logged move: file back where it was, path restored, entry
    /// marked reverted. One-shot per entry.
    public func revertMove(
        _ logID: UUID, fileAccess: any FileAccess = LiveFileAccess()
    ) throws {
        guard let log = try writer.read({ try FileMoveLog.fetchOne($0, key: logID) }) else {
            throw MoveError.logNotFound
        }
        guard log.revertedAt == nil else { throw MoveError.alreadyReverted }
        // Only the move that put the item where it IS can be put back.
        // An older one's destination may now hold another item's file.
        guard let item = try writer.read({ try MediaItem.fetchOne($0, key: log.mediaItemID) }) else {
            throw MoveError.itemNotFound
        }
        guard item.relativePath == log.toPath else { throw MoveError.movedSince }
        guard let source = try writer.read({ try Source.fetchOne($0, key: log.sourceID) }),
              source.enabled, source.isOnline(using: fileAccess)
        else { throw MoveError.sourceUnavailable }

        let root = URL(fileURLWithPath: source.rootPath, isDirectory: true)
        // Journaled like the move it undoes; see `moveFile`.
        let intent = PendingMove(
            mediaItemID: log.mediaItemID, sourceID: log.sourceID, fileName: log.fileName,
            fromPath: log.toPath, toPath: log.fromPath, sessionID: log.sessionID,
            revertsLogID: log.id)
        try writer.write { try intent.insert($0) }
        do {
            try Self.moveWithRetries(
                fileAccess: fileAccess,
                from: root.appendingPathComponent(log.toPath),
                to: root.appendingPathComponent(log.fromPath))
        } catch {
            _ = try? writer.write { try PendingMove.deleteOne($0, key: intent.id) }
            throw error
        }

        let tookText = carrySidecars(
            of: item.id, sourceID: source.id, root: root, from: log.toPath, to: log.fromPath,
            fileAccess: fileAccess)
        AppLog.shared.info("moves", "reverted \(log.toPath) → \(log.fromPath)")
        _ = try writer.write { db in try Self.finish(intent, db) }
        if !tookText { recheckTextFile(of: item.id, fileAccess: fileAccess) }
    }

    /// The move log. `limit` is a DISPLAY default — the rows themselves
    /// are complete, because a large run that contained moves nobody can
    /// put back is the failure this whole path exists to prevent.
    public func moveLogs(limit: Int = 200) throws -> [FileMoveLog] {
        try writer.read { db in
            try FileMoveLog.order(sql: "movedAt DESC").limit(limit).fetchAll(db)
        }
    }

    /// One run of moves, as the history lists them.
    public struct MoveSession: Codable, Sendable, Identifiable, Equatable {
        public var id: UUID
        public var movedAt: Date
        public var logs: [FileMoveLog]

        /// A half-undone run must never be mistaken for a clean one.
        public enum State: String, Sendable {
            case applied, partlyReverted, fullyReverted

            public var displayName: String {
                switch self {
                case .applied: "applied"
                case .partlyReverted: "partly reverted"
                case .fullyReverted: "fully reverted"
                }
            }
        }

        public var state: State {
            let reverted = logs.count { $0.revertedAt != nil }
            if reverted == 0 { return .applied }
            return reverted == logs.count ? .fullyReverted : .partlyReverted
        }

        public var revertibleCount: Int { logs.count { $0.revertedAt == nil } }
    }

    /// Moves grouped into runs, newest first. A move with no session id —
    /// staging, a manual move — is its own single-move session, which is
    /// exactly what it is.
    public func moveSessions(limit: Int = 200) throws -> [MoveSession] {
        let logs = try moveLogs(limit: limit)
        var sessions: [UUID: MoveSession] = [:]
        var order: [UUID] = []
        for log in logs {
            let key = log.sessionID ?? log.id
            if sessions[key] == nil {
                sessions[key] = MoveSession(id: key, movedAt: log.movedAt, logs: [])
                order.append(key)
            }
            sessions[key]?.logs.append(log)
            if let existing = sessions[key], log.movedAt > existing.movedAt {
                sessions[key]?.movedAt = log.movedAt
            }
        }
        return order.compactMap { sessions[$0] }
    }

    /// Put a whole run back. Already-reverted rows are skipped rather
    /// than throwing on the first one — half a session put back by hand
    /// must not block putting the rest back.
    @discardableResult
    public func revertSession(
        _ sessionID: UUID, fileAccess: any FileAccess = LiveFileAccess()
    ) throws -> (reverted: Int, failures: [String]) {
        let logs = try writer.read { db in
            try FileMoveLog
                .filter(sql: "(sessionID = ? OR id = ?) AND revertedAt IS NULL",
                        arguments: [sessionID, sessionID])
                .order(sql: "movedAt DESC")
                .fetchAll(db)
        }
        var reverted = 0
        var failures: [String] = []
        for log in logs {
            do {
                try revertMove(log.id, fileAccess: fileAccess)
                reverted += 1
            } catch {
                failures.append("\(log.fileName): \(error)")
            }
        }
        return (reverted, failures)
    }

    // MARK: - Staging

    /// Flag an item and stage its file under the staging folder. The flag
    /// commits before the move is attempted; a move failure throws AFTER
    /// the decision is safe.
    public func stage(
        _ folder: StagingFolder, itemID: UUID,
        fileAccess: any FileAccess = LiveFileAccess()
    ) throws {
        guard let item = try writer.read({ try MediaItem.fetchOne($0, key: itemID) }) else {
            throw MoveError.itemNotFound
        }
        try writer.write { db in
            try db.execute(
                sql: "UPDATE mediaItem SET \(Self.flagColumn(folder)) = 1, needsReview = 0 WHERE id = ?",
                arguments: [itemID])
        }

        // Embedded clips share the parent's file: flag only.
        guard item.parentMediaItemID == nil else { return }
        // Already staged: flag only.
        guard !item.relativePath.lowercased().hasPrefix(folder.rawValue.lowercased() + "/") else { return }
        // Missing file: flag only (probe through the boundary).
        guard let source = try writer.read({ try Source.fetchOne($0, key: item.sourceID) }),
              source.enabled, source.isOnline(using: fileAccess),
              fileAccess.isReachable(
                URL(fileURLWithPath: source.rootPath, isDirectory: true)
                    .appendingPathComponent(item.relativePath))
        else { return }

        _ = try moveFile(
            itemID: itemID, to: "\(folder.rawValue)/\(item.relativePath)",
            fileAccess: fileAccess)
        if folder == .playbackIssue { capturePlaybackIssueEvidenceLater(itemID: itemID, fileAccess: fileAccess) }
    }

    /// What the file says NOW is the evidence — Review matches repair
    /// recipes on it. ffprobe can take seconds on a damaged or sleeping
    /// file, so it runs on a utility queue rather than the caller's
    /// thread (often main) or the cooperative pool.
    private func capturePlaybackIssueEvidenceLater(itemID: UUID, fileAccess: any FileAccess) {
        DispatchQueue.global(qos: .utility).async { [self] in
            do {
                try capturePlaybackIssueEvidence(itemID: itemID, fileAccess: fileAccess)
            } catch {
                AppLog.shared.warning("review", "could not capture playback evidence: \(error)")
            }
        }
    }

    /// Clear the flag and, when the latest staging move is still
    /// revertible, put the file back.
    public func unstage(
        _ folder: StagingFolder, itemID: UUID,
        fileAccess: any FileAccess = LiveFileAccess()
    ) throws {
        try writer.write { db in
            try db.execute(
                sql: "UPDATE mediaItem SET \(Self.flagColumn(folder)) = 0 WHERE id = ?",
                arguments: [itemID])
        }
        let latest = try writer.read { db in
            try FileMoveLog
                .filter(sql: "mediaItemID = ? AND revertedAt IS NULL", arguments: [itemID])
                .order(sql: "movedAt DESC")
                .fetchOne(db)
        }
        if let latest, latest.toPath.lowercased().hasPrefix(folder.rawValue.lowercased() + "/") {
            try revertMove(latest.id, fileAccess: fileAccess)
        }
    }

    private static func flagColumn(_ folder: StagingFolder) -> String {
        switch folder {
        case .toDelete: "markedForDeletion"
        case .playbackIssue: "playbackIssue"
        }
    }

    // MARK: - Purge

    public struct PurgeOutcome: Codable, Sendable, Equatable {
        public var rowsDeleted = 0
        /// Files that left the library, by either route.
        public var filesDeleted = 0
        /// How many of those went to the Trash and can be put back. The
        /// rest were on a volume with no Trash and are gone.
        public var filesTrashed = 0
        public var fileFailures: [String] = []
        /// Items whose file left but whose row could not be removed —
        /// one line each. The purge carries on past them.
        public var rowFailures: [String] = []
        /// Shows left untouched — file and row — because they still have
        /// segments nobody has saved as files. One line each.
        public var keptForSegments: [String] = []
    }

    /// A flagged show and the segments that would be lost with its file.
    public struct UnsavedSegments: Codable, Sendable, Equatable {
        public let parentID: UUID
        public let parentFileName: String
        public let segmentIDs: [UUID]
    }

    /// Which flagged shows still have unsaved segments — what the delete
    /// list asks about before it purges. A segment counts as saved once
    /// it has been exported to a file of its own; one the user marked for
    /// deletion themselves is theirs to lose and is not counted.
    /// `itemIDs` narrows it exactly as it narrows `purgeDeleted`.
    public func unsavedSegments(ofFlagged itemIDs: [UUID]?) throws -> [UnsavedSegments] {
        try writer.read { db in
            var sql = """
                SELECT segment.id AS segmentID, parent.id AS parentID, parent.fileName AS fileName \
                FROM mediaItem segment \
                JOIN mediaItem parent ON parent.id = segment.parentMediaItemID \
                WHERE parent.markedForDeletion = 1 \
                AND segment.clipExported = 0 AND segment.markedForDeletion = 0
                """
            var arguments = StatementArguments()
            if let itemIDs {
                guard !itemIDs.isEmpty else { return [] }
                let placeholders = Array(repeating: "?", count: itemIDs.count).joined(separator: ", ")
                sql += " AND parent.id IN (\(placeholders))"
                arguments = StatementArguments(itemIDs)
            }
            sql += " ORDER BY parent.relativePath, segment.clipStartSeconds"
            var order: [UUID] = []
            var grouped: [UUID: (name: String, segments: [UUID])] = [:]
            for row in try Row.fetchAll(db, sql: sql, arguments: arguments) {
                let parentID: UUID = row["parentID"]
                if grouped[parentID] == nil {
                    order.append(parentID)
                    grouped[parentID] = (row["fileName"], [])
                }
                grouped[parentID]?.segments.append(row["segmentID"])
            }
            return order.map {
                UnsavedSegments(
                    parentID: $0, parentFileName: grouped[$0]!.name, segmentIDs: grouped[$0]!.segments)
            }
        }
    }

    /// The size of everything currently flagged for deletion — the
    /// review list's headline number.
    public func reclaimableBytes() throws -> Int64 {
        try writer.read { db in
            try Int64.fetchOne(
                db, sql: "SELECT COALESCE(SUM(fileSize), 0) FROM mediaItem WHERE markedForDeletion = 1")
                ?? 0
        }
    }

    /// Remove marked-for-deletion items: files first (through the
    /// boundary's `discardFile` — to the Trash where the volume has one,
    /// else for good; offline sources' items are skipped entirely), then
    /// rows — cascades sweep tags, values, feature state and candidates.
    /// The caller owns the confirmation.
    ///
    /// A show that still has unsaved segments is left alone, file and
    /// row: a segment plays from its show's file, so deleting the show
    /// would silently take the segments too. The caller asks about them
    /// first (`unsavedSegments(ofFlagged:)`) and the outcome names any
    /// show kept for this reason. Segments the user marked themselves go
    /// first, and an exported segment's breadcrumb row leaves with the
    /// timeline it marked — the saved file is its own item and stays.
    ///
    /// `itemIDs` narrows it to a reviewed subset; nil means everything
    /// flagged. **The flag check stays the guard either way** — a passed
    /// id that is not flagged is not deleted, so a stale list cannot
    /// take a file nobody marked.
    @discardableResult
    public func purgeDeleted(
        itemIDs: [UUID]? = nil, fileAccess: any FileAccess = LiveFileAccess()
    ) throws -> PurgeOutcome {
        let flagged = try writer.read { db -> [MediaItem] in
            guard let itemIDs else {
                return try MediaItem.filter(sql: "markedForDeletion = 1").fetchAll(db)
            }
            guard !itemIDs.isEmpty else { return [] }
            let placeholders = Array(repeating: "?", count: itemIDs.count).joined(separator: ", ")
            return try MediaItem.fetchAll(
                db,
                sql: "SELECT * FROM mediaItem WHERE markedForDeletion = 1 AND id IN (\(placeholders))",
                arguments: StatementArguments(itemIDs))
        }
        let sources = try writer.read { db in
            Dictionary(uniqueKeysWithValues: try Source.fetchAll(db).map { ($0.id, $0) })
        }

        let unsaved = Dictionary(
            uniqueKeysWithValues: try unsavedSegments(ofFlagged: itemIDs).map { ($0.parentID, $0) })

        var outcome = PurgeOutcome()
        // Segments first, so a show whose segments were all marked with
        // it has none left by the time its turn comes.
        for item in flagged.sorted(by: { ($0.parentMediaItemID != nil) && ($1.parentMediaItemID == nil) }) {
            if let kept = unsaved[item.id] {
                let count = kept.segmentIDs.count
                outcome.keptForSegments.append(
                    "\(item.fileName): \(count) segment\(count == 1 ? " is" : "s are") not saved as files")
                continue
            }
            guard let source = sources[item.sourceID] else { continue }
            // An offline source's staged files can't be deleted — skip the
            // whole item so file and row leave together, later.
            let online = source.enabled && source.isOnline(using: fileAccess)
            if item.parentMediaItemID == nil {
                guard online else { continue }
                let url = URL(fileURLWithPath: source.rootPath, isDirectory: true)
                    .appendingPathComponent(item.relativePath)
                if fileAccess.isReachable(url) {
                    do {
                        if try fileAccess.discardFile(at: url) == .trashed { outcome.filesTrashed += 1 }
                        outcome.filesDeleted += 1
                    } catch {
                        outcome.fileFailures.append("\(item.fileName): \(error)")
                        continue  // keep the row while the file survives
                    }
                }
            }
            // Embedded clip rows are pure metadata — always removable.
            // One item's database error must not strand the rest of the
            // list: its file is already gone, so say so and carry on.
            do {
                let removed = try writer.write { db -> Bool in
                    // What can still be parented here is a breadcrumb of
                    // an exported segment, or a segment the user marked
                    // but left out of this pass. Un-parenting them instead
                    // would put them on the show's path under the
                    // path-unique index.
                    try db.execute(
                        sql: """
                        DELETE FROM mediaItem WHERE parentMediaItemID = ? \
                        AND (clipExported = 1 OR markedForDeletion = 1)
                        """,
                        arguments: [item.id])
                    return try MediaItem.deleteOne(db, key: item.id)
                }
                if removed { outcome.rowsDeleted += 1 }
            } catch {
                outcome.rowFailures.append("\(item.fileName): \(error)")
            }
        }
        return outcome
    }

    // MARK: - Mechanics

    static func collisionStamp() -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMddHHmmss"
        formatter.timeZone = TimeZone(identifier: "UTC")
        return formatter.string(from: Date())
    }

    /// Six attempts for transient IO, ported pacing. A missing source file
    /// surfaces immediately — retrying can't conjure it back.
    static let neverSucceedsOnRetry: Set<CocoaError.Code> = [
        .fileWriteFileExists, .fileWriteNoPermission, .fileWriteVolumeReadOnly,
        .fileWriteInvalidFileName, .fileReadNoPermission,
    ]

    static func moveWithRetries(fileAccess: any FileAccess, from: URL, to: URL) throws {
        var lastError: (any Error)?
        for attempt in 1...6 {
            do {
                try fileAccess.moveFile(at: from, to: to)
                return
            } catch let error as CocoaError where error.code == .fileNoSuchFile {
                throw MoveError.moveFailed("source file is missing")
            } catch let error as CocoaError where Self.neverSucceedsOnRetry.contains(error.code) {
                // Just as true in a tenth of a second, and every retry
                // sleeps: say so now.
                throw MoveError.moveFailed("\(error.localizedDescription)")
            } catch {
                lastError = error
                if attempt < 6 { usleep(useconds_t(100_000 * attempt)) }
            }
        }
        throw MoveError.moveFailed("\(lastError.map(String.init(describing:)) ?? "unknown") after 6 attempts")
    }
}
