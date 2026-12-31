import SwiftUI
import SightsAndSoundsKit

/// The cross-library background-tasks dashboard.
///
/// It groups by library because that is what the runner is: one
/// `JobRunner` per library, one job at a time each, three open libraries
/// meaning three queues that cannot race. The lane cards lift each
/// library's *currently running* job out of the chronological list so the
/// state of the machine reads at a glance; the table below stays one
/// stream across every library, which is how you answer "what happened at
/// 9:14".
///
/// Summaries and errors come straight from the job rows — the dashboard
/// states what happened, it never re-derives it.
struct BackgroundTasksView: View {
    @Environment(AppModel.self) private var app

    @State private var lanes: [Lane] = []
    @State private var selectedJob: JobRecord?
    @State private var filter: StateFilter = .all
    @State private var toast: String?
    /// With the details dragged wide the list keeps what tells the jobs
    /// apart; the library and the times are in the details.
    @State private var tableWidth: CGFloat = 0
    private var showsAllColumns: Bool { tableWidth == 0 || tableWidth >= 570 }
    /// The sweeps ledger is shut unless it was left open: it is a
    /// maintenance tool, and the lanes and table come first.
    @AppStorage("backgroundTasks.sweepsExpanded") private var sweepsExpanded = false

    struct Lane: Identifiable {
        let id: UUID
        let name: String
        var jobs: [JobRecord]
        var isPaused: Bool
        /// False for a library that did not answer this time. Its jobs
        /// are then the last it told of.
        var isAnswering = true
        var answeredAt: Date?

        /// How long a library may be late before its list is called old.
        static let patience: TimeInterval = 10

        func isSilent(at now: Date) -> Bool {
            guard !isAnswering else { return false }
            return answeredAt.map { now.timeIntervalSince($0) > Self.patience } ?? true
        }

        var running: JobRecord? { jobs.first { $0.state == .running } }
        var queued: Int { jobs.count { $0.state == .queued } }

        /// What the card's button does for the queue as it stands.
        enum Control {
            case pause, resume, start

            var title: String {
                switch self {
                case .pause: "Pause"
                case .resume: "Resume"
                case .start: "Start"
                }
            }

            var help: String {
                switch self {
                case .pause: "Hold this library's queue — the running job finishes its current item"
                case .resume: "Let this library's queue go again"
                case .start: "Run the jobs waiting in this library's queue"
                }
            }

            /// What it asks of the queue: to be held, or let go.
            var pauses: Bool { self == .pause }
        }

        /// Start is for jobs waiting on a queue that is not paused and
        /// runs nothing: those left when the app last quit. Opening a
        /// library does not start them by itself.
        var control: Control {
            if isPaused { return .resume }
            return running == nil && queued > 0 ? .start : .pause
        }
    }

    enum StateFilter: String, CaseIterable {
        case all, active, failed, finished

        var title: String {
            switch self {
            case .all: "All"
            case .active: "Active"
            case .failed: "Failed"
            case .finished: "Finished"
            }
        }

        func admits(_ job: JobRecord) -> Bool {
            switch self {
            case .all: true
            case .active: job.state == .queued || job.state == .running
            case .failed: job.state == .failed
            case .finished: job.state == .succeeded || job.state == .cancelled
            }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            // Toolbar, banner, lanes, then the sweeps ledger shut, then
            // the table: spec 06's order, with the sweeps where they do
            // not push the state of the machine below the fold.
            toolbar
            if app.tasksPaused { pausedBanner }
            if !lanes.isEmpty { laneCards }
            SweepPanel(isExpanded: $sweepsExpanded)
            SidePanelSplit(.jobDetails, side: .trailing) { inspector } rest: { table }
        }
        .frame(minWidth: 900, minHeight: 560)
        .defaultToolbarShowsLabels()
        .background(Theme.Surface.content)
        .overlay(alignment: .bottom) {
            if let toast {
                Text(toast)
                    .font(Theme.ui(12.5))
                    .foregroundStyle(Theme.Text.primary)
                    .padding(.vertical, 9)
                    .padding(.horizontal, 16)
                    .background(
                        RoundedRectangle(cornerRadius: Theme.Radius.button)
                            .fill(Theme.Surface.iconTile)
                            .stroke(Theme.Border.subtleButtonHover, lineWidth: 1))
                    .padding(.bottom, 24)
            }
        }
        .task {
            while !Task.isCancelled {
                await refresh()
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    // MARK: - Toolbar

    private var toolbar: some View {
        HStack(spacing: 10) {
            ThemeSegmentedControl(
                selection: $filter,
                options: StateFilter.allCases.map { ($0, $0.title) },
                emphasis: .neutral)
            Text(headline)
                .font(Theme.mono(11))
                .foregroundStyle(Theme.Text.quaternary)
            Spacer()
            Button("Clear finished") { clearFinished() }
                .buttonStyle(SecondaryButtonStyle(compact: true))
                .help("Removes succeeded and cancelled rows. Failed jobs stay until Clear failed.")
            Button("Clear failed") { clearFailed() }
                .buttonStyle(SecondaryButtonStyle(compact: true))
                .help("Removes every failed row and its error, in all the libraries listed. "
                    + "A job cleared here can no longer be retried from the list.")
            Button(app.tasksPaused ? "Resume all workers" : "Pause all workers") {
                let paused = !app.tasksPaused
                app.setTasksPaused(paused)
                show(paused
                    ? "Workers paused — running jobs finish their current item first"
                    : "Workers resumed")
            }
            .buttonStyle(SecondaryButtonStyle(compact: true))
            .help("Hold the queues — the running job finishes, nothing new starts")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .overlay(alignment: .bottom) {
            Rectangle().fill(Theme.Border.standard).frame(height: 1)
        }
    }

    private var headline: String {
        let jobs = lanes.flatMap(\.jobs)
        return "\(jobs.count { $0.state == .running }) running · "
            + "\(jobs.count { $0.state == .queued }) queued · "
            + "\(jobs.count { $0.state == .failed }) failed"
    }

    /// Paused must be VISIBLE state, not just a toggled button.
    private var pausedBanner: some View {
        HStack(spacing: 7) {
            Image(systemName: "pause.circle.fill")
                .foregroundStyle(Theme.Accent.amber)
            Text("Background tasks are paused — queued work waits, the running job finishes.")
                .font(Theme.ui(12))
                .foregroundStyle(Theme.Status.warnText)
            Spacer()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
        .background(Theme.Surface.selectedRow)
        .overlay(alignment: .bottom) {
            Rectangle().fill(Theme.Border.activeCard).frame(height: 1)
        }
    }

    // MARK: - Lanes

    private var laneCards: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                ForEach(lanes) { lane in
                    LaneCard(
                        lane: lane,
                        onPause: { paused in setLanePaused(lane, paused) })
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
        }
        .overlay(alignment: .bottom) {
            Rectangle().fill(Theme.Border.standard).frame(height: 1)
        }
    }

    // MARK: - Table

    private var visibleJobs: [(job: JobRecord, libraryID: UUID, library: String, rowID: String)] {
        lanes
            .flatMap { lane in lane.jobs.map { ($0, lane.id, lane.name) } }
            .filter { filter.admits($0.0) }
            .sorted { $0.0.createdAt > $1.0.createdAt }
            // By lane as well: a library open here and through another
            // Mac shows the same job in both lanes.
            .map { (job: $0.0, libraryID: $0.1, library: $0.2, rowID: "\($0.1)/\($0.0.id)") }
    }

    private var table: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                Color.clear.frame(width: 22)
                Text("Job").modifier(Theme.sectionLabel()).frame(maxWidth: .infinity, alignment: .leading)
                if showsAllColumns {
                    Text("Library").modifier(Theme.sectionLabel()).frame(width: 132, alignment: .leading)
                }
                Text("Progress").modifier(Theme.sectionLabel()).frame(width: 118, alignment: .leading)
                if showsAllColumns {
                    Text("Elapsed").modifier(Theme.sectionLabel()).frame(width: 92, alignment: .trailing)
                }
                Text("State").modifier(Theme.sectionLabel()).frame(width: 116, alignment: .leading)
            }
            .padding(.horizontal, 14)
            .frame(height: 31)
            .background(Theme.Surface.toolbar)
            .overlay(alignment: .bottom) {
                Rectangle().fill(Theme.Border.standard).frame(height: 1)
            }

            if visibleJobs.isEmpty {
                // An empty window is the healthy state, and should say so.
                VStack(spacing: 6) {
                    Text("Nothing here")
                        .font(Theme.ui(15, .semibold))
                        .foregroundStyle(Theme.Text.quaternary)
                    Text("Workers sleep until there is work. This is the normal state.")
                        .font(Theme.ui(12.5))
                        .foregroundStyle(Theme.Text.meta)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(visibleJobs, id: \.rowID) { entry in
                            JobRow(
                                job: entry.job,
                                library: entry.library,
                                selected: selectedJob?.id == entry.job.id,
                                showsAllColumns: showsAllColumns,
                                onSelect: { selectedJob = entry.job },
                                onCancel: { cancel(entry.job, in: entry.libraryID) })
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity)
        .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { tableWidth = $0 }
    }

    // MARK: - Inspector

    private var inspector: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let job = selectedJob.flatMap({ selected in
                visibleJobs.first { $0.job.id == selected.id }
            }) {
                JobInspector(
                    job: job.job,
                    library: job.library,
                    onAction: { action in perform(action, on: job.job, in: job.libraryID) })
            } else {
                Text("Select a job to see its timeline, payload and any error.")
                    .font(Theme.ui(12))
                    .foregroundStyle(Theme.Text.meta)
                    .multilineTextAlignment(.center)
                    .padding(20)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(Theme.Surface.raised)
    }

    // MARK: - Actions

    private func perform(_ action: JobAction, on job: JobRecord, in libraryID: UUID) {
        switch action {
        case .cancel:
            cancel(job, in: libraryID)
        case .runNext:
            // The runner is serialized: this changes what starts next,
            // never what stops.
            ask(libraryID, "Moved to the front of this library's queue") { try await $0.moveJobToFront(id: job.id) }
        case .retry, .runAgain:
            // Started, not waited for: the toast and the list waited for
            // the whole queue to empty.
            ask(libraryID, "Queued again") { try await $0.retryJob(id: job.id) }
        case .copyError:
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(job.error ?? "", forType: .string)
            show("Error copied")
        }
    }

    /// One thing asked of a library's queue, through its service — this
    /// Mac's runner, or the Mac's that holds the library. What it did is
    /// said only once it has been done.
    private func ask(
        _ libraryID: UUID, _ done: String,
        _ body: @escaping @Sendable (any LibraryService) async throws -> Void
    ) {
        Task {
            do {
                try await body(try app.service(for: libraryID))
                show(done)
            } catch {
                show("That did not work: \(error)")
            }
            await refresh()
        }
    }

    private func cancel(_ job: JobRecord, in libraryID: UUID) {
        ask(libraryID, job.state == .running ? "Cancelling after the current item" : "Removed from the queue") {
            try await $0.cancelJob(id: job.id)
        }
    }

    private func clearFinished() {
        clear("Finished jobs cleared from the list") { try await $0.clearFinishedJobs() }
    }

    private func clearFailed() {
        clear("Failed jobs cleared from the list") { try await $0.clearFailedJobs() }
    }

    private func clear(
        _ done: String, _ body: @escaping @Sendable (any LibraryService) async throws -> Void
    ) {
        Task {
            let refused = await Self.clear(lanes, service: { try app.service(for: $0) }, body)
            await refresh()
            show(refused.isEmpty ? done : "Could not clear the jobs of \(refused.formatted(.list(type: .and)))")
        }
    }

    /// Clears each library's rows, and returns the names of those that
    /// could not do it: one that does not answer stops none of the others.
    static func clear(
        _ lanes: [Lane], service: (UUID) throws -> any LibraryService,
        _ body: @Sendable (any LibraryService) async throws -> Void
    ) async -> [String] {
        var refused: [String] = []
        for lane in lanes {
            do {
                try await body(try service(lane.id))
            } catch {
                refused.append(lane.name)
            }
        }
        return refused
    }

    private func setLanePaused(_ lane: Lane, _ paused: Bool) {
        Task {
            do {
                try await app.service(for: lane.id).setQueuePaused(paused)
            } catch {
                show("That did not work: \(error)")
            }
            await refresh()
        }
    }

    private func show(_ message: String) {
        toast = message
        Task {
            try? await Task.sleep(for: .seconds(2.5))
            if toast == message { toast = nil }
        }
    }

    private func refresh() async {
        let answers = await Self.lanes(of: app)
        lanes = Self.keepingLastAnswers(answers, after: lanes, at: Date())
    }

    /// The new reading, with the last known list for a library that did
    /// not answer in time. Its lane and its rows used to empty and fill
    /// again with each late answer.
    static func keepingLastAnswers(_ new: [Lane], after old: [Lane], at now: Date) -> [Lane] {
        new.map { lane in
            var lane = lane
            if lane.isAnswering {
                lane.answeredAt = now
            } else if let last = old.first(where: { $0.id == lane.id }) {
                lane.jobs = last.jobs
                lane.isPaused = last.isPaused
                lane.answeredAt = last.answeredAt
            }
            return lane
        }
    }

    /// Lanes for the libraries something already opened, on this Mac or
    /// another. This polls once a second, so it never opens a handle,
    /// builds a runner or makes a connection itself: that used to wake
    /// every registered library on each tick, on the main actor —
    /// retrying a missing drive every second, and starting runners (and
    /// their queued work) for libraries nobody had opened. A closed
    /// library has no runner, so nothing of its is running; its history
    /// shows once it is opened.
    static func lanes(of app: AppModel) async -> [Lane] {
        await lanes(for: app.openLibraries(), tasksPaused: app.tasksPaused)
    }

    /// Each library is asked through its service, all at once, and
    /// given `limit` to answer. A Mac that is asleep takes ten seconds
    /// to be given up on, and every lane used to wait for it: now its
    /// lane says "not answering" and the others are on time. A question
    /// still unanswered is not asked again beside itself — the next
    /// reading waits on the same one.
    /// `asking` is how a library is asked; tests hold one at a gate.
    static func lanes(
        for open: [AppModel.OpenLibrary], tasksPaused: Bool, answerWithin limit: Duration = .seconds(2),
        asking: @escaping @Sendable (any LibraryService) async -> JobLane? = { try? await $0.jobLane(limit: 40) }
    ) async -> [Lane] {
        let asks = open.map { library -> Task<JobLane?, Never> in
            if let unanswered = laneAsks[library.id] { return unanswered }
            let service = library.service
            // Off the main actor: a window busy drawing must not be what
            // makes a library look as if it were not answering.
            let ask = Task.detached { await asking(service) }
            laneAsks[library.id] = ask
            Task {
                _ = await ask.value
                if laneAsks[library.id] == ask { laneAsks[library.id] = nil }
            }
            return ask
        }
        let answers = await withTaskGroup(of: (Int, JobLane?).self) { group -> [Int: JobLane] in
            for (index, ask) in asks.enumerated() {
                group.addTask { (index, await FirstAnswer.of(ask, within: limit)) }
            }
            var answered: [Int: JobLane] = [:]
            for await (index, lane) in group { answered[index] = lane }
            return answered
        }
        return open.enumerated().map { index, library in
            guard let lane = answers[index] else {
                return Lane(id: library.id, name: library.name, jobs: [], isPaused: false, isAnswering: false)
            }
            // No runner yet: the queue would start as the app's switch says.
            return Lane(id: library.id, name: library.name, jobs: lane.jobs, isPaused: lane.isPaused ?? tasksPaused)
        }
    }

    /// The question each library is still being asked.
    private static var laneAsks: [UUID: Task<JobLane?, Never>] = [:]
}

/// What a task answers, or nil if it has not by the time allowed. The
/// task is left to finish: its answer is for whoever asks next.
enum FirstAnswer {
    static func of<T: Sendable>(_ ask: Task<T?, Never>, within limit: Duration) async -> T? {
        let once = Once<T?>()
        return await withCheckedContinuation { continuation in
            once.hold(continuation)
            Task { once.resume(await ask.value) }
            Task {
                try? await Task.sleep(for: limit)
                once.resume(nil)
            }
        }
    }

    private final class Once<Value: Sendable>: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<Value, Never>?

        func hold(_ continuation: CheckedContinuation<Value, Never>) {
            lock.withLock { self.continuation = continuation }
        }

        func resume(_ value: Value) {
            let waiting = lock.withLock { () -> CheckedContinuation<Value, Never>? in
                defer { continuation = nil }
                return continuation
            }
            waiting?.resume(returning: value)
        }
    }
}

enum JobAction { case cancel, runNext, retry, runAgain, copyError }

/// One library's lane: what its queue holds, and what it is running.
///
/// Queue depth and "is something running" are two facts — a lane with a
/// live job must never read `idle` because its queue is empty.
private struct LaneCard: View {
    let lane: BackgroundTasksView.Lane
    let onPause: (Bool) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 8) {
                Circle()
                    .fill(dotColor)
                    .frame(width: 7, height: 7)
                Text(lane.name)
                    .font(Theme.ui(12.5, .semibold))
                    .foregroundStyle(Theme.Text.primary)
                Text(lane.queued == 0 ? "no queue" : "\(lane.queued) queued")
                    .font(Theme.mono(10))
                    .foregroundStyle(Theme.Text.meta)
                Spacer(minLength: 12)
                Button(lane.control.title) { onPause(lane.control.pauses) }
                    .buttonStyle(SecondaryButtonStyle(compact: true))
                    .help(lane.control.help)
            }
            if let running = lane.running {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(JobNames.displayName(running.kind))
                            .font(Theme.ui(12))
                            .foregroundStyle(Theme.Text.secondary)
                        Text(running.kind)
                            .font(Theme.mono(10))
                            .foregroundStyle(Theme.Text.meta)
                    }
                    ThemeProgressBar.determinate(
                        running.progressCurrent, of: running.progressTotal ?? 0,
                        running: !lane.isPaused)
                    Text(progressText(running))
                        .font(Theme.mono(10))
                        .foregroundStyle(Theme.Text.meta)
                }
            } else {
                Text(idleText)
                    .font(Theme.ui(11.5))
                    .foregroundStyle(Theme.Text.meta)
            }
            if lane.isSilent(at: Date()) {
                Text(silence)
                    .font(Theme.ui(11))
                    .foregroundStyle(Theme.Status.warnText)
            }
        }
        .padding(11)
        .frame(width: 320, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: Theme.Radius.card)
                .fill(Theme.Surface.raised)
                .stroke(
                    lane.running != nil ? Theme.Border.activeCard : Theme.Border.standard,
                    lineWidth: 1))
    }

    private var idleText: String {
        switch lane.control {
        case .resume: "paused · waiting for work"
        case .start: "not started · press Start to run the queue"
        case .pause: "no job running"
        }
    }

    private var silence: String {
        guard let at = lane.answeredAt else { return "Not answering" }
        return "Not answering · as it was at \(at.formatted(date: .omitted, time: .standard))"
    }

    private var dotColor: Color {
        if lane.isPaused { return Theme.Text.disabled }
        if lane.running != nil { return Theme.Accent.amber }
        return Theme.Border.raised
    }

    private func progressText(_ job: JobRecord) -> String {
        guard let total = job.progressTotal, total > 0 else { return "working…" }
        let percent = Int(Double(job.progressCurrent) / Double(total) * 100)
        return "\(job.progressCurrent) of \(total) · \(percent)%"
    }
}

private struct JobRow: View {
    let job: JobRecord
    let library: String
    let selected: Bool
    let showsAllColumns: Bool
    let onSelect: () -> Void
    let onCancel: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            // Colour by FAMILY here; the state pill carries the status
            // hue. Two encodings of the same fact in one row is the
            // mistake; two different facts is not.
            Circle()
                .fill(JobNames.familyColor(job.kind))
                .frame(width: 7, height: 7)
                .frame(width: 22, alignment: .leading)
            VStack(alignment: .leading, spacing: 2) {
                Text(JobNames.displayName(job.kind))
                    .font(Theme.ui(12.5))
                    .foregroundStyle(Theme.Text.primary)
                if let summary = job.summary {
                    Text(summary)
                        .font(Theme.ui(10.5))
                        .foregroundStyle(Theme.Text.meta)
                        .lineLimit(1)
                } else if let error = job.error {
                    Text(error)
                        .font(Theme.ui(10.5))
                        .foregroundStyle(Theme.Status.red)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if showsAllColumns {
                Text(library)
                    .font(Theme.ui(11.5))
                    .foregroundStyle(Theme.Text.quaternary)
                    .lineLimit(1)
                    .frame(width: 132, alignment: .leading)
            }
            Group {
                if job.state == .running, let total = job.progressTotal, total > 0 {
                    // The bar and the count: a bar alone says "some",
                    // and the row beneath it, finished, says a number.
                    HStack(spacing: 6) {
                        ThemeProgressBar.determinate(job.progressCurrent, of: total, running: true)
                        Text("\(job.progressCurrent) of \(total)")
                            .font(Theme.mono(10))
                            .foregroundStyle(Theme.Text.disabled)
                            .fixedSize()
                    }
                } else if job.state == .running {
                    ThemeProgressBar.indeterminate(running: true)
                } else if let total = job.progressTotal, total > 0 {
                    Text("\(job.progressCurrent) of \(total)")
                        .font(Theme.mono(10))
                        .foregroundStyle(Theme.Text.meta)
                } else {
                    Text("—")
                        .font(Theme.mono(10))
                        .foregroundStyle(Theme.Text.zeroCount)
                }
            }
            .frame(width: 118, alignment: .leading)
            if showsAllColumns {
                Text(elapsed)
                    .font(Theme.mono(10))
                    .foregroundStyle(Theme.Text.meta)
                    .frame(width: 92, alignment: .trailing)
            }
            HStack(spacing: 6) {
                StatePill(state: job.state)
                if job.state == .queued || job.state == .running {
                    // Irreversible, so it gets a real target — the word
                    // alone was a ~12pt one.
                    IconButton("Cancel \(JobNames.displayName(job.kind))", action: onCancel) {
                        Text("Cancel")
                            .font(Theme.ui(10.5))
                            .foregroundStyle(Theme.Text.quaternary)
                    }
                }
                Spacer(minLength: 0)
            }
            .frame(width: 116, alignment: .leading)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
        .background(selected ? Theme.Surface.selectedSegment : .clear)
        .overlay(alignment: .leading) {
            if selected {
                Rectangle().fill(Theme.Accent.amber)
                    .frame(width: Theme.Border.selectionInsetWidth)
            }
        }
        .contentShape(Rectangle())
        .onTapAsButton(perform: onSelect)
    }

    /// Derived from the clock, never a ticking counter — three separate
    /// timer bugs in this project came from counters that died on a
    /// remount or rewound on a pause.
    private var elapsed: String {
        guard let started = job.startedAt else { return "—" }
        let end = job.finishedAt ?? Date()
        let seconds = Int(end.timeIntervalSince(started))
        let m = seconds / 60, s = seconds % 60
        return m > 0 ? "\(m)m \(s)s" : "\(s)s"
    }
}

private struct StatePill: View {
    let state: JobState

    var body: some View {
        Text(label)
            .font(Theme.ui(10, .bold))
            .foregroundStyle(color)
            .padding(.vertical, 1.5)
            .padding(.horizontal, 6)
            .background(
                RoundedRectangle(cornerRadius: Theme.Radius.chip).fill(color.opacity(0.15)))
    }

    private var label: String {
        switch state {
        case .queued: "QUEUED"
        case .running: "RUNNING"
        case .succeeded: "DONE"
        case .failed: "FAILED"
        case .cancelled: "CANCELLED"
        }
    }

    private var color: Color {
        switch state {
        case .queued: Theme.Text.quaternary
        case .running: Theme.Accent.amber
        case .succeeded: Theme.Status.green
        case .failed: Theme.Status.red
        case .cancelled: Theme.Text.meta
        }
    }
}

/// Everything the row could not fit: the raw kind you grep the log for,
/// the full error rather than its one-line truncation, the timeline, and
/// the payload. Retry becomes a decision instead of a guess.
private struct JobInspector: View {
    let job: JobRecord
    let library: String
    let onAction: (JobAction) -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(JobNames.displayName(job.kind))
                        .font(Theme.ui(Theme.TypeScale.dialogTitle, .semibold))
                        .foregroundStyle(Theme.Text.primary)
                    Text(job.kind)
                        .font(Theme.mono(10))
                        .foregroundStyle(Theme.Text.meta)
                        .textSelection(.enabled)
                    Text(library)
                        .font(Theme.ui(11.5))
                        .foregroundStyle(Theme.Text.quaternary)
                }

                if job.state == .running {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("Progress").modifier(Theme.sectionLabel())
                        ThemeProgressBar.determinate(
                            job.progressCurrent, of: job.progressTotal ?? 0, running: true)
                        Text(progressText)
                            .font(Theme.mono(10))
                            .foregroundStyle(Theme.Text.quaternary)
                    }
                }

                if let summary = job.summary {
                    block(title: "Outcome", body: summary, tint: Theme.Text.secondary)
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text("Timeline").modifier(Theme.sectionLabel())
                    timelineRow("created", job.createdAt)
                    timelineRow("started", job.startedAt)
                    timelineRow("finished", job.finishedAt)
                }

                if let error = job.error {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Error").modifier(Theme.sectionLabel(Theme.Status.red))
                        Text(error)
                            .font(Theme.mono(10.5))
                            .foregroundStyle(Theme.Status.redBright)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(9)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(
                                RoundedRectangle(cornerRadius: Theme.Radius.control)
                                    .fill(Theme.Surface.well)
                                    .stroke(Theme.Status.red.opacity(0.35), lineWidth: 1))
                    }
                }

                if let payload = job.payload, let text = String(data: payload, encoding: .utf8) {
                    block(title: "Payload", body: text, tint: Theme.Text.quaternary)
                }

                VStack(spacing: 6) {
                    ForEach(Self.actions, id: \.self) { action in
                        Button(label(for: action)) { onAction(action) }
                            .buttonStyle(SecondaryButtonStyle(compact: true))
                            .frame(maxWidth: .infinity)
                            .disabled(!available(action))
                            .help(requirement(for: action))
                    }
                }
            }
            .padding(14)
        }
    }

    /// Every action, always — greyed when the job's state rules it out,
    /// with the tooltip saying which state it wants. Hiding them made the
    /// inspector's foot a different height per row and left no way to
    /// learn what a queued job could have had done to it.
    static let actions: [JobAction] = [.runNext, .cancel, .retry, .runAgain, .copyError]

    private func available(_ action: JobAction) -> Bool {
        switch action {
        case .cancel: job.state == .running || job.state == .queued
        case .runNext: job.state == .queued
        case .copyError: job.state == .failed || job.state == .cancelled
        case .retry: (job.state == .failed || job.state == .cancelled) && JobCatalog.knows(job.kind)
        case .runAgain: job.state == .succeeded && JobCatalog.knows(job.kind)
        }
    }

    private func requirement(for action: JobAction) -> String {
        if action == .retry || action == .runAgain, !JobCatalog.knows(job.kind) {
            return "The app no longer does this kind of job"
        }
        return switch action {
        case .cancel: "Only a running or queued job can be cancelled"
        case .runNext: "Only a queued job can be run next"
        case .retry: "Only a failed or cancelled job can be retried"
        case .runAgain: "Only a finished job can be run again"
        case .copyError: "Only a failed or cancelled job has an error to copy"
        }
    }

    private func label(for action: JobAction) -> String {
        switch action {
        case .cancel: job.state == .running ? "Cancel job" : "Remove from queue"
        case .runNext: "Run next"
        case .retry: "Retry"
        case .runAgain: "Run again"
        case .copyError: "Copy error"
        }
    }

    /// The same words the lane card uses for the same job.
    private var progressText: String {
        guard let total = job.progressTotal, total > 0 else { return "working…" }
        let percent = Int(Double(job.progressCurrent) / Double(total) * 100)
        return "\(job.progressCurrent) of \(total) · \(percent)%"
    }

    private func timelineRow(_ label: String, _ date: Date?) -> some View {
        HStack {
            Text(label)
                .font(Theme.ui(11))
                .foregroundStyle(Theme.Text.meta)
            Spacer()
            Text(date?.formatted(date: .abbreviated, time: .standard) ?? "—")
                .font(Theme.mono(10))
                .foregroundStyle(Theme.Text.quaternary)
        }
    }

    private func block(title: String, body text: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).modifier(Theme.sectionLabel())
            Text(text)
                .font(Theme.mono(10.5))
                .foregroundStyle(tint)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .padding(9)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: Theme.Radius.control)
                        .fill(Theme.Surface.well)
                        .stroke(Theme.Border.standard, lineWidth: 1))
        }
    }
}

/// The app's ONLY source of job labels — the tasks window, import
/// history, and any toast that names a job all read this. A second
/// mapping is how two windows come to call the same job different things.
enum JobNames {
    static func displayName(_ kind: String) -> String {
        switch kind {
        case ImportJob.kind: "Import"
        case ContentHashJob.kind: "Content hashing"
        case ThumbnailBatchJob.kind: "Thumbnail generation"
        case ClipExportJob.kind: "Clip export"
        case RemuxJob.kind: "Remux"
        case EncodeJob.kind: "Encode"
        case BlockRemovalJob.kind: "Block removal"
        case OcrJob.kind: "Text scan (OCR)"
        case JoinJob.kind: "Join"
        case ReorganizeJob.kind: "Reorganize"
        case WritebackJob.kind: "Tag write-back"
        case RestoreTagsJob.kind: "Tag restore"
        case ValidationJob.kind: "Validation"
        case StorageTestJob.kind: "Storage speed test"
        case MediaSignalJob.kind: "File origin"
        case TextFileJob.kind: "Find text files"
        // Kinds the app no longer has, still in a library's history.
        case "duplicates.hashSweep", "duplicates.fingerprintSweep": "Duplicate check (removed)"
        case "fingerprints.capture": "Audio fingerprinting (removed)"
        default: kind
        }
    }

    /// The family a kind belongs to, from the prefix every `Job.kind`
    /// carries. Anything not named is an operation — the edits to media
    /// are the family that grows. The prefixes are the kinds' real ones:
    /// `hash` and `thumbnail` used to be listed here and never matched
    /// `contentHash.sweep` or `thumbnails.sweep`, so those drew as
    /// operations.
    static func family(_ kind: String) -> Theme.JobFamily {
        switch kind.split(separator: ".").first.map(String.init) ?? "" {
        case "import", "contentHash", "thumbnails", "mediaSignal", "tagAnalysis", "textFiles": .ingest
        case "writeback": .writeback
        case "validation", "storage": .validation
        default: .operations
        }
    }

    /// Colour by family; the palette lives with the other tokens.
    static func familyColor(_ kind: String) -> Color {
        family(kind).color
    }
}
