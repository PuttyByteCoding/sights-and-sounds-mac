import Foundation
import Observation
import SightsAndSoundsKit

/// The imports asked for in one library this session, in the order they
/// were asked for.
///
/// The Import window held one run at a time and kept Import off until it
/// was over, so twenty folders that each want their own tags were twenty
/// waits. Each press is an entry here now, with its own files and tags,
/// and the next can be pressed at once. The app owns the queue, not the
/// window: closing the window stops nothing, and opening it again finds
/// the list as it is.
///
/// A file in an entry that has not settled is claimed, and is not
/// offered again: that is what used to need Import switched off.
@Observable @MainActor
final class ImportQueue {
    struct Entry: Identifiable {
        let id = UUID()
        let sourceID: UUID
        let title: String
        let paths: Set<String>
        let staging: ImportStaging?
        let run: ImportRun
        /// Nil until it settles.
        fileprivate(set) var outcome: ImportRun.Outcome?
        fileprivate(set) var settledAt: Date?

        var isActive: Bool { outcome == nil }
        /// Every file it was given is in the library, or was already.
        var landed: Bool { outcome.map { !$0.cancelled && $0.failures.isEmpty } ?? false }
    }

    private(set) var entries: [Entry] = []

    /// Called as each import settles: new files want thumbnails.
    private let onSettled: @MainActor () -> Void

    init(onSettled: @escaping @MainActor () -> Void = {}) {
        self.onSettled = onSettled
    }

    var active: [Entry] { entries.filter(\.isActive) }

    /// The entries that have settled; a window watches this to bring its
    /// scan up to date.
    var settledIDs: [UUID] { entries.filter { !$0.isActive }.map(\.id) }

    func entry(_ id: UUID) -> Entry? { entries.first { $0.id == id } }

    /// Files of a source that an import still to finish will bring in.
    func claimedPaths(of sourceID: UUID) -> Set<String> {
        entries.reduce(into: []) { claimed, entry in
            if entry.isActive, entry.sourceID == sourceID { claimed.formUnion(entry.paths) }
        }
    }

    /// Files of a source that landed after a moment: a scan begun then
    /// may have read the library before they were in it.
    func landedPaths(of sourceID: UUID, since: Date) -> Set<String> {
        entries.reduce(into: []) { landed, entry in
            if entry.landed, entry.sourceID == sourceID, let at = entry.settledAt, at >= since {
                landed.formUnion(entry.paths)
            }
        }
    }

    /// Adds an import. Files already claimed are left out; nil when that
    /// leaves nothing to do.
    @discardableResult
    func add(
        sourceID: UUID, title: String, paths: Set<String>, staging: ImportStaging?,
        run: ImportRun
    ) -> Entry.ID? {
        let taken = Set(claimedPaths(of: sourceID).map { $0.lowercased() })
        let wanted = paths.filter { !taken.contains($0.lowercased()) }
        guard !wanted.isEmpty else { return nil }
        let entry = Entry(sourceID: sourceID, title: title, paths: wanted, staging: staging, run: run)
        let ahead = entries.last { $0.isActive }?.run
        entries.append(entry)
        let id = entry.id
        run.start(sourceID: sourceID, preparing: {
            // The library runs its jobs in the order they were queued;
            // two presses close together must not change places.
            await ahead?.untilQueued()
            return [ImportRun.Group(paths: wanted.sorted(), staging: staging)]
        }) { [weak self] outcome in
            self?.settle(id, outcome)
        }
        return id
    }

    /// Stops one import between files. The others go on.
    func cancel(_ id: UUID) {
        guard let entry = entry(id), entry.isActive else { return }
        entry.run.cancel()
    }

    /// An import that failed or was stopped, asked for again with the
    /// files and tags it had. What it did bring in is skipped as known.
    @discardableResult
    func retry(_ id: UUID, run: ImportRun) -> Entry.ID? {
        guard let old = entry(id), !old.isActive, !old.landed else { return nil }
        entries.removeAll { $0.id == id }
        return add(
            sourceID: old.sourceID, title: old.title, paths: old.paths, staging: old.staging, run: run)
    }

    func clearSettled() {
        entries.removeAll { !$0.isActive }
    }

    private func settle(_ id: UUID, _ outcome: ImportRun.Outcome) {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
        entries[index].outcome = outcome
        entries[index].settledAt = Date()
        onSettled()
    }

    /// What to call an import in the list: its folders, the first by name
    /// and the rest by number.
    static func title(for paths: Set<String>, sourceName: String) -> String {
        let folders = Set(paths.map(MediaPath.folder(of:)))
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        guard let first = folders.first else { return sourceName }
        let name = first.isEmpty ? sourceName : first
        return folders.count > 1 ? "\(name) and \(folders.count - 1) more" : name
    }
}

extension ImportRun.Outcome {
    /// One line for the list: what went in, and what stopped the rest.
    var line: String {
        var parts = ["\(tally.inserted) added"]
        if tally.skipped > 0 { parts.append("\(tally.skipped) already in library") }
        if cancelled { parts.append("stopped before the rest") }
        parts += failures.map { "failed: \($0)" }
        return parts.joined(separator: " · ")
    }
}
