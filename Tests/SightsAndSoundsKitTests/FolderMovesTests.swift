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
