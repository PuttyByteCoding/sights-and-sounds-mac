import SightsAndSoundsKit
import SwiftUI

/// Everything the palette reaches from a library window.
///
/// Most of it is generated: from `Destination`, the settings panes, the
/// sidebar's flags, the operations, and the library's own vocabulary. A
/// new category or window is in the palette without being added here.
@MainActor
struct PaletteInventory {
    /// What only the window itself can open.
    enum Place: Equatable {
        case destination(Destination)
        case aux(AuxWindowRequest)
        case settings(SettingsTab)
        case properties(LibraryPropertiesView.Tab)
        case openLibrary, newLibrary, viewOptions
    }

    let model: BrowseModel
    let app: AppModel
    let open: (Place) -> Void

    var source: PaletteSource {
        PaletteSource(
            commands: { commands }, tags: tags(matching:), command: command(id:),
            selected: { model.selection.count })
    }

    var commands: [PaletteCommand] {
        windows + playing + filters + selection + library + views + properties + settings
    }

    // MARK: - Windows

    /// Names and symbols come from `Destination`, so the palette, the
    /// toolbar and the Library menu cannot drift apart.
    private var windows: [PaletteCommand] {
        var windows = Destination.allCases.map { destination in
            PaletteCommand(.goTo, destination.title, symbol: destination.symbol) { open(.destination(destination)) }
        }
        windows.append(PaletteCommand(.goTo, "Open Library…", symbol: "books.vertical", keys: "⌘O") {
            open(.openLibrary)
        })
        windows.append(PaletteCommand(.goTo, "New Library…", symbol: "plus.rectangle.on.folder", keys: "⌘N") {
            open(.newLibrary)
        })
        return windows
    }

    private var settings: [PaletteCommand] {
        var settings = [
            PaletteCommand(.settings, "Settings…", symbol: "gearshape", keys: "⌘,", keywords: ["Preferences"]) {
                open(.settings(PaneRequests.shared.settingsTab))
            },
        ]
        for tab in SettingsTab.allCases {
            let pane = "Settings › \(tab.title)"
            settings.append(PaletteCommand(.settings, pane, symbol: tab.symbol, keywords: [tab.title]) {
                open(.settings(tab))
            })
            for setting in tab.settings {
                settings.append(PaletteCommand(.settings, setting, symbol: tab.symbol, detail: pane) {
                    open(.settings(tab))
                })
            }
        }
        return settings
    }

    private var properties: [PaletteCommand] {
        let parts: [(LibraryPropertiesView.Tab, String, [String])] = [
            (.info, "Identity", ["file", "path", "size", "id"]),
            (.info, "Contents", ["counts", "items", "how many"]),
            (.info, "Coverage", ["percent", "progress"]),
            (.info, "History", ["created", "backups"]),
            (.configuration, "Name", ["rename library"]),
            (.configuration, "Separator characters", ["hyphen", "underscore"]),
            (.configuration, "Video extensions", ["file types"]),
            (.configuration, "Audio extensions", ["file types"]),
            (.configuration, "Vocabulary", ["categories", "tags", "fields"]),
        ]
        return parts.map { tab, part, words in
            PaletteCommand(
                .properties, "Library Properties › \(part)", symbol: Destination.libraryProperties.symbol,
                keywords: [part] + words, detail: tab.title
            ) { open(.properties(tab)) }
        }
    }

    // MARK: - Filters

    private var filters: [PaletteCommand] {
        var commands = [
            PaletteCommand(.filter, "Clear the filter", symbol: "xmark.circle", keywords: ["reset", "show everything"]) {
                model.clearFilter()
            },
            PaletteCommand(
                .filter, model.hideOfflineItems ? "Show offline items" : "Hide offline items",
                symbol: "externaldrive.badge.xmark", key: "offline"
            ) { model.hideOfflineItems.toggle() },
        ]
        commands += MediaKind.allCases.map { kind in
            PaletteCommand(
                .filter, model.kinds.contains(kind) ? "Hide \(kind.displayName)" : "Show \(kind.displayName)",
                symbol: kind == .video ? "film" : "music.note", key: "kind:\(kind.rawValue)", keywords: ["media type"]
            ) { model.toggleKind(kind) }
        }
        commands += model.savedFilters.map { saved in
            PaletteCommand(
                .filter, saved.name, symbol: "line.3.horizontal.decrease.circle", key: "saved:\(saved.id)",
                detail: "Saved filter"
            ) { model.applySavedFilter(saved) }
        }
        commands += model.counts.offeredFlags.map { flag in
            PaletteCommand(
                .filter, "\(flag.displayName) is…", symbol: "flag", key: "status:\(flag.rawValue)",
                keywords: flag == .favorite ? ["Favourite", "star"] : [], arguments: { places(for: .status(flag)) })
        }
        commands += model.sources.map { source in
            PaletteCommand(
                .filter, source.name, symbol: "externaldrive", key: "source:\(source.id)", detail: "Source",
                arguments: { places(for: .source(source.id)) })
        }
        for entry in model.vocabulary {
            let category = entry.category
            commands.append(PaletteCommand(
                .filter, "\(category.name) is…", symbol: "line.3.horizontal.decrease", key: "is:\(category.id)",
                arguments: { tagCommands(in: entry) }))
            commands.append(PaletteCommand(
                .filter, SidebarTagSearch.missingLabel(for: category), symbol: "questionmark.circle",
                key: "missing:\(category.id)", keywords: ["untagged"],
                arguments: { places(for: .missingCategory(category.id)) }))
        }
        return commands
    }

    /// The sidebar's second list: what the filter does with a term.
    private func places(for term: FilterTerm) -> [PaletteCommand] {
        let current = model.filter.slot(of: term)
        var places = MediaFilter.TagSlot.allCases.map { slot in
            PaletteCommand(
                .filter, slot.name, symbol: slot == current ? "checkmark" : "line.3.horizontal.decrease",
                key: "slot:\(slot)", detail: slot == current ? "Filter · now" : nil
            ) { model.filter.setSlot(slot, for: term) }
        }
        if current != nil {
            places.append(PaletteCommand(.filter, "Remove from the filter", symbol: "minus.circle", key: "slot:none") {
                model.filter.setSlot(nil, for: term)
            })
        }
        return places
    }

    // MARK: - Tags

    /// The tags a query finds, by name or alias.
    private func tags(matching query: String) -> [PaletteCommand] {
        TagSearchEntry.ranked(model.tagSearchIndex, query: query, limit: PaletteCommand.rowLimit).map { match in
            tag(match.entry.tag, category: match.entry.categoryName, aliases: match.entry.foldedAliases.map(\.alias))
        }
    }

    private func command(id: String) -> PaletteCommand? {
        model.tagSearchIndex.first { PaletteCommand.tagID($0.id) == id }.map {
            tag($0.tag, category: $0.categoryName, aliases: $0.foldedAliases.map(\.alias))
        }
    }

    private func tagCommands(in entry: CategoryTags) -> [PaletteCommand] {
        entry.tags.map { tag($0, category: entry.category.name) }
    }

    private func tag(_ tag: SightsAndSoundsKit.Tag, category: String, aliases: [String] = []) -> PaletteCommand {
        PaletteCommand(
            .tags, tag.name, symbol: "tag", key: tag.id.uuidString, keywords: aliases, detail: category,
            arguments: { places(for: .tag(tag.id)) + uses(of: tag.id) })
    }

    /// What else can be done with a tag.
    private func uses(of tagID: UUID) -> [PaletteCommand] {
        var uses: [PaletteCommand] = []
        if let player = model.player, player.item != nil {
            uses.append(PaletteCommand(
                .playing, player.hasTag(tagID) ? "Remove from what is playing" : "Add to what is playing",
                symbol: "play.rectangle", key: "tag"
            ) { player.toggleTag(tagID) })
        }
        uses.append(PaletteCommand(
            .selection, "Add to the selection", symbol: "plus.circle", key: "add-tag", requiresSelection: 1
        ) { Task { await model.applyTagToSelection(tagID) } })
        uses.append(PaletteCommand(
            .selection, "Remove from the selection", symbol: "minus.circle", key: "remove-tag", requiresSelection: 1
        ) { Task { await model.removeTagFromSelection(tagID) } })
        return uses
    }

    // MARK: - The selection

    private var selection: [PaletteCommand] {
        var commands = [
            PaletteCommand(.selection, "Select All", symbol: "checklist", keys: "⌘A") { model.selectAll() },
            PaletteCommand(.selection, "Clear the selection", symbol: "xmark.square", requiresSelection: 1) {
                model.clearSelection()
            },
            PaletteCommand(.selection, "Play the selection", symbol: "play.rectangle", requiresSelection: 1) {
                model.queueSelection()
            },
            PaletteCommand(.selection, "Mark reviewed", symbol: "checkmark.circle", keys: "R", requiresSelection: 1) {
                Task { await model.markSelectionReviewed() }
            },
            PaletteCommand(.selection, "Mark for deletion", symbol: "trash", keys: "D", requiresSelection: 1) {
                model.markSelectionForDeletion()
            },
            PaletteCommand(
                .selection, "Restore from deletion", symbol: "arrow.uturn.backward", requiresSelection: 1
            ) { model.unmarkSelectionForDeletion() },
            PaletteCommand(.selection, "Mark as won't play", symbol: "wrench", requiresSelection: 1) {
                model.markSelectionWontPlay()
            },
            PaletteCommand(.selection, "Clear won't play", symbol: "play.circle", requiresSelection: 1) {
                model.unmarkSelectionWontPlay()
            },
            PaletteCommand(
                .selection, "Examine selected files (File Origin)", symbol: "waveform.badge.magnifyingglass",
                requiresSelection: 1
            ) { model.examineSelection() },
            PaletteCommand(
                .selection, "Remove a tag…", symbol: "minus.circle", requiresSelection: 1,
                arguments: {
                    model.tagsOnSelection.map { pill in
                        PaletteCommand(
                            .tags, pill.name, symbol: "tag", key: pill.id.uuidString, detail: pill.categoryName
                        ) { Task { await model.removeTagFromSelection(pill.id) } }
                    }
                }),
        ]
        commands += model.vocabulary.map { entry in
            PaletteCommand(
                .selection, "Add a \(entry.category.name) tag…", symbol: "plus.circle",
                key: "add:\(entry.category.id)", requiresSelection: 1,
                arguments: {
                    entry.tags.map { tag in
                        PaletteCommand(
                            .tags, tag.name, symbol: "tag", key: tag.id.uuidString, detail: entry.category.name
                        ) { Task { await model.applyTagToSelection(tag.id) } }
                    }
                })
        }
        // The one list the grid's menu and the Operations window share.
        commands += Operation.allCases.map { operation in
            PaletteCommand(
                .selection, operation.title, symbol: "bolt", requiresSelection: operation == .join ? 2 : 1
            ) {
                open(.aux(AuxWindowRequest(
                    libraryID: model.libraryID, kind: .operations, itemIDs: model.selectedItems.map(\.id))))
            }
        }
        return commands
    }

    // MARK: - What is playing

    /// The player's own commands, while one is up in this window.
    private var playing: [PaletteCommand] {
        guard let player = model.player else { return [] }
        let item = player.item
        func flag(_ flag: PlayerToggleFlag, _ isOn: Bool?, _ run: @escaping () -> Void) -> PaletteCommand {
            PaletteCommand(
                .playing, flag.buttonTitle, symbol: isOn == true ? flag.onSymbol : flag.symbol,
                key: "flag:\(flag.symbol)", detail: isOn == true ? "Now playing · on" : nil, run: run)
        }
        return [
            PaletteCommand(
                .playing, player.isPlaying ? "Pause" : "Play", symbol: player.isPlaying ? "pause" : "play",
                key: "play", keys: "Space"
            ) { player.perform(.playPause) },
            PaletteCommand(.playing, "Next item", symbol: "forward.end") { player.goNext() },
            PaletteCommand(.playing, "Previous item", symbol: "backward.end") { player.goPrevious() },
            PaletteCommand(.playing, "Start over", symbol: "arrow.counterclockwise") { player.perform(.seekToStart) },
            PaletteCommand(
                .playing, player.isMuted ? "Unmute" : "Mute", symbol: "speaker.slash", key: "mute",
                keywords: ["sound", "volume"]
            ) { player.toggleMute() },
            PaletteCommand(
                .playing, player.isLooping ? "Stop looping" : "Loop", symbol: "repeat", key: "loop"
            ) { player.toggleLoop() },
            flag(.favorite, item?.isFavorite) { player.perform(.toggleFavorite) },
            flag(.needsReview, item?.needsReview) { player.perform(.toggleNeedsReview) },
            flag(.playbackIssue, item?.playbackIssue) { player.perform(.togglePlaybackIssue) },
            flag(.markedForDeletion, item?.markedForDeletion) { player.perform(.toggleMarkedForDeletion) },
            PaletteCommand(
                .playing, "Tag what is playing", symbol: "tag", keywords: ["tag field"], waitsForClose: true
            ) { player.perform(.focusUniversalField) },
            PaletteCommand(
                .playing, "Read the text on screen", symbol: "text.viewfinder", keywords: ["OCR"], waitsForClose: true
            ) { player.perform(.readOnScreenText) },
        ]
    }

    // MARK: - The library and the view

    private var library: [PaletteCommand] {
        let subject = model.searchSubject
        var commands = [
            PaletteCommand(
                .do, "Back Up Now", symbol: "externaldrive.badge.timemachine", detail: "Library"
            ) { model.backUpNow() },
            PaletteCommand(
                .do, "Write Tags to Filtered Items", symbol: "square.and.pencil",
                unavailable: model.visibleItems.isEmpty ? "needs items in the grid" : nil
            ) { model.writeTagsToFilteredItems() },
            PaletteCommand(
                .do, "Find Text Files", symbol: "doc.text.magnifyingglass",
                keywords: ["notes", "txt", "sidecar", "tag analysis"], detail: "Library"
            ) { model.findTextFiles() },
        ]
        commands += SearchCommand.allCases.map { command in
            PaletteCommand(
                .do, command.title, symbol: "magnifyingglass", keys: "⇧⌘\(command.key.character.uppercased())",
                detail: "Search", unavailable: subject == nil ? "needs an item playing, or one selected" : nil
            ) {
                SearchActions(app: app, browse: model, subject: subject) { open(.aux($0)) }.run(command)
            }
        }
        return commands
    }

    private var views: [PaletteCommand] {
        let display = GridDisplaySettings.shared
        let orders: [(String, MediaOrdering)] = [
            ("Name", .fileName), ("Path", .relativePath), ("Full Path (source + path)", .fullPath),
            ("File Size (largest first)", .fileSize(ascending: false)),
            ("Duration (longest first)", .duration(ascending: false)),
        ]
        var commands = orders.map { name, ordering in
            PaletteCommand(
                .view, "Sort by \(name)", symbol: model.ordering == ordering ? "checkmark" : "arrow.up.arrow.down",
                keywords: ["order"]
            ) { model.ordering = ordering }
        }
        commands.append(PaletteCommand(.view, "Shuffle", symbol: "shuffle", keywords: ["random order"]) {
            model.shuffle()
        })
        commands += display.grid.views.map { view in
            PaletteCommand(
                .view, "Tile view · \(view.name)", symbol: "square.grid.2x2", key: "tile-view:\(view.id)",
                keywords: [view.name],
                run: {
                    display.grid.activeViewID = view.id
                    display.persist()
                })
        }
        commands += [
            PaletteCommand(.view, "Fit tiles to media aspect", symbol: "aspectratio", run: {
                display.grid.fitToAspect.toggle()
                display.persist()
            }),
            PaletteCommand(
                .view, "View Options…", symbol: "slider.horizontal.3", keys: "⌘J",
                keywords: ["thumbnail size", "tile fields"],
                unavailable: model.playerRequest == nil ? nil : "needs the grid, not the player", waitsForClose: true
            ) { open(.viewOptions) },
            PaletteCommand(.view, "Zoom In", symbol: "plus.magnifyingglass", keys: "⌘=", keywords: ["bigger text"]) {
                UIZoom.shared.zoomIn()
            },
            PaletteCommand(.view, "Zoom Out", symbol: "minus.magnifyingglass", keys: "⌘-", keywords: ["smaller text"]) {
                UIZoom.shared.zoomOut()
            },
            PaletteCommand(.view, "Actual Size", symbol: "1.magnifyingglass", keys: "⌘0") { UIZoom.shared.reset() },
            PaletteCommand(
                .view, "Capture UI Snapshot", symbol: "camera.viewfinder", keys: "⌃⌘S", keywords: ["screenshot"],
                waitsForClose: true
            ) { UISnapshot.captureAndReveal() },
        ]
        return commands
    }
}

extension BrowseModel {
    /// Made by the library, on the Mac that holds it: there the file is
    /// shown, and from another Mac it is named.
    func backUpNow() {
        Task {
            do {
                let backup = try await service.backUp()
                errorMessage = nil
                if let host = remoteHostName {
                    showSearchNotice("Backed up on \(host): \(backup.lastPathComponent)")
                } else {
                    NSWorkspace.shared.activateFileViewerSelecting([backup])
                }
            } catch {
                errorMessage = "Backup failed: \(error)"
            }
        }
    }

    func writeTagsToFilteredItems() {
        writeTags(itemIDs: visibleItems.map(\.id), scope: "filtered (\(visibleItems.count) files)")
    }
}
