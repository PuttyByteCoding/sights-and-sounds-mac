import Foundation
import GRDB
import Testing

@testable import SightsAndSoundsKit

/// Which videos have a text file of their own: the sweep that looks, the
/// flag that filters, and what keeps the answer right between sweeps.
@Suite struct TextFileFlagTests {
    struct Fixture {
        let root: URL
        let library: LibraryDatabase
        let source: Source

        init() throws {
            root = FileManager.default.temporaryDirectory
                .appendingPathComponent("sas-textfiles-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            library = try LibraryDatabase.openInMemory()
            try library.ensureInfo(name: "Text files")
            source = Source(name: "S", rootPath: root.path)
            try library.writer.write { [source] in try source.insert($0) }
        }

        func tearDown() { try? FileManager.default.removeItem(at: root) }

        func write(_ path: String, _ data: Data = Data("notes".utf8)) throws {
            let url = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url)
        }

        func remove(_ path: String) throws {
            try FileManager.default.removeItem(at: root.appendingPathComponent(path))
        }

        @discardableResult
        func add(_ path: String, in other: Source? = nil, parent: UUID? = nil) throws -> MediaItem {
            if parent == nil, other == nil { try write(path) }
            var item = MediaItem(sourceID: (other ?? source).id, kind: .video, relativePath: path)
            item.parentMediaItemID = parent
            if parent != nil { (item.clipStartSeconds, item.clipEndSeconds) = (1, 2) }
            let made = item
            try library.writer.write { try made.insert($0) }
            return made
        }

        @discardableResult
        func sweep(_ fileAccess: any FileAccess = LiveFileAccess()) async throws -> String? {
            let report = ImportJobReportTests.Report()
            try await TextFileJob(fileAccess: fileAccess).run(report.context(library))
            return report.summaryText
        }

        func flagged() throws -> [String] {
            try library.mediaItems(matching: MediaFilter(required: [.status(.hasTextFile)]), kinds: .video)
                .map(\.relativePath).sorted()
        }

        func count() throws -> Int? { try library.browseCounts(kinds: .video).byStatus[.hasTextFile] }
    }

    @Test func itFindsAFilesOwnNotesAndNoOthers() async throws {
        let f = try Fixture()
        defer { f.tearDown() }
        for path in ["a.mp4", "sub/b.mp4", "sub/none.mp4", "elsewhere/a.mp4", "empty.mp4", "huge.mp4", "j.mp4"] {
            try f.add(path)
        }
        try f.write("a.txt")
        try f.write("sub/B.TXT")
        try f.write("sub/readme.txt")
        try f.write("empty.txt", Data())
        try f.write("huge.txt", Data(count: SidecarFiles.maxBytes + 1))
        try f.write("j.json")
        let summary = try await f.sweep()
        #expect(try f.flagged() == ["a.mp4", "sub/b.mp4"])
        #expect(try f.count() == 2)
        #expect(summary == "2 with a text file, 5 without")

        // Looked at again, both ways.
        try f.remove("a.txt")
        try f.write("j.txt")
        try await f.sweep()
        #expect(try f.flagged() == ["j.mp4", "sub/b.mp4"])
    }

    /// The flag and Tag Analysis go by one rule.
    @Test func whatIsFlaggedIsWhatTagAnalysisReads() async throws {
        let f = try Fixture()
        defer { f.tearDown() }
        let item = try f.add("Show One.mp4")
        try f.write("show one.TXT")
        try await f.sweep()
        #expect(try f.flagged() == ["Show One.mp4"])
        let analysis = try f.library.analyzeItem(item.id, rules: [])
        #expect(analysis.readerReports.first { $0.readerID == "sidecarText" }?.sources.map(\.text) == ["notes"])
    }

    @Test func aSegmentIsNotFlagged() async throws {
        let f = try Fixture()
        defer { f.tearDown() }
        let whole = try f.add("a.mp4")
        try f.write("a.txt")
        try f.add("a.mp4", parent: whole.id)
        try await f.sweep()
        #expect(try f.count() == 1)
    }

    /// A drive that is away says nothing about its files.
    @Test func aSourceThatIsAwayKeepsWhatWasKnown() async throws {
        let f = try Fixture()
        defer { f.tearDown() }
        try f.add("a.mp4")
        try f.write("a.txt")
        try await f.sweep()
        let away = f.root.appendingPathExtension("away")
        try FileManager.default.moveItem(at: f.root, to: away)
        defer { try? FileManager.default.removeItem(at: away) }
        try await f.sweep()
        #expect(try f.flagged() == ["a.mp4"])
    }

    private struct Unreadable: FileAccess {
        let live = LiveFileAccess()
        let folder: String
        /// Run once, when the first folder is read.
        var meanwhile: @Sendable () -> Void = {}
        func isReachable(_ url: URL) -> Bool { live.isReachable(url) }
        func contentsOfDirectory(at url: URL) throws -> [URL] {
            meanwhile()
            guard url.lastPathComponent != folder else { throw CocoaError(.fileReadNoPermission) }
            return try live.contentsOfDirectory(at: url)
        }
        func allFiles(under url: URL) throws -> [URL] { try live.allFiles(under: url) }
        func fileSize(at url: URL) throws -> Int64 { try live.fileSize(at: url) }
        func readFile(at url: URL, chunk: (Data) throws -> Void) throws { try live.readFile(at: url, chunk: chunk) }
        func removeFile(at url: URL) throws { try live.removeFile(at: url) }
        func moveFile(at url: URL, to destination: URL) throws { try live.moveFile(at: url, to: destination) }
    }

    @Test func aFolderThatCannotBeReadKeepsWhatWasKnown() async throws {
        let f = try Fixture()
        defer { f.tearDown() }
        try f.add("shut/a.mp4")
        try f.add("open/b.mp4")
        try f.write("shut/a.txt")
        try await f.sweep()
        try f.write("open/b.txt")
        let summary = try await f.sweep(Unreadable(folder: "shut"))
        #expect(try f.flagged() == ["open/b.mp4", "shut/a.mp4"])
        #expect(summary == "1 with a text file, 0 without, 1 folder could not be read")
    }

    /// Read in its old folder, moved, and only then written down.
    @Test func aVideoMovedWhileTheSweepRunsIsNotRecordedFromItsOldPlace() async throws {
        let f = try Fixture()
        defer { f.tearDown() }
        let item = try f.add("a.mp4")
        let library = f.library
        try await f.sweep(Unreadable(folder: "", meanwhile: {
            _ = try? library.writer.write { db in
                try db.execute(
                    sql: "UPDATE mediaItem SET relativePath = 'new/a.mp4', folderPath = 'new' WHERE id = ?",
                    arguments: [item.id])
            }
        }))
        #expect(try await f.library.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM textFileState") } == 0)
    }

    // MARK: - Being offered

    /// 0 is said only once every file has been looked for.
    @Test func itIsOfferedOnceThereIsAnAnswer() async throws {
        let f = try Fixture()
        defer { f.tearDown() }
        try f.add("a.mp4")
        #expect(try f.count() == nil)
        #expect(try !f.library.browseCounts(kinds: .video).offeredFlags.contains(.hasTextFile))
        try await f.sweep()
        #expect(try f.count() == 0)
        #expect(try f.library.browseCounts(kinds: .video).offeredFlags.contains(.hasTextFile))

        // A newcomer nobody has looked at: 0 would be a guess again.
        let late = try f.add("late.mp4")
        #expect(try f.count() == nil)
        try f.write("late.txt")
        try f.library.recordTextFile(true, for: late)
        #expect(try f.count() == 1)
    }

    @Test func theSweepIsStartedCountedAndForgotten() async throws {
        let f = try Fixture()
        defer { f.tearDown() }
        try f.add("a.mp4")
        try f.write("a.txt")
        let runner = JobRunner(library: f.library, jobTypes: JobCatalog.all)
        let service = LocalLibraryService(library: f.library, runner: runner)
        #expect(try await service.sweepStatuses()[.textFiles] == SweepStatus(missing: 1, failed: 0))
        try await service.startSweep(.textFiles, after: .nothing)
        try await runner.runPending()
        #expect(try await service.sweepStatuses()[.textFiles] == SweepStatus(missing: 0, failed: 0))
        #expect(try f.flagged() == ["a.mp4"])
        try f.library.resetTextFiles()
        #expect(try await service.sweepStatuses()[.textFiles]?.missing == 1)
    }

    // MARK: - Between sweeps

    @Test func anImportSaysWhichOfItsFilesHaveOne() async throws {
        let f = try Fixture()
        defer { f.tearDown() }
        for path in ["a.mp4", "a.txt", "sub/b.mp4", "sub/c.mp4", "sub/C.txt"] { try f.write(path) }
        let job = ImportJob(payload: .init(sourceID: f.source.id), fileAccess: LiveFileAccess())
        try await job.run(ImportJobReportTests.Report().context(f.library))
        #expect(try f.flagged() == ["a.mp4", "sub/c.mp4"])
        #expect(try f.library.textFileStatus().missing == 0)
    }

    @Test func openingAVideoInTagAnalysisPutsItsAnswerRight() async throws {
        let f = try Fixture()
        defer { f.tearDown() }
        let item = try f.add("a.mp4")
        let service = LocalLibraryService(library: f.library)
        // Never looked for: left to the sweep, which looks at them all.
        try f.write("a.txt")
        _ = try await service.itemAnalysis(itemID: item.id)
        #expect(try f.count() == nil)

        try await f.sweep()
        try f.remove("a.txt")
        _ = try await service.itemAnalysis(itemID: item.id)
        #expect(try f.count() == 0)
        try f.write("a.txt")
        _ = try await service.itemAnalysis(itemID: item.id)
        #expect(try f.count() == 1)

        // Offline is not "gone".
        let away = f.root.appendingPathExtension("away")
        try FileManager.default.moveItem(at: f.root, to: away)
        defer { try? FileManager.default.removeItem(at: away) }
        _ = try await service.itemAnalysis(itemID: item.id)
        #expect(try f.count() == 1)
    }

    @Test func aVideoThatMovesAwayFromSharedNotesIsNoLongerFlagged() async throws {
        let f = try Fixture()
        defer { f.tearDown() }
        let a = try f.add("a.mp4")
        try f.add("a.mkv")
        try f.write("a.txt")
        try await f.sweep()
        #expect(try f.count() == 2)
        _ = try f.library.moveFile(itemID: a.id, to: "Live/a.mp4")
        #expect(try f.flagged() == ["a.mkv"])
        _ = try f.library.moveFile(itemID: try #require(
            try f.library.mediaItems(matching: MediaFilter(), kinds: .video).first { $0.fileName == "a.mkv" }).id,
            to: "Live/a.mkv")
        #expect(try f.flagged() == ["Live/a.mkv"], "the notes went with the last to leave")
    }

    /// Windows listing the flag are told.
    @Test(.timeLimit(.minutes(1)))
    func theWindowsHearOfIt() async throws {
        let f = try Fixture()
        defer { f.tearDown() }
        try f.add("a.mp4")
        try f.write("a.txt")
        try await Task.sleep(for: .milliseconds(300))
        var changes = LocalLibraryService(library: f.library).changes().makeAsyncIterator()
        try await f.sweep()
        #expect(await changes.next()?.domains == [.items])
    }
}
