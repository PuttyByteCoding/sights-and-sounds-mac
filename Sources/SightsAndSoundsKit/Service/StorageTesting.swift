import Foundation

/// The Storage Speed window's history. The tests themselves are a job,
/// asked for like any other, and run on the Mac that holds the library.
public protocol StorageTesting: Sendable {
    /// Every test made, newest first.
    func storageTests() async throws -> [StorageTest]

    /// What else was going on when a test ran.
    func setStorageTestNote(id: UUID, note: String) async throws

    func deleteStorageTest(id: UUID) async throws
}

// MARK: - On this Mac

extension LocalLibraryService {
    public func storageTests() async throws -> [StorageTest] { try library.storageTests() }

    public func setStorageTestNote(id: UUID, note: String) async throws {
        try library.setStorageTestNote(id, note)
    }

    public func deleteStorageTest(id: UUID) async throws { try library.deleteStorageTest(id) }
}
