import Foundation
import GRDB

/// Finds which files have a text file of their own — `show.txt` beside
/// `show.mp4` — so that they can be filtered for and gone through in Tag
/// Analysis.
///
/// Nothing tells the app when a text file is put beside a video, so every
/// run looks at every folder again. That is one listing for each folder
/// that holds items; no text file is opened. A folder or a source that
/// cannot be read keeps what was known of it: not seen is not gone.
public struct TextFileJob: Job {
    public static let kind = "textFiles.sweep"

    let fileAccess: any FileAccess

    public init(payload: Data?) throws { fileAccess = LiveFileAccess() }

    /// For tests: a stand-in volume.
    init(fileAccess: any FileAccess) { self.fileAccess = fileAccess }

    public func run(_ context: JobContext) async throws {
        let library = context.library
        let (sources, items) = try await library.read { db in
            (try Source.fetchAll(db),
             try MediaItem.filter(sql: "parentMediaItemID IS NULL").fetchAll(db))
        }
        let bySource = Dictionary(grouping: items, by: \.sourceID)
        var with = 0, without = 0, unread = 0, looked = 0
        let work = sources
            .filter { $0.enabled && $0.isOnline(using: fileAccess) }
            .map { source in (source, Dictionary(grouping: bySource[source.id] ?? [], by: \.folderPath)) }
        let total = work.reduce(0) { $0 + $1.1.count }
        await context.reportProgress(current: 0, total: total)

        for (source, folders) in work {
            let root = URL(fileURLWithPath: source.rootPath, isDirectory: true)
            // Written a source at a time: a window showing the library is
            // told once, not once for each folder.
            var found: [(item: MediaItem, hasTextFile: Bool)] = []
            for (path, items) in folders.sorted(by: { $0.key < $1.key }) {
                try await context.checkCancellation()
                try await context.stepAsideIfAnImportIsWaiting()
                let folder = path.isEmpty ? root : root.appendingPathComponent(path, isDirectory: true)
                do {
                    let stems = try await Blocking.run { [fileAccess] in
                        try SidecarFiles.textFileStems(in: folder, fileAccess: fileAccess)
                    }
                    found += items.map { ($0, stems.contains(SidecarFiles.stem(of: $0.fileName))) }
                } catch {
                    unread += 1
                    AppLog.shared.warning("textFiles", "could not read \(path.isEmpty ? source.name : path): \(error)")
                }
                looked += 1
                await context.reportProgress(current: looked, total: total)
            }
            with += found.count(where: \.hasTextFile)
            without += found.count { !$0.hasTextFile }
            try await library.writer.write { [found] db in
                for (item, has) in found { try LibraryDatabase.recordTextFile(has, for: item, in: db) }
            }
        }
        var summary = "\(with) with a text file, \(without) without"
        if unread > 0 { summary += ", \(unread) folder\(unread == 1 ? "" : "s") could not be read" }
        await context.setSummary(summary)
    }
}

extension LibraryDatabase {
    /// Write down what was seen beside a file — unless the file has gone
    /// or moved since, when what was seen was beside its old place.
    static func recordTextFile(_ has: Bool, for item: MediaItem, in db: Database) throws {
        try db.execute(
            sql: """
            INSERT INTO textFileState (mediaItemID, hasTextFile) \
            SELECT id, ? FROM mediaItem WHERE id = ? AND relativePath = ? \
            ON CONFLICT (mediaItemID) DO UPDATE SET hasTextFile = excluded.hasTextFile \
            WHERE hasTextFile <> excluded.hasTextFile
            """,
            arguments: [has, item.id, item.relativePath])
    }

    func recordTextFile(_ has: Bool, for item: MediaItem) throws {
        try writer.write { try Self.recordTextFile(has, for: item, in: $0) }
    }

    /// Look again for one file, where something suggests its answer may
    /// be out of date. One nobody has looked for is left to the sweep,
    /// and one that cannot be looked for keeps its answer.
    func recheckTextFile(of itemID: UUID, fileAccess: any FileAccess) {
        do {
            let known = try writer.read { db in
                try Bool.fetchOne(
                    db, sql: "SELECT hasTextFile FROM textFileState WHERE mediaItemID = ?", arguments: [itemID])
            }
            guard let known, let item = try writer.read({ try MediaItem.fetchOne($0, key: itemID) }),
                  let url = try? resolvedFileURL(for: item, fileAccess: fileAccess)
            else { return }
            let has = try SidecarFiles.textFileStems(
                in: url.deletingLastPathComponent(), fileAccess: fileAccess)
                .contains(SidecarFiles.stem(of: item.fileName))
            if has != known { try recordTextFile(has, for: item) }
        } catch {
            AppLog.shared.warning("textFiles", "could not look for a text file: \(error)")
        }
    }

    /// Whether some file in an enabled source has yet to be looked for,
    /// so that finding none so far means nothing.
    static func textFilesUnknown(_ db: Database) throws -> Bool {
        try Bool.fetchOne(
            db,
            sql: """
            SELECT EXISTS (SELECT 1 FROM mediaItem \
            WHERE parentMediaItemID IS NULL AND \(FilterCompiler.Baseline.enabledSource) \
            AND NOT EXISTS (SELECT 1 FROM textFileState WHERE textFileState.mediaItemID = mediaItem.id))
            """) ?? false
    }

    public func textFileStatus() throws -> SweepStatus {
        try writer.read { db in
            SweepStatus(
                missing: try Int.fetchOne(
                    db,
                    sql: """
                    SELECT COUNT(*) FROM mediaItem WHERE parentMediaItemID IS NULL \
                    AND NOT EXISTS (SELECT 1 FROM textFileState \
                                    WHERE textFileState.mediaItemID = mediaItem.id)
                    """) ?? 0,
                failed: 0)
        }
    }

    public func resetTextFiles() throws {
        try writer.write { try $0.execute(sql: "DELETE FROM textFileState") }
    }
}
