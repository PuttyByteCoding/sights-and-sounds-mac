import Foundation
import GRDB

/// One measured test of a source's storage, kept so that a slow day can
/// be compared with a good one. The note says what else was going on: the
/// app can measure the server, not know that it was being backed up.
public struct StorageTest: Codable, Equatable, Identifiable, Sendable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "storageTest"

    public enum Kind: String, Codable, Sendable, CaseIterable {
        /// Reading the library's own files, start to end, as playing does.
        case stream
        /// Writing a new file.
        case copy
    }

    public var id: UUID
    public var sourceID: UUID
    /// As it was called then: the history outlives the source.
    public var sourceName: String
    public var kind: Kind
    public var testedAt: Date
    public var bytes: Int64
    /// Time spent reading or writing, and nothing else.
    public var seconds: Double
    /// From asking for a file to its first bytes; for a copy, to the
    /// first piece being taken.
    public var firstByteSeconds: Double
    public var note: String

    public init(
        id: UUID = UUID(), sourceID: UUID, sourceName: String, kind: Kind, testedAt: Date = Date(),
        bytes: Int64, seconds: Double, firstByteSeconds: Double, note: String = ""
    ) {
        self.id = id
        self.sourceID = sourceID
        self.sourceName = sourceName
        self.kind = kind
        self.testedAt = testedAt
        self.bytes = bytes
        self.seconds = seconds
        self.firstByteSeconds = firstByteSeconds
        self.note = note
    }

    public var bytesPerSecond: Double { seconds > 0 ? Double(bytes) / seconds : 0 }
    /// In the megabytes a drive's box means: a million bytes.
    public var megabytesPerSecond: Double { bytesPerSecond / 1_000_000 }
}

extension LibraryDatabase {
    /// Every test, newest first.
    public func storageTests() throws -> [StorageTest] {
        try writer.read { try StorageTest.order(sql: "testedAt DESC, rowid DESC").fetchAll($0) }
    }

    public func setStorageTestNote(_ id: UUID, _ note: String) throws {
        try writer.write { db in
            try db.execute(sql: "UPDATE storageTest SET note = ? WHERE id = ?", arguments: [note, id])
        }
    }

    public func deleteStorageTest(_ id: UUID) throws {
        try writer.write { db in _ = try StorageTest.deleteOne(db, key: id) }
    }
}
