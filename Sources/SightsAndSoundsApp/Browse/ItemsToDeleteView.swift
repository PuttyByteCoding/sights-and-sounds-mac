import SwiftUI
import SightsAndSoundsKit

/// Everything marked `D` during a triage pass, waiting for one question:
/// are you done with it? Nothing leaves disk except from here.
struct ItemsToDeleteView: View {
    @Environment(BrowseModel.self) private var model

    @State private var deleteList: [MediaItem] = []
    @State private var ticks = DeleteListTicks()
    private var deleteTicked: Set<UUID> { ticks.ticked }
    @State private var reclaimable: Int64 = 0
    /// What deleting the TICKED files would free; `reclaimable` is the
    /// whole flagged set, which is the headline, not the button.
    private var reclaimableTicked: Int64 {
        ticks.reclaimableBytes(
            sizes: Dictionary(deleteList.map { ($0.id, $0.fileSize) }, uniquingKeysWith: { first, _ in first }))
    }
    @State private var errorText: String?
    /// The empty state is an answer only once the first read has landed.
    @State private var firstRead = FirstRead()
    @State private var deletedThisPass = 0
    @State private var confirmDelete = false
    @State private var isPurging = false
    /// Reloads race (two quick restores); only the newest may land, or an
    /// older list re-ticks what was just restored.
    @State private var reloadGeneration = 0
    /// Ticked videos whose segments are not saved yet — asked about in
    /// place of the ordinary confirmation.
    @State private var unsavedSegments: [LibraryDatabase.UnsavedSegments]?

    var body: some View {
        VStack(spacing: 0) {
            ReviewHeader(
                headline: headline, resolved: deletedThisPass, resolvedWord: "deleted",
                safety: "Files leave the library only when you delete them here, and go to the Trash.")
            deleteCentre
            footer
        }
        .frame(minWidth: 760, minHeight: 480)
        .background(Theme.Surface.content)
        .onAppear { reload() }
        // Marks and restores made anywhere else show here.
        .followsLibraryChanges(model, [.items]) { reload() }
    }

    private var headline: String {
        "\(deleteList.count) marked · \(ByteCountFormatter.string(fromByteCount: reclaimable, countStyle: .file)) reclaimable"
    }

    @ViewBuilder private var deleteCentre: some View {
        if !firstRead.landed {
            FirstReadPlaceholder()
        } else if firstRead.showsEmpty(deleteList.isEmpty) {
            ReviewEmpty(
                title: "Nothing marked for deletion",
                detail: "Press D during a triage pass, and the files land here.")
        } else {
            VStack(spacing: 0) {
                Text("Everything marked with D during triage. Nothing here has been touched yet.")
                    .font(Theme.ui(11.5))
                    .foregroundStyle(Theme.Text.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                HStack(spacing: 0) {
                    Color.clear.frame(width: 30)
                    Text("File").modifier(Theme.sectionLabel())
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text("Marked by").modifier(Theme.sectionLabel()).frame(width: 150, alignment: .leading)
                    Text("Size").modifier(Theme.sectionLabel()).frame(width: 84, alignment: .trailing)
                    Color.clear.frame(width: 108)
                }
                .padding(.horizontal, 14)
                .frame(height: 31)
                .background(Theme.Surface.toolbar)
                .overlay(alignment: .bottom) {
                    Rectangle().fill(Theme.Border.standard).frame(height: 1)
                }
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(deleteList) { item in
                            deleteRow(item)
                        }
                    }
                }
            }
        }
    }

    private func deleteRow(_ item: MediaItem) -> some View {
        HStack(spacing: 0) {
            Button {
                toggleDelete(item)
            } label: {
                RoundedRectangle(cornerRadius: Theme.Radius.chip)
                    .fill(deleteTicked.contains(item.id) ? Theme.Accent.amber : .clear)
                    .stroke(
                        deleteTicked.contains(item.id)
                            ? Theme.Accent.amber : Theme.Border.subtleButtonHover,
                        lineWidth: 1)
                    .frame(width: 13, height: 13)
            }
            .buttonStyle(.plain)
            // A drawn square says nothing to VoiceOver — on the one screen
            // where what is ticked gets deleted.
            .accessibilityLabel("Delete \(item.fileName)")
            .accessibilityValue(deleteTicked.contains(item.id) ? "ticked" : "not ticked")
            .accessibilityAddTraits(deleteTicked.contains(item.id) ? .isSelected : [])
            .frame(width: 30, alignment: .leading)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.fileName)
                    .font(Theme.ui(12.5))
                    .foregroundStyle(Theme.Text.primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(item.folderPath)
                    .font(Theme.mono(10))
                    .foregroundStyle(Theme.Text.meta)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(markedBy(item).components(separatedBy: " · ").first ?? "")
                .font(Theme.ui(11.5))
                .foregroundStyle(Theme.Text.quaternary)
                .frame(width: 150, alignment: .leading)
            Text(ByteCountFormatter.string(fromByteCount: item.fileSize, countStyle: .file))
                .font(Theme.mono(10.5))
                .foregroundStyle(Theme.Text.quaternary)
                .frame(width: 84, alignment: .trailing)
            Button("Restore") { restore(item) }
                .buttonStyle(SecondaryButtonStyle(compact: true))
                .frame(width: 108, alignment: .trailing)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
    }

    private func markedBy(_ item: MediaItem) -> String {
        let reason = item.relativePath.lowercased().hasPrefix("_todelete/")
            ? "staged" : "triage pass"
        return "\(reason) · \(ByteCountFormatter.string(fromByteCount: item.fileSize, countStyle: .file))"
    }

    // MARK: - Footer

    private var footer: some View {
        HStack(spacing: 12) {
            Text(deleteTicked.isEmpty
                ? "Nothing selected. Tick the files you want gone."
                : "Deleting moves the files to the Trash and removes their items from the library.")
                .font(Theme.ui(11.5))
                .foregroundStyle(Theme.Text.tertiary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer()
            StatusLine(errorText.map { .error($0) })
            Button("Restore selected") { restoreSelected() }
                .buttonStyle(SecondaryButtonStyle(compact: true))
                .disabled(deleteTicked.isEmpty)
            // The count and the bytes are the TICKED set's: what this
            // button does, not what the list holds.
            Button(isPurging
                ? "Deleting…"
                : "Delete \(deleteTicked.count) files · \(ByteCountFormatter.string(fromByteCount: reclaimableTicked, countStyle: .file))") {
                askBeforePurging()
            }
                .buttonStyle(DestructiveButtonStyle())
                .disabled(deleteTicked.isEmpty || isPurging)
                .unsavedSegmentsPrompt(
                    $unsavedSegments,
                    deletableCount: deleteTicked.count - (unsavedSegments?.count ?? 0),
                    saveSegments: { model.saveSegmentsAsFiles($0) },
                    deleteTheOthers: { purge() })
                // The same shape as Maintenance's purge: a short titled
                // question, the count and the bytes in the body, a
                // destructive button that carries its count, Cancel.
                .confirmationDialog(
                    "Delete \(deleteTicked.count) files?", isPresented: $confirmDelete
                ) {
                    Button("Delete \(deleteTicked.count) Files", role: .destructive) { purge() }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text("\(deleteTicked.count) files move to the Trash and their items leave the library · \(ByteCountFormatter.string(fromByteCount: reclaimableTicked, countStyle: .file)) reclaimed. On a volume that has no Trash they are deleted for good.")
                }
        }
        .reviewFooter()
    }

    // MARK: - Actions

    /// Unticking must actually unstage: `purgeDeleted` takes the ids it
    /// is given, but the FLAG is still the guard inside it, so a row that
    /// stays flagged and unticked would be a lie in the confirmation
    /// count if the view merely filtered.
    private func toggleDelete(_ item: MediaItem) {
        ticks.toggle(item.id)
    }

    /// A file move, so off the main actor like Restore Selected.
    private func restore(_ item: MediaItem) {
        let service = model.service, id = item.id
        ticks.untick(id)
        Task {
            do {
                let failures = try await service.setStaging(.toDelete, on: false, itemIDs: [id])
                if let first = failures.first { errorText = first.reason }
            } catch { errorText = "\(error)" }
            reload()
        }
    }

    /// A file move per item, so off the main actor; and a restore that
    /// could not happen says so instead of looking like it did.
    private func restoreSelected() {
        let service = model.service, ids = Array(deleteTicked)
        ticks.clear()
        Task {
            let failures: [String]
            do {
                failures = try await service.setStaging(.toDelete, on: false, itemIDs: ids).map(\.reason)
            } catch {
                failures = ["\(error)"]
            }
            if let first = failures.first {
                errorText = failures.count == 1
                    ? "Could not restore: \(first)"
                    : "\(failures.count) of \(ids.count) could not be restored. First: \(first)"
            }
            reload()
        }
    }

    /// A ticked video that still has unsaved segments changes the
    /// question: the user hears about the segments before anything is
    /// deleted, not afterwards in an outcome line.
    private func askBeforePurging() {
        let service = model.service, ids = Array(deleteTicked)
        Task {
            do {
                let unsaved = try await service.unsavedSegmentsOfMarked(itemIDs: ids)
                if unsaved.isEmpty { confirmDelete = true } else { unsavedSegments = unsaved }
            } catch { errorText = "\(error)" }
        }
    }

    /// Off the main actor: a purge moves a file per item, and a delete
    /// list on a sleeping or networked drive used to beachball the window
    /// for as long as that took.
    private func purge() {
        let service = model.service, ids = Array(deleteTicked)
        isPurging = true
        Task {
            let result: Result<LibraryDatabase.PurgeOutcome, any Error>
            do {
                result = .success(try await service.purgeMarked(itemIDs: ids))
            } catch {
                result = .failure(error)
            }
            isPurging = false
            finishPurge(result)
        }
    }

    private func finishPurge(_ result: Result<LibraryDatabase.PurgeOutcome, any Error>) {
        do {
            let outcome = try result.get()
            deletedThisPass += outcome.rowsDeleted
            var failures = outcome.fileFailures + outcome.rowFailures + outcome.keptForSegments
            let permanent = outcome.filesDeleted - outcome.filesTrashed
            if permanent > 0 {
                failures.append("\(permanent) deleted for good: their volume has no Trash")
            }
            errorText = failures.isEmpty ? nil : failures.joined(separator: "; ")
            ticks.clear()
            reload()
        } catch { errorText = "\(error)" }
    }

    /// The fetch runs off the main actor — the window's open used to
    /// block on it.
    private func reload() {
        let service = model.service
        reloadGeneration += 1
        let generation = reloadGeneration
        Task {
            do {
                let lists = try await service.reviewLists()
                guard generation == reloadGeneration else { return }
                firstRead.land()
                deleteList = lists.deleteList
                // A file arrives ticked — the list exists because you
                // already marked it — and keeps whatever you set after.
                ticks.listLoaded(deleteList.map(\.id))
                reclaimable = lists.reclaimableBytes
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

/// The destructive confirm — the only place red fills.
struct DestructiveButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(Theme.ui(Theme.TypeScale.body, .semibold))
            .foregroundStyle(isEnabled ? Theme.Status.destructiveText : Theme.Text.disabled)
            .padding(.vertical, 7)
            .padding(.horizontal, 17)
            .background(
                RoundedRectangle(cornerRadius: Theme.Radius.button)
                    .fill(isEnabled ? Theme.Status.destructiveFill : Theme.Surface.buttonDisabled))
            .opacity(configuration.isPressed ? 0.82 : 1)
            .contentShape(Rectangle())
    }
}
