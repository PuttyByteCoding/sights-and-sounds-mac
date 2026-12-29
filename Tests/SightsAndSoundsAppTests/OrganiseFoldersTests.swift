import Foundation
import SightsAndSoundsKit
import Testing

@testable import SightsAndSoundsApp

/// Organise ▸ Move files, without its window.
@Suite @MainActor struct OrganiseFoldersTests {
    @MainActor struct Fixture {
        let root: URL
        let source: Source
        let stub: StubLibraryService
        let folders: OrganiseFolders

        init(_ paths: [String]) async throws {
            root = FileManager.default.temporaryDirectory
                .appendingPathComponent("organise-folders-\(UUID().uuidString)", isDirectory: true)
            let library = try LibraryDatabase.openInMemory()
            try library.ensureInfo(name: "Folders")
            let made = Source(name: "Here", rootPath: root.path)
            source = made
            let items = paths.map { MediaItem(sourceID: made.id, kind: .video, relativePath: $0) }
            for path in paths {
                let file = root.appendingPathComponent(path)
                try FileManager.default.createDirectory(
                    at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data("x".utf8).write(to: file)
            }
            try FileManager.default.createDirectory(
                at: root.appendingPathComponent("Empty"), withIntermediateDirectories: true)
            try await library.writer.write { db in
                try made.insert(db)
                for item in items { try item.insert(db) }
            }
            stub = StubLibraryService(LocalLibraryService(library: library))
            folders = OrganiseFolders(service: stub)
        }

        func tearDown() { try? FileManager.default.removeItem(at: root) }
        func names() -> [String] { folders.rows(sourceName: "Here").map { "\($0.depth) \($0.name) \($0.count)" } }
    }

    @Test func theTreeShowsEmptyFoldersAndFoldsAway() async throws {
        let f = try await Fixture(["a.mp4", "Live/1999/b.mp4", "Live/c.mp4"])
        defer { f.tearDown() }
        await f.folders.open(source: f.source.id)
        #expect(f.names() == ["0 Here 1", "1 Empty 0", "1 Live 1", "2 1999 1"])
        f.folders.collapsed = ["Live"]
        #expect(f.names() == ["0 Here 1", "1 Empty 0", "1 Live 1"])
        #expect(f.folders.items.map(\.fileName) == ["a.mp4"])
        // Opening a folder does not walk the disk again, nor lose the
        // empty folders the first walk found.
        await f.folders.open(folder: "Live")
        #expect(f.folders.items.map(\.fileName) == ["c.mp4"])
        #expect(f.names().contains("1 Empty 0"))
    }

    @Test func draggingASelectedFileTakesTheSelection() async throws {
        let f = try await Fixture(["a.mp4", "b.mp4", "c.mp4"])
        defer { f.tearDown() }
        await f.folders.open(source: f.source.id)
        let items = f.folders.items
        f.folders.selection = [items[2].id, items[0].id]
        #expect(f.folders.dropped([items[0].id]) == [items[0].id, items[2].id])
        #expect(f.folders.dropped([items[1].id]) == [items[1].id])
        #expect(f.folders.draggedCount(from: items[0]) == 2 && f.folders.draggedCount(from: items[1]) == 1)
    }

    @Test func aDropMovesTheFilesAndTheListFollows() async throws {
        let f = try await Fixture(["a.mp4", "b.mp4"])
        defer { f.tearDown() }
        await f.folders.open(source: f.source.id)
        #expect(await f.folders.createFolder(named: "New", in: "Empty"))
        #expect(f.names().contains("2 New 0"))
        let moved = f.folders.items[0]
        f.folders.selection = [moved.id]
        await f.folders.move([moved.id], to: "Empty/New")
        #expect(FileManager.default.fileExists(atPath: f.root.appendingPathComponent("Empty/New/a.mp4").path))
        #expect(f.folders.items.map(\.fileName) == ["b.mp4"])
        #expect(f.folders.selection.isEmpty, "a file that left is not still selected")
        #expect(f.names() == ["0 Here 1", "1 Empty 0", "2 New 1"])
        #expect(f.folders.status == .notice("1 moved to Empty/New"))
    }

    /// Dragging a selection hands over a payload for every selected row.
    /// Each used to carry the whole selection, so 4,000 files were moved
    /// as 16 million. The status counts the files, once each.
    @Test func aDraggedSelectionIsEachFileOnce() async throws {
        let f = try await Fixture((0..<20).map { "f\($0).mp4" })
        defer { f.tearDown() }
        await f.folders.open(source: f.source.id)
        let ids = f.folders.items.map(\.id)
        f.folders.selection = Set(ids)
        let dropped = f.folders.dropped(ids + ids)
        #expect(dropped == ids)
        await f.folders.move(dropped + dropped, to: "Empty")
        #expect(f.folders.status == .notice("20 moved to Empty"))
    }

    /// Cancel finishes the few files in hand and asks for no more. What
    /// moved is one run in the history.
    @Test func aCancelledMoveStopsAndTheRestStay() async throws {
        let f = try await Fixture((0..<25).map { "f\($0).mp4" })
        defer { f.tearDown() }
        await f.folders.open(source: f.source.id)
        let asking = "moveItems(_:toFolder:sourceID:sessionID:)"
        f.stub.holdAnswer(asking, by: .milliseconds(300))
        let ids = f.folders.items.map(\.id)
        let move = Task { await f.folders.move(ids, to: "Empty") }
        while f.stub.calls(asking) == 0 { try await Task.sleep(for: .milliseconds(5)) }
        #expect(f.folders.status == .notice("Moving 25 files to Empty… 0 done"))
        f.folders.cancelMove()
        await move.value
        #expect(f.folders.status == .notice("Cancelled · 10 moved to Empty · 15 left where they were"))
        #expect(f.folders.items.count == 15 && !f.folders.isMoving && !f.folders.isCancelling)

        // Not left cancelled: the rest go in one run, over two askings.
        await f.folders.move(f.folders.items.map(\.id), to: "Empty")
        #expect(f.folders.status == .notice("15 moved to Empty"))
        #expect(f.stub.calls(asking) == 3)
        #expect(try await f.stub.moveSessions().map(\.logs.count).sorted() == [10, 15])
    }

    /// The tree follows a moved folder, its empty folders and the open
    /// one included, without reading the disk again.
    @Test func aDraggedFolderMovesAndTheTreeFollows() async throws {
        let f = try await Fixture(["Live/1999/a.mp4", "Live/b.mp4"])
        defer { f.tearDown() }
        await f.folders.open(source: f.source.id)
        #expect(await f.folders.createFolder(named: "Later", in: "Live"))
        await f.folders.open(folder: "Live/1999")
        await f.folders.moveFolder("Live", into: "Empty")
        #expect(f.folders.status == .notice("Moved Live to Empty, with 2 library files"))
        #expect(f.names() == ["0 Here 0", "1 Empty 0", "2 Live 1", "3 1999 1", "3 Later 0"])
        #expect(f.folders.openFolder == "Empty/Live/1999" && f.folders.items.map(\.fileName) == ["a.mp4"])
        #expect(!f.folders.isMoving)

        await f.folders.moveFolder("Empty", into: "Empty/Live")
        #expect(f.folders.status == .error("Could not move Empty: Empty cannot go inside itself"))
        #expect(!OrganiseFoldersView.canDrag("") && !OrganiseFoldersView.canDrag("_ToDelete/x"))
        #expect(OrganiseFoldersView.canDrag("Live"))
    }

    @Test func whatCouldNotBeDoneIsSaid() async throws {
        let f = try await Fixture(["a.mp4"])
        defer { f.tearDown() }
        await f.folders.open(source: f.source.id)
        #expect(await f.folders.createFolder(named: "Empty", in: "") == false)
        #expect(f.folders.status == .error("Could not make the folder: there is already something called Empty"))
        let outcome = FolderMoveOutcome(moved: 2, renamed: 1, alreadyThere: 1, failures: ["a", "b", "c", "d"])
        #expect(OrganiseFolders.status(of: outcome, place: "Live") == .error(
            "2 moved to Live · 1 renamed, as the name was taken · 1 already there · a · b · c · and 1 more not moved"))
    }

    /// A row dragged from another window is not files.
    @Test func onlyAFilesDragIsRead() throws {
        let drag = OrganiseFilesDrag(organiseItemIDs: [UUID(), UUID()])
        let data = try JSONEncoder().encode(drag)
        #expect(try JSONDecoder().decode(OrganiseFilesDrag.self, from: data) == drag)
        #expect(throws: (any Error).self) {
            try JSONDecoder().decode(OrganiseFilesDrag.self, from: Data(UUID().uuidString.utf8))
        }
    }
}
