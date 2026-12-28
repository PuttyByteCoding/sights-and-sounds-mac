import Foundation
import SightsAndSoundsKit
import Testing

@testable import SightsAndSoundsApp

/// Twenty folders, each with its own tags, used to be twenty waits: the
/// Import window ran one import at a time and kept Import off until it
/// was done.
@Suite @MainActor struct ImportQueueTests {
    @MainActor struct Fixture {
        let library: LibraryDatabase
        let source: Source
        let service: LocalLibraryService
        let root: URL

        init(files: [String], paused: Bool = false) async throws {
            root = FileManager.default.temporaryDirectory
                .appendingPathComponent("import-queue-\(UUID().uuidString)", isDirectory: true)
            for path in files {
                try DemoMediaFactory.writeAudio(to: root.appendingPathComponent(path), seconds: 1)
            }
            library = try LibraryDatabase.openInMemory()
            try library.ensureInfo(name: "ImportQueue")
            let made = Source(name: "Here", rootPath: root.path)
            source = made
            try await library.writer.write { try made.insert($0) }
            service = LocalLibraryService(
                library: library, runner: JobRunner(library: library, paused: paused))
        }

        func run() -> ImportRun {
            let run = ImportRun(service: service)
            run.pollInterval = .milliseconds(10)
            return run
        }

        func tearDown() { try? FileManager.default.removeItem(at: root) }

        func jobs() async throws -> [JobRecord] {
            try await library.writer.read {
                try JobRecord.fetchAll($0).filter { $0.kind == ImportJob.kind }
                    .sorted { $0.createdAt < $1.createdAt }
            }
        }
    }

    private func wait(_ what: String, _ condition: @MainActor () -> Bool) async throws {
        for _ in 0..<2000 where !condition() { try await Task.sleep(for: .milliseconds(10)) }
        try #require(condition(), "\(what): never happened")
    }

    /// The point of it: the second is pressed while the first still runs,
    /// and each file gets its own import's tags.
    @Test(.timeLimit(.minutes(1)))
    func eachImportKeepsItsOwnTags() async throws {
        let f = try await Fixture(files: ["one/a.m4a", "two/b.m4a"])
        defer { f.tearDown() }
        let band = TagCategory(name: "Band")
        try await f.library.writer.write { try band.insert($0) }
        let alpha = try await f.service.ensureTag(named: "Alpha", inCategory: band.id)
        let beta = try await f.service.ensureTag(named: "Beta", inCategory: band.id)
        var settled = 0
        let queue = ImportQueue { settled += 1 }

        queue.add(
            sourceID: f.source.id, title: "one", paths: ["one/a.m4a"],
            staging: StagingDraft(tagIDs: [alpha.id]).payload, run: f.run())
        queue.add(
            sourceID: f.source.id, title: "two", paths: ["two/b.m4a"],
            staging: StagingDraft(tagIDs: [beta.id]).payload, run: f.run())
        #expect(queue.active.count == 2)
        try await wait("both imports") { queue.active.isEmpty }

        #expect(settled == 2)
        #expect(queue.entries.allSatisfy { $0.landed && $0.outcome?.tally.inserted == 1 })
        let items = try await f.library.writer.read { try MediaItem.fetchAll($0) }
        var tags: [String: [String]] = [:]
        for item in items {
            tags[item.relativePath] = try await f.service.itemTags(itemID: item.id).flatMap(\.tags).map(\.name)
        }
        #expect(tags == ["one/a.m4a": ["Alpha"], "two/b.m4a": ["Beta"]])
    }

    @Test(.timeLimit(.minutes(1)))
    func importsAreQueuedInTheOrderTheyWereAsked() async throws {
        let f = try await Fixture(files: [], paused: true)
        defer { f.tearDown() }
        let queue = ImportQueue()
        for index in 0..<6 {
            queue.add(
                sourceID: f.source.id, title: "\(index)", paths: ["\(index)/a.m4a"], staging: nil, run: f.run())
        }
        try await wait("all queued") { queue.entries.allSatisfy { $0.run.running != nil } }
        let order = try await f.jobs().map(\.id)
        #expect(order == queue.entries.map { $0.run.running?.id })
        for entry in queue.entries { queue.cancel(entry.id) }
        try await wait("all cancelled") { queue.active.isEmpty }
    }

    /// The same files cannot be asked for twice, whatever case they are
    /// spelled in; that is what switching Import off was for.
    @Test(.timeLimit(.minutes(1)))
    func aClaimedFileIsNotImportedTwice() async throws {
        let f = try await Fixture(files: [], paused: true)
        defer { f.tearDown() }
        let queue = ImportQueue()
        let first = try #require(queue.add(
            sourceID: f.source.id, title: "one", paths: ["one/a.m4a"], staging: nil, run: f.run()))
        #expect(queue.add(
            sourceID: f.source.id, title: "again", paths: ["ONE/a.m4a"], staging: nil, run: f.run()) == nil)
        let second = try #require(queue.add(
            sourceID: f.source.id, title: "both", paths: ["one/a.m4a", "two/b.m4a"], staging: nil, run: f.run()))
        #expect(queue.entry(second)?.paths == ["two/b.m4a"])
        #expect(queue.claimedPaths(of: f.source.id) == ["one/a.m4a", "two/b.m4a"])
        #expect(queue.claimedPaths(of: UUID()).isEmpty)

        // Cancelled: its files are on offer again, and the other goes on.
        queue.cancel(first)
        try await wait("the cancel") { queue.entry(first)?.isActive == false }
        #expect(queue.entry(first)?.outcome?.cancelled == true)
        #expect(queue.entry(first)?.landed == false)
        #expect(queue.claimedPaths(of: f.source.id) == ["two/b.m4a"])
        #expect(queue.entry(second)?.isActive == true)
        queue.cancel(second)
        try await wait("the second cancel") { queue.active.isEmpty }
    }

    @Test(.timeLimit(.minutes(1)))
    func aFailedImportGivesItsFilesBackAndTheNextStillRuns() async throws {
        let f = try await Fixture(files: ["two/b.m4a"])
        defer { f.tearDown() }
        let gone = Source(name: "Gone", rootPath: "/tmp/sas-import-queue-gone-\(UUID().uuidString)")
        try await f.library.writer.write { try gone.insert($0) }
        let queue = ImportQueue()
        let bad = try #require(queue.add(
            sourceID: gone.id, title: "gone", paths: ["a.m4a"], staging: nil, run: f.run()))
        let good = try #require(queue.add(
            sourceID: f.source.id, title: "two", paths: ["two/b.m4a"], staging: nil, run: f.run()))
        try await wait("both") { queue.active.isEmpty }
        #expect(queue.entry(bad)?.outcome?.failures.count == 1)
        #expect(queue.claimedPaths(of: gone.id).isEmpty)
        #expect(queue.landedPaths(of: gone.id, since: .distantPast).isEmpty)
        #expect(queue.entry(good)?.landed == true)
        #expect(queue.landedPaths(of: f.source.id, since: .distantPast) == ["two/b.m4a"])
        #expect(queue.landedPaths(of: f.source.id, since: .distantFuture).isEmpty)
        queue.clearSettled()
        #expect(queue.entries.isEmpty)
    }

    /// The tags typed for a folder are not lost with the import.
    @Test(.timeLimit(.minutes(1)))
    func aStoppedImportCanBeAskedForAgainWithItsTags() async throws {
        let f = try await Fixture(files: [], paused: true)
        defer { f.tearDown() }
        let queue = ImportQueue()
        let staging = StagingDraft(marksFavorite: true).payload
        let id = try #require(queue.add(
            sourceID: f.source.id, title: "one", paths: ["one/a.m4a"], staging: staging, run: f.run()))
        #expect(queue.retry(id, run: f.run()) == nil, "it has not stopped yet")
        queue.cancel(id)
        try await wait("the cancel") { queue.active.isEmpty }
        let again = try #require(queue.retry(id, run: f.run()))
        #expect(queue.entries.map(\.id) == [again])
        #expect(queue.entry(again)?.paths == ["one/a.m4a"])
        #expect(queue.entry(again)?.staging == staging)
        queue.cancel(again)
        try await wait("the second cancel") { queue.active.isEmpty }
    }

    @Test func aSettledImportSaysWhatHappened() {
        var outcome = ImportRun.Outcome(tally: .init(inserted: 12, skipped: 0))
        #expect(outcome.line == "12 added")
        outcome.tally.skipped = 3
        outcome.cancelled = true
        #expect(outcome.line == "12 added · 3 already in library · stopped before the rest")
        #expect(ImportRun.Outcome(failures: ["offline"]).line == "0 added · failed: offline")
    }

    @Test func anImportIsNamedByItsFolders() {
        #expect(ImportQueue.title(for: ["set/a.m4a", "set/b.m4a"], sourceName: "Here") == "set")
        #expect(ImportQueue.title(for: ["b/a.m4a", "a/b.m4a", "c/x.m4a"], sourceName: "Here") == "a and 2 more")
        #expect(ImportQueue.title(for: ["a.m4a"], sourceName: "Here") == "Here")
    }

    /// A folder with nothing left to offer leaves the scope at the press,
    /// so the next can be ticked at once.
    @Test func aScanWithClaimedFilesOffersTheRest() {
        var selection = ImportFolderSelection()
        let scan = ScanOutcome(candidates: ["one", "two"].map {
            ScanCandidate(
                relativePath: "\($0)/a.m4a", folderPath: $0, fileName: "a.m4a", fileExtension: "m4a",
                kind: .audio, fileSize: 1, isKnown: false, isRemoved: false)
        }, skippedByExtension: [:], scannedAt: Date())
        selection.click("one", in: scan)
        let shown = scan.markingKnown(["one/a.m4a"])
        selection.afterImport(["one/a.m4a"], updated: shown)
        #expect(selection.paths.isEmpty && selection.checked.isEmpty)
        #expect(shown.newPaths(under: "two") == ["two/a.m4a"])
    }
}
