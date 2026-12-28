import SwiftUI
import SightsAndSoundsKit
import SightsAndSoundsRemote

/// Early app shell: the library registry and the new-library flow (name →
/// template → review → create). The browse workspace arrives in Phase 3.
@main
struct SightsAndSoundsApp: App {
    @State private var model = AppModel()
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    static let pickerWindowID = "picker"

    init() {
        // Before the first view draws, so nothing renders a frame in the
        // system face and reflows once Archivo arrives.
        Fonts.registerAll()

        // Tooltips: the macOS default initial delay (~1.5 s) makes every
        // `.help()` feel unresponsive. Shorter, but deliberately not
        // instant so tooltips don't flash while mousing across a toolbar.
        // Registered, not set — an explicit user default still wins.
        UserDefaults.standard.register(defaults: ["NSInitialToolTipDelay": 500])

        // ⌘V anywhere: title case without its spaces gets them back.
        PasteTitleCaseSplitter.shared.install()

        // Run as a REGULAR app even when launched as a bare executable
        // (`swift run`): without a bundle, macOS treats the process as
        // background — windows draw and clicks land, but keyboard focus
        // never arrives (it stays with Terminal). Harmless when launched
        // from a real .app bundle.
        NSApplication.shared.setActivationPolicy(.regular)
        DispatchQueue.main.async {
            NSApplication.shared.activate(ignoringOtherApps: true)
        }
    }

    var body: some Scene {
        // The picker is a DIALOG, not the app's root window (spec 01): it
        // appears at launch and from File ▸ Open Library…, and goes away
        // as soon as a library is chosen. A `Window`, not a `WindowGroup`
        // — there is only ever one, and choosing twice should return to
        // the one already up rather than stack a second.
        Window("Libraries", id: Self.pickerWindowID) {
            LibraryPickerView()
                .environment(model)
                .uiZoomed()
                .appWindowAppearance()
                .onAppear { appDelegate.model = model }
        }
        .windowResizability(.contentSize)
        .defaultPosition(.center)
        .commands {
            // Replacing, not after: SwiftUI's default New Window (⌘N)
            // targets the library window group with no library, which
            // can only open an empty window. Libraries open from here.
            CommandGroup(replacing: .newItem) {
                NewLibraryCommand()
                    .environment(model)
                OpenLibraryCommand()
                    .environment(model)
            }
            // The workspaces have a menu of their own rather than a
            // tail on View. They are all per-library and all open a
            // window, which is one job; View had been carrying four.
            CommandMenu("Library") {
                LibraryMenuCommands()
                    .environment(model)
            }
            // What is left of View: the palette and the zoom. Appended
            // to the toolbar group, not the sidebar group — this app has
            // no sidebar command, and asking for one made SwiftUI
            // materialise a stray Toggle Sidebar item in Help.
            CommandGroup(replacing: .toolbar) {
                ViewMenuCommands()
                    .environment(model)
            }
            // The windows that are not a library: they belong with the
            // other windows, not among the library workspaces.
            CommandGroup(before: .windowList) {
                AppWindowCommands()
            }
            // The search string (spec 17): three commands that act on the
            // focused window's item — playing, else singly selected —
            // from anywhere, a tag field included, because a menu
            // shortcut is read before any view's key handler.
            CommandMenu("Search") {
                SearchMenuCommands()
                    .environment(model)
            }
        }

        // One library per window — several can be open at once, each backed
        // by its own LibraryDatabase (locked decision 02).
        WindowGroup(id: "library", for: LibraryRef.ID.self) { $libraryID in
            if let libraryID {
                LibraryWindowView(libraryID: libraryID)
                    .environment(model)
                    .uiZoomed()
                    .appWindowAppearance()
                    // Restored windows can come up before the picker.
                    .onAppear { appDelegate.model = model }
                    // The picker's OPEN badge, its Bring Forward, and the
                    // summary cache all key off this.
                    .onAppear { model.libraryWindowAppeared(libraryID) }
                    .onDisappear { model.libraryWindowDisappeared(libraryID) }
                    .focusedSceneValue(\.openLibraryID, libraryID)
            }
        }

        // Auxiliary workspaces — Categories, Items to Delete, Move History,
        // Reorganize, Validation — one window per (library, surface).
        // Windows, not sheets: draggable, resizable, usable beside the
        // grid.
        WindowGroup(id: "aux", for: AuxWindowRequest.self) { $request in
            if let request {
                if model.remoteLibraries.ref(for: request.libraryID) != nil {
                    if request.kind.worksOnARemoteLibrary {
                        // These ask everything of the library's
                        // service, so they are the same for a library
                        // on another Mac.
                        AuxiliaryWindowView(request: request)
                            .environment(model)
                            .uiZoomed()
                            .appWindowAppearance()
                            .onAppear { model.remoteLibraries.windowOpened(request.libraryID) }
                            .onDisappear { model.remoteLibraries.windowClosed(request.libraryID) }
                    } else {
                        // None of the others has been moved onto the
                        // library's service yet, and there is no
                        // database here to give them.
                        NotAvailableRemotelyView(what: request.title ?? request.kind.title)
                            .uiZoomed()
                            .appWindowAppearance()
                    }
                } else {
                    AuxiliaryWindowView(request: request)
                        .environment(model)
                        .uiZoomed()
                        .appWindowAppearance()
                        // Holds the handle: Restore and Remove wait for it.
                        .onAppear { model.holdLibrary(request.libraryID) }
                        .onDisappear { model.releaseLibrary(request.libraryID) }
                }
            }
        }

        // Get Info for one library — facts, coverage, jump-offs.
        WindowGroup(id: "properties", for: LibraryRef.ID.self) { $libraryID in
            if let libraryID {
                if model.remoteLibraries.ref(for: libraryID) != nil {
                    // Asked of the other Mac. Its connection is the
                    // library window's, kept while either is open.
                    LibraryPropertiesView(libraryID: libraryID)
                        .environment(model)
                        .uiZoomed()
                        .appWindowAppearance()
                        .onAppear { model.remoteLibraries.windowOpened(libraryID) }
                        .onDisappear { model.remoteLibraries.windowClosed(libraryID) }
                } else {
                    LibraryPropertiesView(libraryID: libraryID)
                        .environment(model)
                        .uiZoomed()
                        .appWindowAppearance()
                        // Holds the handle: Restore and Remove wait for it.
                        .onAppear { model.holdLibrary(libraryID) }
                        .onDisappear { model.releaseLibrary(libraryID) }
                }
            }
        }

        // One dashboard across every library (workers run once and
        // service them all).
        Window("Background Tasks", id: "tasks") {
            BackgroundTasksView()
                .environment(model)
                .uiZoomed()
                .appWindowAppearance()
        }

        Window(Destination.log.title, id: "log") {
            LogView()
                .uiZoomed()
                .appWindowAppearance()
        }

        Settings {
            SettingsView()
                .environment(model)
        }
        // Minimums are a floor, not the size — without this the Settings
        // window tracks its content's ideal size and can't be resized.
        .windowResizability(.contentMinSize)
    }
}

/// App-level state: the registry store, opened once.
@Observable @MainActor
final class AppModel {
    let appDatabase: AppDatabase?
    var libraries: [LibraryRef] = []
    var loadError: String? {
        didSet {
            if let loadError { AppLog.shared.error("app", loadError) }
        }
    }

    // MARK: - Tag Analysis sessions

    /// One per player that has opened a companion. Keyed by id because
    /// the companion's window request carries the id, not the object.
    private(set) var analysisSessions: [UUID: TagAnalysisSession] = [:]

    func registerAnalysisSession(_ session: TagAnalysisSession) {
        analysisSessions[session.id] = session
    }

    func analysisSession(for id: UUID) -> TagAnalysisSession? {
        analysisSessions[id]
    }

    /// Drop a session both sides have closed. Called by whichever side
    /// closes last; harmless when the other is still up.
    func releaseAnalysisSessionIfFinished(_ id: UUID) {
        guard let session = analysisSessions[id], session.isFinished else { return }
        analysisSessions[id] = nil
    }

    init() {
        // Settings first: loading them is what points the log at its
        // file, so everything logged from here on reaches it.
        _ = AppSettingsStore.shared
        do {
            // A test that builds an AppModel gets a registry of its own,
            // not the list of this machine's real libraries.
            let dir = AppSettingsStore.isUnderTest
                ? AppSettingsStore.testScratch
                : try FileManager.default.url(
                    for: .applicationSupportDirectory, in: .userDomainMask,
                    appropriateFor: nil, create: true
                ).appendingPathComponent("SightsAndSounds", isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            appDatabase = try AppDatabase.open(at: dir.appendingPathComponent("App.sqlite"))
        } catch {
            appDatabase = nil
            loadError = "Could not open the app store: \(error)"
        }
        refresh()
        if let appDatabase {
            AppSettingsStore.shared.migrateLegacySkip(from: appDatabase)
        }
        Task { await remoteAccess.startIfLeftOn() }
    }

    // MARK: - Remote access

    /// Where the approved Macs, and the Macs this one is paired with,
    /// are kept.
    ///
    /// Under test it is a folder of this model's own. A test run makes
    /// many app models in one process, and with one folder between them
    /// a test that turned remote access on left it "on" for every model
    /// made after it: each began listening as it was made, on the same
    /// port, and whichever of them took a connection answered it.
    @ObservationIgnored
    let remoteAccessFolder: URL = AppSettingsStore.isUnderTest
        ? AppSettingsStore.testScratch.appendingPathComponent("RemoteAccess-\(UUID().uuidString)", isDirectory: true)
        : AppModel.supportDirectory().appendingPathComponent("RemoteAccess", isDirectory: true)

    /// This Mac's libraries, offered to the Macs it has approved.
    @ObservationIgnored
    private(set) lazy var remoteAccess = RemoteAccessModel(
        file: remoteAccessFolder.appendingPathComponent("approved-devices.json"),
        offer: RemoteAccessModel.Offer(
            hostName: { Host.current().localizedName ?? "This Mac" },
            libraries: { [weak self] in
                (self?.libraries ?? []).map { RemoteLibraryInfo(id: $0.id, name: $0.name) }
            },
            service: { [weak self] id in self?.serviceForAnotherMac(id) },
            turnedOff: { [weak self] in self?.remoteAccessTurnedOff() }),
        ask: { [weak self] question in
            await (self?.askAboutAMac ?? RemoteAccessModel.askWithAnAlert)(question)
        })

    /// How whoever is at this Mac is asked whether to let another in.
    /// An alert; a test answers for them.
    @ObservationIgnored
    var askAboutAMac: @MainActor (PairingAsk) async -> Bool = RemoteAccessModel.askWithAnAlert

    /// The libraries another Mac has been given, each with the one
    /// service all of that Mac's connections share.
    private var servedToOtherMacs: [UUID: any LibraryService] = [:]

    /// Whether another Mac has been given this library since remote
    /// access was last turned on.
    func isServedToOtherMacs(_ libraryID: UUID) -> Bool { servedToOtherMacs[libraryID] != nil }

    private func serviceForAnotherMac(_ libraryID: UUID) -> (any LibraryService)? {
        if let served = servedToOtherMacs[libraryID] { return served }
        guard let library = try? library(for: libraryID), let runner = try? runner(for: libraryID) else {
            return nil
        }
        let service = LocalLibraryService(library: library, runner: runner)
        servedToOtherMacs[libraryID] = service
        return service
    }

    private func remoteAccessTurnedOff() {
        servedToOtherMacs = [:]
    }

    /// The service for a library, by the id its windows go by: the
    /// other Mac's for a library held there, and one over this Mac's
    /// own file otherwise. For a window that is not part of a library
    /// window and so has no model to take one from.
    func service(for libraryID: UUID) throws -> any LibraryService {
        if let remote = remoteLibraries.service(for: libraryID) { return remote }
        return LocalLibraryService(library: try library(for: libraryID), runner: try runner(for: libraryID))
    }

    /// A library something has open, with a service to ask it through.
    struct OpenLibrary: Identifiable {
        let id: UUID
        let name: String
        let service: any LibraryService
        /// Held by another Mac.
        let isRemote: Bool
    }

    /// Every library something already has open, on this Mac or on
    /// another. For what looks across libraries on a timer — Background
    /// Tasks — so it opens no file, builds no runner and connects to
    /// nothing: a library on this Mac that has no runner yet gets a
    /// service that can read its jobs and start none. `withAWindow`
    /// keeps only the libraries with a window of their own.
    func openLibraries(withAWindow: Bool = false) -> [OpenLibrary] {
        var result: [OpenLibrary] = []
        for ref in libraries {
            guard let library = openHandles[ref.id], !withAWindow || openLibraryIDs.contains(ref.id)
            else { continue }
            let service = runners[ref.id].map { LocalLibraryService(library: library, runner: $0) }
                ?? LocalLibraryService(library: library)
            result.append(OpenLibrary(id: ref.id, name: ref.name, service: service, isRemote: false))
        }
        for open in remoteLibraries.openLibraries {
            result.append(OpenLibrary(
                id: open.ref.id, name: "\(open.ref.library.name) — \(open.ref.host.name)",
                service: open.service, isRemote: true))
        }
        return result
    }

    /// A library Settings can be pointed at.
    struct SettingsLibrary: Identifiable, Equatable {
        let id: UUID
        let name: String
    }

    /// The libraries Settings offers for what is kept per library: every
    /// one on this Mac, open or shut, and those on other Macs that have a
    /// window open — a Mac is not connected to just to list it.
    var librariesForSettings: [SettingsLibrary] {
        libraries.map { SettingsLibrary(id: $0.id, name: $0.name) }
            + remoteLibraries.openLibraries.map {
                SettingsLibrary(id: $0.ref.id, name: "\($0.ref.library.name) — \($0.ref.host.name)")
            }
    }

    /// The service for a library chosen in Settings. One on this Mac is
    /// opened if it was shut, and is given no runner: nothing in Settings
    /// starts work. One on another Mac is asked through the connection
    /// its window has.
    func settingsService(for libraryID: UUID) throws -> any LibraryService {
        if let open = remoteLibraries.openLibraries.first(where: { $0.ref.id == libraryID }) {
            return open.service
        }
        return LocalLibraryService(library: try library(for: libraryID))
    }

    // MARK: - Libraries on other Macs

    /// The Macs this one has been paired with, and their libraries.
    @ObservationIgnored
    private(set) lazy var remoteLibraries = RemoteLibrariesModel(
        file: remoteAccessFolder.appendingPathComponent("hosts.json"))

    /// Where the app keeps its own files; a folder of the run's own
    /// under test.
    static func supportDirectory() -> URL {
        if AppSettingsStore.isUnderTest { return AppSettingsStore.testScratch }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("SightsAndSounds", isDirectory: true)
    }

    func refresh() {
        guard let appDatabase else { return }
        do { libraries = try appDatabase.libraries() } catch {
            loadError = "Could not read libraries: \(error)"
        }
    }

    // MARK: - The library picker

    /// Which way the picker was reached. It decides three things: the
    /// title, whether cancel reads Quit, and whether the placement band
    /// appears — because only from the menu is there a window to replace.
    enum PickerContext { case launch, menu }

    var pickerContext: PickerContext = .launch
    /// Set by File ▸ New Library…, read and cleared by the picker,
    /// which owns the sheet. The menu item has no view of its own to
    /// raise it from.
    var startsNewLibrary = false
    /// The library whose window "This window" would close. Nil from
    /// launch, and nil from the menu when no library window has focus.
    var pickerOriginLibraryID: UUID?

    /// Libraries with a window on screen. Drives the `OPEN` badge, the
    /// Bring Forward primary, and the default selection landing on
    /// something you can actually open.
    private(set) var openLibraryIDs: Set<UUID> = []

    /// Offline source counts, for open libraries only. A shut library
    /// cannot be asked whether its drives are plugged in without opening
    /// it and stat-ing every root — the slow case the cached summary
    /// exists to avoid.
    private(set) var offlineSourceCounts: [UUID: Int] = [:]

    /// Windows other than the library window that hold a library's
    /// handle — Properties and the auxiliary windows, which stay open
    /// after the library window closes. Counted, since several can be
    /// open over one library.
    private var libraryHolds: [UUID: Int] = [:]

    func holdLibrary(_ libraryID: UUID) {
        libraryHolds[libraryID, default: 0] += 1
    }

    func releaseLibrary(_ libraryID: UUID) {
        guard let held = libraryHolds[libraryID] else { return }
        libraryHolds[libraryID] = held > 1 ? held - 1 : nil
    }

    func libraryWindowAppeared(_ libraryID: UUID) {
        remoteLibraries.windowOpened(libraryID)
        openLibraryIDs.insert(libraryID)
        refreshOfflineCount(for: libraryID)
    }

    func libraryWindowDisappeared(_ libraryID: UUID) {
        openLibraryIDs.remove(libraryID)
        offlineSourceCounts[libraryID] = nil
        // A window on another Mac's library: its connections go with
        // the last window on it.
        remoteLibraries.windowClosed(libraryID)
        // The one moment the counts are both current and free: the handle
        // is open and the user is done with it.
        cacheSummary(for: libraryID)
    }

    /// Snapshot a library's counts into the registry so the picker can
    /// show them without opening the file. Off the main actor — a
    /// `SUM(fileSize)` over a large library is not a main-thread read.
    ///
    /// The handle is deliberately left open: a job may still be running
    /// against it, and the runner is the owner of that lifetime.
    func cacheSummary(for libraryID: UUID) {
        guard let appDatabase, let library = try? library(for: libraryID) else { return }
        Task.detached(priority: .utility) {
            do {
                try appDatabase.cacheSummary(try library.summary(), for: libraryID)
            } catch {
                // Never surfaced: a stale row summary is a cosmetic loss,
                // and this runs as a window is going away.
                AppLog.shared.warning("app", "Could not cache the library summary: \(error)")
            }
            await MainActor.run { self.refresh() }
        }
    }

    /// Re-observe every open library's sources. Called when the picker
    /// appears — the badge has to be right at the moment it is read, and
    /// a drive can be unplugged while the dialog is not up.
    func refreshOpenLibraryStatus() {
        for id in openLibraryIDs { refreshOfflineCount(for: id) }
    }

    private func refreshOfflineCount(for libraryID: UUID) {
        guard let library = try? library(for: libraryID) else { return }
        Task.detached(priority: .utility) {
            let access: any FileAccess = LiveFileAccess()
            guard let sources = try? await library.read({ try Source.fetchAll($0) }) else { return }
            let offline = sources.filter { $0.enabled && !$0.isOnline(using: access) }.count
            await MainActor.run {
                // Only for a library still open: the window may have closed
                // while this was in flight, and a stale count would badge a
                // row the spec says cannot be badged.
                guard self.openLibraryIDs.contains(libraryID) else { return }
                self.offlineSourceCounts[libraryID] = offline
            }
        }
    }

    // One open handle per library, shared by every window and the player.
    private var openHandles: [UUID: LibraryDatabase] = [:]

    /// The library's handle if something already opened it — never opens
    /// one. For readers that must not wake a closed library (and its
    /// drive) just to look at it.
    func openLibrary(for id: UUID) -> LibraryDatabase? { openHandles[id] }

    func library(for id: UUID) throws -> LibraryDatabase {
        if let open = openHandles[id] { return open }
        guard !restoringIDs.contains(id) else { throw LibraryIsBeingRestored() }
        guard let ref = libraries.first(where: { $0.id == id }) else {
            throw CocoaError(.fileNoSuchFile)
        }
        let library = try LibraryDatabase.open(at: URL(fileURLWithPath: ref.filePath))
        openHandles[id] = library
        try? appDatabase?.touchLastOpened(id)
        // Settle any move the app was in the middle of when it last
        // stopped. Normally there are none and this is one small read; when
        // there are, it looks at the disk, so it stays off the main actor.
        Task.detached(priority: .utility) {
            do {
                try library.reconcileInterruptedMoves()
            } catch {
                AppLog.shared.error("moves", "could not settle interrupted moves: \(error)")
            }
        }
        return library
    }

    // ONE job runner per library, shared by windows and the dashboard —
    // cancellation only works against the runner that owns the job.
    private var runners: [UUID: JobRunner] = [:]

    /// Each library's imports, held here so that closing the Import
    /// window neither stops one nor loses the list.
    @ObservationIgnored private var importQueues: [UUID: ImportQueue] = [:]

    func importQueue(for libraryID: UUID) -> ImportQueue {
        if let queue = importQueues[libraryID] { return queue }
        let queue = ImportQueue { [weak self] in self?.signalMaintenance(for: libraryID) }
        importQueues[libraryID] = queue
        return queue
    }

    /// App-wide background-task pause, session-only. Runners created
    /// while paused start paused; resuming kicks each runner's drain so
    /// held queues empty without waiting for the next signal.
    private(set) var tasksPaused = false

    func setTasksPaused(_ paused: Bool) {
        tasksPaused = paused
        for runner in runners.values {
            Task {
                await runner.setPaused(paused)
                if !paused { _ = try? await runner.runPending() }
            }
        }
    }

    /// The library's runner if one exists — never creates one.
    func existingRunner(for libraryID: UUID) -> JobRunner? { runners[libraryID] }

    func runner(for libraryID: UUID) throws -> JobRunner {
        if let existing = runners[libraryID] { return existing }
        let runner = JobRunner(
            library: try library(for: libraryID),
            jobTypes: JobCatalog.all,
            paused: tasksPaused)
        runners[libraryID] = runner
        return runner
    }

    /// Jobs running now, across every library with a runner this session.
    /// A library without one cannot be running anything; a row it has left
    /// `running` from a crash is settled when a runner next starts.
    func runningJobCount() -> Int {
        runners.keys.reduce(0) { total, id in
            guard let open = openHandles[id] else { return total }
            // The read returns a plain Int, so `try?` adds exactly one
            // optional on every compiler: CI's older Swift flagged a
            // second `??` here as coalescing a non-optional.
            let running: Int? = try? open.writer.read { db -> Int in
                try Int.fetchOne(
                    db, sql: "SELECT COUNT(*) FROM job WHERE state = ?",
                    arguments: [JobState.running.rawValue]) ?? 0
            }
            return total + (running ?? 0)
        }
    }

    /// Why a library's file cannot be swapped or let go of right now.
    enum LibraryInUse: Error, CustomStringConvertible {
        case windowsOpen
        case jobRunning
        case usedByAnotherMac

        var description: String {
            switch self {
            case .windowsOpen: "close this library's windows first"
            case .jobRunning: "a background task is running on this library — let it finish or cancel it first"
            case .usedByAnotherMac:
                "another Mac has been using this library — turn off Remote Access in Settings first"
            }
        }
    }

    /// The handle is about to be closed under whoever holds it. A dialog
    /// asking nicely is not a guard: a window left open keeps a closed
    /// handle and every read after that fails, and a job mid-write is
    /// writing to a file that is about to be moved.
    private func ensureNotInUse(_ id: UUID) throws {
        guard !openLibraryIDs.contains(id), libraryHolds[id] == nil else {
            throw LibraryInUse.windowsOpen
        }
        // Another Mac may have a window on it, which this Mac cannot see
        // or close; what it can do is stop serving.
        guard servedToOtherMacs[id] == nil else { throw LibraryInUse.usedByAnotherMac }
        // No runner this session means nothing can be running; a row left
        // `running` by a crash is settled when a runner is next created
        // and must not block a restore until then.
        guard runners[id] != nil, let open = openHandles[id] else { return }
        let running = try open.writer.read { db in
            try Int.fetchOne(
                db, sql: "SELECT COUNT(*) FROM job WHERE state = ?",
                arguments: [JobState.running.rawValue]) ?? 0
        }
        guard running == 0 else { throw LibraryInUse.jobRunning }
    }

    /// Restore a library file from a backup: refuse while the library is
    /// in use, close the live handle, then let the kit verify the backup,
    /// archive the current file with its sidecars beside the backups
    /// (never destroyed) and copy the backup into place. Caches are
    /// dropped so the next open is fresh.
    ///
    /// The slow halves — reading the whole backup to verify it, and
    /// copying it into place — run off the main actor; they used to
    /// beachball the picker on a large library. While the copy runs the
    /// library is marked restoring, and nothing may open it.
    func restoreLibrary(id: UUID, from backupURL: URL) async throws {
        guard let ref = libraries.first(where: { $0.id == id }) else {
            throw CocoaError(.fileNoSuchFile)
        }
        _ = try await Task.detached(priority: .userInitiated) {
            try LibraryDatabase.verifyBackup(at: backupURL)
        }.value
        // Checked after the await, and nothing awaits between here and
        // the handle being dropped: the state it checks cannot change
        // under it.
        try ensureNotInUse(id)

        // Opened if it was not, so the close can fold the WAL into the
        // file that is about to be archived. A close that fails stops the
        // restore: swapping the file under a handle that is still open is
        // the thing this must never do. A closed library is opened bare,
        // not through `library(for:)`: that stamps it as last opened and
        // starts settling interrupted moves on a handle about to close.
        let handle = try openHandles[id]
            ?? LibraryDatabase.open(at: URL(fileURLWithPath: ref.filePath))
        try handle.close()
        runners[id] = nil
        openHandles[id] = nil

        restoringIDs.insert(id)
        defer { restoringIDs.remove(id) }
        let libraryURL = URL(fileURLWithPath: ref.filePath)
        let archive = LibraryDatabase.defaultBackupDirectory()
            .appendingPathComponent(ref.name, isDirectory: true)
        _ = try await Task.detached(priority: .userInitiated) {
            try LibraryDatabase.restore(backup: backupURL, over: libraryURL, archivingInto: archive)
        }.value
        refresh()
    }

    /// Libraries whose file is being replaced right now. `library(for:)`
    /// refuses them: a handle opened mid-copy would read half a file.
    private var restoringIDs: Set<UUID> = []

    struct LibraryIsBeingRestored: Error, CustomStringConvertible {
        var description: String { "this library is being restored from a backup — try again in a moment" }
    }

    /// Forget a library: close its open handle, drop its runner, delete
    /// the registry row. The library FILE on disk is untouched — Add
    /// Existing… re-registers it, reconciled by the library's own id.
    /// Refused while the library has windows open or a task running.
    func removeLibrary(id: UUID) {
        do {
            try ensureNotInUse(id)
            try openHandles[id]?.close()
        } catch {
            loadError = "Could not remove the library from the list: \(error)"
            return
        }
        runners[id] = nil
        importQueues[id] = nil
        openHandles[id] = nil
        do {
            try appDatabase?.unregister(id)
        } catch {
            loadError = "Could not remove the library from the list: \(error)"
        }
        refresh()
    }

    /// The signal: wake the library's workers. Sleeps-until-woken, never
    /// polls — imports finishing and volumes mounting call this. Work is
    /// decided from disk/db state inside the jobs; duplicate signals
    /// collapse via enqueueUnlessPending.
    func signalMaintenance(for libraryID: UUID) {
        Task {
            do {
                // The library's own workers, wherever it is: for one
                // another Mac holds they are that Mac's, and it is asked.
                try await service(for: libraryID).wakeWorkers()
                // Here the queue is waited for as well, so that one which
                // cannot be read is said.
                if remoteLibraries.ref(for: libraryID) == nil {
                    try await runner(for: libraryID).runPending()
                }
            } catch {
                loadError = "Maintenance failed: \(error)"
            }
        }
    }
}

/// The library window that has focus, published to the menu bar so File ▸
/// Open Library… knows which window "This window" would replace. A scene
/// value, not a window value: the command lives on the menu bar, which is
/// outside every window.
struct OpenLibraryFocusKey: FocusedValueKey {
    typealias Value = UUID
}

/// The focused window's BrowseModel, for the one menu command that needs
/// more than the library's identity: View ▸ Tag Analysis carries the
/// window's CURRENT listing — the queue — and the menu bar lives outside
/// every window.
struct BrowseModelFocusKey: FocusedValueKey {
    typealias Value = BrowseModel
}

/// The focused library window's "show the command palette" switch, so
/// View ▸ Command Palette… (⌃K) is a menu item anyone can find rather
/// than a shortcut you had to be told about.
struct CommandPaletteFocusKey: FocusedValueKey {
    typealias Value = Binding<Bool>
}

/// The focused grid's "show the view options" switch, for Library ▸ View
/// Options…. Nil while the window shows a player, which has no tiles.
struct ViewOptionsFocusKey: FocusedValueKey {
    typealias Value = Binding<Bool>
}

extension FocusedValues {
    var viewOptions: Binding<Bool>? {
        get { self[ViewOptionsFocusKey.self] }
        set { self[ViewOptionsFocusKey.self] = newValue }
    }

    var browseModel: BrowseModel? {
        get { self[BrowseModelFocusKey.self] }
        set { self[BrowseModelFocusKey.self] = newValue }
    }

    var commandPalette: Binding<Bool>? {
        get { self[CommandPaletteFocusKey.self] }
        set { self[CommandPaletteFocusKey.self] = newValue }
    }

    var openLibraryID: UUID? {
        get { self[OpenLibraryFocusKey.self] }
        set { self[OpenLibraryFocusKey.self] = newValue }
    }
}

/// File ▸ Open Library… — the second way into the picker.
///
/// It reads the focused library window so the dialog can name what "This
/// window" would close. With no library window focused there is nothing
/// to replace, so the placement band stays away and the dialog behaves as
/// it does at launch, apart from cancel still meaning cancel.
struct NewLibraryCommand: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("New Library…") {
            model.pickerContext = .menu
            model.refresh()
            model.startsNewLibrary = true
            openWindow(id: SightsAndSoundsApp.pickerWindowID)
        }
        .keyboardShortcut("n", modifiers: .command)
    }
}

struct OpenLibraryCommand: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    @FocusedValue(\.openLibraryID) private var focusedLibraryID

    var body: some View {
        Button("Open Library…") {
            model.pickerContext = .menu
            model.pickerOriginLibraryID = focusedLibraryID
            model.refresh()
            openWindow(id: SightsAndSoundsApp.pickerWindowID)
        }
        .keyboardShortcut("o", modifiers: .command)
    }
}

/// What the Library menu lists, in order, and the key each has with ⌥⌘.
/// A table, so a test can hold every destination to being in it once.
enum LibraryMenu {
    struct Entry {
        let destination: Destination
        var key: Character?
    }

    /// Groups, with a divider between each.
    static let groups: [[Entry]] = [
        [
            Entry(destination: .tagManager, key: "1"),
            Entry(destination: .importMedia, key: "2"),
            Entry(destination: .itemsToDelete, key: "3"),
            Entry(destination: .playbackIssues),
            Entry(destination: .organise, key: "4"),
            Entry(destination: .maintenance, key: "5"),
            Entry(destination: .storageSpeed),
            Entry(destination: .tagAnalysis, key: "6"),
            Entry(destination: .history, key: "7"),
        ],
        // ⌘I, the Mac's Get Info key, given where the menu is built. It
        // was ⌥⌘8, which macOS keeps for Accessibility Zoom on/off — it
        // never reached the app for anyone with that shortcut enabled.
        [Entry(destination: .libraryProperties)],
        [
            Entry(destination: .backgroundTasks, key: "9"),
            Entry(destination: .log, key: "0"),
        ],
    ]

    static var entries: [Entry] { groups.flatMap { $0 } }
}

/// The Library menu: every window the app opens over a library, the
/// grid's view options, and the app's own two windows. All but those two
/// are enabled only while a library window has focus — with no library
/// in front there is nothing coherent for them to open.
///
/// Operations is deliberately absent — it opens against a selection of
/// items (`AuxWindowRequest.itemIDs`), which a menu bar does not have.
///
/// Titles and icons come from `Destination`, the one table the toolbar
/// and the command palette read as well.
struct LibraryMenuCommands: View {
    @Environment(\.openWindow) private var openWindow
    @FocusedValue(\.openLibraryID) private var focusedLibraryID
    @FocusedValue(\.browseModel) private var focusedBrowse
    @FocusedBinding(\.viewOptions) private var viewOptions

    var body: some View {
        ForEach(LibraryMenu.groups.indices, id: \.self) { group in
            if group > 0 { Divider() }
            ForEach(LibraryMenu.groups[group], id: \.destination) { entry in
                item(entry)
            }
            if group == 1 {
                // ⌘J, as Finder's Show View Options. The grid's own: a
                // window showing a player has no tiles to set up.
                Button("View Options…", systemImage: "slider.horizontal.3") { viewOptions = true }
                    .keyboardShortcut("j", modifiers: .command)
                    .disabled(viewOptions == nil)
            }
        }
    }

    private func item(_ entry: LibraryMenu.Entry) -> some View {
        Button { open(entry.destination) } label: { entry.destination.label }
            .keyboardShortcut(shortcut(for: entry))
            .disabled(entry.destination.needsALibrary && focusedLibraryID == nil)
    }

    private func shortcut(for entry: LibraryMenu.Entry) -> KeyboardShortcut? {
        if entry.destination == .libraryProperties { return KeyboardShortcut("i", modifiers: .command) }
        return entry.key.map { KeyboardShortcut(KeyEquivalent($0), modifiers: [.command, .option]) }
    }

    private func open(_ destination: Destination) {
        switch destination {
        case .backgroundTasks: openWindow(id: "tasks")
        case .log: openWindow(id: "log")
        case .libraryProperties:
            if let focusedLibraryID { openWindow(id: "properties", value: focusedLibraryID) }
        case .tagAnalysis:
            // It follows a player: the focused window opens one first,
            // and that opens the companion.
            focusedBrowse?.openPlayerForAnalysis()
        default:
            guard let focusedLibraryID, let kind = destination.auxKind else { return }
            openWindow(id: "aux", value: Self.request(kind, libraryID: focusedLibraryID, browse: focusedBrowse))
        }
    }

    /// The same request the toolbar and the palette make, so the menu
    /// opens the same window on the same items: Organise and Maintenance
    /// act on "the filtered items", which only the focused grid knows.
    static func request(
        _ kind: AuxWindowRequest.Kind, libraryID: UUID, browse: BrowseModel?
    ) -> AuxWindowRequest {
        guard let browse, browse.libraryID == libraryID else {
            return AuxWindowRequest(libraryID: libraryID, kind: kind)
        }
        return browse.auxRequest(kind)
    }
}

/// What is left in View once the workspaces have their own menu: the
/// one field that reaches everything, and the zoom.
struct ViewMenuCommands: View {
    @FocusedBinding(\.commandPalette) private var commandPalette

    var body: some View {
        // ⌃K over the library window: one field reaching windows,
        // filters, tagging, operations and views. A menu shortcut is read
        // before any view's key handler, so it works from the grid, the
        // player and a tag field alike.
        Button("Command Palette…", systemImage: "magnifyingglass") { commandPalette = true }
            .keyboardShortcut("k", modifiers: .control)
            .disabled(commandPalette == nil)
        Divider()
        // ⌘= is the zoom-in key (the same physical key as +, unshifted —
        // the convention every browser follows).
        Button("Zoom In", systemImage: "plus.magnifyingglass") { UIZoom.shared.zoomIn() }
            .keyboardShortcut("=", modifiers: .command)
        Button("Zoom Out", systemImage: "minus.magnifyingglass") { UIZoom.shared.zoomOut() }
            .keyboardShortcut("-", modifiers: .command)
        Button("Actual Size", systemImage: "1.magnifyingglass") { UIZoom.shared.reset() }
            .keyboardShortcut("0", modifiers: .command)
    }
}

/// What the Window menu gets beside the windows the system lists there.
/// Background Tasks and the Log Viewer open from the Library menu.
struct AppWindowCommands: View {
    var body: some View {
        // Writes this app's own windows and menus to a folder: the
        // permission-free way to show someone helping remotely what the
        // app looks like, without handing them the whole screen.
        Button("Capture UI Snapshot", systemImage: "camera.viewfinder") {
            UISnapshot.captureAndReveal()
        }
        .keyboardShortcut("s", modifiers: [.control, .command])
        Divider()
    }
}

/// Identifies one item to play and the queue it plays inside: the
/// definition (so Refresh can run it again) and the ids the definition
/// produced at the moment of opening (so the player starts at once).
/// Setting one on a BrowseModel swaps that library window over to the
/// embedded player.
struct PlayerRequest: Hashable {
    var libraryID: UUID
    var itemID: UUID
    var definition: QueueDefinition
    var playlist: [UUID]

    init(libraryID: UUID, itemID: UUID, definition: QueueDefinition, playlist: [UUID]) {
        self.libraryID = libraryID
        self.itemID = itemID
        self.definition = definition
        self.playlist = playlist
    }

    /// A fixed set with a name — the compare pane, a selection.
    init(libraryID: UUID, itemID: UUID, playlist: [UUID], name: String) {
        self.init(
            libraryID: libraryID, itemID: itemID,
            definition: .explicit(ids: playlist, name: name), playlist: playlist)
    }
}

/// Builds a complete demo library — vocabulary, items, and tiny synthesized
/// media files — so every pipeline (thumbnails, waveforms, scrub previews,
/// playback, filters) runs on data that is fake by construction.
struct DemoLibraryButton: View {
    @Environment(AppModel.self) private var model
    /// Where "working…" is said. Inside the picker's More… menu the
    /// button is a menu item, and a menu that is closed cannot show
    /// progress — so the picker lends a binding and draws the label in
    /// its own row. Standing alone, the button says it itself.
    var busyText: Binding<String?>?
    var inMenu = false
    @State private var ownBusyText: String?

    private var busy: Binding<String?> { busyText ?? $ownBusyText }

    var body: some View {
        if inMenu {
            Button("Create Demo Library…", systemImage: "sparkles") { create() }
                .disabled(busy.wrappedValue != nil)
                .help("A fake concert collection with generated media files")
        } else if let text = busy.wrappedValue {
            LibraryGenerationLabel(text: text)
        } else {
            Button("Create Demo Library…") { create() }
                .buttonStyle(SecondaryButtonStyle(compact: true))
                .help("A fake concert collection with generated media files")
        }
    }

    private func create() {
        let panel = NSOpenPanel()
        panel.title = "Choose a folder for the demo library"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = "Create Here"
        guard panel.runModal() == .OK, let folder = panel.url else { return }

        busy.wrappedValue = "Generating demo library…"
        let appDatabase = model.appDatabase
        Task.detached(priority: .userInitiated) {
            var failure: String?
            do {
                let libraryURL = folder.appendingPathComponent("Demo Concerts.sqlite")
                let mediaRoot = folder.appendingPathComponent("Demo Media", isDirectory: true)
                try await DemoLibrarySeeder.makeLibrary(
                    at: libraryURL, mediaFolder: mediaRoot, registerIn: appDatabase
                ) { path, kind in
                    let fileURL = mediaRoot.appendingPathComponent(path)
                    // Variant from the path bytes: deterministic, no shared
                    // counter to capture.
                    let variant = Int(path.utf8.reduce(UInt64(0)) { $0 &+ UInt64($1) } % 8)
                    switch kind {
                    case .video:
                        try await DemoMediaFactory.writeVideo(to: fileURL, variant: variant)
                    case .audio:
                        try DemoMediaFactory.writeAudio(to: fileURL, variant: variant)
                    }
                    let size = try FileManager.default.attributesOfItem(atPath: fileURL.path)[.size]
                    return (size as? Int64) ?? 0
                }
            } catch {
                failure = "\(error)"
            }
            let message = failure
            await MainActor.run {
                busy.wrappedValue = nil
                if let message { model.loadError = "Demo library failed: \(message)" }
                model.refresh()
            }
        }
    }
}


/// A library of File Origin samples: short files made to order, each
/// showing one property the analysis reads, its truth in the notes.
/// What the sweep concludes about them can be set beside what they are.
struct SignalSamplesLibraryButton: View {
    @Environment(AppModel.self) private var model
    /// See `DemoLibraryButton.busyText`: lent by the picker when this is
    /// a menu item, so the progress reads while the menu is closed.
    var busyText: Binding<String?>?
    var inMenu = false
    @State private var ownBusyText: String?

    private var busy: Binding<String?> { busyText ?? $ownBusyText }

    var body: some View {
        if inMenu {
            Button("Create File Origin Samples…", systemImage: "waveform.path.ecg") { create() }
                .disabled(busy.wrappedValue != nil)
                .help("Short generated files, each showing one property File Origin reads (needs ffmpeg)")
        } else if let text = busy.wrappedValue {
            LibraryGenerationLabel(text: text)
        } else {
            Button("Create File Origin Samples…") { create() }
                .buttonStyle(SecondaryButtonStyle(compact: true))
                .help("Short generated files, each showing one property File Origin reads (needs ffmpeg)")
        }
    }

    private func create() {
        guard let ffmpeg = FfmpegTool.path() else {
            model.loadError = "File origin samples are made with ffmpeg. \(FfmpegTool.installHint)"
            return
        }
        let panel = NSOpenPanel()
        panel.title = "Choose a folder for the file origin samples"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = "Create Here"
        guard panel.runModal() == .OK, let folder = panel.url else { return }

        busy.wrappedValue = "Making file origin samples…"
        let appDatabase = model.appDatabase
        Task.detached(priority: .userInitiated) {
            var failure: String?
            do {
                // Registered inside, so a failed registration takes the file
                // away too rather than leaving one that blocks a retry.
                _ = try await SignalSamples.makeLibrary(
                    at: folder.appendingPathComponent("File Origin Samples.sqlite"),
                    mediaFolder: folder.appendingPathComponent("File Origin Samples", isDirectory: true),
                    ffmpeg: ffmpeg, registerIn: appDatabase
                ) { done, total in
                    Task { @MainActor in busy.wrappedValue = "Making file origin samples… \(done) of \(total)" }
                }
            } catch let error as LibraryCreationError {
                // The name is fixed here; only the folder can change.
                failure = "\(error) Choose another folder."
            } catch {
                failure = "\(error)"
            }
            let message = failure
            await MainActor.run {
                busy.wrappedValue = nil
                if let message { model.loadError = "File origin samples failed: \(message)" }
                model.refresh()
            }
        }
    }
}

/// Register a library file that already exists — a migrated library, a
/// restored backup, or a file from another machine. Verified to open and
/// migrate before it's registered; reconciliation by the library's own id
/// means re-adding is never a duplicate.
struct AddExistingLibraryButton: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Button("Add Existing…") { add() }
            .buttonStyle(SecondaryButtonStyle(compact: true))
            .help("Register a library file — e.g. one the migrator produced")
    }

    private func add() {
        let panel = NSOpenPanel()
        panel.title = "Add Existing Library"
        panel.allowedContentTypes = [.init(filenameExtension: "sqlite")].compactMap { $0 }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard let appDatabase = model.appDatabase else { return }
        Task {
            do {
                // Opening migrates the file to the current schema — on an
                // old or large library, a wait that used to be on the main
                // thread. A migrated/created library is already named; a
                // bare file gets its filename as identity.
                let library = try await Task.detached(priority: .userInitiated) {
                    let library = try LibraryDatabase.open(at: url)
                    try library.ensureInfo(name: url.deletingPathExtension().lastPathComponent)
                    return library
                }.value
                try appDatabase.register(library)
                // Registered; the app opens its own handle when a window
                // asks for one, so this one is not left open beside it.
                try? library.close()
                model.refresh()
            } catch {
                model.loadError = "Could not add library: \(error)"
            }
        }
    }
}

/// "Generating demo library…" beside a spinner, in the picker's button
/// row: the one line of progress a library being made has.
struct LibraryGenerationLabel: View {
    let text: String

    var body: some View {
        HStack(spacing: 6) {
            ProgressView().controlSize(.small)
            Text(text)
                .font(Theme.ui(Theme.TypeScale.secondary))
                .foregroundStyle(Theme.Text.tertiary)
                .lineLimit(1)
        }
    }
}

extension View {
    /// Every window but Settings is dark. The content paints fixed
    /// charcoal surfaces, while the title bar, menus, alerts, pickers and
    /// other native controls follow the window's appearance — so on a Mac
    /// in Light mode they came out light on dark. Settings keeps the
    /// system's appearance, like the rest of the system's settings.
    func appWindowAppearance() -> some View {
        preferredColorScheme(.dark)
    }
}
