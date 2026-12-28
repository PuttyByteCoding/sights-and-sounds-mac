import Foundation
import Testing

@testable import SightsAndSoundsKit

/// Files were probed one at a time, and on a server nearly all of a probe
/// is waiting for it.
@Suite struct ImportProbeTests {
    /// Counts probes under way, and how many there ever were at once.
    final class Meter: @unchecked Sendable {
        private let lock = NSLock()
        private var now = 0
        private var peak = 0
        private var total = 0
        func begin() { lock.withLock { now += 1; total += 1; peak = max(peak, now) } }
        func end() { lock.withLock { now -= 1 } }
        var most: Int { lock.withLock { peak } }
        var count: Int { lock.withLock { total } }
    }

    private func job(_ f: ImportJobReportTests.Fixture, meter: Meter) -> ImportJob {
        var job = ImportJob(payload: .init(sourceID: f.source.id), fileAccess: LiveFileAccess())
        job.probe = { url in
            meter.begin()
            // The first is the slowest, so finishing order is not path order.
            let index = Int(url.deletingPathExtension().lastPathComponent) ?? 0
            try? await Task.sleep(for: .milliseconds(80 - index * 6))
            meter.end()
            var result = ProbeResult()
            result.durationSeconds = Double(index)
            return result
        }
        return job
    }

    private func fixture() async throws -> ImportJobReportTests.Fixture {
        let f = try await ImportJobReportTests.Fixture()
        try FileManager.default.removeItem(at: f.root.appendingPathComponent("set"))
        try FileManager.default.createDirectory(
            at: f.root.appendingPathComponent("many"), withIntermediateDirectories: true)
        for index in 0..<10 {
            try Data("x".utf8).write(to: f.root.appendingPathComponent("many/\(index).m4a"))
        }
        return f
    }

    @Test func aFewFilesAreProbedAtOnceAndGoInInPathOrder() async throws {
        let f = try await fixture()
        defer { f.tearDown() }
        let meter = Meter()
        let report = ImportJobReportTests.Report()
        try await job(f, meter: meter).run(report.context(f.library))

        #expect(meter.most > 1 && meter.most <= ImportJob.probesAtOnce, "\(meter.most) at once")
        #expect(meter.count == 10)
        let rows = try await f.library.writer.read {
            try MediaItem.fetchAll($0, sql: "SELECT * FROM mediaItem ORDER BY rowid")
        }
        #expect(rows.map(\.relativePath) == (0..<10).map { "many/\($0).m4a" })
        // Each row has its own file's reading, not a neighbour's.
        #expect(rows.map(\.durationSeconds) == (0..<10).map { Double($0) })
        #expect(report.progressValues == Array(0...10))
    }

    @Test func whatIsAlreadyInIsNotProbedAgain() async throws {
        let f = try await fixture()
        defer { f.tearDown() }
        try await job(f, meter: Meter()).run(ImportJobReportTests.Report().context(f.library))
        let meter = Meter()
        let report = ImportJobReportTests.Report()
        try await job(f, meter: meter).run(report.context(f.library))
        #expect(meter.count == 0)
        #expect(report.summaryText?.hasPrefix("0 new, 10 already imported") == true)
    }

    /// Stopped between files: what was probed ahead does not go in.
    @Test func aStoppedImportInsertsNothingItHadOnlyProbed() async throws {
        let f = try await fixture()
        defer { f.tearDown() }
        let report = ImportJobReportTests.Report()
        report.cancelAfterChecks = 3
        await #expect(throws: CancellationError.self) {
            try await job(f, meter: Meter()).run(report.context(f.library))
        }
        #expect(try await f.library.writer.read { try MediaItem.fetchCount($0) } == 3)
        #expect(report.summaryText?.contains("7 not reached") == true)
    }
}
