import Foundation
import GRDB
import Testing

@testable import SightsAndSoundsKit

/// The Identical File flag: what it finds, and that a library which does
/// not use MD5 is not offered it.
@Suite struct IdenticalFileFlagTests {
    struct Fixture {
        let library: LibraryDatabase
        let on = Source(name: "On", rootPath: "/tmp/sas-identical-on")
        let off = Source(name: "Off", rootPath: "/tmp/sas-identical-off", enabled: false)

        init() throws {
            library = try LibraryDatabase.openInMemory()
            try library.ensureInfo(name: "Identical")
            try library.useMD5()
            try library.writer.write { [on, off] db in
                try on.insert(db)
                try off.insert(db)
            }
        }

        @discardableResult
        func add(_ path: String, hash: String?, in source: Source? = nil, parent: UUID? = nil) throws -> MediaItem {
            var item = MediaItem(sourceID: (source ?? on).id, kind: .video, relativePath: path)
            item.contentHash = hash
            item.parentMediaItemID = parent
            if parent != nil {
                item.clipStartSeconds = 1
                item.clipEndSeconds = 2
            }
            let made = item
            try library.writer.write { try made.insert($0) }
            return made
        }

        func flagged() throws -> [String] {
            try library.mediaItems(matching: MediaFilter(required: [.status(.identicalFile)]), kinds: .video)
                .map(\.relativePath).sorted()
        }
    }

    @Test func itFindsEveryFileThatSharesItsHash() throws {
        let f = try Fixture()
        try f.add("a.mp4", hash: "one")
        try f.add("copies/a.mp4", hash: "one")
        try f.add("copies/a 2.mp4", hash: "one")
        try f.add("alone.mp4", hash: "two")
        try f.add("unhashed 1.mp4", hash: nil)
        try f.add("unhashed 2.mp4", hash: nil)
        #expect(try f.flagged() == ["a.mp4", "copies/a 2.mp4", "copies/a.mp4"])
        #expect(try f.library.browseCounts(kinds: .video).byStatus[.identicalFile] == 3)
    }

    /// A segment is a part of its parent's file, not a copy of it.
    @Test func aSegmentIsNeverOneNorMakesOne() throws {
        let f = try Fixture()
        let parent = try f.add("a.mp4", hash: "one")
        try f.add("a.mp4#1", hash: "one", parent: parent.id)
        #expect(try f.flagged().isEmpty)
        try f.add("b.mp4", hash: "one")
        #expect(try f.flagged() == ["a.mp4", "b.mp4"])
    }

    /// A twin nobody can be shown would leave a flag with no reason.
    @Test func aTwinInADisabledSourceDoesNotCount() throws {
        let f = try Fixture()
        try f.add("a.mp4", hash: "one")
        try f.add("b.mp4", hash: "one", in: f.off)
        #expect(try f.flagged().isEmpty)
    }

    /// Off, the hashes are kept but no longer kept up, so there is no
    /// count, and with no count the flag is not offered.
    @Test func aLibraryThatDoesNotUseMD5IsNotOfferedIt() async throws {
        let f = try Fixture()
        #expect(try f.library.browseCounts(kinds: .video).offeredFlags == StatusFlag.allCases)
        try await LocalLibraryService(library: f.library).setUsesMD5(false)
        let counts = try f.library.browseCounts(kinds: .video)
        #expect(counts.byStatus[.identicalFile] == nil)
        #expect(counts.offeredFlags == StatusFlag.allCases.filter { $0 != .identicalFile })
    }

    /// Nothing says a hash was written, on purpose, so the windows are
    /// told once, when the sweep ends, and when the setting is switched.
    @Test(.timeLimit(.minutes(1)))
    func theWindowsHearWhenASweepEndsAndWhenTheSettingChanges() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("sas-identical-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let f = try Fixture()
        let source = Source(name: "Real", rootPath: root.path)
        try await f.library.writer.write { try source.insert($0) }
        for name in ["a.mp4", "b.mp4"] {
            try Data("same".utf8).write(to: root.appendingPathComponent(name))
            try f.add(name, hash: nil, in: source)
        }
        let service = LocalLibraryService(library: f.library)
        // The inserts above are delivered before anything is listened for.
        try await Task.sleep(for: .milliseconds(300))
        var changes = service.changes().makeAsyncIterator()

        try await ContentHashJob(payload: nil).run(ImportJobReportTests.Report().context(f.library))
        #expect(await changes.next()?.domains == [.items])
        #expect(try f.flagged() == ["a.mp4", "b.mp4"])
        try await service.setUsesMD5(false)
        #expect(await changes.next()?.domains == [.items])
    }
}
