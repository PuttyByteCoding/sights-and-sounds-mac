import Foundation
import GRDB
import Testing

@testable import SightsAndSoundsKit

/// Duplicate detection is gone, and what it stored with it. MD5 hashing
/// stays as a choice each library makes: off unless it is turned on, and
/// with it off nothing reads a whole file to hash it.
@Suite struct DuplicateDetectionRemovedTests {
    struct Fixture {
        let root: URL
        let library: LibraryDatabase
        let runner: JobRunner
        let service: LocalLibraryService
        let source: Source

        init(usesMD5: Bool) async throws {
            root = FileManager.default.temporaryDirectory
                .appendingPathComponent("sas-md5-\(UUID().uuidString)", isDirectory: true)
            for name in ["a", "b"] {
                try DemoMediaFactory.writeAudio(
                    to: root.appendingPathComponent("set/\(name).m4a"), seconds: 1, variant: 1)
            }
            library = try LibraryDatabase.openInMemory()
            try library.ensureInfo(name: "MD5")
            source = Source(name: "Root", rootPath: root.path)
            try await library.writer.write { [source] in try source.insert($0) }
            runner = JobRunner(library: library, paused: true)
            service = LocalLibraryService(library: library, runner: runner)
            if usesMD5 { try await service.setUsesMD5(true) }
        }

        func kinds() throws -> [String] {
            try library.writer.read { try JobRecord.fetchAll($0) }.map(\.kind).sorted()
        }

        func hashed() throws -> Int {
            try library.writer.read {
                try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM mediaItem WHERE contentHash IS NOT NULL") ?? 0
            }
        }

        func tearDown() { try? FileManager.default.removeItem(at: root) }
    }

    // MARK: - The migration

    @Test func theStoredFingerprintsAndPairsGoAndWhatPeopleMarkedStays() throws {
        let queue = try DatabaseQueue()
        try LibraryDatabase.migrator.migrate(queue, upTo: "removedItems")
        let source = UUID(), a = UUID(), b = UUID()
        try queue.write { db in
            try db.execute(
                sql: "INSERT INTO source (id, name, rootPath, kind, enabled) VALUES (?, 'S', '/nowhere', 'local', 1)",
                arguments: [source])
            for (id, name) in [(a, "a.mp4"), (b, "b.mp4")] {
                try MediaItem(
                    id: id, sourceID: source, kind: .video, relativePath: name,
                    contentHash: "abc", markedForDeletion: id == b).insert(db)
            }
            for kind in ["duplicates.hashSweep", "fingerprints.capture", "duplicates.fingerprintSweep", "import.scan"] {
                try JobRecord(kind: kind).insert(db)
            }
            var finished = JobRecord(kind: "fingerprints.capture")
            finished.state = .succeeded
            try finished.insert(db)
        }
        try LibraryDatabase.migrator.migrate(queue)
        try queue.read { db in
            for table in ["duplicateCandidate", "audioFingerprint", "fingerprintFailure"] {
                #expect(try !db.tableExists(table), "\(table) is still there")
            }
            // A queued job of a kind that is gone would fail for want of
            // its type; it goes with the kind.
            // What already ran is history, and stays.
            let left = try JobRecord.fetchAll(db).map { "\($0.kind) \($0.state.rawValue)" }
            #expect(left.sorted() == ["fingerprints.capture succeeded", "import.scan queued"])
            let items = try MediaItem.order(sql: "relativePath").fetchAll(db)
            #expect(items.map(\.contentHash) == ["abc", "abc"])
            #expect(items.map(\.markedForDeletion) == [false, true])
        }
    }

    // MARK: - The setting

    @Test func itIsOffUntilTheLibraryTurnsItOn() async throws {
        let f = try await Fixture(usesMD5: false)
        defer { f.tearDown() }
        #expect(try await f.service.libraryInfo()?.usesMD5 == false)
        try await f.service.setUsesMD5(true)
        #expect(try await f.service.libraryInfo()?.usesMD5 == true)
        try await f.service.setUsesMD5(false)
        #expect(try await f.service.libraryInfo()?.usesMD5 == false)
    }

    /// A backup is read as it is, never migrated, so a library file from
    /// before the setting has no such column: it reads as off.
    @Test func aLibraryFileFromBeforeTheSettingStillReads() throws {
        let queue = try DatabaseQueue()
        try LibraryDatabase.migrator.migrate(queue, upTo: "removedItems")
        try queue.write { db in
            try db.execute(
                sql: "INSERT INTO libraryInfo (id, libraryID, name, createdAt) VALUES (1, ?, 'Old', ?)",
                arguments: [UUID(), Date()])
        }
        let info = try #require(try queue.read { try LibraryInfo.fetchOne($0) })
        #expect(info.name == "Old" && !info.usesMD5)
    }

    // MARK: - What it decides

    @Test func withItOffNothingQueuesAHash() async throws {
        let f = try await Fixture(usesMD5: false)
        defer { f.tearDown() }
        try await ImportJob.enqueue(on: f.runner, sourceID: f.source.id)
        await f.runner.setPaused(false)
        try await f.runner.runPending()
        await f.runner.setPaused(true)
        try await f.service.wakeWorkers()
        try await f.service.startSweep(.contentHash, after: .nothing)
        #expect(try !f.kinds().contains(ContentHashJob.kind))
        #expect(try f.hashed() == 0)
        #expect(try await f.service.sweepStatuses()[.contentHash] == nil)
    }

    @Test func withItOnAnImportHashesWhatItBroughtIn() async throws {
        let f = try await Fixture(usesMD5: true)
        defer { f.tearDown() }
        try await ImportJob.enqueue(on: f.runner, sourceID: f.source.id)
        await f.runner.setPaused(false)
        try await f.runner.runPending()
        #expect(try f.hashed() == 2)
        await f.runner.setPaused(true)
        try await f.service.wakeWorkers()
        #expect(try await f.service.jobQueue(kind: ContentHashJob.kind, startingQueue: false).pendingCount == 1)
    }

    /// Turned off with a sweep still waiting: the sweep reads nothing.
    @Test func aHashAlreadyQueuedDoesNothingOnceItIsOff() async throws {
        let f = try await Fixture(usesMD5: false)
        defer { f.tearDown() }
        try await ImportJob.enqueue(on: f.runner, sourceID: f.source.id)
        let hash = try await f.runner.enqueue(ContentHashJob.self)
        await f.runner.setPaused(false)
        try await f.runner.runPending()
        #expect(try await f.service.job(id: hash.id)?.state == .succeeded)
        #expect(try f.hashed() == 0)
    }

    // MARK: - Saved tile views

    /// A saved view that showed the duplicate badge loads without it,
    /// and keeps everything else it had.
    @Test func aSavedViewNamingTheBadgeStillLoads() throws {
        let saved = Data(#"{"showsPath": true, "showsDuplicate": true}"#.utf8)
        let grid = try JSONDecoder().decode(GridSettings.self, from: saved)
        #expect(grid.activeView.contains(.path))
    }
}

extension LibraryDatabase {
    /// Turn hashing on, for a test of what hashing does.
    func useMD5() throws {
        try writer.write { try $0.execute(sql: "UPDATE libraryInfo SET md5ForDuplicates = 1") }
    }
}
