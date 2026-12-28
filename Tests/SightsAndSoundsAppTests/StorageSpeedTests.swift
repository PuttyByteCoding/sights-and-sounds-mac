import Foundation
import SightsAndSoundsKit
import Testing

@testable import SightsAndSoundsApp

/// Storage Speed without its window.
@Suite @MainActor struct StorageSpeedTests {
    private func make(root: URL? = nil) async throws -> (StorageSpeed, StubLibraryService, LibraryDatabase, Source) {
        let library = try LibraryDatabase.openInMemory()
        try library.ensureInfo(name: "Speed")
        let source = Source(name: "Server", rootPath: root?.path ?? "/tmp/sas-speed-gone-\(UUID().uuidString)")
        try await library.writer.write { try source.insert($0) }
        let stub = StubLibraryService(LocalLibraryService(library: library, runner: JobRunner(library: library)))
        let speed = StorageSpeed(service: stub)
        speed.pollInterval = .milliseconds(10)
        return (speed, stub, library, source)
    }

    private func test(_ source: Source, _ kind: StorageTest.Kind, _ megabytes: Int64, daysAgo: Double) -> StorageTest {
        StorageTest(
            sourceID: source.id, sourceName: source.name, kind: kind,
            testedAt: Date(timeIntervalSinceNow: -86_400 * daysAgo),
            bytes: megabytes * 1_000_000, seconds: 1, firstByteSeconds: 0.01)
    }

    @Test(.timeLimit(.minutes(1)))
    func aTestThatFailsSaysWhyAndCanBeRunAgain() async throws {
        let (speed, _, _, source) = try await make()
        await speed.run([.stream], on: source.id, note: "")
        #expect(!speed.isRunning)
        guard case .error(let text) = speed.status else {
            Issue.record("no error shown: \(String(describing: speed.status))")
            return
        }
        #expect(text.contains("offline"), "\(text)")
        #expect(speed.tests.isEmpty)
    }

    @Test func notesAndDeletionsReachTheLibrary() async throws {
        let (speed, stub, library, source) = try await make()
        let first = test(source, .stream, 100, daysAgo: 1), second = test(source, .copy, 90, daysAgo: 0)
        try await library.writer.write { db in
            try first.insert(db)
            try second.insert(db)
        }
        await speed.reload()
        #expect(speed.tests.map(\.id) == [second.id, first.id])
        await speed.setNote("scrub running", of: first.id)
        #expect(try library.storageTests().last?.note == "scrub running")
        #expect(speed.tests.last?.note == "scrub running")
        // Leaving the field without a change writes nothing.
        await speed.setNote("scrub running", of: first.id)
        #expect(stub.calls("setStorageTestNote(id:note:)") == 1)
        await speed.delete(second.id)
        #expect(speed.tests.map(\.id) == [first.id])
        #expect(try library.storageTests().count == 1)
    }

    /// One bad day is not what is usual, and two tests are not a habit.
    @Test func theUsualSpeedIsTheMiddleOne() async throws {
        let (speed, _, library, source) = try await make()
        let rows = [100, 110, 5].enumerated().map { test(source, .stream, Int64($1), daysAgo: Double($0)) }
            + [test(source, .copy, 80, daysAgo: 0), test(source, .copy, 90, daysAgo: 1)]
        try await library.writer.write { db in for row in rows { try row.insert(db) } }
        await speed.reload()
        #expect(speed.usual(.stream, of: source.id) == 100)
        #expect(speed.usual(.copy, of: source.id) == nil)
        #expect(speed.usual(.stream, of: UUID()) == nil)
    }

    @Test func aWaitingTestSaysItIsWaiting() {
        var job = JobRecord(kind: StorageTestJob.kind)
        #expect(StorageSpeed.progress(of: job) == "Waiting for the library's queue…")
        job.state = .running
        job.progressCurrent = 250
        job.progressTotal = 2_000
        #expect(StorageSpeed.progress(of: job) == "250 of 2000 MB")
        job.state = .cancelled
        #expect(StorageSpeed.status(of: job) == .notice("Stopped"))
    }
}
