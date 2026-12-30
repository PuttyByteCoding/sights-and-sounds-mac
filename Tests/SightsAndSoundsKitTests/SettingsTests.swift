import Foundation
import Testing
@testable import SightsAndSoundsKit

/// Issue #23: the JSON settings store (tolerant decode, round-trip,
/// legacy migration) and vocabulary export/import.
@Suite struct SettingsTests {

    @Test func handEditedJSONWithMissingKeysLoadsCleanly() throws {
        // Only one key present; everything else defaults.
        let partial = #"{"ocrSampleIntervalSeconds": 2.5}"#
        let decoded = try JSONDecoder().decode(AppSettings.self, from: Data(partial.utf8))
        #expect(decoded.ocrSampleIntervalSeconds == 2.5)
        #expect(decoded.videoExtensions == AppSettings.defaultVideoExtensions)
        #expect(decoded.skip == SkipSettings())
        #expect(decoded.backupDirectory == nil)

        // Unknown keys are ignored.
        let extra = #"{"someFutureKey": true, "audioExtensions": ["flac"]}"#
        let decoded2 = try JSONDecoder().decode(AppSettings.self, from: Data(extra.utf8))
        #expect(decoded2.audioExtensions == ["flac"])
    }

    /// Spec 17's two app-wide fields: absent keys fall back, present
    /// keys are read.
    @Test func searchFieldsDefaultAndDecode() throws {
        let empty = try JSONDecoder().decode(AppSettings.self, from: Data("{}".utf8))
        #expect(empty.firefoxProfilePath == nil)
        #expect(empty.webSearchURL == "https://duckduckgo.com/?q={query}")
        let set = try JSONDecoder().decode(AppSettings.self, from: Data(
            #"{"firefoxProfilePath": "/p/x.default", "webSearchURL": "https://example.org/s?q={query}"}"#.utf8))
        #expect(set.firefoxProfilePath == "/p/x.default")
        #expect(set.webSearchURL == "https://example.org/s?q={query}")
    }

    @Test func storeRoundTripsThroughDisk() throws {
        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent("sas-settings-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }

        let store = AppSettingsStore(fileURL: file)
        store.update {
            $0.backupDirectory = "/Volumes/Backups"
            $0.skip.key7Seconds = 300
        }
        // A fresh store from the same file sees the saved values.
        let reloaded = AppSettingsStore(fileURL: file)
        #expect(reloaded.current.backupDirectory == "/Volumes/Backups")
        #expect(reloaded.current.skip.key7Seconds == 300)
        // The file itself is valid, pretty JSON.
        let text = try String(contentsOf: file, encoding: .utf8)
        #expect(text.contains("\"backupDirectory\""))
    }

    @Test func invalidJSONFallsBackToDefaults() throws {
        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent("sas-settings-bad-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        try Data("{{not json".utf8).write(to: file)
        let store = AppSettingsStore(fileURL: file)
        #expect(store.current == AppSettings())
    }

    /// Falling back to defaults is right; the first save then replacing
    /// the file someone hand-edited is not. The unreadable file is set
    /// aside before anything can write over it.
    @Test func anInvalidSettingsFileIsSetAsideBeforeItCanBeOverwritten() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("sas-settings-aside-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("settings.json")
        let handEdited = "{ \"backupDirectory\": \"/Volumes/Backups\""  // the brace went missing
        try Data(handEdited.utf8).write(to: file)

        let store = AppSettingsStore(fileURL: file)
        store.update { $0.skip.key7Seconds = 300 }

        let aside = try FileManager.default.contentsOfDirectory(atPath: dir.path)
            .filter { $0.hasPrefix("settings.invalid-") && $0.hasSuffix(".json") }
        #expect(aside.count == 1)
        let name = try #require(aside.first)
        let kept = try String(contentsOf: dir.appendingPathComponent(name), encoding: .utf8)
        #expect(kept == handEdited)
        // And the live file is valid again.
        #expect(AppSettingsStore(fileURL: file).current.skip.key7Seconds == 300)
    }

    /// Every model reads `AppSettingsStore.shared`, and the thumbnail
    /// sweep writes under `ThumbnailStore.root`. In a test run both used
    /// to be the developer's own: tests behaved according to whoever's
    /// machine they ran on, and wrote into a real cache.
    @Test func aTestRunNeverTouchesTheRealSettingsOrCache() {
        let temp = FileManager.default.temporaryDirectory.standardizedFileURL.path
        #expect(AppSettingsStore.isUnderTest)
        #expect(AppSettingsStore.shared.fileURL.standardizedFileURL.path.hasPrefix(temp))
        #expect(AppSettingsStore.shared.fileURL != AppSettingsStore.defaultFileURL())
        #expect(ThumbnailStore.root.standardizedFileURL.path.hasPrefix(temp))
        #expect(LibraryDatabase.defaultBackupDirectory().standardizedFileURL.path.hasPrefix(temp))
        // And it starts from defaults, whatever this machine's file says.
        #expect(AppSettingsStore.shared.current.thumbnailDirectory == nil)
    }

    @Test func vocabularyExportImportRoundTrips() async throws {
        let f = try FilterFixture()
        try f.library.addAlias("Soundboard", toTag: f.sbd.id)
        try await f.library.writer.write { db in
            try FieldDefinition(
                name: "Lesson Number", dataType: .number, scope: .mediaItem).insert(db)
        }

        let json = try VocabularyIO.exportJSON(from: f.library)
        let plan = try JSONDecoder().decode(LibraryPlan.self, from: json)
        #expect(plan.categories.map(\.name) == ["Band", "Recording Type"])
        #expect(plan.categories[1].tags.contains { $0.name == "SBD" && $0.aliases == ["Soundboard"] })
        #expect(plan.itemFields.map(\.name) == ["Lesson Number"])

        // Import into an empty library: everything created.
        let target = try LibraryDatabase.openInMemory()
        try target.ensureInfo(name: "Target")
        let outcome = try VocabularyIO.importJSON(json, into: target)
        #expect(outcome.categoriesCreated == 2)
        #expect(outcome.tagsCreated == 5)
        #expect(outcome.fieldsCreated == 1)
        let names = try await target.writer.read { try TagCategory.fetchAll($0).map(\.name) }
        #expect(Set(names) == ["Band", "Recording Type"])
        // Aliases came along.
        #expect(try await target.writer.read { try TagAlias.fetchCount($0) } == 1)

        // Import again: additive means nothing new, nothing broken.
        let again = try VocabularyIO.importJSON(json, into: target)
        #expect(again.categoriesCreated == 0)
        #expect(again.tagsCreated == 0)
        #expect(again.skippedExisting > 0)
    }

    /// An imported vocabulary carries its display styles across without
    /// the caller restating them.
    @Test func importCarriesTheDisplayStyle() async throws {
        let f = try FilterFixture()
        var band = f.band
        band.displayStyle = .checkboxes
        try f.library.updateCategory(band)
        let json = try VocabularyIO.exportJSON(from: f.library)

        let target = try LibraryDatabase.openInMemory()
        try target.ensureInfo(name: "T")
        _ = try VocabularyIO.importJSON(json, into: target)
        let styles = try await target.writer.read { db in
            try TagCategory.fetchAll(db)
        }
        #expect(styles.first { $0.name == "Band" }?.displayStyle == .checkboxes)
    }
}

/// Saved tile views, and the two older shapes of this section that must
/// keep loading: the per-field booleans (#99's predecessor) and the
/// placements that replaced them.
/// The order a library window opens with.
@Suite struct DefaultOrderingTests {

    /// The reason this is a stored CHOICE and not a stored MediaOrdering:
    /// a persisted `.random(seed:)` would deal the same shuffle at every
    /// launch, which is the opposite of what picking random is for.
    @Test func randomDealsAFreshSeedEveryTime() {
        let seeds = (0..<8).map { _ -> Int in
            guard case .random(let seed) = DefaultOrdering.random.ordering() else {
                return -1
            }
            return seed
        }
        #expect(!seeds.contains(-1))
        #expect(Set(seeds).count > 1)
    }

    /// Everything else is stable — only random is meant to move.
    @Test func theOtherChoicesAreStable() {
        for choice in DefaultOrdering.allCases where choice != .random {
            #expect(choice.ordering() == choice.ordering())
        }
    }

    @Test func everyChoiceMapsToItsOrdering() {
        #expect(DefaultOrdering.path.ordering() == .relativePath)
        #expect(DefaultOrdering.name.ordering() == .fileName)
        #expect(DefaultOrdering.fullPath.ordering() == .fullPath)
        #expect(DefaultOrdering.largestFirst.ordering() == .fileSize(ascending: false))
        #expect(DefaultOrdering.longestFirst.ordering() == .duration(ascending: false))
    }

    @Test func aSettingsFileWrittenBeforeThisSettingStillLoads() throws {
        let json = #"{"startVideosMuted": false}"#
        let decoded = try JSONDecoder().decode(AppSettings.self, from: Data(json.utf8))
        #expect(decoded.defaultOrdering == .path)
        #expect(!decoded.startVideosMuted)
    }

    @Test func theChoiceRoundTrips() throws {
        var settings = AppSettings()
        settings.defaultOrdering = .random
        let data = try JSONEncoder().encode(settings)
        let decoded = try JSONDecoder().decode(AppSettings.self, from: data)
        #expect(decoded.defaultOrdering == .random)
    }
}

@Suite struct TileViewSettingsTests {

    @Test func aFreshInstallGetsTheShippedViews() {
        let grid = GridSettings()
        #expect(grid.views.map(\.name)
            == ["Default", "Triage", "Tagging", "Contact sheet", "Clean"])
        #expect(grid.activeView.name == "Default")
        #expect(grid.activeView.entries(in: .below).map(\.value) == [.fileName])
    }

    @Test func legacyBooleansBecomeOneCarriedForwardView() throws {
        let json = """
        {"thumbnailSize": 250, "showsFileName": false, "showsDuration": true,
         "showsPath": true, "showsDuplicate": false}
        """
        let grid = try JSONDecoder().decode(GridSettings.self, from: Data(json.utf8))
        #expect(grid.thumbnailSize == 250)
        // What was on lands under the thumbnail, and it is what opens.
        #expect(grid.activeView.name == "Custom")
        #expect(Set(grid.activeView.entries(in: .below).map(\.value)) == [.duration, .path])
        #expect(!grid.activeView.contains(.fileName))
        // The shipped views are still there to switch to.
        #expect(grid.views.count == TileView.shipped.count + 1)
    }

    @Test func legacyPlacementsKeepTheirCorners() throws {
        let json = """
        {"fileName": "bottomLeft", "favorite": "topRight", "duration": "hidden",
         "tags": "under"}
        """
        let grid = try JSONDecoder().decode(GridSettings.self, from: Data(json.utf8))
        #expect(grid.activeView.slot(of: .fileName) == .bottomLeft)
        #expect(grid.activeView.slot(of: .favorite) == .topRight)
        #expect(grid.activeView.slot(of: .tags) == .below)
        #expect(!grid.activeView.contains(.duration))
    }

    @Test func viewsRoundTrip() throws {
        var grid = GridSettings()
        grid.views[0].toggle(.fileSize, in: .topLeft)
        grid.views[0].update(.fileSize) { $0.alignment = .center; $0.width = .fixed(120) }
        grid.activeViewID = grid.views[1].id
        let data = try JSONEncoder().encode(grid)
        let decoded = try JSONDecoder().decode(GridSettings.self, from: data)
        #expect(decoded == grid)
        #expect(decoded.activeView.name == "Triage")
    }

    /// A value lives in one slot at a time — moving it does not leave a
    /// copy behind in the slot it came from.
    @Test func aValueLivesInOneSlot() {
        var view = TileView(name: "Test")
        view.toggle(.duration, in: .topLeft)
        view.toggle(.duration, in: .bottomRight)
        #expect(view.slot(of: .duration) == .bottomRight)
        #expect(view.entries(in: .topLeft).isEmpty)
        view.toggle(.duration, in: .bottomRight)
        #expect(!view.contains(.duration))
        #expect(view.placements.isEmpty)
    }

    /// Only the views that actually show tags pay for the join.
    @Test func onlyTagViewsNeedTheBatchQueries() {
        var grid = GridSettings()
        grid.activeViewID = grid.views.first { $0.name == "Clean" }?.id
        #expect(!grid.needsTagData)
        grid.activeViewID = grid.views.first { $0.name == "Tagging" }?.id
        #expect(grid.needsTagData)
    }

    /// The per-category entries survive a round trip through the raw
    /// string form, which is what settings.json stores.
    @Test func perCategoryTagValuesRoundTripThroughTheirRawForm() {
        let id = UUID()
        let value = TileValue.tagsIn(id)
        #expect(TileValue(rawValue: value.rawValue) == value)
        #expect(TileValue(rawValue: "tags:not-a-uuid") == nil)
    }

    /// A named view that has since been deleted must not leave the grid
    /// with nothing to draw.
    @Test func aMissingActiveViewFallsBackToTheFirst() {
        var grid = GridSettings()
        grid.activeViewID = UUID()
        #expect(grid.activeView.name == "Default")
        #expect(grid.activeIndex == 0)
    }
}

/// The tag-suggestion limit, and its clamp.
@Suite struct TagSuggestionLimitTests {

    @Test func defaultsToFifteen() {
        #expect(AppSettings().tagSuggestionLimit == 15)
    }

    @Test func aSettingsFileWrittenBeforeThisSettingStillLoads() throws {
        let decoded = try JSONDecoder().decode(
            AppSettings.self, from: Data(#"{"loopVideos": false}"#.utf8))
        #expect(decoded.tagSuggestionLimit == 15)
    }

    /// Hand-edited nonsense is clamped rather than obeyed: zero would
    /// make the field useless, and thousands would make it unscrollable.
    @Test func aHandEditedValueIsClamped() throws {
        let low = try JSONDecoder().decode(
            AppSettings.self, from: Data(#"{"tagSuggestionLimit": 0}"#.utf8))
        let high = try JSONDecoder().decode(
            AppSettings.self, from: Data(#"{"tagSuggestionLimit": 5000}"#.utf8))
        #expect(low.tagSuggestionLimit == 3)
        #expect(high.tagSuggestionLimit == 50)
    }

    @Test func aSaneValueSurvives() throws {
        let decoded = try JSONDecoder().decode(
            AppSettings.self, from: Data(#"{"tagSuggestionLimit": 25}"#.utf8))
        #expect(decoded.tagSuggestionLimit == 25)
    }
}

/// The digit keys' mode: stamping by default, and an older file loads.
@Suite struct DigitKeysModeTests {
    @Test func stampsByDefaultAndAnOlderFileStillLoads() throws {
        #expect(AppSettings().digitKeysStampTags)
        let decoded = try JSONDecoder().decode(
            AppSettings.self, from: Data(#"{"loopVideos": false}"#.utf8))
        #expect(decoded.digitKeysStampTags)
    }

    @Test func offRoundTrips() throws {
        var settings = AppSettings()
        settings.digitKeysStampTags = false
        let decoded = try JSONDecoder().decode(
            AppSettings.self, from: JSONEncoder().encode(settings))
        #expect(!decoded.digitKeysStampTags)
    }

    /// The paste split is on by default, an older file loads with it on,
    /// and off round-trips.
    @Test func thePasteSplitIsOnByDefaultAndOffRoundTrips() throws {
        #expect(AppSettings().pasteSplitsTitleCase)
        let old = try JSONDecoder().decode(
            AppSettings.self, from: Data(#"{"loopVideos": false}"#.utf8))
        #expect(old.pasteSplitsTitleCase)
        var settings = AppSettings()
        settings.pasteSplitsTitleCase = false
        let decoded = try JSONDecoder().decode(
            AppSettings.self, from: JSONEncoder().encode(settings))
        #expect(!decoded.pasteSplitsTitleCase)
    }

    /// The laptop numpad is off by default — its keys are letters on a
    /// desk — and on round-trips.
    @Test func theLaptopNumpadIsOffByDefaultAndOnRoundTrips() throws {
        #expect(!AppSettings().laptopNumpad)
        var settings = AppSettings()
        settings.laptopNumpad = true
        let decoded = try JSONDecoder().decode(
            AppSettings.self, from: JSONEncoder().encode(settings))
        #expect(decoded.laptopNumpad)
    }
}

/// The ↑-history limit, and its clamp.
@Suite struct TagHistoryLimitTests {

    @Test func defaultsToFive() {
        #expect(AppSettings().tagHistoryLimit == 5)
    }

    @Test func aSettingsFileWrittenBeforeThisSettingStillLoads() throws {
        let decoded = try JSONDecoder().decode(
            AppSettings.self, from: Data(#"{"tagSuggestionLimit": 15}"#.utf8))
        #expect(decoded.tagHistoryLimit == 5)
    }

    /// Zero would make ↑ a dead key; more than the model keeps is empty
    /// promise.
    @Test func aHandEditedValueIsClamped() throws {
        let low = try JSONDecoder().decode(
            AppSettings.self, from: Data(#"{"tagHistoryLimit": 0}"#.utf8))
        let high = try JSONDecoder().decode(
            AppSettings.self, from: Data(#"{"tagHistoryLimit": 500}"#.utf8))
        #expect(low.tagHistoryLimit == 1)
        #expect(high.tagHistoryLimit == 30)
    }

    @Test func aSaneValueRoundTrips() throws {
        var settings = AppSettings()
        settings.tagHistoryLimit = 12
        let decoded = try JSONDecoder().decode(
            AppSettings.self, from: JSONEncoder().encode(settings))
        #expect(decoded.tagHistoryLimit == 12)
    }
}

/// Side panels stay where they were dragged.
@Suite struct PanelWidthSettingsTests {
    @Test func draggedWidthsAreKept() throws {
        let absent = try JSONDecoder().decode(AppSettings.self, from: Data("{}".utf8))
        #expect(absent.panelWidths.isEmpty)
        var settings = AppSettings()
        settings.panelWidths["jobDetails"] = 610
        let kept = try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(settings))
        #expect(kept.panelWidths == ["jobDetails": 610])
        let damaged = try JSONDecoder().decode(
            AppSettings.self, from: Data(#"{"panelWidths": {"a": -5, "b": 300}}"#.utf8))
        #expect(damaged.panelWidths == ["b": 300])
        let nonsense = try JSONDecoder().decode(AppSettings.self, from: Data(#"{"panelWidths": "wide"}"#.utf8))
        #expect(nonsense.panelWidths.isEmpty)
    }

    /// The Organise window's two came first, with a setting each.
    @Test func theOrganiseWidthsCarryForward() throws {
        let old = Data(#"{"organiseFoldersWidth": 480, "organisePlanWidth": 350}"#.utf8)
        let carried = try JSONDecoder().decode(AppSettings.self, from: old)
        #expect(carried.panelWidths == ["organiseFolders": 480, "organisePlan": 350])
    }
}

/// What the command palette remembers between launches.
@Suite struct PaletteMemoryTests {
    @Test func whatWasChosenAndAddedIsKept() throws {
        var settings = AppSettings()
        settings.palette.remember(["a"])
        settings.palette.remember(["b", "c"])
        settings.palette.setKeywords(" label , , Sticker,label", for: "a")
        let kept = try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(settings))
        #expect(kept.palette.recents == [["b", "c"], ["a"]])
        #expect(kept.palette.keywords == ["a": ["label", "Sticker"]])
    }

    @Test func choosingAgainMovesToTheFrontAndTheListHasAnEnd() {
        var memory = PaletteMemory()
        for number in 0..<100 { memory.remember(["\(number)"]) }
        memory.remember(["98"])
        #expect(memory.recents.count == PaletteMemory.recentsKept)
        #expect(memory.recents.prefix(3) == [["98"], ["99"], ["97"]])
    }

    @Test func noWordsTakeTheEntryAway() {
        var memory = PaletteMemory(keywords: ["a": ["label"]])
        memory.setKeywords(" , ", for: "a")
        #expect(memory.keywords.isEmpty)
    }

    /// One damaged part leaves the other, and the rest of the settings.
    @Test func aDamagedFileLosesOnlyThatPart() throws {
        let damaged = try JSONDecoder().decode(AppSettings.self, from: Data(
            #"{"loopVideos": false, "palette": {"recents": 3, "keywords": {"a": ["label"]}}}"#.utf8))
        #expect(damaged.palette == PaletteMemory(keywords: ["a": ["label"]]))
        #expect(!damaged.loopVideos)
        #expect(try JSONDecoder().decode(AppSettings.self, from: Data("{}".utf8)).palette == PaletteMemory())
    }
}

/// The Tag Analysis rail's width — dragged wider to make the preview
/// bigger, and kept between launches like the player's rail.
@Suite struct TagAnalysisRailWidthTests {
    @Test func theDefaultIsTheRailsIdealWidth() {
        #expect(AppSettings().tagAnalysisRailWidth == 240)
    }

    @Test func aSettingsFileWrittenBeforeThisSettingStillLoads() throws {
        let decoded = try JSONDecoder().decode(
            AppSettings.self, from: Data(#"{"loopVideos": false}"#.utf8))
        #expect(decoded.tagAnalysisRailWidth == 240)
    }

    /// Clamped to what the window can honour: narrower than the rail's
    /// floor would hide it, wider than the cap would push the table out.
    @Test func aHandEditedValueIsClamped() throws {
        let low = try JSONDecoder().decode(
            AppSettings.self, from: Data(#"{"tagAnalysisRailWidth": 10}"#.utf8))
        let high = try JSONDecoder().decode(
            AppSettings.self, from: Data(#"{"tagAnalysisRailWidth": 5000}"#.utf8))
        #expect(low.tagAnalysisRailWidth == 210)
        #expect(high.tagAnalysisRailWidth == 900)
    }

    @Test func theWidthRoundTrips() throws {
        var settings = AppSettings()
        settings.tagAnalysisRailWidth = 480
        let decoded = try JSONDecoder().decode(
            AppSettings.self, from: JSONEncoder().encode(settings))
        #expect(decoded.tagAnalysisRailWidth == 480)
    }
}

/// The Tag Analysis Results field's place among the tag panel's
/// categories — the Universal field's rule, one slot later by default.
@Suite struct AnalysisResultsFieldPositionTests {
    @Test func theDefaultSitsAfterTheUniversalField() {
        #expect(AppSettings().analysisResultsFieldPosition == 1)
    }

    @Test func aSettingsFileWrittenBeforeThisSettingStillLoads() throws {
        let decoded = try JSONDecoder().decode(
            AppSettings.self, from: Data(#"{"loopVideos": false}"#.utf8))
        #expect(decoded.analysisResultsFieldPosition == 1)
    }

    @Test func aNegativeValueIsClampedToFirst() throws {
        let decoded = try JSONDecoder().decode(
            AppSettings.self, from: Data(#"{"analysisResultsFieldPosition": -3}"#.utf8))
        #expect(decoded.analysisResultsFieldPosition == 0)
    }
}

/// The tag panel's row order — categories and the three pseudo-fields
/// in one list, by key. Empty means "not yet chosen"; the panel seeds
/// it from the older per-field positions.
@Suite struct TagPanelRowOrderTests {
    @Test func theDefaultIsEmptyAndAnOldFileLoads() throws {
        #expect(AppSettings().tagPanelRowOrder.isEmpty)
        let decoded = try JSONDecoder().decode(
            AppSettings.self, from: Data(#"{"loopVideos": false}"#.utf8))
        #expect(decoded.tagPanelRowOrder.isEmpty)
    }

    @Test func theOrderRoundTrips() throws {
        var settings = AppSettings()
        settings.tagPanelRowOrder = ["universal", "abc", "results"]
        let decoded = try JSONDecoder().decode(
            AppSettings.self, from: JSONEncoder().encode(settings))
        #expect(decoded.tagPanelRowOrder == ["universal", "abc", "results"])
    }
}
