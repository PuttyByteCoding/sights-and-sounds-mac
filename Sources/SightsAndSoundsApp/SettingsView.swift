import SwiftUI
import SightsAndSoundsKit

/// The Settings scene (⌘,): app-level configuration backed by
/// `settings.json`. Per-library data (tag key bindings, category
/// configuration) stays in the library files; the Vocabulary pane does
/// JSON export/import instead of relocating storage.
struct SettingsView: View {
    var body: some View {
        // App-wide panes first, then per-library — and every pane opens
        // with a ScopeHeader saying which it is (#66).
        TabView {
            GeneralSettingsPane()
                .tabItem { Label("General", systemImage: "gearshape") }
            ImportSettingsPane()
                .tabItem { Label("Import", systemImage: "square.and.arrow.down") }
            PlaybackSettingsPane()
                .tabItem { Label("Playback", systemImage: "play.circle") }
            JobsSettingsPane()
                .tabItem { Label("Jobs", systemImage: "gearshape.2") }
            RepairSettingsPane()
                .tabItem { Label("Repair", systemImage: "bandage") }
            RemoteAccessSettingsPane()
                .tabItem { Label("Remote Access", systemImage: "lock.laptopcomputer") }
            VocabularySettingsPane()
                .tabItem { Label("Tag Category Configuration", systemImage: "tag") }
            SearchSettingsPane()
                .tabItem { Label("Search String", systemImage: "magnifyingglass") }
            LibraryImportSettingsPane()
                .tabItem { Label("Library Import", systemImage: "square.and.arrow.down.on.square") }
        }
        // A minimum, not a fixed width — the Settings window resizes
        // like any other (#73). The infinity maximums matter: the
        // Settings scene sizes its window to the content's ideal size,
        // and rigid content leaves nothing to grow into (#101). The
        // ideal is what a fresh window opens at: roomy enough for the
        // Search String tab's rows, which the old 560-point width cut
        // into wrapped controls.
        .frame(
            minWidth: 560, idealWidth: 880, maxWidth: .infinity,
            minHeight: 420, idealHeight: 720, maxHeight: .infinity)
        .padding(.bottom, 8)
        .background(SettingsWindowConfigurator())
    }
}

/// The Settings scene doesn't reliably honor `windowResizability` —
/// AppKit can leave `.resizable` out of the panel's style mask even
/// with flexible content (#101). This reaches the hosting NSWindow
/// once attached, forces the resizable bit, and names a frame
/// autosave so the chosen size and position persist across opens.
private struct SettingsWindowConfigurator: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { AttachView() }
    func updateNSView(_ nsView: NSView, context: Context) {}

    private final class AttachView: NSView {
        private static let autosaveName = "SASSettingsWindow"

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            configure(window)
            // The scene sizes the window to its content AFTER attaching
            // it, which threw away both the resizable bit and the frame
            // the autosave name had just restored — so an enlarged
            // window came back small on every open. Once that pass has
            // run, assert both again.
            DispatchQueue.main.async { [weak window] in
                guard let window else { return }
                self.configure(window)
                window.setFrameUsingName(Self.autosaveName)
            }
        }

        private func configure(_ window: NSWindow) {
            window.styleMask.insert(.resizable)
            // No ceiling: the content's maximums are infinite, and a
            // stale AppKit maximum would stop the drag at the old size.
            window.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
            window.contentMaxSize = window.maxSize
            window.setFrameAutosaveName(Self.autosaveName)
        }
    }
}

/// The scope line at the top of every pane — a setting's reach should be
/// readable before its controls are. Presentation only; the storage
/// split (settings.json vs the library file) is long-standing.
struct ScopeHeader: View {
    enum Scope { case app, library }
    let scope: Scope
    /// Where the pane's data lives, when it is not the scope's usual
    /// place — Remote Access keeps the approved Macs in a file of its own.
    var storage: String? = nil

    init(scope: Scope, storage: String? = nil) {
        self.scope = scope
        self.storage = storage
    }

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: scope == .app ? "laptopcomputer" : "books.vertical")
            Text(scope == .app
                ? "Applies to this Mac — every library. \(storage ?? "Stored in settings.json.")"
                : "Applies to the selected library only. \(storage ?? "Stored in its library file.")")
            Spacer()
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }
}

private struct PathSettingRow: View {
    let title: String
    let help: String
    let keyPath: WritableKeyPath<AppSettings, String?>
    let defaultLabel: String
    @State private var tick = false

    var body: some View {
        LabeledContent(title) {
            HStack {
                Text(AppSettingsStore.shared.current[keyPath: keyPath] ?? defaultLabel)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(help)
                Button("Choose…") {
                    let panel = NSOpenPanel()
                    panel.canChooseFiles = false
                    panel.canChooseDirectories = true
                    panel.canCreateDirectories = true
                    guard panel.runModal() == .OK, let url = panel.url else { return }
                    AppSettingsStore.shared.update { $0[keyPath: keyPath] = url.path }
                    tick.toggle()
                }
                if AppSettingsStore.shared.current[keyPath: keyPath] != nil {
                    Button("Reset") {
                        AppSettingsStore.shared.update { $0[keyPath: keyPath] = nil }
                        tick.toggle()
                    }
                }
            }
        }
        .id(tick)
    }
}

private struct GeneralSettingsPane: View {
    @State private var defaultOrdering = AppSettingsStore.shared.current.defaultOrdering
    @State private var suggestionLimit = AppSettingsStore.shared.current.tagSuggestionLimit
    @State private var historyLimit = AppSettingsStore.shared.current.tagHistoryLimit
    @State private var pasteSplits = AppSettingsStore.shared.current.pasteSplitsTitleCase

    var body: some View {
        Form {
            ScopeHeader(scope: .app)
            Section("Text") {
                Toggle("Pasted title case gets its spaces back", isOn: $pasteSplits)
                Text("⌘V into any text field: \u{201C}ThisExampleHere\u{201D} pastes as \u{201C}This Example Here\u{201D}; \u{201C}DMBLive\u{201D} as \u{201C}DMB Live\u{201D}. Anything that does not look like title case pastes as copied.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section("Tagging") {
                Stepper(
                    "Tag suggestions shown: \(suggestionLimit)",
                    value: $suggestionLimit, in: 3...50)
                Stepper(
                    "Recent tags on ↑: \(historyLimit)",
                    value: $historyLimit, in: 1...30)
                Text("How many matches the tagging field offers while you type. Arrow up and down to pick one; Enter with nothing picked creates a new tag.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section("Browse") {
                Picker("Open libraries sorted by", selection: $defaultOrdering) {
                    ForEach(DefaultOrdering.allCases, id: \.self) { order in
                        Text(order.displayName).tag(order)
                    }
                }
                Text("Applies to each library window as it opens; the Sort menu changes the window you are in. Random deals a new shuffle every time a window opens, which is the way to be shown things you have not watched.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            PathSettingRow(
                title: "Backups",
                help: "Where Back Up Now writes dated library copies",
                keyPath: \.backupDirectory,
                defaultLabel: "Application Support (default)")
            PathSettingRow(
                title: "Log files",
                help: "When set, the debug log also appends to a daily file here",
                keyPath: \.logDirectory,
                defaultLabel: "off — in-app log and Console only")
            PathSettingRow(
                title: "Thumbnail cache",
                help: "Where grid thumbnails are stored",
                keyPath: \.thumbnailDirectory,
                defaultLabel: "Caches (default)")
            Text("Settings live in settings.json in Application Support — hand-editable; missing keys fall back to defaults.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .formStyle(.grouped)
        .onChange(of: defaultOrdering) {
            AppSettingsStore.shared.update { $0.defaultOrdering = defaultOrdering }
        }
        .onChange(of: suggestionLimit) {
            AppSettingsStore.shared.update { $0.tagSuggestionLimit = suggestionLimit }
        }
        .onChange(of: historyLimit) {
            AppSettingsStore.shared.update { $0.tagHistoryLimit = historyLimit }
        }
        .onChange(of: pasteSplits) {
            AppSettingsStore.shared.update { $0.pasteSplitsTitleCase = pasteSplits }
        }
    }
}

private struct ImportSettingsPane: View {
    @State private var video = AppSettingsStore.shared.current.videoExtensions.joined(separator: ", ")
    @State private var audio = AppSettingsStore.shared.current.audioExtensions.joined(separator: ", ")

    var body: some View {
        Form {
            ScopeHeader(scope: .app)
            Section("File types imported into libraries") {
                TextField("Video extensions", text: $video)
                TextField("Audio extensions", text: $audio)
                HStack {
                    Button("Reset to Defaults") {
                        video = AppSettings.defaultVideoExtensions.joined(separator: ", ")
                        audio = AppSettings.defaultAudioExtensions.joined(separator: ", ")
                    }
                    Spacer()
                }
                Text("Comma-separated, case-insensitive. Applies to the next import; existing items are untouched. A library can override these lists in the Library Import tab.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        // Saved as you type, like every other pane: this one saved only on
        // Return or a Save button, so an edit made and closed was lost.
        .onChange(of: video) {
            guard let list = ImportExtensionsField.listToSave(video) else { return }
            AppSettingsStore.shared.update { $0.videoExtensions = list }
        }
        .onChange(of: audio) {
            guard let list = ImportExtensionsField.listToSave(audio) else { return }
            AppSettingsStore.shared.update { $0.audioExtensions = list }
        }
    }
}

/// What an extensions field saves.
enum ImportExtensionsField {
    /// The typed list, lowercased and trimmed — or nil for a field with
    /// nothing in it, which keeps the saved list: an empty list would stop
    /// every import of that kind, and an emptied field is usually one
    /// being retyped.
    static func listToSave(_ raw: String) -> [String]? {
        let list = raw.split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
            .filter { !$0.isEmpty }
        return list.isEmpty ? nil : list
    }
}

private struct PlaybackSettingsPane: View {
    @State private var skip = AppSettingsStore.shared.current.skip
    @State private var startVideosMuted = AppSettingsStore.shared.current.startVideosMuted
    @State private var loopVideos = AppSettingsStore.shared.current.loopVideos
    @State private var deletionMarkAdvances = AppSettingsStore.shared.current.deletionMarkAdvances
    @State private var needsReviewMarkAdvances = AppSettingsStore.shared.current.needsReviewMarkAdvances
    @State private var infoBar = AppSettingsStore.shared.current.infoBar
    @State private var keyMap = AppSettingsStore.shared.current.keyMap
    @State private var digitsStamp = AppSettingsStore.shared.current.digitKeysStampTags
    @State private var laptopNumpad = AppSettingsStore.shared.current.laptopNumpad
    @State private var videoAnchor = AppSettingsStore.shared.current.videoAnchor

    var body: some View {
        Form {
            ScopeHeader(scope: .app)
            Section("Sound") {
                Toggle("Start videos muted", isOn: $startVideosMuted)
                Text("Audio items are never muted. Applies to the next item you play; M or the speaker button unmutes during playback.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section("Video position") {
                Picker("Anchor", selection: $videoAnchor) {
                    ForEach(VideoAnchor.allCases, id: \.self) { anchor in
                        Text(anchor.displayName).tag(anchor)
                    }
                }
                Text("Where the video sits when it doesn't fill the player area. Applies immediately.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section("Looping") {
                Toggle("Loop videos", isOn: $loopVideos)
                Text("Restart from the beginning at the end of the item. Applies to the next item you play; L or the repeat button toggles it during playback.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section("Marking for deletion") {
                Toggle("Move to the next item after marking", isOn: $deletionMarkAdvances)
                Text("D, the Delete key and the toolbar button mark the item and move on, as Shift-Delete always does. Unmarking stays put. Applies immediately.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section("Needs review") {
                Toggle("Move to the next item after clearing", isOn: $needsReviewMarkAdvances)
                Text("R and the toolbar button clear Needs Review and move on. Marking an item as needing review stays put. Applies immediately.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section("Keyboard map") {
                Picker("Map", selection: $keyMap) {
                    ForEach(KeyMapStyle.allCases, id: \.self) { style in
                        Text(style.displayName).tag(style)
                    }
                }
                .pickerStyle(.inline)
                Text("The two maps differ on four rows. Press ? in the player to compare them side by side; every hint in the window follows this choice.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Toggle("Laptop numpad: U I O · J K L · M , . as the keypad", isOn: $laptopNumpad)
                Text("For a keyboard without a keypad. The right-hand cluster becomes 7 8 9 · 4 5 6 · 1 2 3, ; is 0 and ' is −, inside a tag field too. Tap Control twice in the player to flip it.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Toggle("Top-row digits stamp their bound tags", isOn: $digitsStamp)
                Text("On, a digit applies the tag bound to it — inside a tag field too. Off, digits type, for a tag whose name is a year. Tap Shift twice in the player to flip it; bind digits from the player's bindings editor.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section("Player chrome") {
                Toggle("Position (\u{201C}x of y\u{201D}) in the footer", isOn: $infoBar.showsPosition)
                Toggle("Save a Copy button", isOn: $infoBar.showsDownload)
                Text("Tags live in the tag panel and the flags are toolbar toggles, so neither is a setting any more. Applies to the next item you play.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section("Seek distances (seconds)") {
                row("Keys 1 / 3 — short", back: $skip.key1Seconds, forward: $skip.key3Seconds)
                row("Keys 4 / 6 — medium", back: $skip.key4Seconds, forward: $skip.key6Seconds)
                row("Keys 7 / 9 — long", back: $skip.key7Seconds, forward: $skip.key9Seconds)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Numpad 1/4/7 seek back · 3/6/9 forward. The top-row digits are tag keys.")
                    Text("Applies to the next item you play.")
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }
            Section("Fixed keys") {
                keyMapGrid
            }
        }
        .formStyle(.grouped)
        .onChange(of: skip) {
            AppSettingsStore.shared.update { $0.skip = skip }
        }
        .onChange(of: startVideosMuted) {
            AppSettingsStore.shared.update { $0.startVideosMuted = startVideosMuted }
        }
        .onChange(of: deletionMarkAdvances) {
            AppSettingsStore.shared.update { $0.deletionMarkAdvances = deletionMarkAdvances }
        }
        .onChange(of: needsReviewMarkAdvances) {
            AppSettingsStore.shared.update { $0.needsReviewMarkAdvances = needsReviewMarkAdvances }
        }
        .onChange(of: loopVideos) {
            AppSettingsStore.shared.update { $0.loopVideos = loopVideos }
        }
        .onChange(of: keyMap) {
            AppSettingsStore.shared.update { $0.keyMap = keyMap }
        }
        .onChange(of: digitsStamp) {
            AppSettingsStore.shared.update { $0.digitKeysStampTags = digitsStamp }
        }
        .onChange(of: laptopNumpad) {
            AppSettingsStore.shared.update { $0.laptopNumpad = laptopNumpad }
        }
        .onChange(of: infoBar) {
            AppSettingsStore.shared.update { $0.infoBar = infoBar }
        }
        .onChange(of: videoAnchor) {
            AppSettingsStore.shared.update { $0.videoAnchor = videoAnchor }
        }
    }

    private func row(_ label: String, back: Binding<Double>, forward: Binding<Double>) -> some View {
        LabeledContent(label) {
            HStack {
                TextField("back", value: back, format: .number)
                    .frame(width: 64)
                Text("back ·")
                TextField("forward", value: forward, format: .number)
                    .frame(width: 64)
                Text("forward")
            }
        }
    }

    /// One key → one meaning per line; a wrapped paragraph split key
    /// names from what they do.
    private var keyMapGrid: some View {
        Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 2) {
            keyRow("5 / Space", "Play / pause")
            keyRow("0", "Start (a clip's in-point)")
            keyRow("8", "Near the end")
            keyRow("F R D W", "Favorite · needs review · deletion · playback issue")
            keyRow("T", "Tag panel")
            keyRow("M", "Mute")
            keyRow("L", "Loop")
            keyRow("{ }", "Hide block: open · close")
            keyRow("⌃{ ⌃}", "Clip: in-point · out-point")
            keyRow("← →", "Previous / next item")
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }

    private func keyRow(_ keys: String, _ action: String) -> some View {
        GridRow {
            Text(keys).monospaced()
            Text(action)
        }
    }
}

private struct VocabularySettingsPane: View {
    @Environment(AppModel.self) private var model
    @State private var selectedLibraryID: UUID?
    @State private var statusText: String?
    @State private var showConfiguration = false

    var body: some View {
        Form {
            ScopeHeader(scope: .library)
            Section("Tag Category Configuration") {
                Picker("Library", selection: $selectedLibraryID) {
                    Text("Choose…").tag(UUID?.none)
                    ForEach(model.libraries) { library in
                        Text(library.name).tag(UUID?.some(library.id))
                    }
                }
                HStack {
                    Button("View Configuration…") { showConfiguration = true }
                        .disabled(selectedLibraryID == nil)
                    Button("Export Configuration…") { exportVocabulary() }
                        .disabled(selectedLibraryID == nil)
                    Button("Import Configuration…") { importVocabulary() }
                        .disabled(selectedLibraryID == nil)
                }
                if let statusText {
                    Text(statusText).font(.callout).foregroundStyle(.secondary)
                }
                Text("The file is the same shape the creation templates use. Import is additive: existing categories keep their configuration; missing categories, tags, aliases and fields are created. Nothing is deleted.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .sheet(isPresented: $showConfiguration) {
            if let id = selectedLibraryID, let library = try? model.library(for: id) {
                ConfigurationSheet(
                    library: library,
                    libraryName: model.libraries.first { $0.id == id }?.name ?? "Library")
            }
        }
    }

    private func exportVocabulary() {
        guard let id = selectedLibraryID, let library = try? model.library(for: id) else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "vocabulary.json"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try VocabularyIO.exportJSON(from: library).write(to: url)
            statusText = "Exported to \(url.lastPathComponent)"
        } catch {
            statusText = "Export failed: \(error)"
        }
    }

    private func importVocabulary() {
        guard let id = selectedLibraryID, let library = try? model.library(for: id) else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let outcome = try VocabularyIO.importJSON(try Data(contentsOf: url), into: library)
            statusText = "Imported: \(outcome.categoriesCreated) categories, \(outcome.tagsCreated) tags, \(outcome.fieldsCreated) fields created (\(outcome.skippedExisting) already present)"
        } catch {
            statusText = "Import failed: \(error)"
        }
    }
}

private struct JobsSettingsPane: View {
    @State private var interval = AppSettingsStore.shared.current.ocrSampleIntervalSeconds
    @State private var budget = AppSettingsStore.shared.current.ocrBudgetSecondsPerRun
    @State private var ocr = AppSettingsStore.shared.current.ocr

    var body: some View {
        Form {
            ScopeHeader(scope: .app)
            Section("OCR text scanning") {
                LabeledContent("Sample a frame every") {
                    TextField("seconds", value: $interval, format: .number)
                        .frame(width: 64)
                    Text("seconds")
                }
                LabeledContent("Per-run budget") {
                    TextField("seconds", value: $budget, format: .number)
                        .frame(width: 64)
                    Text("seconds of media")
                }
                Text("Applies to the next scan; scans resume where they left off.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            // The DEFAULTS. The Operations window overrides them per
            // run, which is where a scan is actually chosen.
            Section("What Vision is told") {
                Picker("Recognition", selection: $ocr.recognitionLevel) {
                    ForEach(OcrSettings.RecognitionLevel.allCases, id: \.self) { level in
                        Text(level.displayName).tag(level)
                    }
                }
                LabeledContent("Smallest text") {
                    TextField("share", value: $ocr.minimumTextHeight, format: .percent)
                        .frame(width: 64)
                    Text("of frame height")
                }
                Toggle("Language correction", isOn: $ocr.usesLanguageCorrection)
                Toggle("Collapse consecutive repeats", isOn: $ocr.collapseRepeats)
                Text("Lower text heights catch captions and credits, and also catch noise. Correction off is literal, which is better when the text is a band name Vision will not know.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .formStyle(.grouped)
        .onChange(of: interval) { AppSettingsStore.shared.update { $0.ocrSampleIntervalSeconds = interval } }
        .onChange(of: budget) { AppSettingsStore.shared.update { $0.ocrBudgetSecondsPerRun = budget } }
        .onChange(of: ocr) { AppSettingsStore.shared.update { $0.ocr = ocr } }
    }
}

/// Read-only, human-readable view of a library's tag category
/// configuration — the "let me see what's in there" affordance. Editing
/// stays in the library window's Categories sheet.
private struct ConfigurationSheet: View {
    let library: LibraryDatabase
    let libraryName: String
    @Environment(\.dismiss) private var dismiss

    private struct Snapshot: Sendable {
        var categories: [(category: TagCategory, tags: [Tag])]
        var aliases: [UUID: [String]]
        var fields: [FieldDefinition]
    }

    @State private var snapshot: Snapshot?
    @State private var errorText: String?

    var body: some View {
        VStack(spacing: 0) {
            Group {
                if let snapshot {
                    // A List, virtualized — a migrated category can hold
                    // thousands of tags.
                    List {
                        ForEach(snapshot.categories, id: \.category.id) { entry in
                            Section {
                                ForEach(entry.tags) { tag in
                                    tagRow(tag, aliases: snapshot.aliases[tag.id] ?? [])
                                }
                            } header: {
                                VStack(alignment: .leading, spacing: 1) {
                                    Text("\(entry.category.name) — \(entry.tags.count) tags")
                                    Text(summary(of: entry.category))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .textCase(nil)
                                }
                            }
                        }
                        if !snapshot.fields.isEmpty {
                            Section("Fields") {
                                ForEach(snapshot.fields) { field in
                                    LabeledContent(field.name) {
                                        Text(String(describing: field.dataType))
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                    }
                } else if let errorText {
                    ContentUnavailableView(
                        "Could Not Read Configuration",
                        systemImage: "exclamationmark.triangle",
                        description: Text(errorText))
                } else {
                    ProgressView()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            Divider()
            HStack {
                Text(libraryName).foregroundStyle(.secondary)
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
            .padding(10)
        }
        .frame(minWidth: 560, minHeight: 480)
        .task { await load() }
    }

    private func tagRow(_ tag: Tag, aliases: [String]) -> some View {
        HStack(spacing: 6) {
            Text(tag.name)
            if !aliases.isEmpty {
                Text("— also \(aliases.joined(separator: ", "))")
                    .foregroundStyle(.secondary)
            }
            if tag.hiddenByDefault {
                Image(systemName: "eye.slash")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .help("Hidden by default — items carrying this tag are suppressed unless the filter references it")
            }
            Spacer()
        }
        .font(.callout)
    }

    /// The category's configuration as one readable line, mirroring the
    /// category manager's summary vocabulary.
    private func summary(of category: TagCategory) -> String {
        var parts = [category.allowMultiple ? "multiple per item" : "single per item"]
        if category.displayStyle != .search {
            parts.append(category.displayStyle.displayName.lowercased())
        }
        if category.hiddenFromBrowse { parts.append("hidden from browse") }
        switch category.textFormat {
        case .noFormatting: break
        case .titleCase: parts.append("Title Case")
        case .allLowercase: parts.append("lowercase")
        case .allUppercase: parts.append("UPPERCASE")
        }
        if category.separatorsToSpaces { parts.append("separators → spaces") }
        if let field = category.writebackField { parts.append("writes back → \(field)") }
        if let label = category.sectionLabel, !label.isEmpty { parts.append("section “\(label)”") }
        return parts.joined(separator: " · ")
    }

    private func load() async {
        let library = library
        do {
            let loaded = try await Task.detached(priority: .userInitiated) {
                let vocabulary = try library.vocabulary()
                let aliases = Dictionary(
                    grouping: try await library.read { try TagAlias.fetchAll($0) },
                    by: \.tagID
                ).mapValues { $0.map(\.alias) }
                let fields = try await library.read {
                    try FieldDefinition.order(sql: "name").fetchAll($0)
                }
                return Snapshot(categories: vocabulary, aliases: aliases, fields: fields)
            }.value
            snapshot = loaded
        } catch {
            errorText = "\(error)"
        }
    }
}

/// Per-library import-extension override (#69). Inherit is the strong
/// default; the override toggle makes replace-vs-inherit a visible
/// choice, never an empty-field ambiguity. The override REPLACES the
/// app-wide list — a lossless-audio library can DROP extensions.
private struct LibraryImportSettingsPane: View {
    @Environment(AppModel.self) private var model
    @State private var selectedLibraryID: UUID?
    @State private var overrideEnabled = false
    @State private var video = ""
    @State private var audio = ""
    @State private var statusText: String?
    /// Only the newest reading lands: the picker can move on while a
    /// library — one on another Mac — is still being asked.
    @State private var loadGeneration = 0
    /// The library whose settings are on the page. Until the one chosen
    /// has been read there is nothing of it to change or save: Save on
    /// the empty page said "no override" and wiped the one it had.
    @State private var loadedLibraryID: UUID?

    private var isLoaded: Bool { selectedLibraryID != nil && loadedLibraryID == selectedLibraryID }
    @State private var usesMD5 = false
    @State private var md5Status: String?

    /// Applies as it is switched: there is nothing to type first.
    private var identicalFilesSection: some View {
        Section("Identical files") {
            Toggle("Use MD5 for duplicate detection", isOn: Binding(get: { usesMD5 }, set: { setUsesMD5($0) }))
                .disabled(!isLoaded)
            if let md5Status {
                Text(md5Status).font(.callout).foregroundStyle(.secondary)
            }
            Text("Hashing reads every byte of every file, which is slow from a network drive. Off, nothing is hashed; hashes already made are kept. On, files are hashed in the background, and new ones as they are imported; files that match another are under Status in the sidebar, as Identical File. Stored in the library file.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func setUsesMD5(_ uses: Bool) {
        guard isLoaded, let id = selectedLibraryID, let service = try? model.settingsService(for: id)
        else { return }
        usesMD5 = uses
        md5Status = nil
        Task {
            do {
                try await service.setUsesMD5(uses)
                // What the library already holds is hashed in the background.
                if uses { try? await service.wakeWorkers() }
            } catch {
                guard selectedLibraryID == id else { return }
                // The switch goes back to what the library still says.
                usesMD5 = !uses
                md5Status = "Could not change it: \(error)"
            }
        }
    }

    var body: some View {
        Form {
            ScopeHeader(scope: .library)
            Section("Imported file extensions") {
                Picker("Library", selection: $selectedLibraryID) {
                    Text("Choose…").tag(UUID?.none)
                    ForEach(model.librariesForSettings) { library in
                        Text(library.name).tag(UUID?.some(library.id))
                    }
                }
                Toggle("Override for this library", isOn: $overrideEnabled)
                    .disabled(!isLoaded)
                if overrideEnabled {
                    TextField("Video extensions", text: $video)
                    TextField("Audio extensions", text: $audio)
                } else {
                    Text("Using the app-wide lists from the Import tab.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                HStack {
                    Button("Save") { save() }
                        .disabled(!isLoaded)
                    if let statusText {
                        Text(statusText).font(.callout).foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                Text("The override replaces the app-wide lists — it can drop extensions, not just add. Comma-separated, case-insensitive; applies to the next import. Stored in the library file, so it travels with the library.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            identicalFilesSection
        }
        .formStyle(.grouped)
        .onChange(of: selectedLibraryID) { loadCurrent() }
    }

    private func loadCurrent() {
        statusText = nil
        loadGeneration += 1
        let generation = loadGeneration
        // Nothing of the library before is left to be saved into this one.
        loadedLibraryID = nil
        usesMD5 = false
        md5Status = nil
        overrideEnabled = false
        video = ""
        audio = ""
        guard let id = selectedLibraryID else { return }
        guard let service = try? model.settingsService(for: id) else {
            statusText = "Could not open the library."
            return
        }
        Task {
            let info: LibraryInfo?
            do {
                info = try await service.libraryInfo()
            } catch {
                if generation == loadGeneration { statusText = "Could not read the library: \(error)" }
                return
            }
            guard let info, generation == loadGeneration else { return }
            loadedLibraryID = id
            usesMD5 = info.usesMD5
            overrideEnabled = info.videoExtensionsOverride != nil
                || info.audioExtensionsOverride != nil
            video = (info.videoExtensionsOverride
                ?? AppSettingsStore.shared.current.videoExtensions).joined(separator: ", ")
            audio = (info.audioExtensionsOverride
                ?? AppSettingsStore.shared.current.audioExtensions).joined(separator: ", ")
        }
    }

    private func save() {
        guard isLoaded, let id = selectedLibraryID, let service = try? model.settingsService(for: id)
        else { return }
        func parse(_ raw: String) -> [String] {
            raw.split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
                .filter { !$0.isEmpty }
        }
        let lists = overrideEnabled ? (video: parse(video), audio: parse(audio)) : nil
        Task {
            do {
                try await service.setExtensionOverrides(video: lists?.video, audio: lists?.audio)
                guard selectedLibraryID == id else { return }
                statusText = lists == nil ? "Inheriting the app-wide lists." : "Override saved."
            } catch {
                statusText = "Save failed: \(error)"
            }
        }
    }
}


/// Repair recipes and the tools they call.
///
/// Recipes are **data**: adding "untrunc for truncated MP4s" is a
/// settings change rather than a release, and the playback issues window's
/// queue reads this list instead of carrying a switch over failure
/// kinds. Tools are declared once and referenced by name, so a recipe
/// whose binary is missing is flagged in place rather than silently
/// never matching.
private struct RepairSettingsPane: View {
    @Environment(AppModel.self) private var app

    @State private var tools: [ExternalTool] = []
    @State private var recipes: [RepairRecipe] = []
    @State private var status: String?

    var body: some View {
        Form {
            ScopeHeader(scope: .app)
            Section("Tools") {
                if tools.isEmpty {
                    Text("No tools detected yet.")
                        .foregroundStyle(.secondary)
                }
                ForEach(tools) { tool in
                    LabeledContent {
                        HStack(spacing: 8) {
                            if let path = tool.path {
                                Text(path)
                                    .font(.caption.monospaced())
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Button("Test") { detect(tool.name) }
                                    .controlSize(.small)
                            } else {
                                Text("\(tool.name) not found")
                                    .font(.caption)
                                    .foregroundStyle(.orange)
                                Button("Locate…") { locate(tool.name) }
                                    .controlSize(.small)
                            }
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Circle()
                                .fill(tool.isAvailable ? Color.green : Color.orange)
                                .frame(width: 7, height: 7)
                            Text(tool.name)
                            Text("\(recipeCount(using: tool.name)) recipes")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    if let version = tool.version {
                        Text(version)
                            .font(.caption.monospaced())
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                    }
                }
                Text("Point at a binary — the app records its path and version, and it becomes available to recipes")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Section("Recipes") {
                ForEach($recipes) { $recipe in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 8) {
                            Toggle("", isOn: $recipe.enabled)
                                .labelsHidden()
                                .onChange(of: recipe.enabled) { save(recipe) }
                            Text(recipe.name)
                            if let kind = recipe.matchesFailureKind,
                               let failure = PlaybackFailureKind(rawValue: kind) {
                                Text(failure.displayName)
                                    .font(.caption2)
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1)
                                    .background(.quaternary, in: Capsule())
                            }
                            Spacer()
                            Text(recipe.risk.displayName)
                                .font(.caption)
                                .foregroundStyle(recipe.risk == .lossy ? .orange : .green)
                            // Order IS offer order (spec 13a §3), so it
                            // is editable here, by keyboard-reachable
                            // buttons rather than a drag.
                            let index = recipes.firstIndex { $0.id == recipe.id } ?? 0
                            Button { move(recipe, up: true) } label: { Image(systemName: "arrow.up") }
                                .controlSize(.small)
                                .disabled(index == 0)
                                .accessibilityLabel("Offer \(recipe.name) earlier")
                                .help("Offer this recipe earlier")
                            Button { move(recipe, up: false) } label: { Image(systemName: "arrow.down") }
                                .controlSize(.small)
                                .disabled(index == recipes.count - 1)
                                .accessibilityLabel("Offer \(recipe.name) later")
                                .help("Offer this recipe later")
                        }
                        if !isAvailable(recipe.tool) {
                            Text("\(recipe.tool) not found")
                                .font(.caption)
                                .foregroundStyle(.orange)
                        }
                        Text(recipe.command(input: "{in}", output: "{out}"))
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                        Text(recipe.estimate)
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                    }
                    .padding(.vertical, 2)
                }
                Text("A recipe is offered by Items with Playback issues in this order, cheapest first. Re-encoding recipes are shown last and never auto-selected.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let status {
                    Text(status).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
        .onAppear { reload(detecting: true) }
    }

    private func recipeCount(using tool: String) -> Int {
        recipes.count { $0.tool == tool }
    }

    private func isAvailable(_ tool: String) -> Bool {
        tools.first { $0.name == tool }?.isAvailable ?? false
    }

    /// The lists, read off the main actor. Detecting runs each shipped
    /// tool with `-version` — a process launch apiece, several of them —
    /// which used to happen on the main thread every time the pane
    /// appeared and after every change. Now: once on appearing, and a
    /// change just re-reads the lists.
    private func reload(detecting: Bool = false) {
        guard let database = app.appDatabase else { return }
        Task {
            let lists = await Task.detached(priority: .userInitiated) { () -> ([ExternalTool], [RepairRecipe]) in
                if detecting {
                    try? database.seedRepairRecipes()
                    try? database.detectShippedTools()
                }
                return ((try? database.externalTools()) ?? [], (try? database.repairRecipes()) ?? [])
            }.value
            tools = lists.0
            recipes = lists.1
        }
    }

    /// Swap places with the neighbour: both rows take the other's
    /// `sortOrder`, so the stored order and the shown order stay one
    /// thing. Equal sortOrders (the seed gives 0, 1, 2, 9) are first
    /// spread to the list's positions, or two swaps could cancel out.
    private func move(_ recipe: RepairRecipe, up: Bool) {
        guard let index = recipes.firstIndex(where: { $0.id == recipe.id }) else { return }
        let other = up ? index - 1 : index + 1
        guard recipes.indices.contains(other) else { return }
        var ordered = recipes
        for position in ordered.indices { ordered[position].sortOrder = position }
        ordered.swapAt(index, other)
        for position in ordered.indices { ordered[position].sortOrder = position }
        for changed in ordered where changed.sortOrder != recipes.first(where: { $0.id == changed.id })?.sortOrder {
            try? app.appDatabase?.saveRepairRecipe(changed)
        }
        recipes = ordered
    }

    private func save(_ recipe: RepairRecipe) {
        try? app.appDatabase?.saveRepairRecipe(recipe)
        status = recipe.enabled ? nil : "Disabled recipes are never offered."
    }

    private func detect(_ name: String) {
        guard let database = app.appDatabase else { return }
        Task {
            let found = await Task.detached(priority: .userInitiated) {
                (try? database.detectTool(named: name))?.isAvailable
            }.value
            guard let found else { return }
            status = found ? "\(name) found." : "\(name) not found."
            reload()
        }
    }

    /// Pointing at a binary by hand — the case where it is installed
    /// somewhere PATH does not reach.
    private func locate(_ name: String) {
        let panel = NSOpenPanel()
        panel.title = "Locate \(name)"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        var tool = tools.first { $0.name == name } ?? ExternalTool(name: name)
        tool.path = url.path
        let database = app.appDatabase
        Task {
            // A process launch: off the main actor.
            tool.version = await Task.detached(priority: .userInitiated) {
                ExternalTool.detectedVersion(ofToolAt: url.path)
            }.value
            tool.lastVerifiedAt = Date()
            try? database?.saveExternalTool(tool)
            reload()
        }
    }
}
