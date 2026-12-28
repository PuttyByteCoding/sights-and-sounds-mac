import SwiftUI
import SightsAndSoundsKit

/// Files that would not play: what the probe said at the moment each one
/// failed, and the fixes that address that failure.
struct PlaybackIssuesView: View {
    @Environment(BrowseModel.self) private var model
    @Environment(AppModel.self) private var app

    @State private var issues: [MediaItem] = []
    @State private var selectedIssueID: UUID?
    @State private var evidence: PlaybackIssueEvidence?
    @State private var recipes: [RepairRecipe] = []
    @State private var pickedRecipeID: UUID?
    @State private var errorText: String?
    /// The empty state is an answer only once the first read has landed.
    @State private var firstRead = FirstRead()
    @State private var resolvedThisPass = 0
    /// Reloads race; only the newest may land.
    @State private var reloadGeneration = 0
    /// Items with a repair this window queued that has not finished.
    @State private var repairs = RepairWatch()
    /// The runner is paused while the selected issue's repair waits.
    @State private var repairQueuePaused = false

    var body: some View {
        VStack(spacing: 0) {
            ReviewHeader(
                headline: "\(issues.count) files flagged", resolved: resolvedThisPass, resolvedWord: "fixed",
                safety: "Every fix archives the original first.")
            HStack(spacing: 0) {
                rail
                Rectangle().fill(Theme.Border.standard).frame(width: 1)
                issuesCentre
            }
            footer
        }
        .frame(minWidth: 860, minHeight: 560)
        .background(Theme.Surface.content)
        .onAppear { reload() }
        // Flags set and cleared anywhere else show here.
        .followsLibraryChanges(model, [.items]) { reload() }
        // "Paused" is said only while the selected issue's repair waits;
        // the moment it does not, it is not.
        .onChange(of: selectedIssueID.map(repairs.isRepairing) == true) { _, waiting in
            if !waiting { repairQueuePaused = false }
        }
        // Repairs queued or running, and whether the queue is paused:
        // asked of the library every two seconds while the window is up,
        // not waited for. The answer says when the last repair has gone
        // and the issues need a look; a question that fails is asked
        // again the next time round. Asking also starts a queue that has
        // repairs waiting and is not running.
        .task {
            let service = model.service
            while !Task.isCancelled {
                if let queue = try? await service.repairQueue(startingQueue: true) {
                    repairQueuePaused = queue.isPaused && selectedIssueID.map(repairs.isRepairing) == true
                    if repairs.pendingChanged(to: queue.pending) { reload() }
                }
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    // MARK: - The list

    private var rail: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                VStack(spacing: 1) {
                    ForEach(issues) { item in
                        queueRow(
                            title: item.fileName,
                            meta: item.folderPath,
                            dot: Theme.Status.orange,
                            selected: selectedIssueID == item.id,
                            onSelect: { select(issue: item) })
                    }
                }
                .padding(.vertical, 6)
            }
            Rectangle().fill(Theme.Border.standard).frame(height: 1)
            safetyBlock
        }
        .frame(width: 262)
        .background(Theme.Surface.sidebar)
    }

    /// The promises this window keeps, fixed to the foot of the rail in
    /// the shape Maintenance's sidebar uses.
    private var safetyBlock: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("Safety").modifier(Theme.sectionLabel())
            ForEach(Self.safetyLines, id: \.self) { line in
                HStack(alignment: .top, spacing: 6) {
                    Circle().fill(Theme.Status.green)
                        .frame(width: 5, height: 5)
                        .padding(.top, 5)
                    Text(line)
                        .font(Theme.ui(11.5))
                        .foregroundStyle(Theme.Text.tertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(12)
    }

    static let safetyLines = [
        "Every repair works on a copy, archives the original, and re-probes before replacing anything.",
        "A repair is not reverted from a log: its original is kept under _Replaced.",
    ]

    private func queueRow(
        title: String, meta: String, dot: Color, selected: Bool, onSelect: @escaping () -> Void
    ) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Circle().fill(dot).frame(width: 6, height: 6).padding(.top, 4)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(Theme.ui(12))
                    .foregroundStyle(Theme.Text.primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(meta)
                    .font(Theme.mono(10))
                    .foregroundStyle(Theme.Text.meta)
                    .lineLimit(2)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 7)
        .padding(.horizontal, 12)
        .background(selected ? Theme.Surface.selectedRow : .clear)
        .overlay(alignment: .leading) {
            if selected {
                Rectangle().fill(Theme.Accent.amber)
                    .frame(width: Theme.Border.selectionInsetWidth)
            }
        }
        .contentShape(Rectangle())
        .onTapAsButton(perform: onSelect)
    }

    // MARK: - The file

    @ViewBuilder private var issuesCentre: some View {
        if let item = issues.first(where: { $0.id == selectedIssueID }) {
            IssueDetail(
                item: item,
                evidence: evidence,
                recipes: recipes,
                pickedRecipeID: $pickedRecipeID)
        } else if !firstRead.landed {
            FirstReadPlaceholder()
        } else {
            ReviewEmpty(
                title: issues.isEmpty ? "No playback issues" : "Pick a file",
                detail: issues.isEmpty
                    ? "Press W in the player when a file will not play, and it lands here with what the probe said."
                    : "The queue shows what the probe said when the file failed, and the fixes that address it.")
        }
    }

    // MARK: - Footer

    private var footer: some View {
        HStack(spacing: 12) {
            Text(pickedRecipeID == nil
                ? "Pick a fix to run against this file."
                : "Runs on a copy. The original is archived and the result is re-probed before it replaces anything.")
                .font(Theme.ui(11.5))
                .foregroundStyle(Theme.Text.tertiary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer()
            StatusLine(errorText.map { .error($0) })
            // Worked out from the selected issue, so it says why Run fix
            // is waiting whenever that issue is shown again, and never
            // lands under another issue.
            if selectedIssueID.map(repairs.isRepairing) == true {
                Text(repairQueuePaused
                    ? "Repair queued — tasks are paused"
                    : "Repair queued — follow it in Background Tasks")
                    .font(Theme.ui(11.5))
                    .foregroundStyle(Theme.Accent.amber)
            }
            Button("Run fix") { runFix() }
                .buttonStyle(PrimaryButtonStyle())
                .disabled(pickedRecipeID == nil || selectedIssueID.map(repairs.isRepairing) == true)
        }
        .reviewFooter()
    }

    // MARK: - Actions

    /// The evidence and the recipes are reads, so off the main actor; the
    /// row being picked shows at once, and a pick superseded by the next
    /// one while it read is dropped.
    private func select(issue item: MediaItem) {
        selectedIssueID = item.id
        pickedRecipeID = nil
        // "Repair queued" was about the last issue, not this one.
        let service = model.service, appDatabase = app.appDatabase, id = item.id
        Task {
            // The evidence is the library's; the recipes are this Mac's
            // own, and whichever is picked is sent with the repair.
            let evidence = (try? await service.playbackIssueEvidence(itemID: id)) ?? nil
            let recipes = await Task.detached(priority: .userInitiated) {
                // Recipes are data: what is offered follows the failure
                // kind, cheapest first, and anything unmatched still
                // offers the last-resort ones.
                (try? appDatabase?.repairRecipes(
                    forFailureKind: evidence?.failureKind,
                    probeOutput: evidence?.probeOutput)) ?? []
            }.value
            guard selectedIssueID == id else { return }
            self.evidence = evidence
            self.recipes = recipes
        }
    }

    private func runFix() {
        guard let itemID = selectedIssueID, !repairs.isRepairing(itemID),
              let recipe = recipes.first(where: { $0.id == pickedRecipeID })
        else { return }
        repairs.queued(itemID)
        let service = model.service
        Task {
            do {
                // Queued and started, not waited for. The queue is read
                // once now it has committed (a repair queued and done
                // between two looks reads as no change), and the watch
                // follows it from there.
                try await service.queueRepair(itemID: itemID, recipe: recipe)
                if let now = try? await service.repairQueue(startingQueue: false) {
                    repairs.enqueueFinished(itemID, pendingNow: now.pending)
                    if repairs.pendingChanged(to: now.pending) { reload() }
                } else {
                    repairs.enqueueFinishedUnread(itemID)
                    // The watch cannot be relied on to correct it: a
                    // repair queued and done before it looks reads as no
                    // change. Read again until a read succeeds.
                    for _ in 0..<5 {
                        try? await Task.sleep(for: .seconds(1))
                        if let now = try? await service.repairQueue(startingQueue: false) {
                            if repairs.pendingChanged(to: now.pending) { reload() }
                            break
                        }
                    }
                }
            } catch {
                errorText = "\(error)"
                repairs.enqueueFinished(itemID, pendingNow: nil)
            }
        }
    }

    /// The fetch runs off the main actor — the window's open used to
    /// block on it.
    private func reload() {
        let service = model.service, appDatabase = app.appDatabase
        reloadGeneration += 1
        let generation = reloadGeneration
        Task {
            do {
                let lists = try await service.reviewLists()
                guard generation == reloadGeneration else { return }
                firstRead.land()
                issues = lists.issues
                resolvedThisPass += repairs.settle(stillFlagged: Set(issues.map(\.id)))
                // The recipes offered for an issue are this Mac's own:
                // in place before the first issue asks for them.
                await Task.detached(priority: .userInitiated) { try? appDatabase?.seedRepairRecipes() }.value
                guard generation == reloadGeneration else { return }
                if selectedIssueID == nil || !issues.contains(where: { $0.id == selectedIssueID }) {
                    if let first = issues.first { select(issue: first) } else { selectedIssueID = nil }
                }
            } catch {
                guard generation == reloadGeneration else { return }
                // A failed read is still an answer: the error says why
                // the list is empty, where a spinner would not.
                firstRead.land()
                errorText = "\(error)"
            }
        }
    }
}

/// What the probe said when the file failed, and the fixes that address
/// that failure — cheapest first, with the command visible.
private struct IssueDetail: View {
    @Environment(BrowseModel.self) private var model
    let item: MediaItem
    let evidence: PlaybackIssueEvidence?
    let recipes: [RepairRecipe]
    @Binding var pickedRecipeID: UUID?
    @State private var thumbnail: NSImage?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .top, spacing: 14) {
                    ZStack {
                        RoundedRectangle(cornerRadius: Theme.Radius.control)
                            .fill(Theme.Surface.page)
                        if let thumbnail {
                            Image(nsImage: thumbnail)
                                .resizable()
                                .aspectRatio(contentMode: .fit)
                        }
                    }
                    .frame(width: 220, height: 124)
                    VStack(alignment: .leading, spacing: 5) {
                        Text(item.fileName)
                            .font(Theme.ui(Theme.TypeScale.dialogTitle, .semibold))
                            .foregroundStyle(Theme.Text.primary)
                            .lineLimit(2)
                            .truncationMode(.middle)
                        PathText(path: item.relativePath, size: 10.5)
                        if let evidence {
                            HStack(spacing: 6) {
                                Text(PlaybackFailureKind(rawValue: evidence.failureKind ?? "")?
                                    .displayName ?? "Unclassified")
                                    .font(Theme.ui(11.5))
                                    .foregroundStyle(Theme.Status.orange)
                                Text("captured \(evidence.capturedAt.formatted(date: .abbreviated, time: .shortened))")
                                    .font(Theme.mono(10))
                                    .foregroundStyle(Theme.Text.meta)
                            }
                        }
                    }
                }

                VStack(alignment: .leading, spacing: 5) {
                    Text("What the probe said").modifier(Theme.sectionLabel())
                    Text(evidence?.probeOutput ?? "No probe output was captured for this file.")
                        .font(Theme.mono(10.5))
                        .foregroundStyle(Theme.Text.secondary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            RoundedRectangle(cornerRadius: Theme.Radius.control)
                                .fill(Theme.Surface.well)
                                .stroke(Theme.Border.standard, lineWidth: 1))
                    Text("Captured when the file failed, not re-run now — a clean probe today would answer a different question.")
                        .font(Theme.ui(10.5))
                        .foregroundStyle(Theme.Text.meta)
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text("Fixes").modifier(Theme.sectionLabel())
                    ForEach(recipes) { recipe in
                        recipeRow(recipe)
                    }
                    if recipes.isEmpty {
                        Text("No repair recipes configured.")
                            .font(Theme.ui(12))
                            .foregroundStyle(Theme.Text.meta)
                    }
                }
            }
            .padding(16)
        }
        .task(id: item.id) {
            let data = await ThumbnailProvider.shared.thumbnailData(
                itemID: item.id, libraryID: model.libraryID,
                durationSeconds: item.durationSeconds,
                fetchStored: model.storedThumbnail(for: item), resolveFile: model.fileResolver(for: item))
            thumbnail = await ThumbnailImages.shared.image(
                libraryID: model.libraryID, itemID: item.id, data: data, points: nil)
        }
    }

    private func recipeRow(_ recipe: RepairRecipe) -> some View {
        let picked = pickedRecipeID == recipe.id
        return Button {
            pickedRecipeID = picked ? nil : recipe.id
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(recipe.name)
                        .font(Theme.ui(12.5, picked ? .semibold : .regular))
                        .foregroundStyle(Theme.Text.primary)
                    // Re-encoding is labelled where it is offered: both
                    // are legitimate, only one should be reached for
                    // first.
                    Text(recipe.risk.displayName)
                        .font(Theme.ui(10))
                        .foregroundStyle(
                            recipe.risk == .lossy ? Theme.Status.orange : Theme.Status.green)
                        .padding(.vertical, 1)
                        .padding(.horizontal, 6)
                        .background(
                            RoundedRectangle(cornerRadius: Theme.Radius.chip)
                                .fill(recipe.risk == .lossy
                                    ? Theme.Status.warnBadgeFill : Theme.Status.goodBadgeFill))
                    Spacer(minLength: 0)
                    Text(recipe.estimate)
                        .font(Theme.ui(10.5))
                        .foregroundStyle(Theme.Text.meta)
                }
                if !recipe.notes.isEmpty {
                    Text(recipe.notes)
                        .font(Theme.ui(11))
                        .foregroundStyle(Theme.Text.tertiary)
                }
                Text(recipe.command(input: item.fileName, output: "repaired-\(item.fileName)"))
                    .font(Theme.mono(10))
                    .foregroundStyle(Theme.Text.meta)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: Theme.Radius.card)
                    .fill(picked ? Theme.Surface.selectedRow : Theme.Surface.raised)
                    .stroke(picked ? Theme.Accent.amber : Theme.Border.standard, lineWidth: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
