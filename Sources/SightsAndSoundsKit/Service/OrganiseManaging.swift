import Foundation

/// The Organise window: what a template would move where, the moves
/// already made, and putting them back. The moving itself is a job,
/// asked for like any other.
public protocol OrganiseManaging: Sendable {
    /// What moving these items by a template would do to each, without
    /// moving anything.
    func organisePlan(template: String, itemIDs: [UUID]) async throws -> [ReorganizePlanEntry]

    /// The runs of moves made so far, newest first.
    func moveSessions() async throws -> [LibraryDatabase.MoveSession]

    /// Put one moved file back where it was.
    func revertMove(logID: UUID) async throws

    /// Put a whole run back. A file that cannot be put back is said, and
    /// the rest are still done.
    func revertMoveSession(sessionID: UUID) async throws -> MoveRevertOutcome

    /// A source's folders with the library's items in each counted. With
    /// `readingDisk` the empty ones are there too, which means walking
    /// the source.
    func folderCounts(sourceID: UUID, readingDisk: Bool) async throws -> [FolderCount]

    /// The items whose files are directly in a folder, by name.
    func itemsInFolder(_ path: String, sourceID: UUID) async throws -> [MediaItem]

    /// Make a folder in a folder of a source ("" is the source itself).
    /// Returns its path.
    func createFolder(named name: String, in parent: String, sourceID: UUID) async throws -> String

    /// Move files to a folder of the source they are in. Calls with the
    /// same `sessionID` are one run in the history, so a caller can ask
    /// for a few at a time, say how far it is, and stop.
    func moveItems(
        _ itemIDs: [UUID], toFolder path: String, sourceID: UUID, sessionID: UUID
    ) async throws -> FolderMoveOutcome

    /// Move a folder into another of its own source ("" is the source
    /// itself), with everything in it, as one run in the history.
    func moveFolder(_ path: String, into parent: String, sourceID: UUID) async throws -> MovedFolder

    /// Give a folder another name where it is, as a run in the history.
    func renameFolder(_ path: String, to name: String, sourceID: UUID) async throws -> MovedFolder

    /// Give a file another name in its folder, its extension kept, as a
    /// run in the history. Returns its new path.
    func renameFile(_ itemID: UUID, to name: String) async throws -> String

    /// How many jobs of one kind are queued or running, and whether the
    /// queue is paused. With `startingQueue`, a queue that has such jobs
    /// waiting and is not running is started; a paused one stays paused.
    func jobQueue(kind: String, startingQueue: Bool) async throws -> JobQueueState
}

extension OrganiseManaging {
    /// All of them at once, as a run of their own.
    public func moveItems(
        _ itemIDs: [UUID], toFolder path: String, sourceID: UUID
    ) async throws -> FolderMoveOutcome {
        try await moveItems(itemIDs, toFolder: path, sourceID: sourceID, sessionID: UUID())
    }
}

extension LibraryService {
    /// Stop the moves a template made: those waiting never start, and
    /// one that is running stops after the file it is on.
    public func cancelQueuedMoves() async throws {
        for job in try await jobLane(limit: 1_000).jobs
        where job.kind == ReorganizeJob.kind && (job.state == .queued || job.state == .running) {
            try await cancelJob(id: job.id)
        }
    }
}

public struct MoveRevertOutcome: Codable, Equatable, Sendable {
    public var reverted: Int
    public var failures: [String]

    public init(reverted: Int, failures: [String]) {
        self.reverted = reverted
        self.failures = failures
    }
}

public struct JobQueueState: Codable, Equatable, Sendable {
    public var pendingCount: Int
    public var isPaused: Bool

    public init(pendingCount: Int, isPaused: Bool) {
        self.pendingCount = pendingCount
        self.isPaused = isPaused
    }
}

// MARK: - On this Mac

extension LocalLibraryService {
    public func organisePlan(template: String, itemIDs: [UUID]) async throws -> [ReorganizePlanEntry] {
        try library.previewReorganize(template: template, itemIDs: itemIDs)
    }

    public func moveSessions() async throws -> [LibraryDatabase.MoveSession] {
        try library.moveSessions()
    }

    public func revertMove(logID: UUID) async throws {
        try library.revertMove(logID, fileAccess: fileAccess)
    }

    public func revertMoveSession(sessionID: UUID) async throws -> MoveRevertOutcome {
        let outcome = try library.revertSession(sessionID, fileAccess: fileAccess)
        return MoveRevertOutcome(reverted: outcome.reverted, failures: outcome.failures)
    }

    public func folderCounts(sourceID: UUID, readingDisk: Bool) async throws -> [FolderCount] {
        try library.folderCounts(sourceID: sourceID, readingDisk: readingDisk, fileAccess: fileAccess)
    }

    public func itemsInFolder(_ path: String, sourceID: UUID) async throws -> [MediaItem] {
        try library.items(inFolder: path, sourceID: sourceID)
    }

    public func createFolder(named name: String, in parent: String, sourceID: UUID) async throws -> String {
        try library.createFolder(named: name, in: parent, sourceID: sourceID, fileAccess: fileAccess)
    }

    public func moveItems(
        _ itemIDs: [UUID], toFolder path: String, sourceID: UUID, sessionID: UUID
    ) async throws -> FolderMoveOutcome {
        try library.moveItems(
            itemIDs, toFolder: path, sourceID: sourceID, sessionID: sessionID, fileAccess: fileAccess)
    }

    public func moveFolder(_ path: String, into parent: String, sourceID: UUID) async throws -> MovedFolder {
        try library.moveFolder(path, into: parent, sourceID: sourceID, fileAccess: fileAccess)
    }

    public func renameFolder(_ path: String, to name: String, sourceID: UUID) async throws -> MovedFolder {
        try library.renameFolder(path, to: name, sourceID: sourceID, fileAccess: fileAccess)
    }

    public func renameFile(_ itemID: UUID, to name: String) async throws -> String {
        try library.renameFile(itemID, to: name, fileAccess: fileAccess)
    }

    public func jobQueue(kind: String, startingQueue: Bool) async throws -> JobQueueState {
        let pending = try await library.read { db in
            try JobRecord
                .filter(sql: "kind = ? AND state IN (?, ?)",
                        arguments: [kind, JobState.queued.rawValue, JobState.running.rawValue])
                .fetchCount(db)
        }
        guard let runner else { return JobQueueState(pendingCount: pending, isPaused: false) }
        if startingQueue, pending > 0 { await runner.startDraining() }
        return JobQueueState(pendingCount: pending, isPaused: runner.isPaused)
    }
}
