import Foundation

public enum StorageTestError: Error, CustomStringConvertible, Equatable {
    case nothingToRead(String)
    case notEnoughRoom(String)
    case cannotWrite(String)

    public var description: String {
        switch self {
        case .nothingToRead(let name): "none of the library's files in “\(name)” could be read"
        case .notEnoughRoom(let name): "“\(name)” has too little free space for the copy test"
        case .cannotWrite(let reason): "the test file could not be written: \(reason)"
        }
    }
}

/// Times reading and writing. Only the reading and writing: what the
/// caller does between pieces, such as saving progress, is not counted.
enum StorageMeter {
    struct Reading: Equatable {
        var bytes: Int64 = 0
        var seconds: Double = 0
        var firstByteSeconds: Double = 0
    }

    static let piece = 4 << 20

    /// The test file: hidden, and of no type a scan takes, so nothing
    /// lists it however long it is there.
    static let filePrefix = ".sas-storage-test-"
    static let fileSuffix = ".tmp"
    /// How old a test file must be to be one left behind, rather than
    /// one another Mac is writing now.
    static let abandonedAfter: TimeInterval = 3_600

    /// Reads files in turn until `limit`, no more than `perFile` of each,
    /// asking the Mac not to answer from memory. A file that cannot be
    /// opened is passed over.
    static func read(
        _ files: [URL], limit: Int64, perFile: Int64,
        between: (Int64) async throws -> Void
    ) async throws -> Reading {
        var reading = Reading()
        var firsts: [Double] = []
        for file in files where reading.bytes < limit {
            var spent = 0.0
            var opened: FileHandle?
            spent += time { opened = try? FileHandle(forReadingFrom: file) }
            guard let handle = opened else { continue }
            defer { try? handle.close() }
            _ = fcntl(handle.fileDescriptor, F_NOCACHE, 1)
            var ofThisFile: Int64 = 0
            while ofThisFile < perFile, reading.bytes < limit {
                let want = Int(min(Int64(piece), perFile - ofThisFile, limit - reading.bytes))
                var got = 0
                var failure: (any Error)?
                spent += time {
                    do {
                        try autoreleasepool { got = try handle.read(upToCount: want)?.count ?? 0 }
                    } catch { failure = error }
                }
                if let failure { throw failure }
                guard got > 0 else { break }
                if ofThisFile == 0 { firsts.append(spent) }
                ofThisFile += Int64(got)
                reading.bytes += Int64(got)
                reading.seconds += spent
                spent = 0
                try await between(reading.bytes)
            }
        }
        reading.firstByteSeconds = firsts.isEmpty ? 0 : firsts.reduce(0, +) / Double(firsts.count)
        return reading
    }

    /// Writes a file of `bytes` into a folder, has it put on the disk,
    /// and deletes it, whether or not it was finished.
    static func copy(
        into folder: URL, bytes: Int64, between: (Int64) async throws -> Void
    ) async throws -> Reading {
        let file = folder.appendingPathComponent("\(filePrefix)\(UUID().uuidString)\(fileSuffix)")
        // Only ever a new file: O_EXCL refuses one that is there.
        let descriptor = open(file.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        guard descriptor >= 0 else {
            throw StorageTestError.cannotWrite(String(cString: strerror(errno)))
        }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer {
            try? handle.close()
            do {
                try FileManager.default.removeItem(at: file)
            } catch {
                AppLog.shared.warning("storage", "could not remove the test file \(file.lastPathComponent): \(error)")
            }
        }
        _ = fcntl(descriptor, F_NOCACHE, 1)
        // Noise, and different in every block, so that a server which
        // compresses or shares equal blocks has it all to write.
        var noise = Data(count: piece)
        noise.withUnsafeMutableBytes { arc4random_buf($0.baseAddress!, $0.count) }
        var reading = Reading()
        var block: UInt64 = 0
        while reading.bytes < bytes {
            noise.withUnsafeMutableBytes { raw in
                for offset in stride(from: 0, to: raw.count, by: 4_096) {
                    raw.storeBytes(of: block, toByteOffset: offset, as: UInt64.self)
                    block += 1
                }
            }
            let count = Int(min(Int64(piece), bytes - reading.bytes))
            var failure: (any Error)?
            let spent = time {
                do { try handle.write(contentsOf: noise.prefix(count)) } catch { failure = error }
            }
            if let failure { throw StorageTestError.cannotWrite(failure.localizedDescription) }
            if reading.bytes == 0 { reading.firstByteSeconds = spent }
            reading.bytes += Int64(count)
            reading.seconds += spent
            try await between(reading.bytes)
        }
        // Not written until it is on the other side.
        var synced: Int32 = 0
        reading.seconds += time { synced = fsync(descriptor) }
        guard synced == 0 else { throw StorageTestError.cannotWrite(String(cString: strerror(errno))) }
        return reading
    }

    /// Test files left by a run the app did not live to finish.
    static func removeAbandoned(in folder: URL, now: Date = Date()) {
        let listed = (try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey])) ?? []
        for file in listed
        where file.lastPathComponent.hasPrefix(filePrefix) && file.lastPathComponent.hasSuffix(fileSuffix) {
            let values = try? file.resourceValues(forKeys: [.contentModificationDateKey, .isRegularFileKey])
            guard values?.isRegularFile == true, let written = values?.contentModificationDate,
                  now.timeIntervalSince(written) > abandonedAfter
            else { continue }
            try? FileManager.default.removeItem(at: file)
        }
    }

    private static func time(_ work: () -> Void) -> Double {
        let start = ContinuousClock.now
        work()
        return (ContinuousClock.now - start) / .seconds(1)
    }
}
