import Foundation
import SightsAndSoundsKit
import Testing

@testable import SightsAndSoundsApp

/// The search box at the top of the sidebar finds tags across every
/// category as you type.
@Suite struct SidebarTagSearchTests {
    private let band = TagCategory(name: "Band", colorIndex: 0)
    private let venue = TagCategory(name: "Venue", colorIndex: 2)
    private let year = TagCategory(name: "Year", colorIndex: 3)

    // Built once: the tags' ids are what the alias and slot tests key on.
    private let vocabulary: [CategoryTags]

    init() {
        vocabulary = [
            CategoryTags(category: band, tags: [
                SightsAndSoundsKit.Tag(tagCategoryID: band.id, name: "Blue Orchestra"),
                SightsAndSoundsKit.Tag(tagCategoryID: band.id, name: "Red Quartet"),
            ]),
            CategoryTags(category: venue, tags: [
                SightsAndSoundsKit.Tag(tagCategoryID: venue.id, name: "Bluebird Hall"),
                SightsAndSoundsKit.Tag(tagCategoryID: venue.id, name: "The Barn"),
            ]),
            CategoryTags(category: year, tags: [
                SightsAndSoundsKit.Tag(tagCategoryID: year.id, name: "1999"),
            ]),
        ]
    }

    private var index: [TagSearchEntry] {
        TagSearchEntry.index(
            vocabulary: vocabulary.map { ($0.category, $0.tags) },
            aliases: [vocabulary[1].tags[1].id: ["Old Granary"]])
    }

    private func names(_ query: String, flags: [StatusFlag] = StatusFlag.allCases) -> [String] {
        SidebarTagSearch.hits(
            query, index: index, offeredFlags: flags, categories: vocabulary.map(\.category)).map(\.name)
    }

    // MARK: - Finding

    @Test func aQueryFindsTagsInEveryCategoryTheLikeliestFirst() {
        #expect(names("blue") == ["Blue Orchestra", "Bluebird Hall"])
        #expect(names("hall") == ["Bluebird Hall"])
        // An exact name leads, whatever else holds the word.
        #expect(names("1999") == ["1999"])
        // A tag starting with it comes before the row that mentions it.
        #expect(names("band") == ["Missing — no Band tag"])
    }

    @Test func caseAccentsAndPunctuationDoNotMatter() {
        for query in ["BLUE", "bLuE", "Blüe", "b.l.u.e"] {
            #expect(names(query) == ["Blue Orchestra", "Bluebird Hall"], "\(query)")
        }
        #expect(names("the barn") == ["The Barn"])
    }

    @Test func anAliasFindsItsTagAndSaysWhy() {
        let hit = SidebarTagSearch.hits("granary", index: index, offeredFlags: [], categories: []).first
        #expect(hit?.name == "The Barn" && hit?.alias == "Old Granary" && hit?.group == "Venue")
    }

    @Test func blankAndUnmatchedQueriesFindNothing() {
        #expect(names("   ").isEmpty && names("purple").isEmpty && names("!").isEmpty)
    }

    @Test func aBroadQueryIsCapped() {
        let many = TagSearchEntry.index(vocabulary: [(band, (0..<200).map {
            SightsAndSoundsKit.Tag(tagCategoryID: band.id, name: "Band \($0)")
        })], aliases: [:])
        #expect(SidebarTagSearch.hits("band", index: many, offeredFlags: [], categories: []).count
            == SidebarTagSearch.limit)
    }

    @Test func everyStatusFlagCanBeFound() {
        for flag in StatusFlag.allCases {
            #expect(SidebarTagSearch.statusMatches(flag.displayName, offered: StatusFlag.allCases).contains(flag))
        }
        #expect(SidebarTagSearch.statusMatches("review", offered: StatusFlag.allCases) == [.needsReview])
        #expect(SidebarTagSearch.statusMatches("identical", offered: BrowseCounts().offeredFlags).isEmpty,
                "not found where the library does not offer it")
    }

    @Test func missingAndACategorysNameFindItsMissingRow() {
        let categories = vocabulary.map(\.category)
        #expect(SidebarTagSearch.missingMatches("missing", in: categories).map(\.name) == ["Band", "Venue", "Year"])
        #expect(SidebarTagSearch.missingMatches("venue", in: categories).map(\.name) == ["Venue"])
        #expect(SidebarTagSearch.missingMatches("missing ven", in: categories).map(\.name) == ["Venue"])
        // "tag" is in every row's label and says nothing about any.
        #expect(SidebarTagSearch.missingMatches("tag", in: categories).isEmpty)
    }

    // MARK: - The two steps

    @Test func theSecondListNarrowsAsYouType() {
        let all: [SidebarTagSearch.Choice] = [.slot(.optional), .slot(.required), .slot(.excluded)]
        #expect(SidebarTagSearch.choices("", slot: nil) == all)
        #expect(SidebarTagSearch.choices("", slot: .required) == all + [.clear])
        #expect(SidebarTagSearch.choices("EX", slot: nil) == [.slot(.excluded)])
        #expect(SidebarTagSearch.choices("re", slot: .optional) == [.slot(.required), .clear])
        #expect(SidebarTagSearch.choices("x", slot: nil) == [.slot(.excluded)])
        #expect(SidebarTagSearch.choices("q z", slot: nil).isEmpty)
    }

    @Test func theArrowsStopAtTheEndsAndEscGoesBackAStep() throws {
        var search = SidebarTagSearch()
        #expect(!search.isActive && !search.back())
        search.type("blue")
        search.move(5, count: 2)
        #expect(search.highlighted == 1)
        search.type("blueb")
        #expect(search.highlighted == 0, "a new list starts at its top")
        search.move(-1, count: 1)
        #expect(search.highlighted == 0)

        let hit = try #require(SidebarTagSearch.hits(
            "blueb", index: index, offeredFlags: [], categories: []).first)
        search.pick(hit, slot: .excluded)
        #expect(search.picked == hit && search.text.isEmpty)
        #expect(search.highlighted == 2, "the place it has now is the one lit")
        #expect(search.back() && search.picked == nil && search.text == "blueb")
        #expect(search.back() && !search.isActive)
    }

    /// The whole of it, on a library: type, Return, Return.
    @MainActor @Test func pickingATagThenItsPlaceFiltersByIt() async throws {
        let library = try LibraryDatabase.openInMemory()
        try library.ensureInfo(name: "Search")
        let band = band
        let tag = vocabulary[0].tags[0]
        try await library.writer.write { db in
            try band.insert(db)
            try tag.insert(db)
        }
        let model = BrowseModel(libraryID: UUID(), library: library, runner: JobRunner(library: library))
        await model.refresh(.vocabulary).value
        var search = SidebarTagSearch()
        search.type("orch")
        #expect(model.rowCount(in: search) == 1)
        model.choose(row: search.highlighted, in: &search)
        #expect(search.picked?.name == "Blue Orchestra" && model.rowCount(in: search) == 3)
        search.type("req")
        model.choose(row: search.highlighted, in: &search)
        #expect(model.filter.slot(of: tag.id) == .required)
        #expect(!search.isActive, "done: the sidebar is back")

        search.type("orch")
        model.choose(row: 0, in: &search)
        #expect(model.rowCount(in: search) == 4)
        model.choose(row: 3, in: &search)
        #expect(model.filter.slot(of: tag.id) == nil)
        model.choose(row: 9, in: &search)
        #expect(!search.isActive)
    }
}
