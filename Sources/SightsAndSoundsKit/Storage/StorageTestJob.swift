import Foundation
import GRDB

/// Times a source's storage: reading the library's files from it, writing
/// a file to it, or both. It takes its turn in the library's queue, so
/// the library's own work is not what it measures.
public struct StorageTestJob: Job {
    public static let kind = "storage.speedTest"
    /// Someone is waiting on it, and a sweep would spoil the reading.
    public static let jumpsQueue = true

    /// Enough to outlast a server's burst, and short enough to wait for.
    public static let fullSize: Int64 = 1_000_000_000

    public struct Payload: Codable, Equatable, Sendable {
        public var sourceID: UUID
        public var kinds: [StorageTest.Kind]
        public var note: String
        public var bytes: Int64

        public init(
            sourceID: UUID, kinds: [StorageTest.Kind], note: String = "", bytes: Int64 = StorageTestJob.fullSize
        ) {
            self.sourceID = sourceID
            self.kinds = kinds
            self.note = note
            self.bytes = bytes
        }
    }

    let payload: Payload
    let fileAccess: any FileAccess

    public init(payload: Data?) throws {
        guard let payload, let decoded = try? JSONDecoder().decode(Payload.self, from: payload)
        else { throw UnknownJobKindError(kind: "\(Self.kind): missing payload") }
        self.payload = decoded
        fileAccess = LiveFileAccess()
    }

    public static func enqueue(on runner: JobRunner, _ payload: Payload) async throws -> JobRecord {
        try await runner.enqueue(StorageTestJob.self, payload: JSONEncoder().encode(payload))
    }

    public func run(_ context: JobContext) async throws {
        guard let source = try await context.library.read({
            try Source.fetchOne($0, key: payload.sourceID)
        }) else { throw ServiceError.noSuchSource }
        guard source.enabled, source.isOnline(using: fileAccess) else { throw MoveError.sourceUnavailable }
        let root = URL(fileURLWithPath: source.rootPath, isDirectory: true)
        StorageMeter.removeAbandoned(in: root)

        let megabytes = Int(payload.bytes / 1_000_000)
        var said: [String] = []
        for (index, kind) in payload.kinds.enumerated() {
            let before = index * megabytes
            let between: (Int64) async throws -> Void = { done in
                try await context.checkCancellation()
                await context.reportProgress(
                    current: before + Int(done / 1_000_000), total: payload.kinds.count * megabytes)
            }
            try await context.checkCancellation()
            let reading: StorageMeter.Reading
            switch kind {
            case .stream: reading = try await stream(from: root, source, in: context.library, between)
            case .copy: reading = try await copy(to: root, source, between)
            }
            let test = StorageTest(
                sourceID: source.id, sourceName: source.name, kind: kind,
                bytes: reading.bytes, seconds: reading.seconds,
                firstByteSeconds: reading.firstByteSeconds, note: payload.note)
            // Kept as each is done: a copy that fails does not take the
            // reading before it along.
            try await context.library.writer.write { try test.insert($0) }
            let speed = String(format: "%.0f MB/s", test.megabytesPerSecond)
            said.append(kind == .stream ? "streamed at \(speed)" : "copied at \(speed)")
            await context.setSummary("\(source.name): " + said.joined(separator: ", "))
        }
    }

    private func stream(
        from root: URL, _ source: Source, in library: LibraryDatabase,
        _ between: (Int64) async throws -> Void
    ) async throws -> StorageMeter.Reading {
        // Others each time: a server answers for the files it was last
        // asked for from its own memory.
        let paths = try await library.read { db in
            try String.fetchAll(
                db, sql: """
                    SELECT relativePath FROM mediaItem \
                    WHERE sourceID = ? AND parentMediaItemID IS NULL AND fileSize > 0 \
                    ORDER BY random() LIMIT 400
                    """, arguments: [source.id])
        }
        let reading = try await StorageMeter.read(
            paths.map { root.appendingPathComponent($0) },
            limit: payload.bytes, perFile: max(payload.bytes / 4, 1), between: between)
        guard reading.bytes > 0 else { throw StorageTestError.nothingToRead(source.name) }
        return reading
    }

    private func copy(
        to root: URL, _ source: Source, _ between: (Int64) async throws -> Void
    ) async throws -> StorageMeter.Reading {
        // Twice the file: a test must not be what fills a drive. A share
        // that will not say how much is free is tried.
        let free = try? root.resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity
        if let free, free > 0, Int64(free) < payload.bytes * 2 {
            throw StorageTestError.notEnoughRoom(source.name)
        }
        return try await StorageMeter.copy(into: root, bytes: payload.bytes, between: between)
    }
}
