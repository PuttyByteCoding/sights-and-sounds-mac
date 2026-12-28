import Foundation
import Observation
import SightsAndSoundsKit

/// Storage Speed, without its window: asking for a test, following it,
/// and the history with its notes.
@Observable @MainActor
final class StorageSpeed {
    private(set) var tests: [StorageTest] = []
    private(set) var hasRead = false
    /// The test asked for here, until it settles.
    private(set) var job: JobRecord?
    var status: StatusLineState?

    /// How often the running test is asked after.
    var pollInterval: Duration = .milliseconds(500)
    private let service: any LibraryService

    init(service: any LibraryService) {
        self.service = service
    }

    var isRunning: Bool { job != nil }

    func reload() async {
        do {
            tests = try await service.storageTests()
        } catch {
            status = .error("Could not read the history: \(error)")
        }
        hasRead = true
    }

    /// Runs a test and follows it to its end. The test is the library's:
    /// it goes on if the window is closed.
    func run(_ kinds: [StorageTest.Kind], on sourceID: UUID, note: String) async {
        guard job == nil, !kinds.isEmpty else { return }
        status = nil
        let payload = StorageTestJob.Payload(
            sourceID: sourceID, kinds: kinds, note: note.trimmingCharacters(in: .whitespacesAndNewlines))
        do {
            job = try await service.run(.storageTest(payload), wait: .none)
            while let current = job, current.state == .queued || current.state == .running {
                try await Task.sleep(for: pollInterval)
                job = try await service.job(id: current.id)
            }
            status = Self.status(of: job)
        } catch is CancellationError {
            // The window went; the test did not.
        } catch {
            status = .error("Could not run the test: \(error)")
        }
        job = nil
        await reload()
    }

    func stop() {
        guard let job else { return }
        let service = service
        Task { try? await service.cancelJob(id: job.id) }
    }

    func setNote(_ note: String, of id: UUID) async {
        guard let index = tests.firstIndex(where: { $0.id == id }), tests[index].note != note else { return }
        do {
            try await service.setStorageTestNote(id: id, note: note)
            if let index = tests.firstIndex(where: { $0.id == id }) { tests[index].note = note }
        } catch {
            status = .error("Could not save the note: \(error)")
        }
    }

    func delete(_ id: UUID) async {
        do {
            try await service.deleteStorageTest(id: id)
            tests.removeAll { $0.id == id }
        } catch {
            status = .error("Could not delete the test: \(error)")
        }
    }

    /// The source's usual speed at this kind of test: the middle one, so
    /// that one bad day does not move it. Nil until there are three.
    func usual(_ kind: StorageTest.Kind, of sourceID: UUID) -> Double? {
        let speeds = tests.filter { $0.kind == kind && $0.sourceID == sourceID }
            .map(\.megabytesPerSecond).sorted()
        guard speeds.count >= 3 else { return nil }
        let middle = speeds.count / 2
        return speeds.count.isMultiple(of: 2) ? (speeds[middle - 1] + speeds[middle]) / 2 : speeds[middle]
    }

    static func status(of job: JobRecord?) -> StatusLineState? {
        guard let job else { return nil }
        switch job.state {
        case .succeeded: return .notice(job.summary ?? "Done")
        case .cancelled: return .notice("Stopped")
        case .failed: return .error("The test failed: \(job.error ?? "no reason given")")
        case .queued, .running: return nil
        }
    }

    static func progress(of job: JobRecord) -> String {
        guard job.state == .running, let total = job.progressTotal, total > 0 else {
            return "Waiting for the library's queue…"
        }
        return "\(job.progressCurrent) of \(total) MB"
    }
}

extension StorageTest.Kind {
    var title: String {
        switch self {
        case .stream: "Stream"
        case .copy: "Copy"
        }
    }

    var explanation: String {
        switch self {
        case .stream: "Reads up to 1 GB of this library's files, as playing does"
        case .copy: "Writes a 1 GB file to the source, then deletes it"
        }
    }
}
