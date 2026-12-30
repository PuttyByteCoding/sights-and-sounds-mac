import AppKit
import SightsAndSoundsKit
import SwiftUI
import Testing

@testable import SightsAndSoundsApp

/// "Search all tags" in the real sidebar, used from the keyboard alone.
@Suite(.serialized) @MainActor struct SidebarTagFieldTests {
    private func spin() { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }

    private func waitFor(
        _ what: String, _ condition: @MainActor () -> Bool, sourceLocation: SourceLocation = #_sourceLocation
    ) async throws {
        let end = Date().addingTimeInterval(10)
        while Date() < end, !condition() {
            spin()
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(condition(), "\(what): never happened", sourceLocation: sourceLocation)
    }

    private func field(in view: NSView?) -> NSTextField? {
        guard let view else { return nil }
        if let field = view as? NSTextField, field.isEditable { return field }
        return view.subviews.lazy.compactMap { self.field(in: $0) }.first
    }

    @Test func aTagIsFoundAndGivenItsPlaceWithoutTheMouse() async throws {
        let library = try LibraryDatabase.openInMemory()
        try library.ensureInfo(name: "Sidebar")
        let band = TagCategory(name: "Band", sortOrder: 0)
        let tags = ["Blue Orchestra", "Bluebird Trio", "Red Quartet"].map {
            SightsAndSoundsKit.Tag(tagCategoryID: band.id, name: $0)
        }
        try await library.writer.write { db in
            try band.insert(db)
            for tag in tags { try tag.insert(db) }
        }
        let model = BrowseModel(libraryID: UUID(), library: library, runner: JobRunner(library: library))
        await model.refresh(.vocabulary).value
        let window = NSWindow(
            contentRect: NSRect(x: -4000, y: -4000, width: 280, height: 500),
            styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentViewController = NSHostingController(rootView: SidebarView().environment(model))
        window.setContentSize(NSSize(width: 280, height: 500))
        window.orderFront(nil)
        defer { window.close() }
        try await waitFor("the field") { self.field(in: window.contentView) != nil }
        let box = try #require(field(in: window.contentView))
        window.makeFirstResponder(box)

        func press(_ characters: String, _ keyCode: UInt16) throws {
            let isArrow = (123...126).contains(keyCode)
            window.sendEvent(try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: isArrow ? [.numericPad, .function] : [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                characters: characters, charactersIgnoringModifiers: characters, isARepeat: false,
                keyCode: keyCode)))
            spin()
        }
        func type(_ text: String) throws {
            for letter in text { try press(String(letter), 0) }
        }

        try type("blue")
        try await waitFor("typed") { box.stringValue == "blue" }
        try press("\u{F701}", 125)  // ↓, to Bluebird Trio
        try press("\r", 36)
        try await waitFor("the second list") { box.stringValue.isEmpty }
        #expect(model.filter.slot(of: tags[1].id) == nil, "nothing is filtered until its place is chosen")
        try type("ex")
        try await waitFor("narrowed") { box.stringValue == "ex" }
        try press("\r", 36)
        try await waitFor("excluded") { model.filter.slot(of: tags[1].id) == .excluded }
        #expect(model.filter.slot(of: tags[0].id) == nil)

        // Esc from the second list is back in the first, what was typed there.
        try type("red")
        try press("\r", 36)
        try await waitFor("the second list") { box.stringValue.isEmpty }
        try press("\u{1B}", 53)
        try await waitFor("back a step") { box.stringValue == "red" }
        try press("\u{1B}", 53)
        try await waitFor("cleared") { box.stringValue.isEmpty }
        #expect(model.filter.slot(of: tags[2].id) == nil)
    }
}
