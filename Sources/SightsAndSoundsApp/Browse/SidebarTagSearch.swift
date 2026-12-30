import Foundation
import SightsAndSoundsKit

/// What the box at the top of the sidebar finds, and the two steps of
/// using it: pick a tag from the hits, then what the filter does with
/// it. Pure, so both are tested without a window.
struct SidebarTagSearch: Equatable {
    /// Anything the filter can hold that a typed name finds.
    struct Hit: Identifiable, Equatable {
        let term: FilterTerm
        let name: String
        /// The tag's category, or what kind of row it is.
        let group: String
        /// The category's colour, for a tag.
        var colorIndex: Int?
        /// The alias that matched, when the name did not.
        var alias: String?
        var id: FilterTerm { term }
    }

    /// A line of the second list.
    enum Choice: Hashable {
        case slot(MediaFilter.TagSlot)
        /// Out of the filter: offered for what is in it.
        case clear

        var title: String {
            switch self {
            case .slot(let slot): slot.name
            case .clear: "Remove from the filter"
            }
        }
    }

    private(set) var text = ""
    /// The hit being given a place in the filter: the second list is up.
    private(set) var picked: Hit?
    private(set) var highlighted = 0
    /// What was typed to find `picked`, for going back.
    private var foundBy = ""

    /// A list is up in place of the sidebar.
    var isActive: Bool { picked != nil || !Self.isBlank(text) }

    mutating func type(_ new: String) {
        guard new != text else { return }
        text = new
        highlighted = 0
    }

    /// Clamped at the ends, like the tag panel's list.
    mutating func move(_ delta: Int, count: Int) {
        highlighted = min(max(0, highlighted + delta), max(0, count - 1))
    }

    /// On to the second list, with the place the hit has now marked.
    mutating func pick(_ hit: Hit, slot: MediaFilter.TagSlot?) {
        foundBy = text
        picked = hit
        text = ""
        highlighted = slot.flatMap { Self.choices("", slot: slot).firstIndex(of: .slot($0)) } ?? 0
    }

    /// Esc: from the second list to the first, and from the first to the
    /// sidebar. False when there is nothing to go back from.
    mutating func back() -> Bool {
        guard isActive || !text.isEmpty else { return false }
        let typed = picked == nil ? "" : foundBy
        self = SidebarTagSearch()
        text = typed
        return true
    }

    mutating func clear() { self = SidebarTagSearch() }

    // MARK: - Finding

    /// Few enough to walk with the arrows.
    static let limit = 40

    private static func isBlank(_ query: String) -> Bool {
        TagSearchEntry.fold(query).trimmingCharacters(in: .whitespaces).isEmpty
    }

    /// Everything a query finds, the likeliest first: tags in any
    /// category by name or alias, status flags, and a category's Missing
    /// row. Ranked together, so an exact name leads whatever it names.
    static func hits(
        _ query: String, index: [TagSearchEntry], offeredFlags: [StatusFlag], categories: [TagCategory]
    ) -> [Hit] {
        guard !isBlank(query) else { return [] }
        let folded = TagSearchEntry.FoldedQuery(query)
        var scored: [(score: Int, hit: Hit)] = statusMatches(query, offered: offeredFlags).map {
            (TagSearchEntry.score(TagSearchEntry.fold($0.displayName), query: folded) ?? 3,
             Hit(term: .status($0), name: $0.displayName, group: "Status"))
        }
        scored += TagSearchEntry.ranked(index, query: query, limit: limit).map { match in
            let entry = match.entry
            let hit = Hit(
                term: .tag(entry.tag.id), name: entry.tag.name, group: entry.categoryName,
                colorIndex: entry.colorIndex, alias: match.alias)
            return (TagSearchEntry.score(TagSearchEntry.fold(match.alias ?? entry.tag.name), query: folded) ?? 3, hit)
        }
        scored += missingMatches(query, in: categories).map {
            (TagSearchEntry.score(TagSearchEntry.fold(missingLabel(for: $0)), query: folded) ?? 3,
             Hit(term: .missingCategory($0.id), name: missingLabel(for: $0), group: "Missing"))
        }
        // By score, and as they are listed above within one.
        return scored.enumerated()
            .sorted { ($0.element.score, $0.offset) < ($1.element.score, $1.offset) }
            .map(\.element.hit)
    }

    /// The places in the filter, narrowed by what is typed: "r" is
    /// Required.
    static func choices(_ query: String, slot: MediaFilter.TagSlot?) -> [Choice] {
        let all = MediaFilter.TagSlot.allCases.map(Choice.slot) + (slot == nil ? [] : [.clear])
        guard !isBlank(query) else { return all }
        let query = TagSearchEntry.fold(query).trimmingCharacters(in: .whitespaces)
        let starting = all.filter { TagSearchEntry.fold($0.title).hasPrefix(query) }
        return starting.isEmpty ? all.filter { TagSearchEntry.fold($0.title).contains(query) } : starting
    }

    /// The status flags a query finds, of those the library offers, by
    /// the name the sidebar gives them.
    static func statusMatches(_ query: String, offered: [StatusFlag]) -> [StatusFlag] {
        guard !isBlank(query) else { return [] }
        let query = TagSearchEntry.fold(query).trimmingCharacters(in: .whitespaces)
        return StatusFlag.allCases.filter {
            offered.contains($0) && TagSearchEntry.fold($0.displayName).contains(query)
        }
    }

    /// The categories whose "Missing" row a query finds: all of them for
    /// "missing", one for its own name.
    static func missingMatches(_ query: String, in categories: [TagCategory]) -> [TagCategory] {
        guard !isBlank(query) else { return [] }
        let query = TagSearchEntry.fold(query).trimmingCharacters(in: .whitespaces)
        return categories.filter { category in
            // From the start of the label, or anywhere in the category's
            // name: matched anywhere in the label, "tag" or "n" would
            // list a row for every category.
            TagSearchEntry.fold(category.name).contains(query)
                || TagSearchEntry.fold("Missing \(category.name)").hasPrefix(query)
                || TagSearchEntry.fold(missingLabel(for: category)).hasPrefix(query)
        }
    }

    /// The Missing row's name, here so what is searched is what is shown.
    static func missingLabel(for category: TagCategory) -> String {
        "Missing — no \(category.name) tag"
    }
}
