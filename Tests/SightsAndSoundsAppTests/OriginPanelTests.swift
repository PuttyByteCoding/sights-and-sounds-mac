import Foundation
@testable import SightsAndSoundsKit
import Testing

@testable import SightsAndSoundsApp

/// The player's Origin panel: what the File Origin sweep concluded about
/// the file on screen, read with the item and again when it changes.
@Suite @MainActor struct OriginPanelTests {
    private struct Rig {
        let library: LibraryDatabase
        let service: StubLibraryService
        let a: MediaItem
        let b: MediaItem
        let segmentOfA: MediaItem
    }

    /// The source is nowhere: the panel answers for the item on screen
    /// whether or not it can play.
    private func makeRig() async throws -> Rig {
        let library = try LibraryDatabase.openInMemory()
        try library.ensureInfo(name: "Origins")
        let source = Source(name: "S", rootPath: "/tmp/sas-origin-\(UUID().uuidString)")
        let a = MediaItem(sourceID: source.id, kind: .video, relativePath: "a.mp4", needsReview: false)
        let b = MediaItem(sourceID: source.id, kind: .video, relativePath: "b.mp4", needsReview: false)
        var segment = MediaItem(sourceID: source.id, kind: .video, relativePath: "a.mp4", needsReview: false)
        segment.parentMediaItemID = a.id
        segment.clipStartSeconds = 1
        segment.clipEndSeconds = 2
        let rows = [a, b, segment]
        try await library.writer.write { db in
            try source.insert(db)
            for row in rows { try row.insert(db) }
        }
        let service = StubLibraryService(
            LocalLibraryService(library: library, runner: JobRunner(library: library)))
        return Rig(library: library, service: service, a: a, b: b, segmentOfA: segment)
    }

    private func conclude(_ category: String, about item: MediaItem, in library: LibraryDatabase) throws {
        try library.replaceSignalConclusions(
            itemID: item.id, evidence: [],
            conclusions: [SignalConclusion(
                kind: .sourceCharacter, category: category, confidence: 0.8, supportedBy: [], contradictedBy: [])],
            rulesVersion: SignalRules.version)
    }

    private func player(_ rig: Rig, showing item: MediaItem) -> PlayerModel {
        let player = PlayerModel(
            request: PlayerRequest(libraryID: UUID(), itemID: item.id, playlist: [item.id], name: "One"),
            library: rig.library, appDatabase: nil, service: rig.service)
        // Not whatever this Mac's settings file says.
        player.panels.origin = true
        return player
    }

    private func waitUntil(_ condition: @MainActor () -> Bool) async throws {
        for _ in 0..<2_000 where !condition() { try await Task.sleep(for: .milliseconds(10)) }
        #expect(condition())
    }

    @Test func thePanelShowsTheItemsOwnOrigin() async throws {
        let rig = try await makeRig()
        try conclude("VHS-like", about: rig.a, in: rig.library)
        let player = player(rig, showing: rig.a)
        defer { player.shutdown() }
        try await waitUntil { player.origin.summary?.origins.first?.phrase == "Probably VHS-like" }

        // The next item has none, and must not wear the last one's.
        player.load(itemID: rig.b.id)
        try await waitUntil { player.item?.id == rig.b.id && player.origin.isRead }
        #expect(player.origin.summary == nil)
    }

    @Test func aSweepThatReachesTheItemShowsWithoutBeingAsked() async throws {
        let rig = try await makeRig()
        let player = player(rig, showing: rig.a)
        defer { player.shutdown() }
        try await waitUntil { player.item?.id == rig.a.id && player.origin.isRead }
        #expect(player.origin.summary == nil)

        try conclude("Film", about: rig.a, in: rig.library)

        try await waitUntil { player.origin.summary?.origins.first?.phrase == "Probably Film" }
    }

    @Test func anAnswerAboutTheLastItemIsDropped() async throws {
        let rig = try await makeRig()
        try conclude("VHS-like", about: rig.a, in: rig.library)
        try conclude("Film", about: rig.b, in: rig.library)
        rig.service.holdAnswer("signalSummary(itemID:)", by: .milliseconds(400))
        let player = player(rig, showing: rig.a)
        defer { player.shutdown() }
        try await waitUntil { rig.service.calls("signalSummary(itemID:)") >= 1 }

        player.load(itemID: rig.b.id)
        try await waitUntil { rig.service.answered("signalSummary(itemID:)") >= 2 && player.panelLoadsInFlight == 0 }

        #expect(player.origin.summary?.origins.first?.phrase == "Probably Film")
    }

    @Test func aClosedPanelReadsNothingUntilItOpens() async throws {
        let rig = try await makeRig()
        try conclude("Film", about: rig.a, in: rig.library)
        let player = player(rig, showing: rig.a)
        player.panels.origin = false
        defer { player.shutdown() }
        try await waitUntil { player.item?.id == rig.a.id && player.panelLoadsInFlight == 0 }
        #expect(rig.service.calls("signalSummary(itemID:)") == 0)

        player.togglePanel(.origin)
        try await waitUntil { player.origin.summary != nil }
    }

    /// A segment is a range of its parent's file: that is what is examined.
    @Test func examiningASegmentExaminesItsFileAndSaysWhenItCouldNot() async throws {
        let rig = try await makeRig()
        let player = player(rig, showing: rig.segmentOfA)
        defer { player.shutdown() }
        try await waitUntil { player.item?.id == rig.segmentOfA.id && player.origin.isRead }

        player.examineOrigin()
        #expect(player.isExaminingOrigin)
        try await waitUntil { !player.isExaminingOrigin }

        let jobs = try await rig.library.read { try JobRecord.fetchAll($0) }
        let job = try #require(jobs.first { $0.kind == MediaSignalJob.kind })
        let payload = try JSONDecoder().decode(MediaSignalJob.Payload.self, from: try #require(job.payload))
        #expect(payload.itemIDs == [rig.a.id])
        // Its drive is not there, so there is still nothing to show, and
        // the panel must not go quietly back to its button.
        #expect(player.origin.summary == nil)
        #expect(player.origin.problem?.contains("drive") == true)

        // The complaint is about that file, not the next one.
        player.load(itemID: rig.b.id)
        try await waitUntil { player.item?.id == rig.b.id && player.origin.isRead }
        #expect(player.origin.problem == nil)
    }

    @Test func aRequestThatFailsSaysSo() async throws {
        let rig = try await makeRig()
        rig.service.fail("run(_:wait:)")
        let player = player(rig, showing: rig.a)
        defer { player.shutdown() }
        try await waitUntil { player.item?.id == rig.a.id && player.origin.isRead }
        player.examineOrigin()
        try await waitUntil { !player.isExaminingOrigin }
        #expect(player.origin.problem?.contains("stubbed failure") == true)
    }

    @Test func theSweepAndItsJobAreCalledFileOrigin() {
        #expect(SweepKind.signal.title == "File Origin")
        #expect(JobNames.displayName(MediaSignalJob.kind) == "File origin")
    }

    @Test func aFinishedFileOnlyConcernsThePanel() {
        #expect(BrowseRefresh.parts(for: [.origins]) == [])
    }
}
