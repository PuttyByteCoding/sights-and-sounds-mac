import Foundation
import SightsAndSoundsKit
import Testing

@testable import SightsAndSoundsApp

/// An import writes a file at a time, for hours. A window that began a
/// whole reload for each write, without waiting for the last, had them
/// running over each other on every core.
@Suite(.serialized) @MainActor struct ReloadsDoNotPileUpTests {
    private func waitUntil(_ condition: @MainActor () -> Bool) async throws {
        let end = ContinuousClock.now + .seconds(20)
        while ContinuousClock.now < end, !condition() { try await Task.sleep(for: .milliseconds(10)) }
        #expect(condition(), "timed out waiting")
    }

    @Test func changesDuringAReloadShareTheNextOne() async throws {
        let library = try LibraryDatabase.openInMemory()
        try library.ensureInfo(name: "Pile")
        let source = Source(name: "S", rootPath: FileManager.default.temporaryDirectory.path)
        try await library.writer.write { try source.insert($0) }
        let runner = JobRunner(library: library)
        let stub = StubLibraryService(LocalLibraryService(library: library, runner: runner))
        let model = BrowseModel(libraryID: UUID(), library: library, runner: runner, service: stub)
        try await waitUntil { stub.answered("listing(_:)") >= 1 }

        let before = stub.calls("listing(_:)")
        var mostAtOnce = 0
        for n in 0..<12 {
            // Every reload is slow, as a large library's is.
            stub.delay("listing(_:)", by: .milliseconds(400))
            try await library.writer.write {
                try MediaItem(sourceID: source.id, kind: .video, relativePath: "\(n).mp4").insert($0)
            }
            try await Task.sleep(for: .milliseconds(120))
            mostAtOnce = max(
                mostAtOnce, stub.calls("listing(_:)") - stub.answered("listing(_:)"))
        }
        // The last write is on screen in the end, whatever was skipped.
        try await waitUntil { model.items.count == 12 }
        #expect(mostAtOnce <= 1)
        #expect(stub.calls("listing(_:)") - before <= 6)
    }

    /// Edits by hand come a few at a time and are answered at once; only a
    /// long run of changes is made to wait.
    @Test func onlyALongRunOfReloadsRests() {
        #expect(ReloadPace.rest(after: 1, took: .seconds(1)) == .zero)
        #expect(ReloadPace.rest(after: 3, took: .seconds(1)) == .zero)
        #expect(ReloadPace.rest(after: 4, took: .milliseconds(200)) == .milliseconds(600))
        #expect(ReloadPace.rest(after: 50, took: .seconds(30)) == ReloadPace.longestRest)
    }
}
