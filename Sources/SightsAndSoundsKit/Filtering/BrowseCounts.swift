import Foundation
import GRDB

/// The numbers down the browse sidebar: how many items each source,
/// folder-free tag, empty category and status flag would show.
///
/// They are counted under the **listing baseline** — the selected media
/// kinds, enabled sources, live rows — and deliberately *not* under the
/// active filter. A count that fell to zero the moment you started
/// filtering would answer a question nobody asked; what these answer is
/// "if I clicked this, what is behind it".
///
/// Zero is a value, not an absence: a tag with no items under the current
/// kinds renders dimmed rather than disappearing, because "exists but
/// unused for this kind" is exactly the information (#96).
public struct BrowseCounts: Sendable, Equatable, Codable {
    public var total: Int = 0
    public var bySource: [UUID: Int] = [:]
    public var byTag: [UUID: Int] = [:]
    /// Items carrying no tag at all from that category — the count on the
    /// `Missing — no <Category> tag` row.
    public var missingByCategory: [UUID: Int] = [:]
    public var byStatus: [StatusFlag: Int] = [:]
    /// The status flags to offer. Identical File is counted only in a
    /// library that uses MD5; in another there are no hashes, or old
    /// ones, and the row would say "0" about files nobody compared. Has
    /// Text File, likewise, says 0 only when every file was looked for.
    public var offeredFlags: [StatusFlag] {
        StatusFlag.allCases.filter {
            ($0 != .identicalFile && $0 != .hasTextFile) || byStatus[$0] != nil
        }
    }
    /// Counted across EVERY kind, not just the selected ones — the media
    /// type rows are the one place the selection must not narrow the
    /// numbers, or an unselected kind would always read zero and look
    /// empty rather than unselected.
    public var byKind: [MediaKind: Int] = [:]

    public init() {}
}

extension LibraryDatabase {
    /// Per-tag counts under the ACTIVE filter: "if I added this, how many
    /// would survive". The number to show while filtering, where
    /// `browseCounts` answers the different question of what is behind a
    /// tag in the library as a whole.
    ///
    /// **Every** tag is counted under the whole filter, including tags in
    /// the same category as the terms doing the filtering. So requiring
    /// Band ▸ Phish leaves every other Band tag reading zero, because
    /// nothing carries both — which is the literal truth of "if I added
    /// this, how many would survive", and the number asked for.
    ///
    /// The faceted alternative (drop a category's own terms when counting
    /// its tags) keeps a category browsable while it is filtered, at the
    /// cost of showing a number that is not the answer to the question
    /// the row is asking. That was tried first and rejected: switching
    /// bands means clearing the first one, and the honest zero — struck
    /// through and sunk to the bottom by the sidebar — is the more useful
    /// signal down a list of thousands.
    ///
    /// One query for every tag, not one per category, so this is cheaper
    /// than the faceted version it replaces.
    ///
    /// A tag with nothing surviving is present with a zero, never absent.
    /// The sidebar sinks and strikes zeros, and "no matching items" is a
    /// different fact from "no data" — only one of them should be shown.
    public func filteredTagCounts(kinds: MediaKinds, filter: MediaFilter) throws -> [UUID: Int] {
        guard !filter.isEmpty else { return [:] }
        let compiled = FilterCompiler.compile(filter: filter, kinds: kinds)
        return try writer.read { db in
            // Seed every tag at zero first: a tag the filter leaves
            // nothing for must READ zero rather than fall back to its
            // library-wide count.
            var counts: [UUID: Int] = [:]
            for id in try UUID.fetchAll(db, sql: "SELECT id FROM tag") { counts[id] = 0 }

            let rows = try Row.fetchAll(
                db,
                sql: """
                SELECT mediaItemTag.tagID AS id, COUNT(*) AS n FROM mediaItemTag \
                JOIN (\(compiled.sql)) AS matched ON matched.id = mediaItemTag.mediaItemID \
                GROUP BY mediaItemTag.tagID
                """,
                arguments: compiled.arguments)
            for row in rows { counts[row["id"] as UUID] = row["n"] as Int }
            return counts
        }
    }

    /// The `Missing — no <Category> tag` rows, counted under the active
    /// filter, so they narrow alongside the tags they sit with. Without
    /// this they stayed on library-wide numbers while every tag around
    /// them moved, which reads as a row that has stopped working.
    ///
    /// One query for every category: the filter runs once.
    public func filteredMissingCategoryCounts(
        kinds: MediaKinds, filter: MediaFilter
    ) throws -> [UUID: Int] {
        guard !filter.isEmpty else { return [:] }
        let compiled = FilterCompiler.compile(filter: filter, kinds: kinds)
        return try writer.read { db in
            try Self.missingByCategory(
                db, matching: "SELECT id FROM (\(compiled.sql))", compiled.arguments)
        }
    }

    /// Per category, how many of the matched items carry no tag from it —
    /// in one query. Asking each category separately re-ran the whole
    /// match (filter, search and all) once per category on every refresh:
    /// the matched items are counted once here, the ones carrying each
    /// category are counted in one grouped pass, and the difference is
    /// the missing count. Every category is present, zero or not.
    static func missingByCategory(
        _ db: Database, matching matchedSQL: String, _ arguments: StatementArguments
    ) throws -> [UUID: Int] {
        let rows = try Row.fetchAll(
            db,
            sql: """
            WITH matched AS MATERIALIZED (\(matchedSQL)), \
            carrying AS ( \
                SELECT tag.tagCategoryID AS categoryID, \
                       COUNT(DISTINCT mediaItemTag.mediaItemID) AS n \
                FROM mediaItemTag \
                JOIN tag ON tag.id = mediaItemTag.tagID \
                JOIN matched ON matched.id = mediaItemTag.mediaItemID \
                GROUP BY tag.tagCategoryID) \
            SELECT tagCategory.id AS id, \
                   (SELECT COUNT(*) FROM matched) - COALESCE(carrying.n, 0) AS n \
            FROM tagCategory LEFT JOIN carrying ON carrying.categoryID = tagCategory.id
            """,
            arguments: arguments)
        return Dictionary(uniqueKeysWithValues: rows.map { ($0["id"] as UUID, $0["n"] as Int) })
    }

    /// Every sidebar count in one read. One pass rather than a query per
    /// row: at library size, a count per tag row is the N+1 that made the
    /// web app's browse panel take seconds to open.
    public func browseCounts(kinds: MediaKinds) throws -> BrowseCounts {
        let base = FilterCompiler.Baseline.sql(kinds)
        // Auto-hide is part of every listing, so it is part of every
        // count: "All Items 10" over a grid of 9 is a number that lies.
        let baseline = (
            sql: "\(base.sql) AND \(FilterCompiler.Baseline.notHidden)", args: base.args)
        return try writer.read { db in
            var counts = BrowseCounts()

            counts.total = try Int.fetchOne(
                db,
                sql: "SELECT COUNT(*) FROM mediaItem WHERE \(baseline.sql)",
                arguments: StatementArguments(baseline.args)) ?? 0

            let sourceRows = try Row.fetchAll(
                db,
                sql: """
                SELECT mediaItem.sourceID AS id, COUNT(*) AS n FROM mediaItem \
                WHERE \(baseline.sql) GROUP BY mediaItem.sourceID
                """,
                arguments: StatementArguments(baseline.args))
            counts.bySource = Dictionary(
                uniqueKeysWithValues: sourceRows.map { ($0["id"] as UUID, $0["n"] as Int) })

            let tagRows = try Row.fetchAll(
                db,
                sql: """
                SELECT mediaItemTag.tagID AS id, COUNT(*) AS n FROM mediaItemTag \
                JOIN mediaItem ON mediaItem.id = mediaItemTag.mediaItemID \
                WHERE \(base.sql) \
                AND \(FilterCompiler.Baseline.notHiddenExceptCountedTag) \
                GROUP BY mediaItemTag.tagID
                """,
                arguments: StatementArguments(base.args))
            counts.byTag = Dictionary(
                uniqueKeysWithValues: tagRows.map { ($0["id"] as UUID, $0["n"] as Int) })

            // Every category in one query, not a scan per category.
            counts.missingByCategory = try Self.missingByCategory(
                db, matching: "SELECT mediaItem.id FROM mediaItem WHERE \(baseline.sql)",
                StatementArguments(baseline.args))

            // Every flag in one row: a SUM each over the same scan, not a
            // scan each.
            let usesMD5 = try LibraryInfo.fetchOne(db)?.usesMD5 ?? false
            let flags = StatusFlag.allCases.filter { usesMD5 || $0 != .identicalFile }
            let sums = flags.enumerated().map { index, flag in
                "SUM(CASE WHEN \(FilterCompiler.Baseline.status(flag)) THEN 1 ELSE 0 END) AS f\(index)"
            }
            if let row = try Row.fetchOne(
                db,
                sql: "SELECT \(sums.joined(separator: ", ")) FROM mediaItem WHERE \(baseline.sql)",
                arguments: StatementArguments(baseline.args)) {
                for (index, flag) in flags.enumerated() {
                    counts.byStatus[flag] = row["f\(index)"] as Int? ?? 0
                }
            }
            if counts.byStatus[.hasTextFile] == 0, try Self.textFilesUnknown(db) {
                counts.byStatus[.hasTextFile] = nil
            }

            let base = FilterCompiler.Baseline.sql(.all)
            let allKinds = (
                sql: "\(base.sql) AND \(FilterCompiler.Baseline.notHidden)", args: base.args)
            let kindRows = try Row.fetchAll(
                db,
                sql: """
                SELECT mediaItem.kind AS kind, COUNT(*) AS n FROM mediaItem \
                WHERE \(allKinds.sql) GROUP BY mediaItem.kind
                """,
                arguments: StatementArguments(allKinds.args))
            for row in kindRows {
                if let kind = MediaKind(rawValue: row["kind"] as Int) {
                    counts.byKind[kind] = row["n"] as Int
                }
            }

            return counts
        }
    }
}

extension LibraryDatabase {
    /// Which tags each of the given items wears — the raw material for a
    /// player's queue rail, which counts tags over the queue's own items
    /// rather than the listing. Every asked-for item is present (an
    /// untagged one with an empty set); nothing else is.
    public func tagIDsByItem(forItems ids: [UUID]) throws -> [UUID: Set<UUID>] {
        guard !ids.isEmpty else { return [:] }
        return try writer.read { db in
            var membership: [UUID: Set<UUID>] = Dictionary(
                uniqueKeysWithValues: Set(ids).map { ($0, Set<UUID>()) })
            let marks = Array(repeating: "?", count: ids.count).joined(separator: ",")
            let rows = try Row.fetchAll(
                db,
                sql: "SELECT mediaItemID, tagID FROM mediaItemTag WHERE mediaItemID IN (\(marks))",
                arguments: StatementArguments(ids))
            for row in rows {
                membership[row["mediaItemID"] as UUID, default: []].insert(row["tagID"] as UUID)
            }
            return membership
        }
    }
}
