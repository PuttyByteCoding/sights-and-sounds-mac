import Foundation
import GRDB
import Testing

@testable import SightsAndSoundsKit

/// Storage Speed: what is measured, what is kept, and that the test file
/// never stays behind.
@Suite struct StorageTestJobTests {
    typealias Report = ImportJobReportTests.Report

    struct Fixture {
        let root: URL
        let library: LibraryDatabase
        let source: Source

        init(files: Int = 3) async throws {
            root = FileManager.default.temporaryDirectory
                .appendingPathComponent("sas-storage-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            library = try LibraryDatabase.openInMemory()
            try library.ensureInfo(name: "Storage")
            let made = Source(name: "Server", rootPath: root.path)
            source = made
            for index in 0..<files {
                try Data(count: 6_000_000).write(to: root.appendingPathComponent("\(index).mp4"))
            }
            try await library.writer.write { db in
                try made.insert(db)
                for index in 0..<files {
                    var item = MediaItem(sourceID: made.id, kind: .video, relativePath: "\(index).mp4")
                    item.fileSize = 6_000_000
                    try item.insert(db)
                }
            }
        }

        func tearDown() { try? FileManager.default.removeItem(at: root) }

        /// Hidden files and all.
        func names() throws -> [String] {
            try FileManager.default.contentsOfDirectory(atPath: root.path).sorted()
        }

        func job(_ kinds: [StorageTest.Kind], bytes: Int64 = 10_000_000, note: String = "") throws -> StorageTestJob {
            try StorageTestJob(payload: JSONEncoder().encode(
                StorageTestJob.Payload(sourceID: source.id, kinds: kinds, note: note, bytes: bytes)))
        }
    }

    @Test func bothTestsAreMeasuredAndKept() async throws {
        let f = try await Fixture(files: 4)
        defer { f.tearDown() }
        let report = Report()
        try await f.job([.stream, .copy], note: "backup running").run(report.context(f.library))

        let tests = try f.library.storageTests()
        #expect(tests.map(\.kind) == [.copy, .stream], "newest first")
        for test in tests {
            #expect(test.bytes == 10_000_000)
            #expect(test.seconds > 0 && test.firstByteSeconds > 0 && test.megabytesPerSecond > 0)
            #expect(test.sourceName == "Server" && test.note == "backup running")
        }
        #expect(report.summaryText?.hasPrefix("Server: streamed at ") == true)
        #expect(report.progressValues.last == 20)
        #expect(try f.names() == ["0.mp4", "1.mp4", "2.mp4", "3.mp4"])
    }

    /// Several files share a reading, so no one file decides it.
    @Test func aStreamTestReadsNoMoreThanAQuarterFromOneFile() async throws {
        let f = try await Fixture(files: 1)
        defer { f.tearDown() }
        try await f.job([.stream]).run(Report().context(f.library))
        #expect(try f.library.storageTests().first?.bytes == 2_500_000)
    }

    @Test func aCancelledCopyLeavesNoFileAndNoReading() async throws {
        let f = try await Fixture()
        defer { f.tearDown() }
        let report = Report()
        report.cancelAfterChecks = 2
        await #expect(throws: CancellationError.self) {
            try await f.job([.copy], bytes: 40_000_000).run(report.context(f.library))
        }
        #expect(try f.names() == ["0.mp4", "1.mp4", "2.mp4"])
        #expect(try f.library.storageTests().isEmpty)
    }

    /// While it is there, the test file is not something a scan lists.
    @Test func theTestFileIsNeverListedAndGoesWhenTheTestFails() async throws {
        struct Stop: Error {}
        let f = try await Fixture()
        defer { f.tearDown() }
        var during: [String] = []
        var listed: [String] = []
        await #expect(throws: Stop.self) {
            _ = try await StorageMeter.copy(into: f.root, bytes: 20_000_000) { _ in
                during = try f.names()
                listed = try await MediaScanner.scan(source: f.source, library: f.library, fileAccess: LiveFileAccess())
                    .candidates.map(\.relativePath)
                throw Stop()
            }
        }
        #expect(during.count == 4 && during[0].hasPrefix(StorageMeter.filePrefix))
        #expect(listed.sorted() == ["0.mp4", "1.mp4", "2.mp4"])
        #expect(try f.names().count == 3)
    }

    /// One the app did not live to remove goes on the next run. One just
    /// written may be another Mac's test, and nothing else is touched.
    @Test func anAbandonedTestFileIsRemovedByTheNextRun() async throws {
        let f = try await Fixture()
        defer { f.tearDown() }
        let old = Date(timeIntervalSinceNow: -2 * StorageMeter.abandonedAfter)
        for (name, date) in [
            (".sas-storage-test-old.tmp", old), (".sas-storage-test-new.tmp", Date()), (".other.tmp", old),
        ] {
            let file = f.root.appendingPathComponent(name)
            try Data("x".utf8).write(to: file)
            try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: file.path)
        }
        try await f.job([.stream]).run(Report().context(f.library))
        #expect(try f.names().prefix(2) == [".other.tmp", ".sas-storage-test-new.tmp"])
        #expect(try f.names().count == 5)
    }

    @Test func aFolderThatCannotBeWrittenIsSaidAndTheReadingBeforeItKept() async throws {
        let f = try await Fixture()
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: f.root.path)
            f.tearDown()
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: f.root.path)
        await #expect(throws: StorageTestError.self) {
            try await f.job([.stream, .copy]).run(Report().context(f.library))
        }
        #expect(try f.library.storageTests().map(\.kind) == [.stream])
    }

    @Test func aSourceWithNothingToReadSaysSo() async throws {
        let f = try await Fixture(files: 0)
        defer { f.tearDown() }
        await #expect(throws: StorageTestError.nothingToRead("Server")) {
            try await f.job([.stream]).run(Report().context(f.library))
        }
    }

    /// Asked for through the service, as the window does; the history
    /// outlives the source.
    @Test(.timeLimit(.minutes(1)))
    func aTestIsAskedForAndItsNoteChanged() async throws {
        let f = try await Fixture()
        defer { f.tearDown() }
        let service = LocalLibraryService(library: f.library, runner: JobRunner(library: f.library))
        let job = try #require(try await service.run(
            .storageTest(StorageTestJob.Payload(sourceID: f.source.id, kinds: [.copy], bytes: 5_000_000)),
            wait: .settled))
        #expect(try await service.job(id: job.id)?.state == .succeeded)
        let test = try #require(try await service.storageTests().first)
        try await service.setStorageTestNote(id: test.id, note: "Nobody else on the server")
        #expect(try await service.storageTests().first?.note == "Nobody else on the server")

        try await f.library.writer.write { db in
            try db.execute(sql: "DELETE FROM mediaItem")
            _ = try Source.deleteAll(db)
        }
        #expect(try await service.storageTests().count == 1)
        try await service.deleteStorageTest(id: test.id)
        #expect(try await service.storageTests().isEmpty)
    }
}
