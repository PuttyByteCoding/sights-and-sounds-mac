import SightsAndSoundsKit
import SwiftUI

/// ⇧⌘P over the library window: one field reaching every window, tag,
/// filter, setting and command.
///
/// It opens on the last commands chosen. With the first letter those
/// give way to what the text finds, best first. The keyboard stays in
/// the field throughout.
struct CommandPalette: View {
    @Environment(BrowseModel.self) private var model
    @Environment(AppModel.self) private var app
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings
    @Environment(\.dismiss) private var dismiss
    var showViewOptions: () -> Void = {}
    /// Takes a command that needs the palette gone.
    var afterClosing: (@escaping () -> Void) -> Void = { $0() }

    @State private var palette: PaletteModel?

    var body: some View {
        VStack(spacing: 0) {
            if let palette {
                PaletteList(palette: palette, run: run, close: { dismiss() })
            }
        }
        .frame(width: 640, height: 460)
        .background(Theme.Surface.dialog)
        .onAppear {
            guard palette == nil else { return }
            palette = PaletteModel(PaletteInventory(model: model, app: app, open: open).source)
        }
    }

    private func run(_ command: PaletteCommand) {
        if command.waitsForClose { afterClosing(command.run) } else { command.run() }
        dismiss()
    }

    private func open(_ place: PaletteInventory.Place) {
        switch place {
        case .destination(.backgroundTasks): openWindow(id: "tasks")
        case .destination(.log): openWindow(id: "log")
        case .destination(.libraryProperties): openWindow(id: "properties", value: model.libraryID)
        // It follows a player: one opens first, and opens the companion.
        case .destination(.tagAnalysis): model.openPlayerForAnalysis()
        case .destination(let destination):
            if let kind = destination.auxKind { openWindow(id: "aux", value: model.auxRequest(kind)) }
        case .aux(let request): openWindow(id: "aux", value: request)
        case .settings(let tab):
            PaneRequests.shared.settingsTab = tab
            openSettings()
        case .properties(let tab):
            PaneRequests.shared.propertiesTabs[model.libraryID] = tab
            openWindow(id: "properties", value: model.libraryID)
        case .openLibrary, .newLibrary:
            app.pickerContext = .menu
            if place == .newLibrary {
                app.startsNewLibrary = true
            } else {
                app.pickerOriginLibraryID = model.libraryID
            }
            app.refresh()
            openWindow(id: SightsAndSoundsApp.pickerWindowID)
        case .viewOptions: showViewOptions()
        }
    }
}

/// The field, the rows and the keys, over a palette's state.
struct PaletteList: View {
    @Bindable var palette: PaletteModel
    let run: (PaletteCommand) -> Void
    let close: () -> Void
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 0) {
            field
            Divider().overlay(Theme.Border.standard)
            if let command = palette.editing {
                wordsHelp(command)
            } else {
                results
            }
            legend
        }
        .onExitCommand(perform: back)
        .onAppear { focused = true }
    }

    private func back() {
        if !palette.back() { close() }
    }

    private func choose() {
        if let command = palette.choose() { run(command) }
    }

    // MARK: - The field

    private var field: some View {
        HStack(spacing: 8) {
            Image(systemName: palette.editing == nil ? "magnifyingglass" : "character.cursor.ibeam")
                .font(Theme.ui(12))
                .foregroundStyle(Theme.Text.disabled)
            if let trail {
                Text(trail)
                    .font(Theme.ui(13, .medium))
                    .foregroundStyle(Theme.Accent.amber)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: 380, alignment: .leading)
                    .fixedSize(horizontal: true, vertical: false)
            }
            TextField(prompt, text: $palette.text)
                .textFieldStyle(.plain)
                .font(Theme.ui(14))
                .foregroundStyle(Theme.Text.primary)
                .focused($focused)
                .onKeyPress(.upArrow) { move(-1) }
                .onKeyPress(.downArrow) { move(1) }
                .onKeyPress(.escape) {
                    back()
                    return .handled
                }
                .onKeyPress(.return) {
                    choose()
                    return .handled
                }
        }
        .padding(14)
    }

    private func move(_ delta: Int) -> KeyPress.Result {
        palette.move(delta)
        return .handled
    }

    private var trail: String? {
        if let command = palette.editing { return "Keywords for \(command.title)" }
        guard !palette.drilled.isEmpty else { return nil }
        return palette.drilled.map { $0.command.title + " ›" }.joined(separator: " ")
    }

    private var prompt: String {
        if palette.editing != nil { return "words, with commas between them" }
        return palette.drilled.isEmpty ? "Search commands, tags, windows and settings…" : "Choose…"
    }

    // MARK: - The rows

    private var results: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if palette.rows.isEmpty {
                        Text(palette.query.isEmpty
                            ? "Type to find any command, tag, filter, window or setting."
                            : "Nothing is called that.")
                            .font(Theme.ui(12))
                            .foregroundStyle(Theme.Text.meta)
                            .padding(16)
                    } else if palette.showsRecents {
                        Text("LAST USED")
                            .modifier(Theme.sectionLabel())
                            .padding(.horizontal, 14)
                            .padding(.vertical, 6)
                    }
                    ForEach(Array(palette.rows.enumerated()), id: \.element.id) { index, row in
                        line(row, isLit: index == palette.highlighted)
                    }
                }
            }
            .onChange(of: palette.lit?.id) { _, id in
                if let id { proxy.scrollTo(id) }
            }
        }
        .frame(maxHeight: .infinity)
    }

    private func line(_ row: PaletteRow, isLit: Bool) -> some View {
        PaletteLine(
            row: row, words: palette.words(for: row.command),
            requirement: palette.unmetRequirement(row.command), isLit: isLit, saysTheWay: palette.showsRecents
        )
        .contentShape(Rectangle())
        .onTapAsButton {
            if let command = palette.choose(row) { run(command) }
        }
        .contextMenu {
            Button("Edit Keywords…") { palette.editWords(of: row) }
        }
    }

    private func wordsHelp(_ command: PaletteCommand) -> some View {
        Text("Typing any of these words finds \u{201C}\(command.title)\u{201D}. Return saves them. An empty field takes them away.")
            .font(Theme.ui(12))
            .foregroundStyle(Theme.Text.meta)
            .fixedSize(horizontal: false, vertical: true)
            .padding(16)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    // MARK: - The legend

    private var legend: some View {
        HStack(spacing: 14) {
            ForEach(keys, id: \.self) { key in
                Text(key)
            }
            Spacer()
            if palette.editing == nil {
                Button("⌘E keywords") { palette.editWords() }
                    .buttonStyle(.plain)
                    .keyboardShortcut("e", modifiers: .command)
                    .disabled(palette.lit == nil)
                    .help("Add words that find the lit row")
            }
        }
        .font(Theme.mono(10))
        .foregroundStyle(Theme.Text.meta)
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(Theme.Surface.toolbar)
        .overlay(alignment: .top) {
            Rectangle().fill(Theme.Border.standard).frame(height: 1)
        }
    }

    private var keys: [String] {
        if palette.editing != nil { return ["⏎ save", "esc cancel"] }
        let escape = !palette.drilled.isEmpty ? "esc back" : palette.query.isEmpty ? "esc close" : "esc clear"
        return ["↑↓ move", "⏎ choose", escape]
    }
}

/// One row: what it does, the words that find it, and what kind it is.
private struct PaletteLine: View {
    let row: PaletteRow
    let words: [String]
    let requirement: String?
    let isLit: Bool
    /// A command chosen before names the steps to it. In a list drilled
    /// into, the field above says them.
    let saysTheWay: Bool

    private var command: PaletteCommand { row.command }

    var body: some View {
        HStack(spacing: 9) {
            // Unavailable, not hidden: the name greys, and the reason
            // under it stays at full strength.
            Image(systemName: command.symbol)
                .font(Theme.ui(11))
                .foregroundStyle(isLit ? Theme.Text.onAmber : Theme.Text.disabled)
                .frame(width: 16)
                .opacity(requirement == nil ? 1 : 0.5)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(Theme.ui(12.5))
                    .foregroundStyle(isLit ? Theme.Text.onAmber : Theme.Text.primary)
                    .opacity(requirement == nil ? 1 : 0.5)
                    .lineLimit(1)
                if let requirement {
                    Text(requirement)
                        .font(Theme.ui(10.5))
                        .foregroundStyle(isLit ? Theme.Text.onAmber.opacity(0.8) : Theme.Status.orange)
                }
            }
            if let note {
                Text(note)
                    .font(Theme.ui(10.5))
                    .foregroundStyle(faint)
                    .lineLimit(1)
                    .layoutPriority(-1)
            }
            Spacer(minLength: 8)
            Text(command.detail ?? command.group.name)
                .font(Theme.ui(10.5))
                .foregroundStyle(faint)
                .lineLimit(1)
            if let keys = command.keyEquivalent {
                Text(keys)
                    .font(Theme.mono(10))
                    .foregroundStyle(faint)
            }
            if command.drills {
                Text("›")
                    .font(Theme.ui(12))
                    .foregroundStyle(faint)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
        .background(isLit ? Theme.Accent.amber : .clear)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isLit ? .isSelected : [])
    }

    private var faint: Color { isLit ? Theme.Text.onAmber.opacity(0.8) : Theme.Text.meta }

    private var title: String {
        saysTheWay ? row.steps.map(\.title).joined(separator: " › ") : command.title
    }

    /// The words added to it, or the one of its own that found it.
    private var note: String? {
        var shown = words
        if let found = row.foundBy, !shown.contains(found) { shown.append(found) }
        return shown.isEmpty ? nil : shown.joined(separator: ", ")
    }
}
