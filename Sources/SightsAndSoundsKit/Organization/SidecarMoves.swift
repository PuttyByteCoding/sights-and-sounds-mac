import Foundation
import GRDB

/// A video's own notes go where it goes.
///
/// `show.txt` and `show.json` beside `show.mp4` are its evidence in Tag
/// Analysis, found by name and folder alone. A move or a rename that took
/// only the video cut them off from it without a word.
extension LibraryDatabase {
    /// Tried as written, rather than found by listing the folder: a run
    /// of a thousand moves out of one folder on a server would list it a
    /// thousand times. Most drives ignore case; on one that does not,
    /// these are the spellings in use. The first found is the one taken:
    /// where case is ignored, both name the same file.
    static let sidecarSpellings = [["txt", "TXT"], ["json", "JSON"]]

    /// Take a file's sidecars from beside `from` to beside `to`, under
    /// the name it has there. Called once the file itself has moved, and
    /// before its row says so, so that a move the app did not live to
    /// record takes them when it is settled.
    ///
    /// Returns false when a text file was left behind: what is known of
    /// the file's own is then to be looked at again.
    ///
    /// Never fails the move it belongs to, and never overwrites. One that
    /// cannot go is left where it is, and the log says why.
    @discardableResult
    func carrySidecars(
        of itemID: UUID, sourceID: UUID, root: URL, from: String, to: String,
        fileAccess: any FileAccess
    ) -> Bool {
        let oldStem = (from as NSString).deletingPathExtension
        let newStem = (to as NSString).deletingPathExtension
        guard oldStem != newStem else { return true }
        let caseOnly = oldStem.caseInsensitiveCompare(newStem) == .orderedSame

        var tookText = true
        for spellings in Self.sidecarSpellings {
            guard let ext = spellings.first(where: {
                fileAccess.isReachable(root.appendingPathComponent("\(oldStem).\($0)"))
            }) else { continue }
            let fromPath = "\(oldStem).\(ext)", toPath = "\(newStem).\(ext)"
            let fromURL = root.appendingPathComponent(fromPath)
            let toURL = root.appendingPathComponent(toPath)
            var took = false
            defer { if !took, spellings[0] == "txt" { tookText = false } }
            do {
                if try isStemUsed(oldStem, in: sourceID, besides: itemID) {
                    AppLog.shared.info("moves", "left \(fromPath): another file in the library uses it")
                    continue
                }
                guard caseOnly || !fileAccess.isReachable(toURL) else {
                    AppLog.shared.warning("moves", "left \(fromPath): \(toPath) is already there")
                    continue
                }
                try Self.moveWithRetries(fileAccess: fileAccess, from: fromURL, to: toURL)
                took = true
            } catch {
                AppLog.shared.warning("moves", "left \(fromPath): \(error)")
            }
        }
        return tookText
    }

    /// Whether another whole file in the library has this path but for
    /// its extension: `a.mkv` beside `a.mp4`.
    private func isStemUsed(_ stem: String, in sourceID: UUID, besides itemID: UUID) throws -> Bool {
        // Everything beginning "stem." — "/" is the character after "." —
        // so that the index on the path answers.
        let paths = try writer.read { db in
            try String.fetchAll(
                db,
                sql: """
                SELECT relativePath FROM mediaItem \
                WHERE sourceID = ? AND parentMediaItemID IS NULL AND id <> ? \
                AND relativePath >= ? COLLATE NOCASE AND relativePath < ? COLLATE NOCASE
                """,
                arguments: [sourceID, itemID, "\(stem).", "\(stem)/"])
        }
        return paths.contains {
            ($0 as NSString).deletingPathExtension.caseInsensitiveCompare(stem) == .orderedSame
        }
    }
}
