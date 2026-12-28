import GRDB
import SwiftUI
import SightsAndSoundsKit

/// Import in three steps — Source › Scan › Review & Stage — and a list of
/// the imports asked for, which run one after another behind them.
///
/// Adding a source used to import everything under it in one pass: the
/// file list was never shown, and there is no un-import. Now scanning
/// produces a *list*, nothing enters the library until the list is
/// confirmed, and the tag staging boxes come along so tagging is not a
/// second trip through the grid.
struct ImportView: View {
    @Environment(BrowseModel.self) private var model
    @Environment(AppModel.self) private var app

    /// Opened on a source: scan it at once. "Import New Files" on a source
    /// and "Import Now" on an orphan both land here — the one way in,
    /// with the list to review and the tags to stage — in place of an
    /// import that took everything unseen.
    var initialSourceID: UUID? = nil
    @State private var openedOnSource = false

    init(browse: BrowseModel, initialSourceID: UUID? = nil) {
        self.initialSourceID = initialSourceID
        _tagging = State(initialValue: ImportTagging(
            service: browse.service, libraryID: browse.libraryID))
    }

    enum Step: Int, CaseIterable {
        case source, scan, review

        var title: String {
            switch self {
            case .source: "Source"
            case .scan: "Scan"
            case .review: "Review & Stage"
            }
        }
    }

    @State private var step: Step = .source
    @State private var selectedSource: Source?
    /// The scan as it was read, with what has landed since marked known.
    @State private var scanned: ScanOutcome?
    /// What the window shows: the scan, less the files an import still to
    /// finish has claimed.
    @State private var outcome: ScanOutcome?
    @State private var claimed: Set<String> = []
    /// Settled imports this window has already taken into its scan.
    @State private var seenSettled: Set<UUID> = []
    /// What went wrong, on whichever step the window is on. It used to be
    /// drawn only on the Scan step, and every place that set it had just
    /// left that step: a failed scan bounced to Source, a failed import
    /// sat on Review, both without a word.
    @State private var notice: String?
    @State private var scanTask: Task<Void, Never>?
    // Review state. The rail is a tree of the source's folders; clicking
    // one adds it, and the new files under it, to the import, and
    // clicking again takes it out. Nothing is chosen to begin with, so
    // the window does not decide the first folder for you.
    @State private var selection = ImportFolderSelection()
    @State private var collapsedFolders: Set<String> = []
    @State private var statusFilter: StatusFilter = .newOnly
    @State private var nameFilter = ""
    /// Per source: a path under one source says nothing about the same
    /// path under another, and a rescan of the same source keeps them.
    @State private var probes: [String: ProbeResult] = [:]
    @State private var probedSource: UUID?

    // Staging, for the import in hand: the player's tag panel over what
    // is staged, and the media-item field boxes under it. Sticky keeps a
    // category's tags or a field's value for the next import; the rest
    // clear when Import is pressed.
    @State private var tagging: ImportTagging
    @State private var showConfigure = false
    private var staging: StagingDraft {
        get { tagging.draft }
        nonmutating set { tagging.draft = newValue }
    }
    private var boxes: [ImportBox] {
        get { tagging.boxes }
        nonmutating set { tagging.boxes = newValue }
    }

    private var queue: ImportQueue { app.importQueue(for: model.libraryID) }
    /// The item-scope fields, read once per reload. They were read from
    /// the database inside `body`, once per staging box per render, and
    /// this view re-renders on every keystroke in any of its fields.
    @State private var itemFields: [FieldDefinition] = []

    // Source step data (carried over unchanged)
    @State private var itemCounts: [UUID: Int] = [:]
    @State private var online: [UUID: Bool] = [:]
    @State private var history: [JobRecord] = []
    @State private var videoExtensions: [String] = []
    @State private var audioExtensions: [String] = []
    @State private var hasOverride = false
    @State private var loadGeneration = 0

    enum StatusFilter: String, CaseIterable {
        case newOnly, all, alreadyImported

        var title: String {
            switch self {
            case .newOnly: "New only"
            case .all: "All"
            case .alreadyImported: "Already imported"
            }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            StepStrip(step: step, scanPath: selectedSource?.rootPath)
            if let notice {
                noticeBanner(notice)
            }
            switch step {
            case .source: sourceStep
            case .scan: scanStep
            case .review: reviewStep
            }
            if !queue.entries.isEmpty {
                ImportQueueList(queue: queue, onRetry: retry)
            }
        }
        .frame(minWidth: 900, minHeight: 560)
        .background(Theme.Surface.content)
        .task {
            tagging.onVocabularyChanged = { [model] in model.refresh(.vocabulary) }
            seenSettled = Set(queue.settledIDs)
            await reload()
            scanInitialSource()
        }
        .onChange(of: queue.settledIDs) { _, ids in importsSettled(ids) }
        .onChange(of: model.vocabulary, initial: true) { showVocabulary() }
        .onChange(of: model.tagAliases) { showVocabulary() }
        .onChange(of: tagging.failure) { _, failure in
            guard let failure else { return }
            notice = failure
            tagging.failure = nil
        }
        .onChange(of: model.sources) {
            Task {
                await reload()
                scanInitialSource()
            }
        }
        .sheet(isPresented: $showConfigure) {
            ConfigureBoxesSheet(
                boxes: Bindable(tagging).boxes,
                fields: itemFields,
                onSave: { _ in tagging.saveBoxes() })
        }
        .onDisappear { scanTask?.cancel() }
    }

    // MARK: - Step 1 · Source

    private var sourceStep: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 7) {
                    Text("Sources").modifier(Theme.sectionLabel())
                    if model.sources.isEmpty {
                        Text("No sources yet — add a folder to import from.")
                            .font(Theme.ui(12.5))
                            .foregroundStyle(Theme.Text.meta)
                    }
                    ForEach(model.sources) { source in
                        ImportSourceRow(
                            source: source,
                            itemCount: itemCounts[source.id],
                            isOnline: online[source.id],
                            onScan: { beginScan(source) })
                    }
                    HStack {
                        // A source is a folder on the Mac that holds the
                        // library, and is added there.
                        Button("Add Folder…") { addFolder() }
                            .buttonStyle(SecondaryButtonStyle(compact: true))
                            .help("Register a folder as a source and scan it — nothing is imported until you review the list")
                            .unavailableRemotely(model.isRemote)
                        Spacer()
                    }
                    Text("Scans are additive: new files are imported, known files are skipped, and files missing from disk are never removed.")
                        .font(Theme.ui(11))
                        .foregroundStyle(Theme.Text.meta)
                        .fixedSize(horizontal: false, vertical: true)
                }

                VStack(alignment: .leading, spacing: 7) {
                    Text("File types").modifier(Theme.sectionLabel())
                    extensionRow(label: "Video", extensions: videoExtensions)
                    extensionRow(label: "Audio", extensions: audioExtensions)
                    Text(hasOverride
                        ? "This library overrides the app-wide lists — edit in Settings › Library Import."
                        : "App-wide lists — edit in Settings › Import, or override per library in Settings › Library Import.")
                        .font(Theme.ui(11))
                        .foregroundStyle(Theme.Text.meta)
                        .fixedSize(horizontal: false, vertical: true)
                }

                VStack(alignment: .leading, spacing: 7) {
                    Text("Recent imports").modifier(Theme.sectionLabel())
                    if history.isEmpty {
                        Text("No imports recorded yet.")
                            .font(Theme.ui(12))
                            .foregroundStyle(Theme.Text.meta)
                    }
                    ForEach(history) { record in
                        ImportHistoryRow(record: record)
                    }
                }
            }
            .padding(16)
        }
    }

    private func extensionRow(label: String, extensions: [String]) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(label)
                .font(Theme.ui(12))
                .foregroundStyle(Theme.Text.tertiary)
                .frame(width: 46, alignment: .leading)
            Text(extensions.isEmpty ? "none" : extensions.joined(separator: ", "))
                .font(Theme.mono(11))
                .foregroundStyle(Theme.Text.quaternary)
                .textSelection(.enabled)
        }
    }

    // MARK: - Step 2 · Scan

    private var scanStep: some View {
        VStack(spacing: 10) {
            ProgressView()
                .controlSize(.small)
            Text("Scanning \(selectedSource?.name ?? "")…")
                .font(Theme.ui(12.5))
                .foregroundStyle(Theme.Text.tertiary)
            Button("Cancel") {
                scanTask?.cancel()
                step = .source
            }
            .buttonStyle(SecondaryButtonStyle(compact: true))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func noticeBanner(_ text: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle")
                .font(Theme.ui(11))
                .foregroundStyle(Theme.Status.orange)
            Text(text)
                .font(Theme.ui(12))
                .foregroundStyle(Theme.Text.primary)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            Spacer(minLength: 0)
            Button {
                notice = nil
            } label: {
                Image(systemName: "xmark")
                    .font(Theme.ui(10))
                    .foregroundStyle(Theme.Text.meta)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Dismiss")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Theme.Status.warnBadgeFill)
        .overlay(alignment: .bottom) {
            Rectangle().fill(Theme.Border.standard).frame(height: 1)
        }
    }

    // MARK: - Step 3 · Review & Stage

    private var reviewStep: some View {
        VStack(spacing: 0) {
            reviewToolbar
            HStack(spacing: 0) {
                scopeRail
                Rectangle().fill(Theme.Border.standard).frame(width: 1)
                fileTable
                Rectangle().fill(Theme.Border.standard).frame(width: 1)
                stageRail
            }
            footer
        }
    }

    private var reviewToolbar: some View {
        HStack(spacing: 9) {
            if let source = selectedSource {
                HStack(spacing: 6) {
                    Circle()
                        .fill(online[source.id] == false ? Theme.Status.orange : Theme.Status.green)
                        .frame(width: 7, height: 7)
                    Text(source.name)
                        .font(Theme.ui(12))
                        .foregroundStyle(Theme.Text.primary)
                }
                .padding(.vertical, 5)
                .padding(.horizontal, 10)
                .background(
                    RoundedRectangle(cornerRadius: Theme.Radius.control)
                        .fill(Theme.Surface.iconTile))
                Button("Rescan") { beginScan(source) }
                    .buttonStyle(SecondaryButtonStyle(compact: true))
            }
            ThemeSegmentedControl(
                selection: $statusFilter,
                options: StatusFilter.allCases.map { ($0, $0.title) },
                emphasis: .neutral)
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(Theme.ui(10))
                    .foregroundStyle(Theme.Text.disabled)
                TextField("Filter by name", text: $nameFilter)
                    .textFieldStyle(.plain)
                    .font(Theme.ui(12))
            }
            .padding(.vertical, 5)
            .padding(.horizontal, 9)
            .frame(width: 200)
            .background(
                RoundedRectangle(cornerRadius: Theme.Radius.control)
                    .fill(Theme.Surface.well)
                    .stroke(Theme.Border.standard, lineWidth: 1))
            Spacer()
            Button("Configure fields…") { showConfigure = true }
                .buttonStyle(SecondaryButtonStyle(compact: true))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .overlay(alignment: .bottom) {
            Rectangle().fill(Theme.Border.standard).frame(height: 1)
        }
    }

    private var scopeRail: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(statusFilter == .newOnly ? "Folders with new files" : "Folders").modifier(Theme.sectionLabel())
                Spacer()
                if !selection.checked.isEmpty {
                    Button("Clear") { selection.clear() }
                        .buttonStyle(SecondaryButtonStyle(compact: true))
                        .help("Take every folder out of this import")
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            ScrollView {
                VStack(spacing: 1) {
                    if folderTree.isEmpty {
                        Text(statusFilter == .newOnly
                            ? "Nothing new under this source."
                            : "No media files under this source.")
                            .font(Theme.ui(11.5))
                            .foregroundStyle(Theme.Text.meta)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(12)
                    }
                    ForEach(folderTree) { node in
                        FolderTreeRows(node: node, depth: 0, collapsed: collapsedFolders) {
                            AnyView(folderRow($0, depth: $1))
                        }
                    }
                }
            }
            if let outcome, !outcome.skippedByExtension.isEmpty {
                Rectangle().fill(Theme.Border.standard).frame(height: 1)
                VStack(alignment: .leading, spacing: 5) {
                    Text("Not listed").modifier(Theme.sectionLabel())
                    ForEach(outcome.skippedByExtension.sorted { $0.value > $1.value }, id: \.key) { ext, count in
                        Button {
                            enableExtension(ext)
                        } label: {
                            Text("\(count) files skipped — enable .\(ext)")
                                .font(Theme.ui(11))
                                .foregroundStyle(Theme.Status.orange)
                                .lineLimit(1)
                        }
                        .buttonStyle(.plain)
                        .help("Adds .\(ext) to this library's import override and rescans")
                    }
                }
                .padding(12)
            }
        }
        .frame(width: 264)
        .background(Theme.Surface.raised)
    }

    private func folderRow(_ node: ScanOutcome.FolderNode, depth: Int) -> some View {
        let checked = selection.checked.contains(node.path)
        let collapsed = collapsedFolders.contains(node.path)
        var counts = "\(node.new) new"
        if statusFilter != .newOnly { counts += " · \(node.known) known" }
        if node.removed > 0 { counts += " · \(node.removed) removed" }
        return HStack(spacing: 6) {
            // Ticking a folder selects the new files under it, subfolders
            // included; unticking it drops them.
            Button {
                toggleFolder(node.path)
            } label: {
                RoundedRectangle(cornerRadius: Theme.Radius.chip)
                    .fill(checked ? Theme.Accent.amber : .clear)
                    .stroke(
                        checked ? Theme.Accent.amber : Theme.Border.subtleButtonHover, lineWidth: 1)
                    .frame(width: 13, height: 13)
            }
            .buttonStyle(.plain)
            .disabled(node.new == 0)
            // A drawn square says nothing to VoiceOver.
            .accessibilityLabel("Import the new files in \(node.name)")
            .accessibilityValue(checked ? "ticked" : "not ticked")
            .accessibilityAddTraits(.isToggle)
            .help(node.new == 0 ? "Nothing new here" : "Select the new files in this folder and its subfolders")
            if node.children.isEmpty {
                Color.clear.frame(width: 10, height: 10)
            } else {
                Button {
                    if collapsed { collapsedFolders.remove(node.path) } else { collapsedFolders.insert(node.path) }
                } label: {
                    Image(systemName: collapsed ? "chevron.right" : "chevron.down")
                        .font(Theme.ui(10, .semibold))
                        .foregroundStyle(Theme.Text.meta)
                        .frame(width: 10, height: 10)
                }
                .buttonStyle(.plain)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(node.name)
                    .font(Theme.ui(12))
                    .foregroundStyle(node.new > 0 ? Theme.Text.primary : Theme.Text.quaternary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(counts)
                    .font(Theme.mono(10))
                    .foregroundStyle(Theme.Text.meta)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 6)
        .padding(.leading, 12 + CGFloat(depth) * 14)
        .padding(.trailing, 12)
        // Every folder in the scope is lit, not just the last one clicked.
        .background(checked ? Theme.Surface.selectedRow : .clear)
        .contentShape(Rectangle())
        // Clicking the name adds this folder to the scope (its files in
        // the table, its new ones selected, its words as tag suggestions)
        // or takes it out. Several folders go into one import.
        .onTapAsButton {
            if let outcome { selection.click(node.path, in: outcome) }
        }
    }

    private func toggleFolder(_ path: String) {
        guard let outcome else { return }
        selection.click(path, in: outcome)
    }

    private var fileTable: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                Color.clear.frame(width: 34)
                Text("File").modifier(Theme.sectionLabel())
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text("Duration").modifier(Theme.sectionLabel()).frame(width: 92, alignment: .trailing)
                Text("Size").modifier(Theme.sectionLabel()).frame(width: 76, alignment: .trailing)
                Text("Status").modifier(Theme.sectionLabel()).frame(width: 118, alignment: .leading)
            }
            .padding(.horizontal, 14)
            .frame(height: 31)
            .background(Theme.Surface.toolbar)
            .overlay(alignment: .bottom) {
                Rectangle().fill(Theme.Border.standard).frame(height: 1)
            }

            if visibleCandidates.isEmpty {
                Text(selection.checked.isEmpty
                    ? "Click a folder on the left to see its files."
                    : "No files match this scope and filter.")
                    .font(Theme.ui(12.5))
                    .foregroundStyle(Theme.Text.meta)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(visibleCandidates) { candidate in
                            CandidateRow(
                                candidate: candidate,
                                probe: probes[candidate.relativePath],
                                isSelected: selection.paths.contains(candidate.relativePath),
                                isImporting: claimed.contains(candidate.relativePath),
                                measure: measurer(of: candidate.relativePath),
                                onToggle: {
                                    guard !candidate.isKnown else { return }
                                    selection.toggleFile(candidate.relativePath)
                                },
                                onProbed: { result in
                                    probes[candidate.relativePath] = result
                                })
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity)
    }

    private var stageRail: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Applies to every selected file in this import. Sticky keeps a category's tags or a field's value for the next one; the rest clear when you press Import.")
                .font(Theme.ui(11))
                .foregroundStyle(Theme.Text.meta)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
            Rectangle().fill(Theme.Border.standard).frame(height: 1)
            // The player's panel: the same fields, keys and pills, over
            // what this import will apply.
            TagPanelView(model: tagging)
                .frame(maxHeight: .infinity)
                .layoutPriority(1)
            Rectangle().fill(Theme.Border.standard).frame(height: 1)
            ScrollView {
                fieldsAndFlags.padding(12)
            }
            .frame(maxHeight: 220)
            .fixedSize(horizontal: false, vertical: true)
            Rectangle().fill(Theme.Border.standard).frame(height: 1)
            willApply
        }
        .frame(width: 340)
        .background(Theme.Surface.raised)
    }

    /// The media-item field boxes and the two flags, under the panel.
    private var fieldsAndFlags: some View {
        VStack(alignment: .leading, spacing: 14) {
            ForEach(boxes.filter { $0.fieldID != nil }) { box in
                StagingBoxView(
                    box: box,
                    fields: itemFields,
                    draft: Bindable(tagging).draft,
                    onSticky: { sticky in setSticky(box, sticky) })
            }
            VStack(alignment: .leading, spacing: 5) {
                Text("Flags").modifier(Theme.sectionLabel())
                Toggle(isOn: Bindable(tagging).draft.clearsNeedsReview) {
                    Text("Already reviewed").font(Theme.ui(12))
                }
                .toggleStyle(.checkbox)
                Toggle(isOn: Bindable(tagging).draft.marksFavorite) {
                    Text("Favourite").font(Theme.ui(12))
                }
                .toggleStyle(.checkbox)
            }
            .foregroundStyle(Theme.Text.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var willApply: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("Will apply").modifier(Theme.sectionLabel())
            Text(willApplySummary)
                .font(Theme.ui(11.5))
                .foregroundStyle(
                    willApplySummary.hasPrefix("Nothing")
                        ? Theme.Text.meta : Theme.Text.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
    }

    private func showVocabulary() {
        tagging.show(vocabulary: model.vocabulary, aliases: model.tagAliases)
    }

    private var footer: some View {
        HStack(spacing: 14) {
            if let outcome {
                Text("\(outcome.newCount) new")
                    .font(Theme.mono(11))
                    .foregroundStyle(Theme.Status.green)
                Text("\(outcome.candidates.count { $0.isKnown && !claimed.contains($0.relativePath) }) already in library")
                    .font(Theme.mono(11))
                    .foregroundStyle(Theme.Text.meta)
                if !claimed.isEmpty {
                    Text("\(claimed.count) importing")
                        .font(Theme.mono(11))
                        .foregroundStyle(Theme.Status.blue)
                }
                if outcome.removedCount > 0 {
                    Text("\(outcome.removedCount) removed")
                        .font(Theme.mono(11))
                        .foregroundStyle(Theme.Text.meta)
                }
                let skipped = outcome.skippedByExtension.values.reduce(0, +)
                if skipped > 0 {
                    Text("\(skipped) extension off")
                        .font(Theme.mono(11))
                        .foregroundStyle(Theme.Status.orange)
                }
            }
            Spacer()
            Text("\(selection.paths.count) selected")
                .font(Theme.mono(11.5))
                .foregroundStyle(Theme.Text.quaternary)
            Button(importButtonTitle) {
                beginImport()
            }
            .buttonStyle(PrimaryButtonStyle())
            // On while others run: their files are claimed and no longer
            // in the selection, so a second press cannot repeat them.
            .disabled(selection.paths.isEmpty)
        }
        .padding(.horizontal, 14)
        .frame(height: 62)
        .background(Theme.Surface.toolbar)
        .overlay(alignment: .top) {
            Rectangle().fill(Theme.Border.standard).frame(height: 1)
        }
    }

    // MARK: - Derived

    private var folderTree: [ScanOutcome.FolderNode] {
        outcome?.folderTree(newOnly: statusFilter == .newOnly) ?? []
    }

    /// The files under the folders in scope. None chosen, none shown:
    /// the rail is the scope, and an empty scope used to show everything.
    private var visibleCandidates: [ScanCandidate] {
        let query = nameFilter.trimmingCharacters(in: .whitespaces)
        return (outcome?.candidates ?? []).filter { candidate in
            guard selection.checked.contains(where: { ScanOutcome.isUnder(candidate.folderPath, $0) })
            else { return false }
            switch statusFilter {
            case .newOnly: if !candidate.isNew { return false }
            case .alreadyImported: if !candidate.isKnown { return false }
            case .all: break
            }
            guard query.isEmpty else {
                return candidate.fileName.localizedCaseInsensitiveContains(query)
            }
            return true
        }
    }

    private var willApplySummary: String {
        let draft = staging
        guard !draft.isEmpty else { return "Nothing staged yet — files import untagged." }
        var parts: [String] = []
        let names = draft.tagIDs.compactMap { id in
            model.vocabulary.flatMap(\.tags).first { $0.id == id }?.name
        }
        if !names.isEmpty { parts.append(names.joined(separator: " · ")) }
        if !draft.fieldValues.isEmpty { parts.append("\(draft.fieldValues.count) field values") }
        if draft.clearsNeedsReview { parts.append("already reviewed") }
        if draft.marksFavorite { parts.append("favourite") }
        return parts.joined(separator: " · ")
    }

    // MARK: - Actions

    private func addFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Add Source"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        // Registering a source SCANS it. Pointing at an unreviewed drive
        // should cost a file list, not four thousand rows you then have
        // to un-import — and there is no un-import.
        Task {
            if let source = await model.addSource(at: url) {
                beginScan(source)
            }
        }
    }

    /// Once, as soon as the source list holds the one asked for.
    private func scanInitialSource() {
        guard !openedOnSource, let id = initialSourceID,
              let source = model.sources.first(where: { $0.id == id })
        else { return }
        openedOnSource = true
        beginScan(source)
    }

    private func beginScan(_ source: Source) {
        selectedSource = source
        notice = nil
        step = .scan
        scanTask?.cancel()
        let service = model.service
        let began = Date()
        scanTask = Task {
            do {
                // The folder is listed where it is: by the library's
                // service, on the Mac that holds it.
                let result = try await service.scanSource(sourceID: source.id)
                guard !Task.isCancelled else { return }
                let saved = (try? await service.importBoxes()) ?? []
                guard !Task.isCancelled else { return }
                show(scan: result, of: source, begunAt: began)
                boxes = saved
                // Sticky boxes arrive already filled.
                staging = tagging.stickyDraft()
                if probedSource != source.id {
                    probes = [:]
                    probedSource = source.id
                }
                // Nothing chosen, nothing selected: pick a folder first.
                selection.reset()
                collapsedFolders = []
                step = .review
            } catch {
                // Replaced by another scan: that one owns the window now.
                guard !Task.isCancelled else { return }
                notice = "Scan of \(source.name) failed: \(error)"
                step = .source
            }
        }
    }

    /// Enabling a skipped extension writes THIS LIBRARY's override, not
    /// the app-wide list — the question was about this drive.
    private func enableExtension(_ ext: String) {
        let service = model.service
        Task {
            do {
                try await service.enableExtension(ext)
                if let selectedSource { beginScan(selectedSource) }
            } catch {
                notice = "Could not enable .\(ext): \(error)"
            }
        }
    }

    /// What measures one of the selected source's files, wherever the
    /// source is. Nil when it could not be asked, so the row asks again
    /// rather than keeping an empty answer.
    private func measurer(of relativePath: String) -> @Sendable () async -> ProbeResult? {
        guard let sourceID = selectedSource?.id else { return { nil } }
        let service = model.service
        return { try? await service.probeFile(sourceID: sourceID, relativePath: relativePath) }
    }

    private var importButtonTitle: String {
        selection.paths.isEmpty ? "Nothing selected" : "Import \(selection.paths.count) Files"
    }

    /// Hands the ticked files and what is staged to the queue, and leaves
    /// the window ready for the next folder.
    private func beginImport() {
        guard let source = selectedSource, !selection.paths.isEmpty else { return }
        let paths = selection.paths
        let sent = staging
        let payload = sent.payload
        queue.add(
            sourceID: source.id, title: ImportQueue.title(for: paths, sourceName: source.name),
            paths: paths, staging: payload.isEmpty ? nil : payload,
            run: ImportRun(service: model.service))
        showScan()
        if let outcome { selection.afterImport(paths, updated: outcome) }
        // Sticky boxes keep their values for the next import; the rest
        // were this one's.
        tagging.persistSticky(from: sent)
        staging = tagging.stickyDraft()
    }

    /// A scan just read. What landed while it was being read may be
    /// missing from it.
    private func show(scan: ScanOutcome, of source: Source, begunAt began: Date) {
        scanned = scan.markingKnown(queue.landedPaths(of: source.id, since: began))
        showScan()
    }

    private func showScan() {
        claimed = selectedSource.map { queue.claimedPaths(of: $0.id) } ?? []
        outcome = scanned?.markingKnown(claimed)
    }

    /// Imports finished behind the window. What went in is known now, and
    /// everything ticked or staged since is kept. For one that failed or
    /// was stopped, what landed is not known here: the folder is read
    /// again.
    private func importsSettled(_ ids: [UUID]) {
        let fresh = ids.filter { !seenSettled.contains($0) }.compactMap(queue.entry)
        seenSettled.formUnion(ids)
        guard !fresh.isEmpty else { return }
        Task { await reload() }
        guard let source = selectedSource else { return }
        let here = fresh.filter { $0.sourceID == source.id }
        for entry in here where entry.landed { scanned = scanned?.markingKnown(entry.paths) }
        showScan()
        if here.contains(where: { !$0.landed }) { rescanInPlace(source) }
    }

    private func rescanInPlace(_ source: Source) {
        let service = model.service
        let began = Date()
        Task {
            guard let result = try? await service.scanSource(sourceID: source.id),
                  selectedSource?.id == source.id, step == .review
            else { return }
            show(scan: result, of: source, begunAt: began)
            guard let outcome else { return }
            let known = Set(outcome.candidates.filter(\.isKnown).map(\.relativePath))
            selection.afterImport(known, updated: outcome)
        }
    }

    private func retry(_ entry: ImportQueue.Entry) {
        queue.retry(entry.id, run: ImportRun(service: model.service))
        showScan()
        if let outcome { selection.afterImport(entry.paths, updated: outcome) }
    }

    private func setSticky(_ box: ImportBox, _ sticky: Bool) {
        guard let index = boxes.firstIndex(where: { $0.id == box.id }) else { return }
        boxes[index].sticky = sticky
        tagging.saveBoxes()
    }

    /// Counts, reachability, history and the effective extension lists —
    /// gathered off the main actor, published behind a generation guard.
    private func reload() async {
        loadGeneration += 1
        let generation = loadGeneration
        let service = model.service
        let fields = (try? await service.fields(scope: .mediaItem, categoryID: nil)) ?? []
        // Leave what is shown when the library could not be asked.
        let overview = try? await service.importOverview()
        let saved = boxes.isEmpty ? try? await service.importBoxes() : nil

        guard generation == loadGeneration else { return }
        itemFields = fields
        if let overview {
            itemCounts = overview.itemCounts
            online = overview.online
            history = overview.history
            videoExtensions = overview.videoExtensions
            audioExtensions = overview.audioExtensions
            hasOverride = overview.hasOverride
        }
        if boxes.isEmpty, let saved { boxes = saved }
    }
}

/// What the rail is staging, before it becomes a payload. Every tag is
/// a real one by now: a name typed in the panel that is not a tag yet
/// goes through the New Tag sheet first.
struct StagingDraft: Equatable {
    var tagIDs: [UUID] = []
    var fieldValues: [UUID: String] = [:]
    var clearsNeedsReview = false
    var marksFavorite = false

    var isEmpty: Bool {
        tagIDs.isEmpty && fieldValues.isEmpty && !clearsNeedsReview && !marksFavorite
    }

    /// What the import job is handed.
    var payload: ImportStaging {
        ImportStaging(
            tagIDs: tagIDs, fieldValues: fieldValues,
            clearsNeedsReview: clearsNeedsReview, marksFavorite: marksFavorite)
    }
}

/// A folder and, unless collapsed, its subfolders beneath it. A struct,
/// because a function returning `some View` may not call itself.
private struct FolderTreeRows: View {
    let node: ScanOutcome.FolderNode
    let depth: Int
    let collapsed: Set<String>
    let row: (ScanOutcome.FolderNode, Int) -> AnyView

    var body: some View {
        row(node, depth)
        if !collapsed.contains(node.path) {
            ForEach(node.children) { child in
                FolderTreeRows(node: child, depth: depth + 1, collapsed: collapsed, row: row)
            }
        }
    }
}

/// The three steps, each with a numbered marker: a check on a green
/// plate for done, the number on amber for the current step, and the
/// number in an outline for what is still to come — so the position
/// reads from the markers alone, not from a dot's colour and weight.
private struct StepStrip: View {
    let step: ImportView.Step
    let scanPath: String?

    var body: some View {
        HStack(spacing: 10) {
            ForEach(ImportView.Step.allCases, id: \.self) { entry in
                HStack(spacing: 6) {
                    marker(for: entry)
                    Text(entry.title)
                        .font(Theme.ui(12, entry == step ? .semibold : .regular))
                        .foregroundStyle(color(for: entry))
                }
                if entry != ImportView.Step.allCases.last {
                    Text("›")
                        .font(Theme.ui(11))
                        .foregroundStyle(Theme.Text.disabled)
                }
            }
            Spacer()
            if let scanPath {
                PathText(path: scanPath, size: 10.5)
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 40)
        .background(Theme.Surface.toolbar)
        .overlay(alignment: .bottom) {
            Rectangle().fill(Theme.Border.standard).frame(height: 1)
        }
    }

    private enum Phase { case done, current, pending }

    private func phase(of entry: ImportView.Step) -> Phase {
        if entry.rawValue < step.rawValue { return .done }
        if entry == step { return .current }
        return .pending
    }

    private func color(for entry: ImportView.Step) -> Color {
        switch phase(of: entry) {
        case .done: Theme.Status.green
        case .current: Theme.Accent.amber
        case .pending: Theme.Text.meta
        }
    }

    @ViewBuilder
    private func marker(for entry: ImportView.Step) -> some View {
        let size: CGFloat = 16
        switch phase(of: entry) {
        case .done:
            Circle()
                .fill(Theme.Status.green)
                .frame(width: size, height: size)
                .overlay {
                    Image(systemName: "checkmark")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(Theme.Text.onAmber)
                }
                .accessibilityLabel("Step \(entry.rawValue + 1), done")
        case .current:
            Circle()
                .fill(Theme.Accent.amber)
                .frame(width: size, height: size)
                .overlay {
                    Text("\(entry.rawValue + 1)")
                        .font(Theme.mono(10, .bold))
                        .foregroundStyle(Theme.Text.onAmber)
                }
                .accessibilityLabel("Step \(entry.rawValue + 1), current")
        case .pending:
            Circle()
                .stroke(Theme.Border.raised, lineWidth: 1)
                .frame(width: size, height: size)
                .overlay {
                    Text("\(entry.rawValue + 1)")
                        .font(Theme.mono(10, .semibold))
                        .foregroundStyle(Theme.Text.meta)
                }
                .accessibilityLabel("Step \(entry.rawValue + 1)")
        }
    }
}

/// One candidate row. Duration and resolution fill in when the row is on
/// screen and its probe resolves — `—` until then, because probing four
/// thousand files up front is the import, not a preview of it.
private struct CandidateRow: View {
    let candidate: ScanCandidate
    let probe: ProbeResult?
    let isSelected: Bool
    /// In an import that has not finished.
    let isImporting: Bool
    /// Measures the file, on the Mac that has it.
    let measure: @Sendable () async -> ProbeResult?
    let onToggle: () -> Void
    let onProbed: (ProbeResult) -> Void

    var body: some View {
        HStack(spacing: 0) {
            Button(action: onToggle) {
                RoundedRectangle(cornerRadius: Theme.Radius.chip)
                    .fill(isSelected ? Theme.Accent.amber : .clear)
                    .stroke(
                        candidate.isKnown ? Theme.Border.standard
                            : (isSelected ? Theme.Accent.amber : Theme.Border.subtleButtonHover),
                        lineWidth: 1)
                    .frame(width: 13, height: 13)
            }
            .buttonStyle(.plain)
            .disabled(candidate.isKnown)
            .accessibilityLabel("Import \(candidate.fileName)")
            .accessibilityValue(
                isImporting ? "importing" : candidate.isKnown ? "already in library" : isSelected ? "ticked" : "not ticked")
            .accessibilityAddTraits(.isToggle)
            .frame(width: 34, alignment: .leading)
            VStack(alignment: .leading, spacing: 2) {
                Text(candidate.fileName)
                    .font(Theme.mono(11.5))
                    .foregroundStyle(
                        candidate.isKnown ? Theme.Text.quaternary : Theme.Text.primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if !candidate.folderPath.isEmpty {
                    Text(candidate.folderPath)
                        .font(Theme.mono(10))
                        .foregroundStyle(Theme.Text.meta)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(probe?.durationSeconds.map(TransportBarTime.format) ?? "—")
                .font(Theme.mono(10.5))
                .foregroundStyle(Theme.Text.quaternary)
                .frame(width: 92, alignment: .trailing)
            Text(ByteCountFormatter.string(fromByteCount: candidate.fileSize, countStyle: .file))
                .font(Theme.mono(10.5))
                .foregroundStyle(Theme.Text.quaternary)
                .frame(width: 76, alignment: .trailing)
            statusPill
                .frame(width: 118, alignment: .leading)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .contentShape(Rectangle())
        .onTapAsButton(perform: onToggle)
        .task(id: candidate.relativePath) {
            guard probe == nil, let result = await measure() else { return }
            onProbed(result)
        }
    }

    @ViewBuilder private var statusPill: some View {
        if isImporting {
            ThemeBadge(
                text: "importing", fill: Theme.Surface.iconTile,
                foreground: Theme.Status.blue)
        } else if candidate.isKnown {
            ThemeBadge(
                text: "in library", fill: Theme.Surface.iconTile,
                foreground: Theme.Text.quaternary)
        } else if candidate.isRemoved {
            ThemeBadge(
                text: "removed", fill: Theme.Surface.iconTile,
                foreground: Theme.Text.quaternary)
        } else {
            ThemeBadge(
                text: "new", fill: Theme.Status.goodBadgeFill,
                foreground: Theme.Status.greenBright)
        }
    }
}

private struct ImportSourceRow: View {
    let source: Source
    let itemCount: Int?
    let isOnline: Bool?
    let onScan: () -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Circle()
                .fill(isOnline == false ? Theme.Status.orange : Theme.Status.green)
                .frame(width: 8, height: 8)
                .help(isOnline == false ? "Offline — the folder is unreachable" : "Online")
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(source.name)
                        .font(Theme.ui(12.5))
                        .foregroundStyle(Theme.Text.primary)
                    if !source.enabled {
                        ThemeBadge(
                            text: "disabled", fill: Theme.Surface.iconTile,
                            foreground: Theme.Text.meta)
                    }
                }
                PathText(path: source.rootPath, size: 10.5)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 2) {
                Text("\(itemCount ?? 0) items")
                    .font(Theme.mono(11))
                    .foregroundStyle(Theme.Text.quaternary)
                if let lastSeen = source.lastSeenAt {
                    Text("scanned \(lastSeen.formatted(.relative(presentation: .named)))")
                        .font(Theme.mono(10))
                        .foregroundStyle(Theme.Text.meta)
                }
            }
            Button("Scan", action: onScan)
                .buttonStyle(SecondaryButtonStyle(compact: true))
                .disabled(!source.enabled || isOnline == false)
                .help(source.enabled
                    ? "Scan this source for new files"
                    : "Enable the source to scan it")
        }
        .padding(.vertical, 4)
    }
}

private struct ImportHistoryRow: View {
    let record: JobRecord

    private var stateLabel: (text: String, color: Color) {
        switch record.state {
        case .queued: ("queued", Theme.Text.meta)
        case .running: ("running", Theme.Status.blue)
        case .succeeded: ("done", Theme.Status.green)
        case .failed: ("failed", Theme.Status.orange)
        case .cancelled: ("cancelled", Theme.Text.meta)
        }
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(stateLabel.text)
                .font(Theme.ui(10.5))
                .foregroundStyle(stateLabel.color)
                .frame(width: 64, alignment: .leading)
            // Verbatim from the job record — never re-derived here.
            Text(record.summary ?? record.error ?? "—")
                .font(Theme.ui(12))
                .foregroundStyle(
                    record.error == nil ? Theme.Text.secondary : Theme.Text.quaternary)
                .lineLimit(2)
            Spacer()
            Text((record.finishedAt ?? record.createdAt)
                .formatted(date: .abbreviated, time: .shortened))
                .font(Theme.mono(10))
                .foregroundStyle(Theme.Text.meta)
        }
    }
}
