import Foundation
import GRDB

/// A kind of thing a window might be showing. The hub reports changes in
/// these terms rather than in tables, so a subscriber asks "did anything
/// I draw change?" without knowing the schema.
public enum LibraryChangeDomain: String, Sendable, Hashable, CaseIterable {
    /// Items appearing, leaving, or changing in a way a listing shows.
    case items
    /// Which tags and field values items carry.
    case tagging
    /// Categories, tags, aliases, fields, key bindings.
    case vocabulary
    case sources
    case savedFilters
    /// Per-item extras: blocks, tag snapshots, recognised text.
    case itemDetails
    /// What the File Origin sweep concluded about files.
    case origins

    var tables: [String] {
        switch self {
        case .items: ["mediaItem", "textFileState"]
        case .tagging: ["mediaItemTag", "mediaItemFieldValue"]
        case .vocabulary: ["tagCategory", "tag", "tagAlias", "fieldDefinition", "tagKeyBinding"]
        case .sources: ["source"]
        case .savedFilters: ["savedFilter"]
        case .itemDetails: ["videoBlock", "embeddedTagSnapshot", "ocrTextLine"]
        case .origins: ["mediaSignalInference"]
        }
    }
}

/// Says what changed in a library, to anyone who asked, whoever wrote it.
///
/// Nothing in the app used to say "this data changed": a window heard
/// about a change only if it made it, or if another browse window
/// happened to refresh. The player's edits, a view's direct writes and a
/// background import were all invisible to everyone else. The database
/// knows, per committed transaction, what was written; this turns that
/// into domains and delivers them. No write site has to do anything,
/// including the ones that do not exist yet.
///
/// See docs/superpowers/specs/2026-09-20-library-change-hub-design.md.
/// One coalesced delivery.
public struct LibraryChange: Sendable {
    public let domains: Set<LibraryChangeDomain>
    /// When the newest commit in this delivery landed. A refresh that
    /// BEGAN after this has already read everything the delivery is
    /// about, which is how a window avoids refreshing twice for its own
    /// write.
    public let lastCommitAt: ContinuousClock.Instant

    /// For a change heard about from somewhere other than this library's
    /// own hub: a library another Mac holds says which domains changed,
    /// and when is when the word arrived.
    public init(domains: Set<LibraryChangeDomain>, lastCommitAt: ContinuousClock.Instant = .now) {
        self.domains = domains
        self.lastCommitAt = lastCommitAt
    }
}

public final class LibraryChangeHub: Sendable {
    public typealias Handler = @Sendable (LibraryChange) -> Void

    /// `mediaItem` columns that are written constantly and that no
    /// listing shows: the hash sweep's, and the player's progress. Every
    /// OTHER column is observed, so a column a later migration adds counts
    /// by default.
    static let unlistedItemColumns: Set<String> = [
        "contentHash", "resumePositionSeconds", "lastWatchedAt", "watchCount",
    ]

    /// The first change after a quiet spell is delivered at once, so a
    /// single edit shows immediately. It opens a window this long;
    /// whatever else commits inside it is delivered together when it
    /// closes, which opens the next. A burst of thousands of commits is
    /// therefore one immediate delivery and then at most ten a second.
    static let coalescingWindow: DispatchTimeInterval = .milliseconds(100)

    private struct State {
        var handlers: [UUID: Handler] = [:]
        var pending: Set<LibraryChangeDomain> = []
        var lastCommitAt = ContinuousClock.now
        /// A coalescing window is open: changes wait for it to close.
        var windowOpen = false
        var observations: [AnyDatabaseCancellable] = []
    }

    private let state = LockedState(State())
    private let delivery = DispatchQueue(label: "sas.library-change-hub")

    init(writer: any DatabaseWriter) {
        var observations: [AnyDatabaseCancellable] = []
        for domain in LibraryChangeDomain.allCases {
            guard let regions = try? writer.read({ try Self.regions(for: domain, $0) }),
                  !regions.isEmpty
            else { continue }
            let observation = DatabaseRegionObservation(tracking: regions)
            observations.append(observation.start(in: writer, onError: { error in
                AppLog.shared.error("changes", "stopped observing \(domain.rawValue): \(error)")
            }, onChange: { [weak self] _ in
                self?.note(domain)
            }))
        }
        state.withLock { $0.observations = observations }
    }

    /// What to track for a domain. Tables that do not exist (a library
    /// stopped at an older schema, in a migration test) are skipped.
    private static func regions(
        for domain: LibraryChangeDomain, _ db: Database
    ) throws -> [any DatabaseRegionConvertible] {
        var regions: [any DatabaseRegionConvertible] = []
        for table in domain.tables where try db.tableExists(table) {
            guard table == "mediaItem" else {
                regions.append(Table(table))
                continue
            }
            let listed = try db.columns(in: table).map(\.name)
                .filter { !unlistedItemColumns.contains($0) }
            let columnList = listed.map { "\"\($0)\"" }.joined(separator: ", ")
            regions.append(SQLRequest<Row>(sql: "SELECT \(columnList) FROM mediaItem"))
        }
        return regions
    }

    /// Hear about changes until the returned subscription is cancelled or
    /// released. Deliveries are coalesced and arrive on a background
    /// queue; hop to your own actor.
    public func subscribe(_ handler: @escaping Handler) -> Subscription {
        let id = UUID()
        state.withLock { $0.handlers[id] = handler }
        return Subscription { [weak self] in
            self?.state.withLock { $0.handlers[id] = nil }
        }
    }

    /// For a change the tables do not say: a column left unobserved on
    /// purpose, now worth hearing about.
    func announce(_ domain: LibraryChangeDomain) { note(domain) }

    private func note(_ domain: LibraryChangeDomain) {
        let opensWindow = state.withLock { state -> Bool in
            state.pending.insert(domain)
            state.lastCommitAt = .now
            guard !state.windowOpen else { return false }
            state.windowOpen = true
            return true
        }
        guard opensWindow else { return }
        // Asynchronously: this runs inside the writer's queue, and a
        // handler must never run there.
        delivery.async { [weak self] in self?.deliverPending() }
        delivery.asyncAfter(deadline: .now() + Self.coalescingWindow) { [weak self] in
            self?.closeWindow()
        }
    }

    /// The window has run its time. If anything committed inside it,
    /// deliver that and keep the window open for another spell; if not,
    /// the next change is a first change again.
    private func closeWindow() {
        let more = state.withLock { state -> Bool in
            if state.pending.isEmpty {
                state.windowOpen = false
                return false
            }
            return true
        }
        guard more else { return }
        deliverPending()
        delivery.asyncAfter(deadline: .now() + Self.coalescingWindow) { [weak self] in
            self?.closeWindow()
        }
    }

    private func deliverPending() {
        let (change, handlers) = state.withLock { state -> (LibraryChange, [Handler]) in
            defer { state.pending = [] }
            return (
                LibraryChange(domains: state.pending, lastCommitAt: state.lastCommitAt),
                Array(state.handlers.values))
        }
        guard !change.domains.isEmpty else { return }
        for handler in handlers { handler(change) }
    }

    /// Ends when cancelled, and when released.
    public final class Subscription: Sendable {
        private let onCancel: @Sendable () -> Void
        init(onCancel: @escaping @Sendable () -> Void) { self.onCancel = onCancel }
        public func cancel() { onCancel() }
        deinit { onCancel() }
    }
}

/// A value behind a lock. (`OSAllocatedUnfairLock` would do, but its
/// closure-only API does not let a lock be held across the `defer` above
/// any more clearly than this.)
final class LockedState<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value
    init(_ value: Value) { self.value = value }
    func withLock<T>(_ body: (inout Value) -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body(&value)
    }
}
