import Foundation
import GRDB
import Testing

@testable import SightsAndSoundsKit

/// A video's own notes, `a.txt` and `a.json` beside `a.mp4`, are found by
/// name. A move or a rename that left them behind cut them off from the
/// video they describe.
@Suite struct SidecarMoveTests {
    typealias Fixture = OrganiseManagingTests.Fixture

    private func write(_ text: String, to path: String, in f: Fixture) throws {
        let url = f.root.appendingPathComponent(path)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    private func read(_ path: String, in f: Fixture) -> String? {
        try? String(contentsOf: f.root.appendingPathComponent(path), encoding: .utf8)
    }

    @Test func aMoveTakesTheTextFilesAndUndoBringsThemBack() async throws {
        let f = try Fixture()
        defer { f.tearDown() }
        try write("notes a", to: "a.txt", in: f)
        try write("{}", to: "a.json", in: f)
        try write("notes b", to: "b.txt", in: f)
        try write("loose", to: "readme.txt", in: f)

        _ = try await f.service.moveItems([f.a.id], toFolder: "Live", sourceID: f.source.id)
        #expect(f.exists("Live/a.mp4") && read("Live/a.txt", in: f) == "notes a" && f.exists("Live/a.json"))
        #expect(!f.exists("a.txt") && !f.exists("a.json"))
        #expect(f.exists("b.txt") && f.exists("readme.txt"), "another file's notes were taken")

        let run = try #require(try await f.service.moveSessions().first)
        #expect(run.logs.count == 1, "a text file is not a move of its own")
        _ = try await f.service.revertMoveSession(sessionID: run.id)
        #expect(read("a.txt", in: f) == "notes a" && f.exists("a.json") && !f.exists("Live/a.txt"))
    }

    @Test func aRenameRenamesThem() async throws {
        let f = try Fixture()
        defer { f.tearDown() }
        try write("notes a", to: "a.txt", in: f)
        _ = try await f.service.renameFile(f.a.id, to: "Evening Show")
        #expect(read("Evening Show.txt", in: f) == "notes a" && !f.exists("a.txt"))
        // Only the letters' case.
        _ = try await f.service.renameFile(f.a.id, to: "evening show")
        let names = try FileManager.default.contentsOfDirectory(atPath: f.root.path)
        #expect(names.contains("evening show.txt"))
    }

    @Test func stagingTakesThemAndUnstagingBringsThemBack() throws {
        let f = try Fixture()
        defer { f.tearDown() }
        try write("notes a", to: "a.txt", in: f)
        try f.library.stage(.toDelete, itemID: f.a.id)
        #expect(f.exists("_ToDelete/a.txt") && !f.exists("a.txt"))
        try f.library.unstage(.toDelete, itemID: f.a.id)
        #expect(f.exists("a.txt") && !f.exists("_ToDelete/a.txt"))
    }

    /// The video had to take another name, so its notes take it too.
    @Test func aStampedVideoAndItsNotesKeepOneName() throws {
        let f = try Fixture()
        defer { f.tearDown() }
        try write("in the way", to: "Live/a.mp4", in: f)
        try write("the other's notes", to: "Live/a.txt", in: f)
        try write("notes a", to: "a.txt", in: f)
        let log = try f.library.moveFile(itemID: f.a.id, to: "Live/a.mp4")
        #expect(log.toPath != "Live/a.mp4")
        let stem = (log.toPath as NSString).deletingPathExtension
        #expect(read("\(stem).txt", in: f) == "notes a")
        #expect(read("Live/a.txt", in: f) == "the other's notes")
    }

    @Test func aTextFileAlreadyThereIsNotOverwritten() throws {
        let f = try Fixture()
        defer { f.tearDown() }
        try write("notes a", to: "a.txt", in: f)
        try write("already here", to: "Live/a.txt", in: f)
        _ = try f.library.moveFile(itemID: f.a.id, to: "Live/a.mp4")
        #expect(f.exists("Live/a.mp4"))
        #expect(read("Live/a.txt", in: f) == "already here" && read("a.txt", in: f) == "notes a")
    }

    /// `a.mp4` and `a.mkv` share `a.txt`: it goes with the last to leave.
    @Test func notesTwoFilesShareStayWhileOneStillNeedsThem() async throws {
        let f = try Fixture()
        defer { f.tearDown() }
        try write("notes a", to: "a.txt", in: f)
        try write("twin", to: "A.mkv", in: f)
        let twin = MediaItem(sourceID: f.source.id, kind: .video, relativePath: "A.mkv")
        // Neither of these uses it.
        let longer = MediaItem(sourceID: f.source.id, kind: .video, relativePath: "a.b.mp4")
        try await f.library.writer.write { db in
            try twin.insert(db)
            try longer.insert(db)
        }
        _ = try f.library.moveFile(itemID: f.a.id, to: "Live/a.mp4")
        #expect(f.exists("a.txt") && !f.exists("Live/a.txt"))
        _ = try f.library.moveFile(itemID: twin.id, to: "Live/A.mkv")
        #expect(!f.exists("a.txt") && f.exists("Live/a.txt"))
    }

    private struct RefusingNotes: FileAccess {
        let live = LiveFileAccess()
        func isReachable(_ url: URL) -> Bool { live.isReachable(url) }
        func contentsOfDirectory(at url: URL) throws -> [URL] { try live.contentsOfDirectory(at: url) }
        func allFiles(under url: URL) throws -> [URL] { try live.allFiles(under: url) }
        func fileSize(at url: URL) throws -> Int64 { try live.fileSize(at: url) }
        func readFile(at url: URL, chunk: (Data) throws -> Void) throws { try live.readFile(at: url, chunk: chunk) }
        func removeFile(at url: URL) throws { try live.removeFile(at: url) }
        func moveFile(at url: URL, to destination: URL) throws {
            guard url.pathExtension == "mp4" else { throw CocoaError(.fileWriteNoPermission) }
            try live.moveFile(at: url, to: destination)
        }
    }

    @Test func notesThatCannotMoveDoNotStopTheVideo() throws {
        let f = try Fixture()
        defer { f.tearDown() }
        try write("notes a", to: "a.txt", in: f)
        _ = try f.library.moveFile(itemID: f.a.id, to: "Live/a.mp4", fileAccess: RefusingNotes())
        #expect(try f.path(of: f.a) == "Live/a.mp4")
        #expect(f.exists("Live/a.mp4") && f.exists("a.txt"))
        #expect(try f.library.writer.read { try PendingMove.fetchCount($0) } == 0)
    }

    /// The app stopped after the video moved and before its notes did.
    @Test func aMoveFinishedAtTheNextLaunchTakesThemToo() throws {
        let f = try Fixture()
        defer { f.tearDown() }
        try write("notes a", to: "a.txt", in: f)
        let intent = PendingMove(
            mediaItemID: f.a.id, sourceID: f.source.id, fileName: "a.mp4",
            fromPath: "a.mp4", toPath: "Live/a.mp4", sessionID: nil)
        try f.library.writer.write { try intent.insert($0) }
        try LiveFileAccess().moveFile(
            at: f.root.appendingPathComponent("a.mp4"), to: f.root.appendingPathComponent("Live/a.mp4"))
        #expect(try f.library.reconcileInterruptedMoves().finished == 1)
        #expect(f.exists("Live/a.txt") && !f.exists("a.txt"))
    }
}
