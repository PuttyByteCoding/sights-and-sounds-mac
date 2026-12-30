import Foundation
import SightsAndSoundsKit

/// One thing the palette can do.
///
/// Every command's name is **the name it already has**: from a menu, a
/// window's title, a row of the sidebar. The palette must not
/// paraphrase, or it becomes a second vocabulary for the same actions.
/// Other words for a command are its `keywords`.
struct PaletteCommand: Identifiable {
    enum Group: String, CaseIterable {
        case goTo, tags, filter, selection, playing, `do`, view, properties, settings

        /// Said at the end of the row, and searchable.
        var name: String {
            switch self {
            case .goTo: "Window"
            case .tags: "Tag"
            case .filter: "Filter"
            case .selection: "Selection"
            case .playing: "Now playing"
            case .do: "Library"
            case .view: "View"
            case .properties: "Library Properties"
            case .settings: "Settings"
            }
        }
    }

    /// Stable across launches: what was chosen, and the words added to a
    /// command, are kept by it.
    let id: String
    let group: Group
    let title: String
    let symbol: String
    var keyEquivalent: String?
    /// Other words that find it, besides the ones a person adds.
    var keywords: [String] = []
    /// In place of the group's name at the end of the row: a tag's category.
    var detail: String?
    /// How many items must be selected. The command is listed without
    /// them, greyed, with the requirement under its name.
    var requiresSelection = 0
    /// Why it cannot run now, whatever is selected.
    var unavailable: String?
    /// Acts on the window under the palette, so it waits for the palette
    /// to be gone.
    var waitsForClose = false
    /// A command that drills: a second list.
    var arguments: (() -> [PaletteCommand])?
    var run: () -> Void

    /// `key` names what the command acts on when its title cannot: a
    /// tag or a saved view, any two of which may share a name, or a
    /// command whose title changes. Without one, the title is the key.
    init(
        _ group: Group, _ title: String, symbol: String, key: String? = nil, keys keyEquivalent: String? = nil,
        keywords: [String] = [], detail: String? = nil, requiresSelection: Int = 0, unavailable: String? = nil,
        waitsForClose: Bool = false, run: @escaping () -> Void
    ) {
        self.id = "\(group.rawValue):\(key ?? title.lowercased())"
        self.group = group
        self.title = title
        self.symbol = symbol
        self.keyEquivalent = keyEquivalent
        self.keywords = keywords
        self.detail = detail
        self.requiresSelection = requiresSelection
        self.unavailable = unavailable
        self.waitsForClose = waitsForClose
        self.run = run
    }

    /// A command that only drills does nothing on its own.
    init(
        _ group: Group, _ title: String, symbol: String, key: String? = nil, keywords: [String] = [],
        detail: String? = nil, requiresSelection: Int = 0, arguments: @escaping () -> [PaletteCommand]
    ) {
        self.init(
            group, title, symbol: symbol, key: key, keywords: keywords, detail: detail,
            requiresSelection: requiresSelection, run: {})
        self.arguments = arguments
    }

    static func tagID(_ id: UUID) -> String { "\(Group.tags.rawValue):\(id.uuidString)" }

    var drills: Bool { arguments != nil }

    func unmetRequirement(selected: Int) -> String? {
        if let unavailable { return unavailable }
        guard selected < requiresSelection else { return nil }
        return requiresSelection == 1 ? "needs an item selected" : "needs \(requiresSelection) items selected"
    }
}

/// A line of the palette: a command, and the steps that lead to it.
struct PaletteRow: Identifiable {
    let command: PaletteCommand
    /// The commands gone through to reach it, itself last.
    let steps: [PaletteCommand]
    /// The word that found it, when its name did not.
    var foundBy: String?

    init(_ command: PaletteCommand, after steps: [PaletteCommand] = [], foundBy: String? = nil) {
        self.command = command
        self.steps = steps + [command]
        self.foundBy = foundBy
    }

    var path: [String] { steps.map(\.id) }
    var id: [String] { path }
}

// MARK: - Matching

extension PaletteCommand {
    /// As many as anyone walks with the arrows.
    static let rowLimit = 60

    /// What a query finds, best first, whatever group it is in: ranked
    /// by the rule every tag search uses, so an exact name leads. The
    /// name counts before the words added to it, those before the words
    /// it came with, and all of them before its group's name.
    static func found(
        _ commands: [PaletteCommand], query: String, words: [String: [String]], after steps: [PaletteCommand] = []
    ) -> [PaletteRow] {
        let query = TagSearchEntry.FoldedQuery(query)
        guard !query.whole.isEmpty else { return commands.map { PaletteRow($0, after: steps) } }
        var scored: [(score: Int, row: PaletteRow)] = []
        for command in commands {
            guard let hit = command.score(query, words: words[command.id] ?? []) else { continue }
            scored.append((hit.score, PaletteRow(command, after: steps, foundBy: hit.word)))
        }
        // Letters in order ("tman" for Tag Manager) only when nothing has
        // the text itself: they match too much to stand beside it.
        if scored.isEmpty {
            scored = commands.filter { $0.hasLetters(of: query.whole) }.map { (0, PaletteRow($0, after: steps)) }
        }
        return scored.enumerated()
            .sorted { ($0.element.score, $0.offset) < ($1.element.score, $1.offset) }
            .prefix(rowLimit)
            .map(\.element.row)
    }

    private static func fold(_ text: String) -> String {
        TagSearchEntry.fold(text).trimmingCharacters(in: .whitespaces)
    }

    private func score(_ query: TagSearchEntry.FoldedQuery, words: [String]) -> (score: Int, word: String?)? {
        let name = Self.fold(title)
        var best = TagSearchEntry.score(name, query: query).map { (score: $0 * 10, word: String?.none) }
        for (list, behind) in [(words, 1), (keywords, 5)] {
            for word in list {
                guard let score = TagSearchEntry.score(Self.fold(word), query: query) else { continue }
                if score * 10 + behind < best?.score ?? .max { best = (score * 10 + behind, word) }
            }
        }
        // A word the name already shows needs no saying beside it.
        if let best { return (best.score, best.word.flatMap { title.localizedCaseInsensitiveContains($0) ? nil : $0 }) }
        let everything = ([name] + (words + keywords + [group.name, detail ?? ""]).map(Self.fold)).joined(separator: " ")
        return TagSearchEntry.score(everything, query: query) == nil ? nil : (40, nil)
    }

    private func hasLetters(of query: String) -> Bool {
        var left = query.filter { !$0.isWhitespace }[...]
        guard left.count > 1 else { return false }
        for letter in Self.fold(title) where letter == left.first {
            left = left.dropFirst()
            if left.isEmpty { return true }
        }
        return false
    }
}
