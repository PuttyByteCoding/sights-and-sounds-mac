import Foundation
import Testing

@testable import SightsAndSoundsKit

/// Background Tasks asks for a library's lane once a second. The lane
/// asked the runner whether it was paused, and the runner may be waiting
/// for its turn to write behind an import or a sweep: the question
/// waited too, and the window emptied its list and said "not answering".
@Suite struct JobLaneWhileWritingTests {
    final class Flag: @unchecked Sendable {
        private let lock = NSLock()
        private var value = false
        var isSet: Bool { lock.withLock { value } }
        func set() { lock.withLock { value = true } }
    }

    @Test(.timeLimit(.minutes(1)))
    func aLaneIsReadWhileTheRunnerWaitsToWrite() async throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("lane-writing-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        // A file: in memory there is one connection, for reads as well.
        let library = try LibraryDatabase.open(at: folder.appendingPathComponent("L.sqlite"))
        try library.ensureInfo(name: "Lane")
        let runner = JobRunner(library: library, paused: true)
        _ = try await runner.enqueue(ImportJob.self)
        let service = LocalLibraryService(library: library, runner: runner)

        // Somebody else is writing, until told to stop.
        let writing = Flag(), written = Flag()
        let release = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            try? library.writer.write { _ in
                writing.set()
                _ = release.wait(timeout: .now() + 20)
            }
            written.set()
        }
        for _ in 0..<500 where !writing.isSet { try await Task.sleep(for: .milliseconds(5)) }
        try #require(writing.isSet)
        // The runner has something to write, and waits its turn.
        let waiting = Task { try await runner.enqueue(ImportJob.self) }
        try await Task.sleep(for: .milliseconds(200))

        let answered = Flag()
        let ask = Task {
            let lane = try await service.jobLane(limit: 40)
            answered.set()
            return lane
        }
        for _ in 0..<300 where !answered.isSet { try await Task.sleep(for: .milliseconds(10)) }
        #expect(answered.isSet, "the lane waited for the writer")
        #expect(!written.isSet)
        release.signal()
        _ = try await waiting.value
        let lane = try await ask.value
        #expect(lane.jobs.count == 1 && lane.isPaused == true)
        try library.close()
    }
}
