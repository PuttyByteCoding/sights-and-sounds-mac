import Foundation
import GRDB

/// Runs queued jobs for one library, one at a time, oldest first — with
/// one exception: a job that jumps the queue (an import, which someone
/// is waiting on in a window) goes ahead of background work, and a
/// sweep already running steps aside for it between files.
///
/// Phase 1 scope: the abstraction and its state machine, proven end to
/// end. Signal-driven waking, per-worker settings and the cross-library
/// dashboard arrive with Phase 5 — as consumers of this runner, not
/// changes to it.
public actor JobRunner {
    private let library: LibraryDatabase
    private var jobTypes: [String: any Job.Type]
    private var cancelRequested: Set<UUID> = []

    /// `jobTypes` and `paused` are taken here, not set afterwards, so a
    /// runner is complete before anyone can reach it: a caller that
    /// enqueues and drains the moment it has the runner must never meet
    /// a kind that is "not registered yet" or a pause that has not
    /// landed.
    ///
    /// Every kind in `JobCatalog` by default: the catalog is the only
    /// place job kinds are registered. The default used to be none, so a
    /// runner built without the list failed every job it was given at
    /// once — and tests driving app code on such a runner passed while
    /// testing nothing.
    public init(library: LibraryDatabase, jobTypes: [any Job.Type] = JobCatalog.all, paused: Bool = false) {
        self.library = library
        self.jobTypes = Dictionary(
            jobTypes.map { ($0.kind, $0) }, uniquingKeysWith: { _, last in last })
        self.pause = PauseSwitch(paused)
        Self.settleInterrupted(in: library)
    }

    /// Rows still `running` when a runner is created were abandoned by a
    /// process that died mid-job. This runner is the lane's only executor,
    /// so nothing can finish them — and left alone they are zombies: the
    /// grid footer shows their progress forever and enqueueUnlessPending
    /// counts them as pending, so the kind never runs again. Settle them
    /// as failed with the evidence (progress, start time) intact; Retry
    /// on the dashboard and the next maintenance signal both work again.
    private static func settleInterrupted(in library: LibraryDatabase) {
        do {
            let settled = try library.writer.write { db -> Int in
                try db.execute(
                    sql: "UPDATE job SET state = ?, error = ?, finishedAt = ? WHERE state = ?",
                    arguments: [
                        JobState.failed.rawValue,
                        "interrupted: the app quit while this job was running",
                        Date(),
                        JobState.running.rawValue,
                    ])
                return db.changesCount
            }
            if settled > 0 {
                AppLog.shared.warning("jobs", "\(settled) interrupted job(s) settled as failed")
            }
        } catch {
            AppLog.shared.error("jobs", "could not settle interrupted jobs: \(error)")
        }
    }

    /// Whether a queued row of this kind can run.
    func handles(kind: String) -> Bool { jobTypes[kind] != nil }

    /// Make a job kind runnable; tests use it for their own kinds. The
    /// app never does: its kinds come from `JobCatalog`. Registering
    /// twice replaces.
    func register(_ type: any Job.Type) {
        jobTypes[type.kind] = type
    }

    /// Persist a new queued job and return its record.
    public func enqueue(_ type: any Job.Type, payload: Data? = nil) throws -> JobRecord {
        let record = newRecord(kind: type.kind, payload: payload)
        try library.writer.write { try record.insert($0) }
        return record
    }

    /// A queue-jumping kind starts at `JobRecord.queueJumpPriority`, one
    /// fixed number, so imports keep their own order among themselves.
    private func newRecord(kind: String, payload: Data?) -> JobRecord {
        var record = JobRecord(kind: kind, payload: payload)
        if jobTypes[kind]?.jumpsQueue == true { record.priority = JobRecord.queueJumpPriority }
        return record
    }

    /// Whether a queue-jumping job is waiting for the one running. A
    /// queue jumper itself never steps aside: imports keep their order.
    private func isQueueJumperWaiting(for kind: String) throws -> Bool {
        guard jobTypes[kind]?.jumpsQueue != true else { return false }
        let jumpers = jobTypes.filter { $0.value.jumpsQueue }.map(\.key)
        guard !jumpers.isEmpty else { return false }
        return try library.writer.read { db in
            try JobRecord
                .filter(Column("state") == JobState.queued.rawValue && jumpers.contains(Column("kind")))
                .fetchCount(db) > 0
        }
    }

    /// Push a queued job to the front of this library's lane.
    ///
    /// It **reorders; it never interrupts** — the runner is serialized on
    /// purpose and a job that is already writing finishes. The new
    /// priority is one above the current maximum among queued rows
    /// rather than a fixed number, so two Run nexts in a row keep their
    /// relative order.
    @discardableResult
    public func runNext(_ jobID: UUID) throws -> Bool {
        try library.writer.write { db in
            guard let record = try JobRecord.fetchOne(db, key: jobID),
                  record.state == .queued
            else { return false }
            let top = try Int.fetchOne(
                db,
                sql: "SELECT COALESCE(MAX(priority), 0) FROM job WHERE state = ?",
                arguments: [JobState.queued.rawValue]) ?? 0
            try db.execute(
                sql: "UPDATE job SET priority = ? WHERE id = ?",
                arguments: [top + 1, jobID])
            return true
        }
    }

    /// Re-enqueue a finished job's kind and payload as a NEW record.
    ///
    /// Retrying must not rewrite history: the failure stays in the list
    /// with its error, and the retry is its own row.
    @discardableResult
    public func retry(_ jobID: UUID) throws -> JobRecord? {
        guard let original = try library.writer.read({ try JobRecord.fetchOne($0, key: jobID) })
        else { return nil }
        let record = newRecord(kind: original.kind, payload: original.payload)
        try library.writer.write { try record.insert($0) }
        return record
    }

    /// Drop the finished-and-uninteresting rows: succeeded and cancelled.
    /// **Failed rows survive** — their evidence is the entire point of
    /// keeping them, until `deleteFailed()` is asked for by name.
    @discardableResult
    public func deleteFinished() throws -> Int {
        try library.writer.write { db in
            try db.execute(
                sql: "DELETE FROM job WHERE state IN (?, ?)",
                arguments: [JobState.succeeded.rawValue, JobState.cancelled.rawValue])
            return db.changesCount
        }
    }

    /// Drop the failed rows, with their errors: the ones the person has
    /// read and is done with. A retry is a row of its own, so one that is
    /// waiting or running is not touched.
    @discardableResult
    public func deleteFailed() throws -> Int {
        try library.writer.write { db in
            try db.execute(
                sql: "DELETE FROM job WHERE state = ?", arguments: [JobState.failed.rawValue])
            return db.changesCount
        }
    }

    /// Enqueue unless a job of this kind is already queued or running —
    /// the signal-driven pattern: signals arrive freely, work never
    /// duplicates. Returns nil when a pending job made this a no-op.
    @discardableResult
    public func enqueueUnlessPending(_ type: any Job.Type, payload: Data? = nil) throws -> JobRecord? {
        let pending = try library.writer.read { db in
            try JobRecord
                .filter(sql: "kind = ? AND state IN ('queued','running')", arguments: [type.kind])
                .fetchCount(db)
        }
        guard pending == 0 else { return nil }
        return try enqueue(type, payload: payload)
    }

    /// Ask a queued or running job to stop. A queued job is cancelled at
    /// once — it used to be only marked, and stayed "queued" until a drain
    /// reached it, behind a sweep possibly days later, while the dashboard
    /// said it was gone. A running job stops at its next cooperative check.
    public func requestCancel(_ jobID: UUID) {
        // One statement, so a job cannot start between the look and the
        // write; and the drain runs on this actor, so it cannot be holding
        // this row between choosing it and starting it.
        let settledKind = try? library.writer.write { db -> String? in
            try db.execute(
                sql: "UPDATE job SET state = ?, finishedAt = ? WHERE id = ? AND state = ?",
                arguments: [JobState.cancelled.rawValue, Date(), jobID, JobState.queued.rawValue])
            guard db.changesCount > 0 else { return nil }
            return try String.fetchOne(db, sql: "SELECT kind FROM job WHERE id = ?", arguments: [jobID])
        }
        if let kind = settledKind ?? nil {
            AppLog.shared.info("jobs", "\(kind): cancelled before start")
        } else {
            cancelRequested.insert(jobID)
        }
    }

    /// Pause is not cancel: no new job starts while paused, the one
    /// already running finishes, queued jobs wait, and enqueues still
    /// land. Session-only — resuming needs a runPending() kick to drain
    /// what accumulated.
    ///
    /// Read without waiting for the runner: it can be holding out for its
    /// turn to write, and a window asking only this waited with it.
    public nonisolated var isPaused: Bool { pause.isOn }

    private let pause: PauseSwitch

    public func setPaused(_ paused: Bool) {
        pause.set(paused)
    }

    private final class PauseSwitch: @unchecked Sendable {
        private let lock = NSLock()
        private var on: Bool
        init(_ on: Bool) { self.on = on }
        var isOn: Bool { lock.withLock { on } }
        func set(_ on: Bool) { lock.withLock { self.on = on } }
    }

    /// Drain the queue: run every queued job, oldest first, serially.
    /// Returns the ids the drain settled, in order; stops early when
    /// paused.
    ///
    /// There is one drain at a time. An actor is reentrant: while a drain
    /// is suspended inside a job, a second call gets in — and every
    /// window and panel calls this. A second loop would start the next
    /// queued job beside the running one, so a caller that arrives
    /// mid-drain joins the drain in flight instead. It returns when that
    /// drain does, which is after anything the caller queued has run:
    /// the loop looks for the next job again after every job.
    @discardableResult
    public func runPending() async throws -> [UUID] {
        if let drain { return try await drain.value }
        let task = Task { try await self.drainQueue() }
        drain = task
        return try await task.value
    }

    private var drain: Task<[UUID], any Error>?

    /// Start the queue draining and return at once — for a caller that
    /// has only queued work and should say so now, rather than after
    /// every job ahead of its own has finished. Joins a drain in flight.
    /// Nobody awaits this drain, so a queue it cannot read is logged
    /// rather than lost.
    public func startDraining() {
        guard drain == nil else { return }
        drain = Task {
            do {
                return try await self.drainQueue()
            } catch {
                AppLog.shared.error("jobs", "The job queue stopped: \(error)")
                throw error
            }
        }
    }

    /// Start the queue and wait for these jobs — not the whole queue —
    /// to settle. For a caller that shows its own work in progress: one
    /// that waited for `runPending` also waited for every job queued after
    /// its own. (Jobs queued before it still run first; `runNext` moves a
    /// job somebody is waiting on to the front.) Observed, not polled. On
    /// a paused runner it waits until Resume, as the jobs do. A cancelled
    /// wait throws rather than reporting the jobs settled.
    public func waitUntilSettled(_ jobIDs: [UUID]) async throws {
        guard !jobIDs.isEmpty else { return }
        try await waitUntilNonePending(JobRecord.filter(jobIDs.contains(Column("id"))))
    }

    /// The same, for a request `enqueueUnlessPending` folded into one
    /// already queued: it has no job of its own, so it waits for the
    /// kind's pending job instead.
    public func waitUntilNonePending(of kind: String) async throws {
        try await waitUntilNonePending(JobRecord.filter(Column("kind") == kind))
    }

    private func waitUntilNonePending(_ jobs: QueryInterfaceRequest<JobRecord>) async throws {
        startDraining()
        let pending = [JobState.queued.rawValue, JobState.running.rawValue]
        let counts = ValueObservation
            .tracking { try jobs.filter(pending.contains(Column("state"))).fetchCount($0) }
            .removeDuplicates()
            .values(in: library.writer)
        for try await count in counts where count == 0 { return }
        // The observation ends quietly when the task is cancelled; that
        // is not the jobs settling.
        try Task.checkCancellation()
    }

    private func drainQueue() async throws -> [UUID] {
        // Cleared in the same actor turn that finds the queue empty, so
        // a caller either joins a loop that will look again or starts
        // its own — never neither.
        defer { drain = nil }
        var settled: [UUID] = []
        while !isPaused, let next = try nextQueued() {
            // One that stepped aside is queued again, not settled: it is
            // reached again behind the import it made way for.
            if await run(next) { settled.append(next.id) }
        }
        return settled
    }

    // MARK: - Internals

    // Highest priority first, then createdAt with rowid as the tiebreak:
    // several jobs can share a millisecond timestamp, and rowid preserves
    // insertion order. Priority is what "Run next" writes; it decides
    // what starts NEXT and never what stops.
    private func nextQueued() throws -> JobRecord? {
        try library.writer.read { db in
            try JobRecord
                .filter(sql: "state = ?", arguments: [JobState.queued.rawValue])
                .order(sql: "priority DESC, createdAt, rowid")
                .fetchOne(db)
        }
    }

    /// Runs one job. False when it stepped aside for an import and is
    /// queued again; true when it settled, however it settled.
    @discardableResult
    private func run(_ record: JobRecord) async -> Bool {
        // A queued job is cancelled by `requestCancel` itself; this is the
        // fallback for when that write failed and only the mark was left.
        if cancelRequested.remove(record.id) != nil {
            AppLog.shared.info("jobs", "\(record.kind): cancelled before start")
            try? transition(record.id) { row in
                row.state = .cancelled
                row.finishedAt = Date()
            }
            return true
        }

        guard let type = jobTypes[record.kind] else {
            AppLog.shared.error("jobs", "\(record.kind): no registered job type")
            try? transition(record.id) { row in
                row.state = .failed
                row.error = UnknownJobKindError(kind: record.kind).description
                row.finishedAt = Date()
            }
            return true
        }

        do {
            try transition(record.id) { row in
                row.state = .running
                row.startedAt = Date()
            }

            let jobID = record.id
            let context = JobContext(
                library: library,
                jobID: jobID,
                progressHandler: { [weak self] current, total in
                    try? await self?.recordProgress(jobID: jobID, current: current, total: total)
                },
                cancellationCheck: { [weak self] in
                    await self?.isCancelRequested(jobID) ?? true
                },
                summaryHandler: { [weak self] text in
                    try? await self?.recordSummary(jobID: jobID, text: text)
                },
                waitingCheck: { [weak self, kind = record.kind] in
                    guard let self else { return false }
                    return (try? await self.isQueueJumperWaiting(for: kind)) ?? false
                },
                enqueueHandler: { [weak self] type, payload in
                    _ = try await self?.enqueue(type, payload: payload)
                }
            )

            AppLog.shared.info("jobs", "\(record.kind): started")
            let job = try type.init(payload: record.payload)
            do {
                try await job.run(context)
                let summary = try? await library.read { db -> String? in
                    try String.fetchOne(
                        db, sql: "SELECT summary FROM job WHERE id = ?", arguments: [jobID])
                }
                AppLog.shared.info(
                    "jobs", "\(record.kind): succeeded\(summary.map { " — \($0)" } ?? "")")
                try transition(jobID) { row in
                    row.state = .succeeded
                    row.finishedAt = Date()
                }
            } catch is CancellationError {
                cancelRequested.remove(jobID)
                AppLog.shared.info("jobs", "\(record.kind): cancelled")
                try transition(jobID) { row in
                    row.state = .cancelled
                    row.finishedAt = Date()
                }
                await job.cancelled(context)
            } catch is SteppingAside {
                // Back in the queue, as it was before it started; what it
                // finished stays finished, and the rest is its next run.
                AppLog.shared.info("jobs", "\(record.kind): stepped aside for an import")
                try transition(jobID) { row in
                    row.state = .queued
                    row.startedAt = nil
                }
                return false
            }
        } catch {
            AppLog.shared.error("jobs", "\(record.kind): failed — \(error)")
            try? transition(record.id) { row in
                row.state = .failed
                row.error = String(describing: error)
                row.finishedAt = Date()
            }
        }
        return true
    }

    private func isCancelRequested(_ jobID: UUID) -> Bool {
        cancelRequested.contains(jobID)
    }

    private func recordSummary(jobID: UUID, text: String) throws {
        try library.writer.write { db in
            try db.execute(
                sql: "UPDATE job SET summary = ? WHERE id = ?",
                arguments: [text, jobID])
        }
    }

    private func recordProgress(jobID: UUID, current: Int, total: Int?) throws {
        try library.writer.write { db in
            try db.execute(
                sql: "UPDATE job SET progressCurrent = ?, progressTotal = ? WHERE id = ?",
                arguments: [current, total, jobID])
        }
    }

    private func transition(_ jobID: UUID, _ mutate: (inout JobRecord) -> Void) throws {
        try library.writer.write { db in
            guard var row = try JobRecord.fetchOne(db, key: jobID) else { return }
            mutate(&row)
            try row.update(db)
        }
    }
}
