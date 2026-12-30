import Foundation
import GRDB
import Testing

@testable import SightsAndSoundsKit

/// Folders made and files moved between them by hand, in the Organise
/// window.
@Suite struct FolderMovesTests {
    typealias Fixture = OrganiseManagingTests.Fixture

    @Test func aFolderIsMadeAndListedThoughItIsEmpty() async throws {
        let f = try Fixture()
        defer { f.tearDown() }
        #expect(try await f.service.createFolder(named: " Live ", in: "", sourceID: f.source.id) == "Live")
        #expect(try await f.service.createFolder(named: "1999", in: "Live", sourceID: f.source.id) == "Live/1999")
        #expect(f.exists("Live/1999"))
        let onDisk = try await f.service.folderCounts(sourceID: f.source.id, readingDisk: true)
        #expect(onDisk == [
            FolderCount(path: "", count: 2), FolderCount(path: "Live", count: 0),
            FolderCount(path: "Live/1999", count: 0),
        ])
        // Without the disk, only what holds items.
        #expect(try await f.service.folderCounts(sourceID: f.source.id, readingDisk: false)
            == [FolderCount(path: "", count: 2)])
    }

    @Test func aFolderThatCannotBeIsRefused() async throws {
        let f = try Fixture()
        defer { f.tearDown() }
        for name in ["", "  ", "..", ".hidden", "a/b", "a\\b", "a:b", String(repeating: "x", count: 300)] {
            await #expect(throws: FolderError.self, "\(name)") {
                try await f.service.createFolder(named: name, in: "", sourceID: f.source.id)
            }
        }
        for name in ["_ToDelete", "_playbackissue", "_Replaced"] {
            await #expect(throws: FolderError.reserved(name)) {
                try await f.service.createFolder(named: name, in: "", sourceID: f.source.id)
            }
        }
        _ = try await f.service.createFolder(named: "Live", in: "", sourceID: f.source.id)
        await #expect(throws: FolderError.exists("Live")) {
            try await f.service.createFolder(named: "Live", in: "", sourceID: f.source.id)
        }
        let made = try FileManager.default.contentsOfDirectory(atPath: f.root.path).sorted()
        #expect(made == ["Live", "a.mp4", "b.mp4"])
    }

    /// One drop is one run in Move history, and goes back as one.
    @Test func filesMovedTogetherArePutBackTogether() async throws {
        let f = try Fixture()
        defer { f.tearDown() }
        let outcome = try await f.service.moveItems([f.a.id, f.b.id], toFolder: "Live", sourceID: f.source.id)
        #expect(outcome == FolderMoveOutcome(moved: 2))
        #expect(f.exists("Live/a.mp4") && f.exists("Live/b.mp4") && !f.exists("a.mp4"))
        #expect(try f.path(of: f.a) == "Live/a.mp4")
        #expect(try await f.service.itemsInFolder("Live", sourceID: f.source.id).map(\.fileName) == ["a.mp4", "b.mp4"])
        #expect(try await f.service.itemsInFolder("", sourceID: f.source.id).isEmpty)

        let sessions = try await f.service.moveSessions()
        #expect(sessions.count == 1 && sessions[0].logs.count == 2)
        #expect(try await f.service.revertMoveSession(sessionID: sessions[0].id).reverted == 2)
        #expect(f.exists("a.mp4") && f.exists("b.mp4"))
    }

    /// Asked for twice, a file is moved and counted once.
    @Test func aFileAskedForTwiceIsOneFile() async throws {
        let f = try Fixture()
        defer { f.tearDown() }
        let outcome = try await f.service.moveItems(
            [f.a.id, f.b.id, f.a.id, f.b.id], toFolder: "Live", sourceID: f.source.id)
        #expect(outcome == FolderMoveOutcome(moved: 2))
    }

    @Test func aFileAlreadyThereStaysAndANameTakenIsNotOverwritten() async throws {
        let f = try Fixture()
        defer { f.tearDown() }
        try FileManager.default.createDirectory(
            at: f.root.appendingPathComponent("Live"), withIntermediateDirectories: true)
        try Data("someone else's".utf8).write(to: f.root.appendingPathComponent("Live/a.mp4"))
        #expect(try await f.service.moveItems([f.a.id], toFolder: "Live", sourceID: f.source.id)
            == FolderMoveOutcome(moved: 1, renamed: 1))
        #expect(try Data(contentsOf: f.root.appendingPathComponent("Live/a.mp4")) == Data("someone else's".utf8))
        #expect(try await f.service.moveItems([f.a.id, f.b.id], toFolder: "live", sourceID: f.source.id)
            == FolderMoveOutcome(moved: 1, alreadyThere: 1))
        #expect(try await f.service.moveSessions().count == 2)
    }

    @Test func whatIsNotToBeMovedByHandIsSaidAndTheRestGo() async throws {
        let f = try Fixture()
        defer { f.tearDown() }
        let other = Source(name: "Other", rootPath: f.root.appendingPathComponent("elsewhere").path)
        let elsewhere = MediaItem(sourceID: other.id, kind: .video, relativePath: "c.mp4")
        let staged = MediaItem(sourceID: f.source.id, kind: .video, relativePath: "_ToDelete/d.mp4")
        var segment = MediaItem(sourceID: f.source.id, kind: .video, relativePath: "a.mp4")
        segment.parentMediaItemID = f.a.id
        try await f.library.writer.write { [segment] db in
            try other.insert(db)
            for row in [elsewhere, staged, segment] { try row.insert(db) }
        }
        let outcome = try await f.service.moveItems(
            [elsewhere.id, staged.id, segment.id, UUID(), f.b.id], toFolder: "Live", sourceID: f.source.id)
        #expect(outcome.moved == 1 && outcome.failures.count == 4, "\(outcome)")
        #expect(f.exists("a.mp4") && f.exists("Live/b.mp4"))
        await #expect(throws: FolderError.self) {
            try await f.service.moveItems([f.a.id], toFolder: "_ToDelete/x", sourceID: f.source.id)
        }
        // Neither the staging folder nor the segment is counted.
        #expect(try await f.service.folderCounts(sourceID: f.source.id, readingDisk: true).map(\.path) == ["", "Live"])
    }

    /// A folder goes whole: what is inside it, what the library does not
    /// know about included, in one run of the history.
    @Test func aFolderMovesWithEverythingInIt() async throws {
        let f = try Fixture()
        defer { f.tearDown() }
        let source = f.source.id
        _ = try await f.service.moveItems([f.a.id], toFolder: "Live_1/1999", sourceID: source)
        _ = try await f.service.moveItems([f.b.id], toFolder: "LiveX1", sourceID: source)
        try Data("notes".utf8).write(to: f.root.appendingPathComponent("Live_1/notes.txt"))
        _ = try await f.service.createFolder(named: "Shows", in: "", sourceID: source)
        var segment = MediaItem(sourceID: source, kind: .video, relativePath: "Live_1/1999/a.mp4")
        segment.parentMediaItemID = f.a.id
        try await f.library.writer.write { [segment] in try segment.insert($0) }

        let moved = try await f.service.moveFolder("Live_1", into: "Shows", sourceID: source)
        #expect(moved == MovedFolder(path: "Shows/Live_1", items: 1))
        #expect(f.exists("Shows/Live_1/1999/a.mp4") && f.exists("Shows/Live_1/notes.txt") && !f.exists("Live_1"))
        #expect(try f.path(of: f.a) == "Shows/Live_1/1999/a.mp4")
        #expect(try f.path(of: segment) == "Shows/Live_1/1999/a.mp4")
        #expect(try f.path(of: f.b) == "LiveX1/b.mp4", "an underscore is not a wildcard")

        let run = try #require(try await f.service.moveSessions().first)
        #expect(run.logs.map(\.toPath) == ["Shows/Live_1/1999/a.mp4"])
        #expect(try await f.service.revertMoveSession(sessionID: run.id).reverted == 1)
        #expect(f.exists("Live_1/1999/a.mp4"))
        // What the library does not know about stayed in the new place,
        // and the two are not run together.
        await #expect(throws: FolderError.exists("Live_1")) {
            try await f.service.moveFolder("Shows/Live_1", into: "", sourceID: source)
        }
    }

    /// A rename is a move in the same place: whole, logged, put back.
    @Test func aFolderIsRenamedWithEverythingInIt() async throws {
        let f = try Fixture()
        defer { f.tearDown() }
        let source = f.source.id
        _ = try await f.service.moveItems([f.a.id], toFolder: "Shows/Live/1999", sourceID: source)
        #expect(try await f.service.renameFolder("Shows/Live", to: " Gigs ", sourceID: source)
            == MovedFolder(path: "Shows/Gigs", items: 1))
        #expect(f.exists("Shows/Gigs/1999/a.mp4") && !f.exists("Shows/Live"))
        #expect(try f.path(of: f.a) == "Shows/Gigs/1999/a.mp4")

        // Only the case of a letter: the same folder on most drives.
        #expect(try await f.service.renameFolder("Shows/Gigs", to: "gigs", sourceID: source).path == "Shows/gigs")
        #expect(try FileManager.default.contentsOfDirectory(atPath: f.root.appendingPathComponent("Shows").path)
            == ["gigs"])
        #expect(try f.path(of: f.a) == "Shows/gigs/1999/a.mp4")

        _ = try await f.service.createFolder(named: "Taken", in: "Shows", sourceID: source)
        let refused: [(String, String, FolderError)] = [
            ("Shows/gigs", "Taken", .exists("Shows/Taken")), ("Shows/gigs", "a/b", .badName("a/b")),
            ("Shows/gigs", " ", .badName("")), ("Shows/gigs", "gigs", .alreadyThere("Shows/gigs")),
            ("", "x", .badName("")), ("Shows", "_ToDelete", .reserved("_ToDelete")),
            ("_ToDelete", "x", .reserved("_ToDelete")), ("Gone", "x", .missing("Gone")),
        ]
        for (folder, name, error) in refused {
            await #expect(throws: error, "\(folder) to \(name)") {
                try await f.service.renameFolder(folder, to: name, sourceID: source)
            }
        }
        #expect(try await f.library.writer.read { try PendingMove.fetchCount($0) } == 0)
    }

    /// A file keeps its extension, and never takes a name in use.
    @Test func aFileIsRenamedInItsFolder() async throws {
        let f = try Fixture()
        defer { f.tearDown() }
        #expect(try await f.service.renameFile(f.a.id, to: "Opening night") == "Opening night.mp4")
        #expect(f.exists("Opening night.mp4") && !f.exists("a.mp4"))
        #expect(try f.path(of: f.a) == "Opening night.mp4")
        #expect(try await f.service.renameFile(f.a.id, to: "opening NIGHT.MP4") == "opening NIGHT.MP4")
        #expect(try await f.service.renameFile(f.a.id, to: "take.2") == "take.2.MP4")
        await #expect(throws: FolderError.exists("b.MP4")) { try await f.service.renameFile(f.a.id, to: "b") }
        await #expect(throws: FolderError.self) { try await f.service.renameFile(f.a.id, to: "x/y") }
        await #expect(throws: FolderError.self) { try await f.service.renameFile(f.a.id, to: ".mp4") }
        #expect(f.exists("take.2.MP4") && f.exists("b.mp4"))

        let last = try #require(try await f.service.moveSessions().first)
        #expect(try await f.service.revertMoveSession(sessionID: last.id).reverted == 1)
        #expect(f.exists("opening NIGHT.MP4"))
    }

    @Test func aFolderThatCannotGoThereStays() async throws {
        let f = try Fixture()
        defer { f.tearDown() }
        let source = f.source.id
        _ = try await f.service.moveItems([f.a.id], toFolder: "Live/Old", sourceID: source)
        _ = try await f.service.moveItems([f.b.id], toFolder: "Shows/live", sourceID: source)
        let refused: [(String, String, FolderError)] = [
            ("Live", "Live/Old", .intoItself("Live")), ("Live", "live", .intoItself("Live")),
            ("Live", "", .alreadyThere("Live")), ("Live", "Shows", .exists("Shows/Live")),
            ("Gone", "Shows", .missing("Gone")), ("", "Shows", .badName("")),
            ("_ToDelete/x", "", .reserved("_ToDelete")), ("Live", "_Replaced", .reserved("_Replaced")),
        ]
        for (folder, parent, error) in refused {
            await #expect(throws: error, "\(folder) into \(parent)") {
                try await f.service.moveFolder(folder, into: parent, sourceID: source)
            }
        }
        #expect(f.exists("Live/Old/a.mp4") && f.exists("Shows/live/b.mp4"))
        #expect(try await f.library.writer.read { try PendingMove.fetchCount($0) } == 0)
    }

    /// A drive that will not rename the folder leaves it, and the library,
    /// as they were. An app that stopped after the rename catches up.
    @Test func aFolderMoveThatStopsHalfwayIsSettled() async throws {
        struct Refusing: FileAccess {
            let live = LiveFileAccess()
            func isReachable(_ url: URL) -> Bool { live.isReachable(url) }
            func contentsOfDirectory(at url: URL) throws -> [URL] { try live.contentsOfDirectory(at: url) }
            func allFiles(under url: URL) throws -> [URL] { try live.allFiles(under: url) }
            func fileSize(at url: URL) throws -> Int64 { try live.fileSize(at: url) }
            func readFile(at url: URL, chunk: (Data) throws -> Void) throws { try live.readFile(at: url, chunk: chunk) }
            func moveFile(at url: URL, to destination: URL) throws { throw POSIXError(.EXDEV) }
            func removeFile(at url: URL) throws { throw POSIXError(.EPERM) }
            func createFolder(at url: URL) throws { try live.createFolder(at: url) }
            func moveFolder(at url: URL, to destination: URL) throws { throw POSIXError(.EXDEV) }
        }
        let f = try Fixture()
        defer { f.tearDown() }
        let source = f.source.id
        _ = try await f.service.moveItems([f.a.id, f.b.id], toFolder: "Live", sourceID: source)
        _ = try await f.service.createFolder(named: "Shows", in: "", sourceID: source)
        #expect(throws: FolderError.self) {
            try f.library.moveFolder("Live", into: "Shows", sourceID: source, fileAccess: Refusing())
        }
        #expect(f.exists("Live/a.mp4") && !f.exists("Shows/Live"))
        #expect(try f.path(of: f.a) == "Live/a.mp4")
        #expect(try await f.library.writer.read { try PendingMove.fetchCount($0) } == 0)

        try await f.library.writer.write { db in
            for item in [f.a, f.b] {
                try PendingMove(
                    mediaItemID: item.id, sourceID: source, fileName: item.fileName,
                    fromPath: "Live/\(item.fileName)", toPath: "Shows/Live/\(item.fileName)",
                    sessionID: nil).insert(db)
            }
        }
        try LiveFileAccess().moveFolder(
            at: f.root.appendingPathComponent("Live"), to: f.root.appendingPathComponent("Shows/Live"))
        #expect(try f.library.reconcileInterruptedMoves().finished == 2)
        #expect(try f.path(of: f.b) == "Shows/Live/b.mp4")
    }

    /// A link inside the source that leads out of it is not a way out.
    @Test func nothingIsMadeOrMovedThroughALinkOutOfTheSource() async throws {
        let f = try Fixture()
        defer { f.tearDown() }
        let outside = FileManager.default.temporaryDirectory
            .appendingPathComponent("sas-outside-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: outside) }
        try FileManager.default.createSymbolicLink(
            at: f.root.appendingPathComponent("out"), withDestinationURL: outside)
        await #expect(throws: FolderError.outsideSource) {
            try await f.service.createFolder(named: "x", in: "out", sourceID: f.source.id)
        }
        await #expect(throws: FolderError.outsideSource) {
            try await f.service.moveItems([f.a.id], toFolder: "out", sourceID: f.source.id)
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: outside.path).isEmpty)
        // Climbing out by name lands inside: the dots are dropped.
        #expect(try await f.service.moveItems([f.a.id], toFolder: "../../up", sourceID: f.source.id).moved == 1)
        #expect(f.exists("up/a.mp4"))
    }

    @Test func aSourceThatIsOfflineIsSaidOnce() async throws {
        let f = try Fixture()
        f.tearDown()
        await #expect(throws: MoveError.self) {
            try await f.service.moveItems([f.a.id, f.b.id], toFolder: "Live", sourceID: f.source.id)
        }
        #expect(try await f.service.folderCounts(sourceID: f.source.id, readingDisk: true)
            == [FolderCount(path: "", count: 2)])
    }
}
