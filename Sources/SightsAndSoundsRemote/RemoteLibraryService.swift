import Foundation
import SightsAndSoundsKit

/// A library another Mac holds, as the app's windows see any library.
///
/// Every operation is a request to the host, which carries it out on the
/// library it holds and answers with the result. Nothing of the library
/// is kept here.
public final class RemoteLibraryService: LibraryService, @unchecked Sendable {
    /// How the connection to the host stands.
    public enum State: Equatable, Sendable {
        case connecting
        case connected
        /// Lost, and being tried again. What was last wrong, in words.
        case reconnecting(String)
        /// The host will not have this Mac: not approved, or revoked, or
        /// a different version. Not tried again.
        case refused(String)
    }

    private let client: RemoteClient
    /// What this Mac's players play the library's items from.
    private let relay: MediaRelay
    private let lock = NSLock()
    private var currentState: State = .connecting
    private var stateWatchers: [UUID: AsyncStream<State>.Continuation] = [:]
    private var isClosed = false
    /// The connections change streams are waiting on.
    private var changeConnections: [UUID: FrameConnection] = [:]

    /// - Parameters:
    ///   - endpoint: where the host is, and who this Mac is to it.
    ///   - libraryID: which of the host's libraries.
    public convenience init(endpoint: RemoteEndpoint, libraryID: UUID) {
        self.init(client: RemoteClient(endpoint: endpoint, libraryID: libraryID))
    }

    init(client: RemoteClient) {
        self.client = client
        relay = MediaRelay { [client] itemID, offset, length in
            try await client.media(MediaRead(itemID: itemID, offset: offset, length: length))
        }
    }

    /// The host's name and the libraries it offers, asked on a connection
    /// of its own. For a list of hosts, before any library is opened.
    public static func welcome(from endpoint: RemoteEndpoint, timeout: Duration = .seconds(10)) async throws -> Welcome {
        let client = RemoteClient(endpoint: endpoint, libraryID: nil, connectTimeout: timeout)
        let (connection, welcome) = try await client.connect()
        await connection.close()
        return welcome
    }

    /// Let go of the host, there and then: nothing more is asked of it
    /// from here, the stream of changes ends, and every connection is
    /// closed.
    ///
    /// That it is closed is noted before this returns. The connections
    /// themselves are closed a moment later, and a request sent in that
    /// moment used to reach the host; now it is refused here first.
    public func close() {
        let following = lock.withLock { () -> [FrameConnection] in
            isClosed = true
            defer { changeConnections = [:] }
            return Array(changeConnections.values)
        }
        relay.stop()
        Task { [client] in
            for connection in following { await connection.close() }
            await client.close()
        }
    }

    private static let closed = RemoteError.unreachable("the connection to the other Mac was closed")

    /// Thrown from, before anything is sent: a closed service says so
    /// itself, and its state is left as it was — the host refused
    /// nothing and did not go away.
    private func checkOpen() throws {
        if lock.withLock({ isClosed }) { throw Self.closed }
    }

    /// Keep hold of a connection the change stream is waiting on, so
    /// that closing can end the wait. False when already closed.
    private func follow(_ connection: FrameConnection, as id: UUID) -> Bool {
        lock.withLock {
            guard !isClosed else { return false }
            changeConnections[id] = connection
            return true
        }
    }

    private func stopFollowing(_ id: UUID) {
        lock.withLock { changeConnections[id] = nil }
    }

    // MARK: - State

    public var state: State { lock.withLock { currentState } }

    /// The state now, and each change of it.
    public func states() -> AsyncStream<State> {
        AsyncStream { continuation in
            let id = UUID()
            let now = lock.withLock { () -> State in
                stateWatchers[id] = continuation
                return currentState
            }
            continuation.yield(now)
            continuation.onTermination = { [weak self] _ in
                self?.lock.withLock { self?.stateWatchers[id] = nil }
            }
        }
    }

    private func set(_ state: State) {
        let watchers = lock.withLock { () -> [AsyncStream<State>.Continuation] in
            guard currentState != state else { return [] }
            // Refused is the end of it: a later failure to connect does
            // not turn it back into "trying again".
            if case .refused = currentState, state != .connected { return [] }
            currentState = state
            return Array(stateWatchers.values)
        }
        for watcher in watchers { watcher.yield(state) }
    }

    private func note(_ error: any Error) {
        switch RemoteClient.remote(error) {
        case .refused(let refusal): set(.refused(refusal.message))
        case .unreachable(let why): set(.reconnecting(why))
        case .failed: set(.connected)  // the host answered: the connection is fine
        }
    }

    // MARK: - Asking

    private func ask<T: Decodable>(_ request: ServiceRequest) async throws -> T {
        try checkOpen()
        do {
            let json = try await client.send(request)
            set(.connected)
            return try RemoteProtocol.decode(T.self, from: json)
        } catch {
            note(error)
            throw RemoteClient.remote(error)
        }
    }

    private func tell(_ request: ServiceRequest) async throws {
        try checkOpen()
        do {
            _ = try await client.send(request)
            set(.connected)
        } catch {
            note(error)
            throw RemoteClient.remote(error)
        }
    }

    /// The host's answer names a file on the host, which means nothing
    /// here. What it says is that the host can reach the file; a player
    /// on this Mac is given the relay's address for it instead.
    private func here(_ playable: Playable) async -> Playable {
        guard let item = playable.item, let onTheHost = playable.url else {
            return Playable(item: playable.item, url: nil)
        }
        let url = try? await relay.url(for: item.id, fileExtension: onTheHost.pathExtension)
        return Playable(item: item, url: url)
    }

    /// Some of an item's file, straight from the host. What the relay
    /// reads with.
    public func fileBytes(itemID: UUID, offset: Int64, length: Int) async throws -> MediaBytes {
        try checkOpen()
        do {
            let bytes = try await client.media(MediaRead(itemID: itemID, offset: offset, length: length))
            set(.connected)
            return bytes
        } catch {
            note(error)
            throw RemoteClient.remote(error)
        }
    }

    // MARK: - LibraryService

    public var filesAreOnThisMac: Bool { false }

    /// The library's changes, as the host hears of them. The stream has a
    /// connection of its own. When that is lost it is made again, and the
    /// first thing said afterwards is that everything may have changed —
    /// whatever happened while nothing could be heard was not heard.
    public func changes() -> AsyncStream<LibraryChange> {
        AsyncStream { continuation in
            let following = Task { [weak self, client] in
                var delay: Duration = .milliseconds(500)
                var connectedBefore = false
                while !Task.isCancelled {
                    let following = UUID()
                    defer { self?.stopFollowing(following) }
                    do {
                        guard let service = self else { break }
                        try service.checkOpen()
                        let (connection, _) = try await client.connect()
                        defer { Task { await connection.close() } }
                        // Closed while it was connecting: the wait below
                        // would have nothing to end it.
                        guard service.follow(connection, as: following) else { break }
                        try await connection.send(Frame(kind: RemoteProtocol.Kind.subscribe))
                        self?.set(.connected)
                        delay = .milliseconds(500)
                        if connectedBefore {
                            continuation.yield(LibraryChange(domains: Set(LibraryChangeDomain.allCases)))
                        }
                        connectedBefore = true
                        while true {
                            let frame = try await connection.receive()
                            guard frame.kind == RemoteProtocol.Kind.change else { continue }
                            let names = try RemoteProtocol.decode([String].self, from: frame.payload)
                            let domains = Set(names.compactMap(LibraryChangeDomain.init(rawValue:)))
                            if !domains.isEmpty { continuation.yield(LibraryChange(domains: domains)) }
                        }
                    } catch {
                        // Closed from here, not lost: nothing to report
                        // and nothing to try again.
                        if Task.isCancelled || (try? self?.checkOpen()) == nil { break }
                        self?.note(error)
                        if case .refused = RemoteClient.remote(error) { break }
                        try? await Task.sleep(for: delay)
                        delay = min(delay * 2, .seconds(10))
                    }
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in following.cancel() }
        }
    }

    // BrowseReading

    public func sourceStates() async throws -> [SourceState] { try await ask(.sourceStates) }
    public func browseVocabulary() async throws -> BrowseVocabulary { try await ask(.browseVocabulary) }
    public func sidebarCounts(kinds: MediaKinds) async throws -> SidebarCounts {
        try await ask(.sidebarCounts(kinds: kinds))
    }

    public func savedFilters() async throws -> [SavedFilter] { try await ask(.savedFilters) }
    public func savedFilterCounts(kinds: MediaKinds) async throws -> [UUID: Int] {
        try await ask(.savedFilterCounts(kinds: kinds))
    }
    public func tileMenuFacts(snapshotsPerItem: Int) async throws -> TileMenuFacts {
        try await ask(.tileMenuFacts(snapshotsPerItem: snapshotsPerItem))
    }
    public func storedThumbnail(itemID: UUID) async throws -> Data? {
        try await ask(.storedThumbnail(itemID: itemID))
    }
    public func thumbnailQueueStatus() async throws -> ThumbnailQueueStatus? {
        try await ask(.thumbnailQueueStatus)
    }

    // BrowseListing

    public func listing(_ request: ListingRequest) async throws -> BrowseListingAnswer {
        try await ask(.listing(request))
    }

    // BrowseWriting

    public func renameSource(_ id: UUID, to name: String) async throws {
        try await tell(.renameSource(id: id, name: name))
    }
    public func setSourceEnabled(_ id: UUID, _ enabled: Bool) async throws {
        try await tell(.setSourceEnabled(id: id, enabled: enabled))
    }
    /// Not offered: a source is a folder on the host's disk. Refused
    /// here without being asked, and the host refuses it too.
    public func addSource(named name: String, rootPath: String) async throws -> Source {
        throw RemoteError.failed(
            ServiceRequest.addSource(name: name, rootPath: rootPath).refusalForAnotherMac
                ?? "A source is added on the Mac that holds the library.")
    }
    @discardableResult
    public func saveFilter(named name: String, _ filter: MediaFilter) async throws -> SavedFilter {
        try await ask(.saveFilter(name: name, filter: filter))
    }
    public func updateSavedFilter(_ id: UUID, to filter: MediaFilter) async throws {
        try await tell(.updateSavedFilter(id: id, filter: filter))
    }
    public func renameSavedFilter(_ id: UUID, to name: String) async throws {
        try await tell(.renameSavedFilter(id: id, name: name))
    }
    public func deleteSavedFilter(_ id: UUID) async throws {
        try await tell(.deleteSavedFilter(id: id))
    }
    public func assignTag(_ tagID: UUID, to itemIDs: [UUID]) async throws {
        try await tell(.assignTag(tagID: tagID, itemIDs: itemIDs))
    }
    public func removeTag(_ tagID: UUID, from itemIDs: [UUID]) async throws {
        try await tell(.removeTag(tagID: tagID, itemIDs: itemIDs))
    }
    public func setFavorite(_ itemIDs: [UUID], _ isFavorite: Bool) async throws {
        try await tell(.setFavorite(itemIDs: itemIDs, isFavorite: isFavorite))
    }
    public func setNeedsReview(_ itemIDs: [UUID], _ needsReview: Bool) async throws {
        try await tell(.setNeedsReview(itemIDs: itemIDs, needsReview: needsReview))
    }
    public func setStaging(
        _ folder: StagingFolder, on: Bool, itemIDs: [UUID]
    ) async throws -> [StagingFailure] {
        try await ask(.setStaging(folder: folder, on: on, itemIDs: itemIDs))
    }

    // JobRequesting

    @discardableResult
    public func run(_ request: JobRequest, wait: JobWait) async throws -> JobRecord? {
        try await ask(.run(request: request, wait: wait))
    }

    // PlayerReading

    public func playable(itemID: UUID) async throws -> Playable {
        await here(try await ask(.playable(itemID: itemID)))
    }
    public func opened(itemID: UUID) async throws -> OpenedItem {
        var opened: OpenedItem = try await ask(.opened(itemID: itemID))
        opened.playable = await here(opened.playable)
        return opened
    }
    public func itemTags(itemID: UUID) async throws -> [CategoryTags] { try await ask(.itemTags(itemID: itemID)) }
    public func tagging(itemID: UUID) async throws -> PlayerTagging { try await ask(.tagging(itemID: itemID)) }
    public func segments(parentID: UUID) async throws -> PlayerSegments {
        try await ask(.segments(parentID: parentID))
    }
    public func searchContext(itemID: UUID) async throws -> SearchContext {
        try await ask(.searchContext(itemID: itemID))
    }
    public func recentlyWatched(limit: Int) async throws -> [MediaItem] {
        try await ask(.recentlyWatched(limit: limit))
    }
    public func items(ids: [UUID]) async throws -> [MediaItem] { try await ask(.items(ids: ids)) }
    public func queueItems(_ definition: QueueDefinition) async throws -> [MediaItem] {
        try await ask(.queueItems(definition))
    }
    public func tagMembership(itemIDs: [UUID]) async throws -> [UUID: Set<UUID>] {
        try await ask(.tagMembership(itemIDs: itemIDs))
    }
    public func pendingTextScan(itemID: UUID) async throws -> UUID? {
        try await ask(.pendingTextScan(itemID: itemID))
    }
    public func textLines(itemID: UUID) async throws -> [OcrTextLine] {
        try await ask(.textLines(itemID: itemID))
    }

    // PlayerWriting

    public func recordPlayback(_ event: PlaybackEvent) async throws {
        try await tell(.recordPlayback(event))
    }
    public func setFlag(_ flag: PlayerToggleFlag, _ on: Bool, itemID: UUID) async throws -> Playable {
        await here(try await ask(.setFlag(flag: flag, on: on, itemID: itemID)))
    }
    public func toggleTag(_ tagID: UUID, on itemID: UUID) async throws -> Bool {
        try await ask(.toggleTag(tagID: tagID, itemID: itemID))
    }
    public func renameTag(_ tagID: UUID, to name: String) async throws {
        try await tell(.renameTag(tagID: tagID, name: name))
    }
    public func ensureTag(named name: String, inCategory categoryID: UUID) async throws -> Tag {
        try await ask(.ensureTag(name: name, categoryID: categoryID))
    }
    public func addAlias(_ alias: String, toTag tagID: UUID) async throws {
        try await tell(.addAlias(alias: alias, tagID: tagID))
    }
    public func setCategoryOrder(_ categoryIDs: [UUID]) async throws {
        try await tell(.setCategoryOrder(categoryIDs: categoryIDs))
    }
    public func setKeyBinding(_ key: String, tagID: UUID, advance: Bool) async throws {
        try await tell(.setKeyBinding(key: key, tagID: tagID, advance: advance))
    }
    public func removeKeyBinding(_ key: String) async throws {
        try await tell(.removeKeyBinding(key: key))
    }
    public func createSegment(
        parentID: UUID, name: String, startSeconds: Double, endSeconds: Double, role: SegmentRole
    ) async throws -> MediaItem {
        try await ask(.createSegment(
            parentID: parentID, name: name, startSeconds: startSeconds, endSeconds: endSeconds, role: role))
    }
    public func renameSegment(_ itemID: UUID, to name: String) async throws {
        try await tell(.renameSegment(itemID: itemID, name: name))
    }
    public func deleteSegment(_ itemID: UUID) async throws {
        try await tell(.deleteSegment(itemID: itemID))
    }
    public func addBlock(
        to itemID: UUID, startSeconds: Double, endSeconds: Double, kind: VideoBlockKind
    ) async throws -> VideoBlock {
        try await ask(.addBlock(itemID: itemID, startSeconds: startSeconds, endSeconds: endSeconds, kind: kind))
    }
    public func deleteBlock(_ blockID: UUID) async throws {
        try await tell(.deleteBlock(blockID: blockID))
    }
    public func setSearchFormats(_ formats: SearchFormats, replacingUnreadable: Bool) async throws {
        try await tell(.setSearchFormats(formats: formats, replacingUnreadable: replacingUnreadable))
    }

    // MARK: TagManaging

    public func fullVocabulary() async throws -> [CategoryTags] { try await ask(.fullVocabulary) }
    public func tagUsageCounts(categoryID: UUID) async throws -> [UUID: Int] {
        try await ask(.tagUsageCounts(categoryID: categoryID))
    }
    public func tagDetails(tagID: UUID) async throws -> TagDetails { try await ask(.tagDetails(tagID: tagID)) }
    public func setTagFavorite(_ tagID: UUID, _ isFavorite: Bool) async throws {
        try await tell(.setTagFavorite(tagID: tagID, isFavorite: isFavorite))
    }
    public func convertTagToAlias(_ tagID: UUID, of targetID: UUID) async throws {
        try await tell(.convertTagToAlias(tagID: tagID, targetID: targetID))
    }
    public func replaceTag(_ tagID: UUID, with targetID: UUID, on itemID: UUID?) async throws {
        try await tell(.replaceTag(tagID: tagID, targetID: targetID, itemID: itemID))
    }
    public func deleteTag(_ tagID: UUID) async throws { try await tell(.deleteTag(tagID: tagID)) }
    public func removeAlias(_ alias: String, fromTag tagID: UUID) async throws {
        try await tell(.removeAlias(alias: alias, tagID: tagID))
    }
    public func saveTag(_ draft: TagDraft) async throws -> Tag { try await ask(.saveTag(draft: draft)) }

    // MARK: VocabularyManaging

    public func categories() async throws -> [TagCategory] { try await ask(.categories) }
    public func categoryTable(categoryID: UUID) async throws -> CategoryTable {
        try await ask(.categoryTable(categoryID: categoryID))
    }
    public func vocabularyIndex() async throws -> VocabularyIndex { try await ask(.vocabularyIndex) }
    public func fields(scope: FieldScope, categoryID: UUID?) async throws -> [FieldDefinition] {
        try await ask(.fields(scope: scope, categoryID: categoryID))
    }
    public func fieldValues(tagID: UUID) async throws -> [UUID: String] { try await ask(.fieldValues(tagID: tagID)) }
    public func takenNames(categoryID: UUID) async throws -> Set<String> {
        try await ask(.takenNames(categoryID: categoryID))
    }
    public func createCategory(_ category: TagCategory) async throws {
        try await tell(.createCategory(category: category))
    }
    public func updateCategory(_ category: TagCategory) async throws {
        try await tell(.updateCategory(category: category))
    }
    public func deleteCategory(_ categoryID: UUID) async throws {
        try await tell(.deleteCategory(categoryID: categoryID))
    }
    public func mergeTags(_ sourceIDs: [UUID], into target: TagMergeTarget) async throws -> Tag {
        try await ask(.mergeTags(sourceIDs: sourceIDs, target: target))
    }
    public func setTagHidden(_ tagID: UUID, _ hidden: Bool) async throws {
        try await tell(.setTagHidden(tagID: tagID, hidden: hidden))
    }
    public func setTagNotes(_ tagID: UUID, _ notes: String) async throws {
        try await tell(.setTagNotes(tagID: tagID, notes: notes))
    }
    public func setFieldValue(_ value: String, tagID: UUID, field: FieldDefinition) async throws {
        try await tell(.setFieldValue(value: value, tagID: tagID, field: field))
    }
    public func createField(_ field: FieldDefinition) async throws -> FieldDefinition {
        try await ask(.createField(field: field))
    }
    public func deleteField(_ fieldID: UUID) async throws { try await tell(.deleteField(fieldID: fieldID)) }

    // MARK: SupportingReading

    public func watchHistory(limit: Int) async throws -> WatchHistory { try await ask(.watchHistory(limit: limit)) }
    public func signalSummary(itemID: UUID) async throws -> SignalSummary? {
        try await ask(.signalSummary(itemID: itemID))
    }
    public func unsavedSegments(itemIDs: [UUID]) async throws -> [LibraryDatabase.UnsavedSegments] {
        try await ask(.unsavedSegments(itemIDs: itemIDs))
    }
    public func runNextAndWait(jobID: UUID) async throws { try await tell(.runNextAndWait(jobID: jobID)) }
    public func job(id: UUID) async throws -> JobRecord? { try await ask(.job(id: id)) }
    public func cancelJob(id: UUID) async throws { try await tell(.cancelJob(id: id)) }
    public func wakeWorkers() async throws { try await tell(.wakeWorkers) }

    // MARK: ReviewManaging

    public func reviewLists() async throws -> ReviewLists { try await ask(.reviewLists) }
    public func unsavedSegmentsOfMarked(itemIDs: [UUID]?) async throws -> [LibraryDatabase.UnsavedSegments] {
        try await ask(.unsavedSegmentsOfMarked(itemIDs: itemIDs))
    }
    public func purgeMarked(itemIDs: [UUID]?) async throws -> LibraryDatabase.PurgeOutcome {
        try await ask(.purgeMarked(itemIDs: itemIDs))
    }
    public func playbackIssueEvidence(itemID: UUID) async throws -> PlaybackIssueEvidence? {
        try await ask(.playbackIssueEvidence(itemID: itemID))
    }
    public func queueRepair(itemID: UUID, recipe: RepairRecipe) async throws -> JobRecord {
        try await ask(.queueRepair(itemID: itemID, recipe: recipe))
    }
    public func repairQueue(startingQueue: Bool) async throws -> RepairQueue {
        try await ask(.repairQueue(startingQueue: startingQueue))
    }

    // MARK: MaintenanceManaging

    public func maintenanceSnapshot(includingBackups: Bool) async throws -> MaintenanceSnapshot {
        try await ask(.maintenanceSnapshot(includingBackups: includingBackups))
    }
    public func acceptDiskSize(itemID: UUID) async throws { try await tell(.acceptDiskSize(itemID: itemID)) }
    public func previewWriteback(itemIDs: [UUID]?) async throws -> WritebackPreview {
        try await ask(.previewWriteback(itemIDs: itemIDs))
    }
    public func backUp() async throws -> URL { try await ask(.backUp) }

    // MARK: OrganiseManaging

    public func organisePlan(template: String, itemIDs: [UUID]) async throws -> [ReorganizePlanEntry] {
        try await ask(.organisePlan(template: template, itemIDs: itemIDs))
    }
    public func moveSessions() async throws -> [LibraryDatabase.MoveSession] { try await ask(.moveSessions) }
    public func folderCounts(sourceID: UUID, readingDisk: Bool) async throws -> [FolderCount] {
        try await ask(.folderCounts(sourceID: sourceID, readingDisk: readingDisk))
    }
    public func itemsInFolder(_ path: String, sourceID: UUID) async throws -> [MediaItem] {
        try await ask(.itemsInFolder(path: path, sourceID: sourceID))
    }
    public func createFolder(named name: String, in parent: String, sourceID: UUID) async throws -> String {
        try await ask(.createFolder(name: name, parent: parent, sourceID: sourceID))
    }
    public func moveFolder(_ path: String, into parent: String, sourceID: UUID) async throws -> MovedFolder {
        try await ask(.moveFolder(path: path, parent: parent, sourceID: sourceID))
    }
    public func renameFolder(_ path: String, to name: String, sourceID: UUID) async throws -> MovedFolder {
        try await ask(.renameFolder(path: path, name: name, sourceID: sourceID))
    }
    public func renameFile(_ itemID: UUID, to name: String) async throws -> String {
        try await ask(.renameFile(itemID: itemID, name: name))
    }
    public func moveItems(
        _ itemIDs: [UUID], toFolder path: String, sourceID: UUID, sessionID: UUID
    ) async throws -> FolderMoveOutcome {
        try await ask(.moveItems(itemIDs: itemIDs, folder: path, sourceID: sourceID, sessionID: sessionID))
    }
    public func storageTests() async throws -> [StorageTest] { try await ask(.storageTests) }
    public func setStorageTestNote(id: UUID, note: String) async throws {
        try await tell(.setStorageTestNote(id: id, note: note))
    }
    public func deleteStorageTest(id: UUID) async throws { try await tell(.deleteStorageTest(id: id)) }
    public func revertMove(logID: UUID) async throws { try await tell(.revertMove(logID: logID)) }
    public func revertMoveSession(sessionID: UUID) async throws -> MoveRevertOutcome {
        try await ask(.revertMoveSession(sessionID: sessionID))
    }
    public func jobQueue(kind: String, startingQueue: Bool) async throws -> JobQueueState {
        try await ask(.jobQueue(kind: kind, startingQueue: startingQueue))
    }

    // MARK: PropertiesManaging

    public func libraryProperties() async throws -> LibraryProperties { try await ask(.libraryProperties) }
    public func libraryInfo() async throws -> LibraryInfo? { try await ask(.libraryInfo) }
    public func searchSettings() async throws -> SearchSettings { try await ask(.searchSettings) }
    public func renameLibrary(to name: String) async throws { try await tell(.renameLibrary(name: name)) }
    public func setSeparatorCharacters(_ characters: String) async throws {
        try await tell(.setSeparatorCharacters(characters: characters))
    }
    public func setExtensionOverrides(video: [String]?, audio: [String]?) async throws {
        try await tell(.setExtensionOverrides(video: video, audio: audio))
    }
    public func setUsesMD5(_ uses: Bool) async throws { try await tell(.setUsesMD5(uses: uses)) }

    // MARK: AnalysisManaging

    public func itemAnalysis(itemID: UUID) async throws -> ItemAnalysisAnswer {
        try await ask(.itemAnalysis(itemID: itemID))
    }
    public func markAnalyzed(itemID: UUID) async throws { try await tell(.markAnalyzed(itemID: itemID)) }
    public func metadataSweepState(itemID: UUID) async throws -> ItemSweepState {
        try await ask(.metadataSweepState(itemID: itemID))
    }
    public func resetMetadataSweep(itemIDs: [UUID]) async throws {
        try await tell(.resetMetadataSweep(itemIDs: itemIDs))
    }
    public func existingTags(inLines lines: [String]) async throws -> [ExistingTagFinding] {
        try await ask(.existingTags(lines: lines))
    }
    public func analysisRules() async throws -> [RuleEngine.Rule] { try await ask(.analysisRules) }
    public func saveAnalysisRule(_ rule: RuleEngine.Rule) async throws {
        try await tell(.saveAnalysisRule(rule: rule))
    }
    public func deleteAnalysisRule(id: UUID) async throws { try await tell(.deleteAnalysisRule(id: id)) }
    public func moveAnalysisRule(id: UUID, up: Bool) async throws {
        try await tell(.moveAnalysisRule(id: id, up: up))
    }
    public func ruleCovering(key: String?, value: String) async throws -> RuleEngine.Rule? {
        try await ask(.ruleCovering(key: key, value: value))
    }
    public func dryRun(of rule: RuleEngine.Rule) async throws -> RuleDryRun { try await ask(.dryRun(rule: rule)) }
    public func dryRuns(of rules: [RuleEngine.Rule]) async throws -> [UUID: RuleDryRun] {
        try await ask(.dryRuns(rules: rules))
    }
    public func applyAnalysisRule(_ rule: RuleEngine.Rule) async throws -> RuleApplication {
        try await ask(.applyAnalysisRule(rule: rule))
    }
    public func jsonSchemas() async throws -> [JsonSchemaDefinition] { try await ask(.jsonSchemas) }
    public func saveJsonSchema(
        id: UUID?, named name: String, keys: [SchemaKey]
    ) async throws -> JsonSchemaDefinition {
        try await ask(.saveJsonSchema(id: id, name: name, keys: keys))
    }
    public func deleteJsonSchema(id: UUID) async throws { try await tell(.deleteJsonSchema(id: id)) }

    // MARK: ImportManaging

    public func importOverview() async throws -> ImportOverview { try await ask(.importOverview) }
    public func scanSource(sourceID: UUID) async throws -> ScanOutcome {
        try await ask(.scanSource(sourceID: sourceID))
    }
    public func probeFile(sourceID: UUID, relativePath: String) async throws -> ProbeResult {
        try await ask(.probeFile(sourceID: sourceID, relativePath: relativePath))
    }
    public func importBoxes() async throws -> [ImportBox] { try await ask(.importBoxes) }
    public func setImportBoxes(_ boxes: [ImportBox]) async throws { try await tell(.setImportBoxes(boxes: boxes)) }
    public func enableExtension(_ fileExtension: String) async throws {
        try await tell(.enableExtension(fileExtension: fileExtension))
    }

    // MARK: QueueManaging

    public func jobLane(limit: Int) async throws -> JobLane { try await ask(.jobLane(limit: limit)) }
    public func moveJobToFront(id: UUID) async throws { try await tell(.moveJobToFront(id: id)) }
    public func retryJob(id: UUID) async throws { try await tell(.retryJob(id: id)) }
    public func clearFinishedJobs() async throws { try await tell(.clearFinishedJobs) }
    public func clearFailedJobs() async throws { try await tell(.clearFailedJobs) }
    public func setQueuePaused(_ paused: Bool) async throws { try await tell(.setQueuePaused(paused: paused)) }
    public func sweepStatuses() async throws -> [SweepKind: SweepStatus] { try await ask(.sweepStatuses) }
    public func startSweep(_ kind: SweepKind, after preparation: SweepPreparation) async throws {
        try await tell(.startSweep(kind: kind, preparation: preparation))
    }
}
