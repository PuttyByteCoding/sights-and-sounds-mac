import AppKit
@testable import SightsAndSoundsKit
import SwiftUI
import Testing

@testable import SightsAndSoundsApp
@testable import enum SightsAndSoundsApp.Operation

/// The palette's own settings file, apart from the one other tests share.
@MainActor private func scratchSettings() -> AppSettingsStore {
    AppSettingsStore(fileURL: AppSettingsStore.testScratch.appendingPathComponent("palette-\(UUID().uuidString).json"))
}

@Suite @MainActor struct PaletteMatchingTests {
    private func command(
        _ group: PaletteCommand.Group, _ title: String, key: String? = nil, keywords: [String] = []
    ) -> PaletteCommand {
        PaletteCommand(group, title, symbol: "circle", key: key, keywords: keywords) {}
    }

    private func found(_ commands: [PaletteCommand], _ query: String, words: [String: [String]] = [:]) -> [String] {
        PaletteCommand.found(commands, query: query, words: words).map(\.command.title)
    }

    @Test func theBestHitLeadsWhateverItsGroup() {
        let commands = [
            command(.goTo, "Next export"), command(.view, "Reexport"), command(.selection, "Export Copy"),
            command(.settings, "Export"),
        ]
        #expect(found(commands, "export") == ["Export", "Export Copy", "Next export", "Reexport"])
    }

    @Test func anAddedWordFindsACommandAndSoDoesItsOwn() {
        let tags = command(.goTo, "Tag Manager")
        let commands = [command(.view, "Labelled tiles"), tags, command(.goTo, "Log Viewer", keywords: ["errors"])]
        #expect(found(commands, "label") == ["Labelled tiles"])
        #expect(found(commands, "label", words: [tags.id: ["labels"]]) == ["Labelled tiles", "Tag Manager"])
        #expect(found(commands, "errors") == ["Log Viewer"])
        let rows = PaletteCommand.found(
            [command(.goTo, "Log Viewer", keywords: ["errors"]), command(.view, "View · Errors", keywords: ["Errors"])],
            query: "errors", words: [:])
        #expect(rows.map(\.foundBy) == ["errors", nil], "not said twice")
    }

    @Test func aGroupsNameFindsWhatIsInItAfterWhatHasTheName() {
        let commands = [command(.settings, "Loop videos"), command(.goTo, "Settings folder"), command(.goTo, "Import")]
        #expect(found(commands, "settings") == ["Settings folder", "Loop videos"])
        #expect(found(commands, "loop settings") == ["Loop videos"])
    }

    @Test func lettersInOrderCountOnlyWhenNothingElseDoes() {
        let commands = [command(.goTo, "Tag Manager"), command(.goTo, "Tile manual"), command(.goTo, "Import")]
        #expect(found(commands, "tman") == ["Tag Manager", "Tile manual"])
        #expect(found(commands + [command(.view, "Tman")], "tman") == ["Tman"])
        #expect(found(commands, "zzz").isEmpty)
    }

    /// Two views may share a name; both list, each with an id of its own.
    @Test func commandsWithTheSameNameBothList() {
        let commands = [command(.view, "Default", key: "a"), command(.view, "default", key: "b")]
        #expect(Set(PaletteCommand.found(commands, query: "default", words: [:]).map(\.id)).count == 2)
    }
}

@Suite @MainActor struct PaletteModelTests {
    private let settings = scratchSettings()

    private func palette(_ commands: [PaletteCommand], selected: Int = 0) -> PaletteModel {
        PaletteModel(PaletteSource(commands: { commands }, selected: { selected }), settings: settings)
    }

    private func numbered(_ count: Int) -> [PaletteCommand] {
        (1...count).map { PaletteCommand(.do, "Command \($0)", symbol: "circle") {} }
    }

    private func choose(_ title: String, in commands: [PaletteCommand]) {
        let palette = palette(commands)
        palette.text = title
        _ = palette.choose()
    }

    @Test func itOpensOnTheLastFiveChosenAlsoInALaterSession() throws {
        let commands = numbered(9)
        #expect(palette(commands).rows.isEmpty)
        for number in [1, 2, 3, 4, 5, 6, 2] { choose("Command \(number)", in: commands) }

        // Another palette, reading the settings from the file.
        let later = PaletteModel(
            PaletteSource(commands: { commands }), settings: AppSettingsStore(fileURL: settings.fileURL))
        #expect(later.showsRecents)
        #expect(later.rows.map(\.command.title) == [2, 6, 5, 4, 3].map { "Command \($0)" })

        later.text = "command 9"
        #expect(!later.showsRecents)
        #expect(later.rows.map(\.command.title) == ["Command 9"], "nothing of the first list stays")
    }

    @Test func aCommandThatIsGoneGivesItsPlaceToAnother() {
        for number in 1...7 { choose("Command \(number)", in: numbered(9)) }
        #expect(palette(numbered(6)).rows.map(\.command.title) == [6, 5, 4, 3, 2].map { "Command \($0)" })
    }

    @Test func aChoiceTwoStepsInIsRememberedWithTheWayToIt() {
        let band = PaletteCommand(.tags, "Blue Orchestra", symbol: "tag", arguments: {
            ["Optional", "Required"].map { PaletteCommand(.filter, $0, symbol: "circle") {} }
        })
        let first = palette([band])
        first.text = "blue"
        #expect(first.choose() == nil)
        #expect(first.query.isEmpty)
        first.text = "req"
        #expect(first.choose()?.title == "Required")

        let second = palette([band])
        #expect(second.rows.first?.steps.map(\.title) == ["Blue Orchestra", "Required"])
        #expect(second.choose()?.title == "Required", "straight from the first list")
    }

    @Test func escGoesBackOneStepAtATime() {
        let drill = PaletteCommand(.filter, "Status is…", symbol: "flag", arguments: {
            [PaletteCommand(.filter, "Optional", symbol: "circle") {}]
        })
        let palette = palette([drill])
        palette.text = "status"
        _ = palette.choose()
        palette.text = "opt"
        #expect(palette.back())
        #expect(palette.query == "status")
        #expect(palette.back())
        #expect(palette.query.isEmpty)
        #expect(!palette.back(), "closes")
    }

    @Test func addedWordsFindTheCommandFromThenOn() {
        let commands = numbered(3)
        let palette = palette(commands)
        palette.text = "command 2"
        palette.editWords()
        #expect(palette.editing?.title == "Command 2")
        palette.text = "sticker, label"
        #expect(palette.query == "command 2", "typing the words is not searching")
        #expect(palette.choose() == nil)
        #expect(palette.editing == nil)

        palette.text = "stick"
        #expect(palette.rows.map(\.command.title) == ["Command 2"])
        palette.editWords()
        #expect(palette.text == "sticker, label")
        palette.text = ""
        _ = palette.choose()
        #expect(palette.rows.isEmpty)
    }

    @Test func aCommandOutOfReachIsListedAndDoesNotRun() {
        let command = PaletteCommand(.selection, "Join", symbol: "bolt", requiresSelection: 2) {}
        let short = palette([command], selected: 1)
        short.text = "join"
        #expect(short.unmetRequirement(command) == "needs 2 items selected")
        #expect(short.choose() == nil)
        #expect(settings.current.palette.recents.isEmpty)
        let enough = palette([command], selected: 2)
        enough.text = "join"
        #expect(enough.choose() != nil)
    }
}

/// The real inventory over a library, and the real field and rows with
/// key presses.
@Suite(.serialized) @MainActor struct PaletteWindowTests {
    private struct Rig {
        let model: BrowseModel
        let band: TagCategory
        let tag: SightsAndSoundsKit.Tag
    }

    private func rig() async throws -> Rig {
        let library = try LibraryDatabase.openInMemory()
        try library.ensureInfo(name: "Palette")
        let band = TagCategory(name: "Band", sortOrder: 0)
        let tag = SightsAndSoundsKit.Tag(tagCategoryID: band.id, name: "Blue Orchestra")
        try await library.writer.write { db in
            try band.insert(db)
            try tag.insert(db)
        }
        let model = BrowseModel(libraryID: UUID(), library: library, runner: JobRunner(library: library))
        await model.refresh(.vocabulary).value
        return Rig(model: model, band: band, tag: tag)
    }

    @Test func everythingIsReachedAndNoTwoCommandsShareAnID() async throws {
        let rig = try await rig()
        let commands = PaletteInventory(model: rig.model, app: AppModel(), open: { _ in }).commands
        #expect(Set(commands.map(\.id)).count == commands.count)
        let titles = Set(commands.map(\.title))
        for destination in Destination.allCases { #expect(titles.contains(destination.title)) }
        for tab in SettingsTab.allCases { #expect(titles.contains("Settings › \(tab.title)")) }
        for operation in Operation.allCases { #expect(titles.contains(operation.title)) }
        #expect(titles.isSuperset(of: ["Library Properties › Coverage", "Band is…", "Needs Review is…", "Shuffle"]))
    }

    @Test func aSettingOpensItsPane() async throws {
        let rig = try await rig()
        var opened: [PaletteInventory.Place] = []
        let source = PaletteInventory(model: rig.model, app: AppModel(), open: { opened.append($0) }).source
        for (query, place) in [
            ("md5", PaletteInventory.Place.settings(.libraryImport)), ("separator", .properties(.configuration)),
            ("tag manager", .destination(.tagManager)),
        ] {
            let palette = PaletteModel(source, settings: scratchSettings())
            palette.text = query
            palette.choose()?.run()
            #expect(opened.last == place, "\(query)")
        }
    }

    private func spin() { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }

    private func field(in view: NSView?) -> NSTextField? {
        guard let view else { return nil }
        if let field = view as? NSTextField, field.isEditable { return field }
        return view.subviews.lazy.compactMap { self.field(in: $0) }.first
    }

    @Test func aTagIsFoundAndRequiredWithTheKeyboardAlone() async throws {
        let rig = try await rig()
        let settings = scratchSettings()
        let source = PaletteInventory(model: rig.model, app: AppModel(), open: { _ in }).source
        let palette = PaletteModel(source, settings: settings)
        var closed = false
        let window = NSWindow(
            contentRect: NSRect(x: -4000, y: -4000, width: 640, height: 460),
            styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentViewController = NSHostingController(rootView: PaletteList(
            palette: palette, run: { $0.run() }, close: { closed = true }
        ).frame(width: 640, height: 460).background(Theme.Surface.dialog))
        window.orderFront(nil)
        defer { window.close() }

        func waitFor(_ what: String, _ condition: @MainActor () -> Bool) async throws {
            let end = Date().addingTimeInterval(10)
            while Date() < end, !condition() {
                spin()
                try await Task.sleep(for: .milliseconds(10))
            }
            #expect(condition(), "\(what): never happened")
        }
        func press(_ characters: String, _ keyCode: UInt16, _ modifiers: NSEvent.ModifierFlags = []) throws {
            let event = try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: modifiers,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                characters: characters, charactersIgnoringModifiers: characters, isARepeat: false,
                keyCode: keyCode))
            if modifiers.contains(.command) { _ = window.performKeyEquivalent(with: event) } else { window.sendEvent(event) }
            spin()
        }
        func type(_ text: String) throws { for letter in text { try press(String(letter), 0) } }
        let down = "\u{F701}", arrow: NSEvent.ModifierFlags = [.numericPad, .function]

        try await waitFor("the field") { self.field(in: window.contentView) != nil }
        window.makeFirstResponder(field(in: window.contentView))
        try type("blue")
        try await waitFor("the tag") { palette.lit?.command.title == "Blue Orchestra" }

        // Words for it, from the keyboard.
        try press("e", 14, .command)
        try await waitFor("the words' field") { palette.editing != nil }
        try type("azure")
        try await waitFor("the words typed") { palette.editedWords == "azure" }
        try press("\r", 36)
        try await waitFor("saved") { palette.editing == nil }
        try press("\u{1B}", 53)
        try await waitFor("cleared") { palette.query.isEmpty }
        try type("azu")
        try await waitFor("found by its word") { palette.lit?.command.title == "Blue Orchestra" }

        try press("\r", 36)
        try await waitFor("the second list") { palette.drilled.count == 1 }
        try press(down, 125, arrow)
        try await waitFor("the second row") { palette.lit?.command.title == "Required" }
        try press("\r", 36)
        try await waitFor("required") { rig.model.filter.slot(of: rig.tag.id) == .required }
        #expect(settings.current.palette.recents.first?.count == 2)

        try press("\u{1B}", 53)
        try press("\u{1B}", 53)
        try press("\u{1B}", 53)
        try await waitFor("closed") { closed }
    }
}
