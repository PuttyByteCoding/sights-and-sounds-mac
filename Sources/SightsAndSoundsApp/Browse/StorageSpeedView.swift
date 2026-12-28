import SightsAndSoundsKit
import SwiftUI

/// How fast a source's storage is, now and before: a read test, a write
/// test, and a history whose notes say what else was going on.
struct StorageSpeedView: View {
    @Environment(BrowseModel.self) private var model
    @State private var speed: StorageSpeed
    @State private var sourceID: UUID?
    @State private var stream = true
    @State private var copy = true
    @State private var note = ""
    /// The last run, so it can be let go of when the window closes.
    @State private var running: Task<Void, Never>?

    init(browse: BrowseModel) {
        _speed = State(initialValue: StorageSpeed(service: browse.service))
    }

    var body: some View {
        VStack(spacing: 0) {
            setup
            history
            footer
        }
        .frame(minWidth: 860, minHeight: 480)
        .background(Theme.Surface.content)
        .task { await speed.reload() }
        .onChange(of: model.sources, initial: true) {
            if sourceID == nil { sourceID = model.sources.first?.id }
        }
        .onDisappear { running?.cancel() }
    }

    // MARK: - The test

    private var setup: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 14) {
                Picker("Source", selection: $sourceID) {
                    ForEach(model.sources) { source in
                        Text(source.name).tag(Optional(source.id))
                    }
                }
                .frame(maxWidth: 280)
                kindToggle(.stream, $stream)
                kindToggle(.copy, $copy)
                Spacer()
                runButton
            }
            TextField("Note: what else is the server doing? You can change this later.", text: $note)
                .textFieldStyle(.roundedBorder)
                .font(Theme.ui(12))
            if let job = speed.job {
                HStack(spacing: 10) {
                    if let total = job.progressTotal, total > 0 {
                        ThemeProgressBar.determinate(job.progressCurrent, of: total, running: true)
                    } else {
                        ThemeProgressBar.indeterminate(running: true)
                    }
                    Text(StorageSpeed.progress(of: job))
                        .font(Theme.mono(11))
                        .foregroundStyle(Theme.Text.meta)
                }
            }
        }
        .padding(14)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.Border.standard).frame(height: 1) }
    }

    private func kindToggle(_ kind: StorageTest.Kind, _ isOn: Binding<Bool>) -> some View {
        Toggle(kind.title, isOn: isOn)
            .toggleStyle(.checkbox)
            .help(kind.explanation)
    }

    @ViewBuilder private var runButton: some View {
        if speed.isRunning {
            Button("Stop") { speed.stop() }
                .buttonStyle(SecondaryButtonStyle())
        } else {
            Button("Run Test") { start() }
                .buttonStyle(PrimaryButtonStyle())
                .disabled(sourceID == nil || !(stream || copy))
        }
    }

    private func start() {
        guard let sourceID else { return }
        var kinds: [StorageTest.Kind] = []
        if stream { kinds.append(.stream) }
        if copy { kinds.append(.copy) }
        let note = note
        running = Task { await speed.run(kinds, on: sourceID, note: note) }
    }

    // MARK: - History

    private var history: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                heading("When", width: 140)
                heading("Source", width: 150)
                heading("Test", width: 60)
                heading("Speed", width: 90, .trailing)
                heading("Usually", width: 80, .trailing)
                heading("First data", width: 80, .trailing)
                Text("Note").modifier(Theme.sectionLabel()).frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 14)
            .frame(height: 31)
            .background(Theme.Surface.toolbar)
            if speed.tests.isEmpty {
                Text(speed.hasRead ? "No tests yet." : "Reading…")
                    .font(Theme.ui(12.5))
                    .foregroundStyle(Theme.Text.meta)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(speed.tests) { test in
                            StorageTestRow(
                                test: test, usual: speed.usual(test.kind, of: test.sourceID),
                                onNote: { text in Task { await speed.setNote(text, of: test.id) } },
                                onDelete: { Task { await speed.delete(test.id) } })
                        }
                    }
                }
            }
        }
    }

    private func heading(_ text: String, width: CGFloat, _ alignment: Alignment = .leading) -> some View {
        Text(text).modifier(Theme.sectionLabel()).frame(width: width, alignment: alignment)
    }

    private var footer: some View {
        HStack(spacing: 12) {
            Text("1 MB is a million bytes. A test takes its turn in this library's queue, ahead of the sweeps.")
                .font(Theme.ui(11))
                .foregroundStyle(Theme.Text.meta)
            Spacer()
            StatusLine(speed.status)
        }
        .padding(.horizontal, 14)
        .frame(height: 48)
        .background(Theme.Surface.toolbar)
        .overlay(alignment: .top) { Rectangle().fill(Theme.Border.standard).frame(height: 1) }
    }
}

private struct StorageTestRow: View {
    let test: StorageTest
    let usual: Double?
    let onNote: (String) -> Void
    let onDelete: () -> Void

    @State private var note = ""
    @FocusState private var editing: Bool

    var body: some View {
        HStack(spacing: 12) {
            Text(test.testedAt.formatted(date: .abbreviated, time: .shortened))
                .frame(width: 140, alignment: .leading)
            Text(test.sourceName)
                .lineLimit(1)
                .frame(width: 150, alignment: .leading)
            Text(test.kind.title)
                .frame(width: 60, alignment: .leading)
            Text(speed(test.megabytesPerSecond))
                .foregroundStyle(Theme.Text.primary)
                .frame(width: 90, alignment: .trailing)
            Text(usual.map(speed) ?? "—")
                .foregroundStyle(Theme.Text.meta)
                .frame(width: 80, alignment: .trailing)
            Text("\(Int((test.firstByteSeconds * 1_000).rounded())) ms")
                .foregroundStyle(Theme.Text.meta)
                .frame(width: 80, alignment: .trailing)
            TextField("Add a note", text: $note)
                .textFieldStyle(.plain)
                .focused($editing)
                .onSubmit { onNote(note) }
                .frame(maxWidth: .infinity)
        }
        .font(Theme.ui(12))
        .foregroundStyle(Theme.Text.secondary)
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .onChange(of: test.note, initial: true) { note = test.note }
        // Clicking away keeps what was typed, as Return does; so does
        // closing the window.
        .onChange(of: editing) { if !editing { onNote(note) } }
        .onDisappear { if editing { onNote(note) } }
        .contextMenu { Button("Delete Test", role: .destructive, action: onDelete) }
    }

    private func speed(_ megabytes: Double) -> String {
        "\(megabytes.formatted(.number.precision(.fractionLength(megabytes < 10 ? 1 : 0)))) MB/s"
    }
}
