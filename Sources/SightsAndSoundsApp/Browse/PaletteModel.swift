import Observation
import SightsAndSoundsKit

/// What the palette can reach, asked for as it is needed: there may be
/// thousands of tags, and only the ones a query finds become commands.
struct PaletteSource {
    var commands: () -> [PaletteCommand]
    var tags: (_ query: String) -> [PaletteCommand] = { _ in [] }
    /// A command by its id that `commands` leaves out: a tag.
    var command: (_ id: String) -> PaletteCommand? = { _ in nil }
    var selected: () -> Int = { 0 }
}

/// The palette without its window: what is typed, how far in it is, and
/// which row is lit.
@Observable @MainActor
final class PaletteModel {
    static let recentsShown = 5

    @ObservationIgnored private let source: PaletteSource
    @ObservationIgnored private let settings: AppSettingsStore
    @ObservationIgnored private lazy var commands = source.commands()

    private(set) var query = ""
    private(set) var rows: [PaletteRow] = []
    private(set) var highlighted = 0
    /// The commands drilled into, each with what was typed to find it.
    private(set) var drilled: [(command: PaletteCommand, foundBy: String)] = []
    /// The command whose words are being typed.
    private(set) var editing: PaletteCommand?
    private(set) var editedWords = ""

    init(_ source: PaletteSource, settings: AppSettingsStore = .shared) {
        self.source = source
        self.settings = settings
        refresh()
    }

    private var memory: PaletteMemory { settings.current.palette }

    /// Nothing typed yet: the rows are the last commands chosen.
    var showsRecents: Bool { drilled.isEmpty && query.isEmpty }

    var lit: PaletteRow? { rows.indices.contains(highlighted) ? rows[highlighted] : nil }

    func words(for command: PaletteCommand) -> [String] { memory.keywords[command.id] ?? [] }

    func unmetRequirement(_ command: PaletteCommand) -> String? {
        command.unmetRequirement(selected: source.selected())
    }

    // MARK: - Typing

    /// The text in the field: the query, or the words being given.
    var text: String {
        get { editing == nil ? query : editedWords }
        set {
            if editing != nil {
                editedWords = newValue
            } else if newValue != query {
                query = newValue
                refresh()
            }
        }
    }

    func move(_ delta: Int) {
        highlighted = min(max(0, highlighted + delta), max(0, rows.count - 1))
    }

    private func refresh() {
        highlighted = 0
        let words = memory.keywords
        if let last = drilled.last?.command {
            rows = PaletteCommand.found(
                last.arguments?() ?? [], query: query, words: words, after: drilled.map(\.command))
        } else if query.isEmpty {
            rows = Array(memory.recents.lazy.compactMap(row(at:)).prefix(Self.recentsShown))
        } else {
            // A tag with words of its own is looked at even when its name
            // is not what was typed.
            let found = source.tags(query)
            let known = Set(found.map(\.id))
            let worded = words.keys.sorted().filter { !known.contains($0) }.compactMap(source.command)
            rows = PaletteCommand.found(commands + found + worded, query: query, words: words)
        }
    }

    /// A command chosen before, if it is still there: it may be a tag of
    /// another library, or a view that was deleted.
    private func row(at path: [String]) -> PaletteRow? {
        var steps: [PaletteCommand] = []
        for id in path {
            let command = if let last = steps.last {
                last.arguments?().first { $0.id == id }
            } else {
                commands.first { $0.id == id } ?? source.command(id)
            }
            guard let command else { return nil }
            steps.append(command)
        }
        guard let command = steps.popLast(), !command.drills else { return nil }
        return PaletteRow(command, after: steps)
    }

    // MARK: - Choosing

    /// Return on the lit row. The command to run, when the row was one:
    /// a row that drills opens its list instead.
    func choose() -> PaletteCommand? {
        guard editing == nil else {
            saveWords()
            return nil
        }
        return lit.flatMap(choose)
    }

    func choose(_ row: PaletteRow) -> PaletteCommand? {
        guard unmetRequirement(row.command) == nil else { return nil }
        if row.command.drills {
            drilled.append((row.command, query))
            query = ""
            refresh()
            return nil
        }
        settings.update { $0.palette.remember(row.path) }
        return row.command
    }

    /// Esc goes back exactly one step. False when there is none left, and
    /// the palette closes.
    func back() -> Bool {
        if editing != nil {
            editing = nil
        } else if let last = drilled.popLast() {
            query = last.foundBy
            refresh()
        } else if !query.isEmpty {
            query = ""
            refresh()
        } else {
            return false
        }
        return true
    }

    // MARK: - Words

    /// Give the row's command words of its own. For a command chosen
    /// before, that is the one typing finds: the tag, not what was done
    /// with it.
    func editWords(of row: PaletteRow? = nil) {
        guard editing == nil, let row = row ?? lit else { return }
        let command = drilled.isEmpty ? row.steps[0] : row.command
        editing = command
        editedWords = words(for: command).joined(separator: ", ")
    }

    private func saveWords() {
        guard let command = editing else { return }
        settings.update { $0.palette.setKeywords(editedWords, for: command.id) }
        editing = nil
        let was = highlighted
        refresh()
        highlighted = min(was, max(0, rows.count - 1))
    }
}
