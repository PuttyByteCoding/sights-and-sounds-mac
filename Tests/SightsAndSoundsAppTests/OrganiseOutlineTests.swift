import AppKit
import SightsAndSoundsKit
import SwiftUI
import Testing

@testable import SightsAndSoundsApp

/// The folders and files of Organise ▸ Move files in a real window,
/// driven by key presses, menus and drops as AppKit hands them over.
@Suite(.serialized) @MainActor struct OrganiseOutlineTests {
    @MainActor final class Rig {
        let root: URL
        let folders: OrganiseFolders
        let window: NSWindow

        init(_ paths: [String]) async throws {
            root = FileManager.default.temporaryDirectory
                .appendingPathComponent("organise-outline-\(UUID().uuidString)", isDirectory: true)
            let library = try LibraryDatabase.openInMemory()
            try library.ensureInfo(name: "Outline")
            let source = Source(name: "Here", rootPath: root.path)
            for path in paths {
                let file = root.appendingPathComponent(path)
                try FileManager.default.createDirectory(
                    at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data("x".utf8).write(to: file)
            }
            try await library.writer.write { db in
                try source.insert(db)
                for path in paths { try MediaItem(sourceID: source.id, kind: .video, relativePath: path).insert(db) }
            }
            let model = BrowseModel(libraryID: UUID(), library: library, runner: JobRunner(library: library))
            folders = OrganiseFolders(service: LocalLibraryService(library: library))
            window = NSWindow(
                contentRect: NSRect(x: -4000, y: -4000, width: 900, height: 500),
                styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            await folders.open(source: source.id)
            window.contentViewController = NSHostingController(
                rootView: OrganiseFoldersView(folders: folders, movesPending: false).environment(model))
            window.setContentSize(NSSize(width: 900, height: 500))
            window.orderFront(nil)
            try await waitFor { (try? self.tree)?.numberOfRows ?? 0 > 1 }
        }

        func tearDown() {
            window.close()
            try? FileManager.default.removeItem(at: root)
        }

        func waitFor(
            _ condition: @MainActor () -> Bool, sourceLocation: SourceLocation = #_sourceLocation
        ) async throws {
            let end = Date().addingTimeInterval(10)
            while Date() < end, !condition() {
                spin()
                try await Task.sleep(for: .milliseconds(10))
            }
            #expect(condition(), "timed out waiting", sourceLocation: sourceLocation)
        }

        private func spin() { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }

        private func find<V: NSView>(_ type: V.Type, in view: NSView?) -> V? {
            guard let view else { return nil }
            if let found = view as? V { return found }
            return view.subviews.lazy.compactMap { self.find(type, in: $0) }.first
        }
        var tree: OrganiseOutlineView { get throws { try #require(find(OrganiseOutlineView.self, in: window.contentView)) } }
        var files: OrganiseTableView { get throws { try #require(find(OrganiseTableView.self, in: window.contentView)) } }

        func names() throws -> [String] {
            let tree = try tree
            return (0..<tree.numberOfRows).compactMap { (tree.item(atRow: $0) as? OrganiseTree.Item)?.name }
        }

        func row(_ path: String) throws -> Int {
            let tree = try tree
            return try #require((0..<tree.numberOfRows).first {
                (tree.item(atRow: $0) as? OrganiseTree.Item)?.path == path
            })
        }

        func press(_ characters: String, _ keyCode: UInt16, in view: NSView) throws {
            let isArrow = (123...126).contains(keyCode)
            view.keyDown(with: try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: isArrow ? [.numericPad, .function] : [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                characters: characters, charactersIgnoringModifiers: characters, isARepeat: false,
                keyCode: keyCode)))
        }
        func down() throws { try press("\u{F701}", 125, in: tree) }
        func up() throws { try press("\u{F700}", 126, in: tree) }
        func left() throws { try press("\u{F702}", 123, in: tree) }
        func right() throws { try press("\u{F703}", 124, in: tree) }
    }

    /// Dropped rows, as the outline is told of them.
    final class Drop: NSObject, NSDraggingInfo {
        let draggingPasteboard = NSPasteboard(name: .init("organise-outline-\(UUID().uuidString)"))
        var draggingDestinationWindow: NSWindow? { nil }
        var draggingSourceOperationMask: NSDragOperation { .move }
        var draggingLocation: NSPoint { .zero }
        var draggedImageLocation: NSPoint { .zero }
        var draggedImage: NSImage? { nil }
        var draggingSource: Any? { nil }
        var draggingSequenceNumber: Int { 1 }
        var draggingFormation: NSDraggingFormation = .none
        var animatesToDestination = false
        var numberOfValidItemsForDrop = 0
        var springLoadingHighlight: NSSpringLoadingHighlight { .none }
        func slideDraggedImage(to screenPoint: NSPoint) {}
        func resetSpringLoading() {}
        func enumerateDraggingItems(
            options: NSDraggingItemEnumerationOptions, for view: NSView?, classes: [AnyClass],
            searchOptions: [NSPasteboard.ReadingOptionKey: Any],
            using block: @escaping (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {}

        @MainActor static func of(_ writers: [any NSPasteboardWriting]) -> Drop {
            let drop = Drop()
            drop.draggingPasteboard.clearContents()
            drop.draggingPasteboard.writeObjects(writers)
            return drop
        }
    }

    @Test func theArrowKeysOpenAndFoldFolders() async throws {
        let rig = try await Rig(["a.mp4", "Live/1999/b.mp4", "Live/c.mp4", "Shows/d.mp4"])
        defer { rig.tearDown() }
        #expect(try rig.names() == ["Here", "Live", "1999", "Shows"])
        #expect(try rig.window.firstResponder === rig.tree, "the keys work without a click first")

        try rig.down()
        #expect(rig.folders.openFolder == "Live")
        try await rig.waitFor { rig.folders.items.map(\.fileName) == ["c.mp4"] }
        try rig.left()
        try await rig.waitFor { rig.folders.collapsed == ["Live"] }
        #expect(try rig.names() == ["Here", "Live", "Shows"])
        try rig.down()
        #expect(rig.folders.openFolder == "Shows")
        try rig.up()
        try rig.right()
        try await rig.waitFor { rig.folders.collapsed.isEmpty }
        #expect(try rig.names() == ["Here", "Live", "1999", "Shows"])

        // Left on a folder with nothing to fold goes to the one it is in,
        // and the source itself never folds away.
        try rig.down()
        #expect(rig.folders.openFolder == "Live/1999")
        try rig.left()
        #expect(rig.folders.openFolder == "Live")
        try rig.up()
        try rig.left()
        #expect(rig.folders.openFolder.isEmpty)
        #expect(try rig.names().count == 4)
    }

    @Test func typingANameGoesToIt() async throws {
        let rig = try await Rig(["Alpha/a.mp4", "Beta/b.mp4", "Gamma/c.mp4"])
        defer { rig.tearDown() }
        try rig.press("g", 5, in: rig.tree)
        try await rig.waitFor { rig.folders.openFolder == "Gamma" }
    }

    /// Folding a folder away with the open one inside it opens the folder.
    @Test func theOpenFolderIsNeverOutOfSight() async throws {
        let rig = try await Rig(["Live/1999/b.mp4"])
        defer { rig.tearDown() }
        rig.folders.show(folder: "Live/1999")
        try await rig.waitFor { (try? rig.tree.selectedRow) == 2 }
        let tree = try rig.tree
        tree.collapseItem(tree.item(atRow: 1))
        #expect(rig.folders.openFolder == "Live")
        #expect(tree.selectedRow == 1)
    }

    @Test func filesAndFoldersDroppedOnAFolderMoveThere() async throws {
        let rig = try await Rig(["a.mp4", "b.mp4", "Live/c.mp4", "Shows/d.mp4"])
        defer { rig.tearDown() }
        let (tree, files) = (try rig.tree, try rig.files)
        try await rig.waitFor { files.numberOfRows == 2 }
        files.selectAll(nil)
        #expect(rig.folders.selection.count == 2)

        func writer(_ row: Int) throws -> any NSPasteboardWriting {
            try #require(files.dataSource?.tableView?(files, pasteboardWriterForRow: row))
        }
        func drop(_ info: Drop, on path: String) throws -> Bool {
            let item = tree.item(atRow: try rig.row(path))
            let source = try #require(tree.dataSource)
            let allowed = source.outlineView?(tree, validateDrop: info, proposedItem: item, proposedChildIndex: 0)
            guard allowed == .move else { return false }
            return source.outlineView?(tree, acceptDrop: info, item: item, childIndex: -1) ?? false
        }
        #expect(try drop(Drop.of([writer(0), writer(1)]), on: "Live"))
        try await rig.waitFor { rig.folders.status == .notice("2 moved to Live") }
        // The notice comes before the tree is read again, and nothing can
        // be dropped until it has been.
        try await rig.waitFor { !rig.folders.isMoving }

        func folder(_ path: String) throws -> (any NSPasteboardWriting)? {
            let item = try #require(tree.item(atRow: try rig.row(path)))
            return tree.dataSource?.outlineView?(tree, pasteboardWriterForItem: item)
        }
        #expect(try folder("") == nil, "the source itself stays put")
        func live() throws -> any NSPasteboardWriting { try #require(try folder("Live")) }
        #expect(try !drop(Drop.of([live()]), on: "Live"))
        #expect(try !drop(Drop.of([NSString("text")]), on: "Live"), "something else dragged is not files")
        #expect(try drop(Drop.of([live()]), on: "Shows"))
        try await rig.waitFor { (try? rig.names()) == ["Here", "Shows", "Live"] }
        #expect(FileManager.default.fileExists(atPath: rig.root.appendingPathComponent("Shows/Live/a.mp4").path))
    }

    /// Right-click anywhere offers a new folder, and on a folder or a file
    /// its new name. Return asks for one too.
    @Test func theMenusAndReturnAskForNames() async throws {
        let rig = try await Rig(["a.mp4", "Live/b.mp4"])
        defer { rig.tearDown() }
        for list in [try rig.tree, try rig.files] as [NSTableView] {
            let menu = try #require(list.menu)
            menu.delegate?.menuNeedsUpdate?(menu)
            #expect(menu.items.map(\.title) == ["New Folder in “Here”…"], "the space below the rows")
            #expect(menu.items.first?.isEnabled == true)
        }
        try rig.down()
        try rig.press("\r", 36, in: rig.tree)
        try await rig.waitFor { rig.window.attachedSheet != nil }
    }

    @Test func renamingKeepsThePlaceInTheTree() async throws {
        let rig = try await Rig(["Live/1999/b.mp4"])
        defer { rig.tearDown() }
        rig.folders.collapsed = ["Live/1999"]
        await rig.folders.open(folder: "Live/1999")
        await rig.folders.renameFolder("Live", to: "Gigs")
        #expect(rig.folders.status == .notice("Renamed Live to Gigs"))
        #expect(rig.folders.openFolder == "Gigs/1999" && rig.folders.collapsed == ["Gigs/1999"])
        try await rig.waitFor { (try? rig.names()) == ["Here", "Gigs", "1999"] }

        let file = try #require(rig.folders.items.first)
        await rig.folders.renameFile(file, to: "encore")
        #expect(rig.folders.status == .notice("Renamed b.mp4 to encore.mp4"))
        #expect(rig.folders.items.map(\.fileName) == ["encore.mp4"])
        await rig.folders.renameFolder("Gigs", to: "a/b")
        guard case .error(let said) = rig.folders.status else { Issue.record("no error said"); return }
        #expect(said.hasPrefix("Could not rename Gigs:"))
    }
}
