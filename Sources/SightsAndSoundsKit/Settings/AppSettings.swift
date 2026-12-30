import Foundation

/// App-level settings — the contents of `settings.json`. Every field has
/// a default; a hand-edited file with missing or extra keys loads
/// cleanly (decode is per-key tolerant). Per-LIBRARY data (tag key
/// bindings, category configuration) deliberately does NOT live here —
/// libraries stay portable.
public struct AppSettings: Codable, Sendable, Equatable {
    /// nil = the built-in default under Application Support.
    public var backupDirectory: String?
    /// When set, the debug log also appends to a daily file here.
    public var logDirectory: String?
    /// nil = the built-in Caches location.
    public var thumbnailDirectory: String?

    public var videoExtensions: [String]
    public var audioExtensions: [String]

    public var skip: SkipSettings

    /// Videos begin playback muted (audio items never do).
    public var startVideosMuted: Bool

    /// Playback restarts from the beginning at the end of the item.
    public var loopVideos: Bool

    /// Marking the item for deletion (D, the ⌫ key, the toolbar button)
    /// moves on to the next item, as ⇧⌫ always does. Unmarking never
    /// moves: what was just restored stays in front of you.
    public var deletionMarkAdvances: Bool

    /// For Needs Review (R, the toolbar button) it runs the other way:
    /// clearing the mark moves on, marking never does.
    public var needsReviewMarkAdvances: Bool

    /// Which elements the player's info bar shows.
    public var infoBar: InfoBarSettings

    /// Which keyboard map the player answers to. One setting, chosen
    /// once: the two maps differ on four rows, and every hint in the
    /// player reads its labels from this.
    public var keyMap: KeyMapStyle

    /// The browse grid's display: thumbnail size, and which fields show
    /// under each thumbnail.
    public var grid: GridSettings

    /// How many tag suggestions the tagging field offers at once.
    /// Enough to scan, few enough to arrow through — and a matter of
    /// screen height, which is why it is a setting rather than a number
    /// baked into the view.
    public var tagSuggestionLimit: Int

    /// How many of the session's recent applies ↑ on an empty tag field
    /// lists. A working set is short — the last handful, not the whole
    /// session — so this is small by default and separate from the
    /// suggestion limit.
    public var tagHistoryLimit: Int

    /// Whether the top-row digits stamp their bound tags — inside a tag
    /// field too — or type. On is the speed run; off is for the tag whose
    /// name is a year. Flipped from the player, so it is a setting rather
    /// than a per-window flag: the mode you left is the mode you find.
    public var digitKeysStampTags: Bool

    /// The laptop numpad layer: U I O · J K L · M , . stand in for the
    /// keypad's 7 8 9 · 4 5 6 · 1 2 3, ; for 0 and ' for −, inside a tag
    /// field too. Off by default — those keys are letters on a desk with
    /// a keypad — and flipped from the player with ⌃⌃.
    public var laptopNumpad: Bool

    /// ⌘V into any text field: a pasted run that looks like title case
    /// without its spaces gets them back. On by default; off for the
    /// person whose pastes are meant literally.
    public var pasteSplitsTitleCase: Bool

    /// The order a library window opens with. `.random` deals a fresh
    /// shuffle each time a window opens, which is what makes it useful
    /// for surfacing things you have not seen.
    public var defaultOrdering: DefaultOrdering

    /// The player's panel layout — sizes survive item switches and
    /// launches; the video is the flexible center and shrinks to fit.
    public var playerLayout: PlayerLayoutSettings

    /// Where the fitted video sits inside the player area.
    public var videoAnchor: VideoAnchor

    /// The Tag Analysis window's left rail, points. The preview fills
    /// the rail's width, so dragging the rail IS sizing the video —
    /// kept between launches like the player's rail.
    public var tagAnalysisRailWidth: Double

    /// The side panels that have been dragged, points, by the name the
    /// app gives each. One that was never dragged is not here.
    public var panelWidths: [String: Double]

    /// What the command palette remembers between launches.
    public var palette: PaletteMemory

    /// The Tag Analysis table's four fixed column widths, dragged to
    /// taste and kept between launches. The Value column takes the rest.
    public var tagAnalysisColumns: TagAnalysisColumnWidths

    public var ocrSampleIntervalSeconds: Double
    public var ocrBudgetSecondsPerRun: Double

    /// The rest of what Vision is told. Five of these were hard-coded in
    /// the job; the Operations window is the one place OCR is *produced*
    /// rather than read, so it is the one place they belong.
    public var ocr: OcrSettings
    /// App-wide UI zoom, driven by ⌘= / ⌘− / ⌘0. Clamped on the way in
    /// so a hand-edited file cannot render the app unusable.
    public var uiScale: Double
    /// Where the tag panel's Universal search field sits among the
    /// categories: an index into the category list, 0 = first. Clamped
    /// non-negative; an index past the end means last.
    public var universalTagFieldPosition: Int
    /// Where the tag panel's Tag Analysis Results field sits among the
    /// categories, the Universal field's rule: an index into the
    /// category list, 0 = first, past the end = last. Both pseudo-fields
    /// at one index render Universal first.
    public var analysisResultsFieldPosition: Int
    /// The tag panel's row order — every category and the three pseudo-
    /// fields in one list, by key (a category's id, or `universal`,
    /// `results`). Empty means not yet chosen: the panel
    /// seeds it from the three positions above, which remain only for
    /// that. One list is what lets a drop mean exactly "before that row".
    public var tagPanelRowOrder: [String]
    /// The Firefox profile folder whose bookmarks the Search menu reads
    /// (spec 17). nil until chosen or detected.
    public var firefoxProfilePath: String?
    /// Where "Search the Web" goes: a URL with `{query}` standing for
    /// the search string.
    public var webSearchURL: String

    public static let defaultWebSearchURL = "https://duckduckgo.com/?q={query}"

    public static let defaultVideoExtensions = [
        "mp4", "m4v", "mov", "mpg", "mpeg", "avi", "mkv", "wmv", "flv", "webm", "ts",
    ]
    public static let defaultAudioExtensions = [
        "flac", "mp3", "m4a", "aac", "wav", "aiff", "aif", "ogg", "opus", "shn", "wma",
    ]

    public init(
        backupDirectory: String? = nil,
        logDirectory: String? = nil,
        thumbnailDirectory: String? = nil,
        videoExtensions: [String] = AppSettings.defaultVideoExtensions,
        audioExtensions: [String] = AppSettings.defaultAudioExtensions,
        skip: SkipSettings = SkipSettings(),
        startVideosMuted: Bool = true,
        loopVideos: Bool = true,
        deletionMarkAdvances: Bool = false,
        needsReviewMarkAdvances: Bool = false,
        infoBar: InfoBarSettings = InfoBarSettings(),
        keyMap: KeyMapStyle = .mac,
        grid: GridSettings = GridSettings(),
        defaultOrdering: DefaultOrdering = .path,
        tagSuggestionLimit: Int = 15,
        tagHistoryLimit: Int = 5,
        digitKeysStampTags: Bool = true,
        laptopNumpad: Bool = false,
        pasteSplitsTitleCase: Bool = true,
        playerLayout: PlayerLayoutSettings = PlayerLayoutSettings(),
        videoAnchor: VideoAnchor = .topLeft,
        tagAnalysisRailWidth: Double = 240,
        panelWidths: [String: Double] = [:],
        palette: PaletteMemory = PaletteMemory(),
        tagAnalysisColumns: TagAnalysisColumnWidths = TagAnalysisColumnWidths(),
        ocrSampleIntervalSeconds: Double = 5,
        ocrBudgetSecondsPerRun: Double = 600,
        ocr: OcrSettings = OcrSettings(),
        uiScale: Double = 1.0,
        universalTagFieldPosition: Int = 0,
        analysisResultsFieldPosition: Int = 1,
        tagPanelRowOrder: [String] = [],
        firefoxProfilePath: String? = nil,
        webSearchURL: String = AppSettings.defaultWebSearchURL
    ) {
        self.backupDirectory = backupDirectory
        self.logDirectory = logDirectory
        self.thumbnailDirectory = thumbnailDirectory
        self.videoExtensions = videoExtensions
        self.audioExtensions = audioExtensions
        self.skip = skip
        self.startVideosMuted = startVideosMuted
        self.loopVideos = loopVideos
        self.deletionMarkAdvances = deletionMarkAdvances
        self.needsReviewMarkAdvances = needsReviewMarkAdvances
        self.infoBar = infoBar
        self.keyMap = keyMap
        self.grid = grid
        self.defaultOrdering = defaultOrdering
        self.tagSuggestionLimit = tagSuggestionLimit
        self.tagHistoryLimit = tagHistoryLimit
        self.digitKeysStampTags = digitKeysStampTags
        self.laptopNumpad = laptopNumpad
        self.pasteSplitsTitleCase = pasteSplitsTitleCase
        self.playerLayout = playerLayout
        self.videoAnchor = videoAnchor
        self.tagAnalysisRailWidth = tagAnalysisRailWidth
        self.panelWidths = panelWidths
        self.palette = palette
        self.tagAnalysisColumns = tagAnalysisColumns
        self.ocrSampleIntervalSeconds = ocrSampleIntervalSeconds
        self.ocrBudgetSecondsPerRun = ocrBudgetSecondsPerRun
        self.ocr = ocr
        self.uiScale = uiScale
        self.universalTagFieldPosition = universalTagFieldPosition
        self.analysisResultsFieldPosition = analysisResultsFieldPosition
        self.tagPanelRowOrder = tagPanelRowOrder
        self.firefoxProfilePath = firefoxProfilePath
        self.webSearchURL = webSearchURL
    }

    private enum FirstPanelWidths: String, CodingKey { case organiseFoldersWidth, organisePlanWidth }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = AppSettings()
        backupDirectory = container.lenient(String.self, forKey: .backupDirectory)
        logDirectory = container.lenient(String.self, forKey: .logDirectory)
        thumbnailDirectory = container.lenient(String.self, forKey: .thumbnailDirectory)
        videoExtensions = container.lenient([String].self, forKey: .videoExtensions)
            ?? defaults.videoExtensions
        audioExtensions = container.lenient([String].self, forKey: .audioExtensions)
            ?? defaults.audioExtensions
        skip = container.lenient(SkipSettings.self, forKey: .skip) ?? defaults.skip
        startVideosMuted = container.lenient(Bool.self, forKey: .startVideosMuted)
            ?? defaults.startVideosMuted
        loopVideos = container.lenient(Bool.self, forKey: .loopVideos)
            ?? defaults.loopVideos
        deletionMarkAdvances = container.lenient(Bool.self, forKey: .deletionMarkAdvances)
            ?? defaults.deletionMarkAdvances
        needsReviewMarkAdvances = container.lenient(Bool.self, forKey: .needsReviewMarkAdvances)
            ?? defaults.needsReviewMarkAdvances
        infoBar = container.lenient(InfoBarSettings.self, forKey: .infoBar)
            ?? defaults.infoBar
        keyMap = container.lenient(KeyMapStyle.self, forKey: .keyMap)
            ?? defaults.keyMap
        grid = container.lenient(GridSettings.self, forKey: .grid)
            ?? defaults.grid
        // decodeIfPresent like every field here: a settings.json written
        // before this setting existed still has to load.
        defaultOrdering = container.lenient(
            DefaultOrdering.self, forKey: .defaultOrdering) ?? defaults.defaultOrdering
        // Clamped on the way in: a hand-edited settings.json saying 0 or
        // 5000 should not make the field useless or unscrollable.
        tagSuggestionLimit = min(50, max(3, container.lenient(
            Int.self, forKey: .tagSuggestionLimit) ?? defaults.tagSuggestionLimit))
        tagHistoryLimit = min(30, max(1, container.lenient(
            Int.self, forKey: .tagHistoryLimit) ?? defaults.tagHistoryLimit))
        digitKeysStampTags = container.lenient(
            Bool.self, forKey: .digitKeysStampTags) ?? defaults.digitKeysStampTags
        laptopNumpad = container.lenient(
            Bool.self, forKey: .laptopNumpad) ?? defaults.laptopNumpad
        pasteSplitsTitleCase = container.lenient(
            Bool.self, forKey: .pasteSplitsTitleCase) ?? defaults.pasteSplitsTitleCase
        playerLayout = container.lenient(
            PlayerLayoutSettings.self, forKey: .playerLayout) ?? defaults.playerLayout
        videoAnchor = container.lenient(VideoAnchor.self, forKey: .videoAnchor)
            ?? defaults.videoAnchor
        // Clamped to what the window can honour — the rail's floor and
        // the cap that keeps the table on screen.
        tagAnalysisRailWidth = min(900, max(210, container.lenient(
            Double.self, forKey: .tagAnalysisRailWidth) ?? defaults.tagAnalysisRailWidth))
        // The window fits a width to the room it has; only what is not a
        // width at all is dropped here.
        var widths = container.lenient([String: Double].self, forKey: .panelWidths) ?? defaults.panelWidths
        // The first two to be dragged had a setting each.
        let first = try? decoder.container(keyedBy: FirstPanelWidths.self)
        for (key, name) in [
            (FirstPanelWidths.organiseFoldersWidth, "organiseFolders"), (.organisePlanWidth, "organisePlan"),
        ] where widths[name] == nil {
            widths[name] = first?.lenient(Double.self, forKey: key)
        }
        panelWidths = widths.filter { $0.value.isFinite && $0.value > 0 }
        palette = container.lenient(PaletteMemory.self, forKey: .palette) ?? defaults.palette
        tagAnalysisColumns = container.lenient(
            TagAnalysisColumnWidths.self, forKey: .tagAnalysisColumns) ?? defaults.tagAnalysisColumns
        ocrSampleIntervalSeconds = container.lenient(
            Double.self, forKey: .ocrSampleIntervalSeconds) ?? defaults.ocrSampleIntervalSeconds
        ocrBudgetSecondsPerRun = container.lenient(
            Double.self, forKey: .ocrBudgetSecondsPerRun) ?? defaults.ocrBudgetSecondsPerRun
        ocr = container.lenient(OcrSettings.self, forKey: .ocr) ?? defaults.ocr
        uiScale = min(1.8, max(0.7, container.lenient(
            Double.self, forKey: .uiScale) ?? defaults.uiScale))
        universalTagFieldPosition = max(0, container.lenient(
            Int.self, forKey: .universalTagFieldPosition)
            ?? defaults.universalTagFieldPosition)
        analysisResultsFieldPosition = max(0, container.lenient(
            Int.self, forKey: .analysisResultsFieldPosition)
            ?? defaults.analysisResultsFieldPosition)
        tagPanelRowOrder = container.lenient(
            [String].self, forKey: .tagPanelRowOrder) ?? defaults.tagPanelRowOrder
        firefoxProfilePath = container.lenient(String.self, forKey: .firefoxProfilePath)
        webSearchURL = container.lenient(String.self, forKey: .webSearchURL)
            ?? defaults.webSearchURL
    }
}

/// The two facts the player still lets you turn off.
///
/// It was four. Tag pills and the favourite star are gone from here
/// because both now have a permanent home — the tag panel shows the same
/// taggings with their category hue, and the flags are toolbar toggles —
/// and a setting for whether a fact appears in one of its two places is
/// a setting nobody can answer. Older files decode without them.
public struct InfoBarSettings: Codable, Equatable, Sendable {
    /// "x of y" — position in the filtered listing playback opened from.
    /// Now in the footer, beside the focus zone.
    public var showsPosition: Bool
    public var showsDownload: Bool

    public init(showsPosition: Bool = true, showsDownload: Bool = true) {
        self.showsPosition = showsPosition
        self.showsDownload = showsDownload
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = InfoBarSettings()
        showsPosition = try container.decodeIfPresent(Bool.self, forKey: .showsPosition)
            ?? defaults.showsPosition
        showsDownload = try container.decodeIfPresent(Bool.self, forKey: .showsDownload)
            ?? defaults.showsDownload
    }
}

/// What Vision is told when it reads a frame.
///
/// The job hard-coded `.accurate` and `usesLanguageCorrection = false`;
/// everything else was not expressible at all. Each of these maps to a
/// `VNRecognizeTextRequest` property or to the sampling loop, and each
/// one changes what a scan costs — which is why the window shows the
/// frame count beside them.
public struct OcrSettings: Codable, Equatable, Sendable {
    public enum RecognitionLevel: String, Codable, Sendable, CaseIterable {
        /// Slower, better with awkward type.
        case accurate
        /// Roughly an order of magnitude faster, and enough for large
        /// burned-in captions.
        case fast

        public var displayName: String {
            switch self {
            case .accurate: "Accurate"
            case .fast: "Fast"
            }
        }
    }

    /// Where in the frame to look, as fractions of the frame. Full frame
    /// by default; a stage banner lives up top and a caption at the
    /// bottom, and narrowing the region is the cheapest accuracy win
    /// there is.
    public struct Region: Codable, Equatable, Sendable {
        public var x: Double
        public var y: Double
        public var width: Double
        public var height: Double

        public init(x: Double = 0, y: Double = 0, width: Double = 1, height: Double = 1) {
            self.x = x
            self.y = y
            self.width = width
            self.height = height
        }

        public static let full = Region()
        public var isFull: Bool { self == .full }
    }

    public var recognitionLevel: RecognitionLevel
    /// As a share of frame height. Lower catches captions and credits;
    /// it also catches noise.
    public var minimumTextHeight: Double
    public var region: Region
    /// Vision guesses at plausible misreads. Off is literal — better
    /// when the text is a band name it will not know.
    public var usesLanguageCorrection: Bool
    /// The same banner across 200 frames is 200 identical lines unless
    /// they are collapsed.
    public var collapseRepeats: Bool

    public init(
        recognitionLevel: RecognitionLevel = .accurate,
        minimumTextHeight: Double = 0.03,
        region: Region = .full,
        usesLanguageCorrection: Bool = false,
        collapseRepeats: Bool = true
    ) {
        self.recognitionLevel = recognitionLevel
        self.minimumTextHeight = minimumTextHeight
        self.region = region
        self.usesLanguageCorrection = usesLanguageCorrection
        self.collapseRepeats = collapseRepeats
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = OcrSettings()
        recognitionLevel = try container.decodeIfPresent(
            RecognitionLevel.self, forKey: .recognitionLevel) ?? defaults.recognitionLevel
        minimumTextHeight = try container.decodeIfPresent(
            Double.self, forKey: .minimumTextHeight) ?? defaults.minimumTextHeight
        region = try container.decodeIfPresent(Region.self, forKey: .region) ?? defaults.region
        usesLanguageCorrection = try container.decodeIfPresent(
            Bool.self, forKey: .usesLanguageCorrection) ?? defaults.usesLanguageCorrection
        collapseRepeats = try container.decodeIfPresent(
            Bool.self, forKey: .collapseRepeats) ?? defaults.collapseRepeats
    }
}

/// Where one thumbnail-metadata field rendered before saved tile views
/// (#99): not at all, under the thumbnail, or overlaid in a corner.
///
/// Kept only to read a settings.json written by an earlier build — the
/// decoder folds those placements into a view named `Custom` so nobody's
/// configuration resets. Nothing writes it any more.
public enum FieldPlacement: String, Codable, Sendable, CaseIterable {
    case hidden, under, topLeft, topRight, bottomLeft, bottomRight

    /// Where the same field sits in the eleven-slot layout.
    var tileSlot: TileSlot? {
        switch self {
        case .hidden: nil
        case .under: .below
        case .topLeft: .topLeft
        case .topRight: .topRight
        case .bottomLeft: .bottomLeft
        case .bottomRight: .bottomRight
        }
    }
}

/// The browse grid's display configuration: how big the tiles are, what
/// they say, and whether they keep a uniform frame.
///
/// What they say is a list of named **views** rather than one set of
/// switches, because the answer changes with the task — triaging,
/// tagging, or just looking — and `V` cycles them. Decode carries
/// forward both older shapes: the per-field booleans of the first grid,
/// and the placements that replaced them.
public struct GridSettings: Codable, Equatable, Sendable {
    /// Adaptive column minimum, in points (the maximum tracks at 1.4x).
    public var thumbnailSize: Double
    /// Tiles keep one frame per media kind; anything narrower pillarboxes
    /// inside it. Turn this on when you are actually reviewing phone
    /// footage and the ragged grid is the point.
    public var fitToAspect: Bool
    public var views: [TileView]
    /// nil = the first view.
    public var activeViewID: UUID?

    public init(
        thumbnailSize: Double = 200,
        fitToAspect: Bool = false,
        views: [TileView] = TileView.shipped,
        activeViewID: UUID? = nil
    ) {
        self.thumbnailSize = thumbnailSize
        self.fitToAspect = fitToAspect
        self.views = views.isEmpty ? TileView.shipped : views
        self.activeViewID = activeViewID
    }

    /// Never nil: a settings file naming a view that has since been
    /// deleted falls back to the first rather than to an empty tile.
    public var activeView: TileView {
        views.first { $0.id == activeViewID } ?? views[0]
    }

    public var activeIndex: Int {
        views.firstIndex { $0.id == activeViewID } ?? 0
    }

    /// True when the active view shows a field needing the per-item tag
    /// join — the grid's batch queries run only then.
    public var needsTagData: Bool {
        let view = activeView
        return view.contains(.tags) || view.contains(.missingTags)
            || view.placements.contains { placement in
                placement.entries.contains {
                    if case .tagsIn = $0.value { return true }
                    return false
                }
            }
    }

    private enum CodingKeys: String, CodingKey {
        case thumbnailSize, fitToAspect, views, activeViewID
    }

    /// Both older shapes of this section, read but never written.
    private enum LegacyKeys: String, CodingKey {
        case showsFileName, showsPath, showsTags, showsMissingCategories
        case showsImportDate, showsViewCount, showsDeleted
        case showsClip, showsDuration, showsFileSize, showsFavorite
        case showsDimensions, showsReviewed
        case fileName, path, tags, missingCategories, importDate, viewCount
        case deleted, clip, duration, fileSize, favorite
        case dimensions, reviewed
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = GridSettings()
        thumbnailSize = try container.decodeIfPresent(Double.self, forKey: .thumbnailSize)
            ?? defaults.thumbnailSize
        fitToAspect = try container.decodeIfPresent(Bool.self, forKey: .fitToAspect)
            ?? defaults.fitToAspect
        let stored = try container.decodeIfPresent([TileView].self, forKey: .views)
        if let stored, !stored.isEmpty {
            views = stored
            activeViewID = try container.decodeIfPresent(UUID.self, forKey: .activeViewID)
            return
        }
        // No views yet: fold whatever the older file said into one named
        // view, so a grid someone configured keeps saying what it said.
        let legacy = try? decoder.container(keyedBy: LegacyKeys.self)
        let carried = legacy.flatMap { Self.carriedForward(from: $0) }
        views = TileView.shipped + (carried.map { [$0] } ?? [])
        activeViewID = carried?.id
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(thumbnailSize, forKey: .thumbnailSize)
        try container.encode(fitToAspect, forKey: .fitToAspect)
        try container.encode(views, forKey: .views)
        try container.encodeIfPresent(activeViewID, forKey: .activeViewID)
    }

    /// The fourteen fields of the previous two shapes, in the order they
    /// were listed, as one view.
    private static func carriedForward(
        from legacy: KeyedDecodingContainer<LegacyKeys>
    ) -> TileView? {
        let fields: [(LegacyKeys, LegacyKeys, TileValue)] = [
            (.fileName, .showsFileName, .fileName),
            (.path, .showsPath, .path),
            (.tags, .showsTags, .tags),
            (.missingCategories, .showsMissingCategories, .missingTags),
            (.importDate, .showsImportDate, .importDate),
            (.viewCount, .showsViewCount, .viewCount),
            (.deleted, .showsDeleted, .markedForDeletion),
            (.clip, .showsClip, .clip),
            (.duration, .showsDuration, .duration),
            (.fileSize, .showsFileSize, .fileSize),
            (.favorite, .showsFavorite, .favorite),
            (.dimensions, .showsDimensions, .format),
            (.reviewed, .showsReviewed, .needsReview),
        ]
        var slots: [TileSlot: [TileValue]] = [:]
        var sawAnything = false
        for (key, booleanKey, value) in fields {
            var placement: FieldPlacement?
            if let stored = (try? legacy.decodeIfPresent(FieldPlacement.self, forKey: key)) ?? nil {
                placement = stored
            } else if let old = (try? legacy.decodeIfPresent(Bool.self, forKey: booleanKey)) ?? nil {
                placement = old ? .under : .hidden
            }
            guard let placement else { continue }
            sawAnything = true
            if let slot = placement.tileSlot { slots[slot, default: []].append(value) }
        }
        guard sawAnything else { return nil }
        return TileView(
            name: "Custom",
            placements: TileSlot.allCases.compactMap { slot in
                guard let values = slots[slot] else { return nil }
                return TileView.placement(slot, values)
            })
    }
}

/// Which of the player's four panels are on screen. Each collapses from
/// the toolbar and is remembered, because whether you want the segments
/// rail up is a fact about how you work, not about this item.
public struct PlayerPanels: Codable, Equatable, Sendable {
    public var tags: Bool
    public var segments: Bool
    public var queue: Bool
    /// On-screen text starts collapsed: most items have none.
    public var text: Bool
    /// The queue rail. Per window in practice — on in Tag Pivot and other
    /// aux players, off in the library window whose sidebar sits there —
    /// so the player does not write it back; the stored value is only a
    /// decode default.
    public var rail: Bool
    /// The history panel in the right rail, off by default.
    public var history: Bool
    /// The search-string panel in the right rail (spec 17), off by default.
    public var search: Bool
    /// Where the file came from, in the right rail. On by default: it is
    /// the only place the File Origin sweep's conclusions are shown.
    public var origin: Bool

    public init(
        tags: Bool = true, segments: Bool = true, queue: Bool = true, text: Bool = false,
        rail: Bool = false, history: Bool = false, search: Bool = false, origin: Bool = true
    ) {
        self.tags = tags
        self.segments = segments
        self.queue = queue
        self.text = text
        self.rail = rail
        self.history = history
        self.search = search
        self.origin = origin
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = PlayerPanels()
        tags = try container.decodeIfPresent(Bool.self, forKey: .tags) ?? defaults.tags
        segments = try container.decodeIfPresent(Bool.self, forKey: .segments) ?? defaults.segments
        queue = try container.decodeIfPresent(Bool.self, forKey: .queue) ?? defaults.queue
        text = try container.decodeIfPresent(Bool.self, forKey: .text) ?? defaults.text
        rail = try container.decodeIfPresent(Bool.self, forKey: .rail) ?? defaults.rail
        history = try container.decodeIfPresent(Bool.self, forKey: .history) ?? defaults.history
        search = try container.decodeIfPresent(Bool.self, forKey: .search) ?? defaults.search
        origin = try container.decodeIfPresent(Bool.self, forKey: .origin) ?? defaults.origin
    }
}

/// The player's resizable-panel layout. Clamps live at the drag sites;
/// these are the remembered sizes.
///
/// The right side is now ONE rail holding tags over segments, and
/// on-screen text is a drawer under the transport rather than a second
/// side panel — so the two right-hand widths that used to scale jointly
/// against the video floor became one width and one height. A file
/// written before that carries its tag-panel width forward into the
/// rail, which is the same edge in the same place.
public struct PlayerLayoutSettings: Codable, Equatable, Sendable {
    /// The right rail's width, points.
    public var railWidth: Double
    /// The on-screen-text drawer's height, points.
    public var textDrawerHeight: Double
    /// Play-queue strip height, points — also the thumbnail scale.
    public var queueHeight: Double
    public var panels: PlayerPanels

    public init(
        railWidth: Double = 352,
        textDrawerHeight: Double = 112,
        queueHeight: Double = 146,
        panels: PlayerPanels = PlayerPanels()
    ) {
        self.railWidth = railWidth
        self.textDrawerHeight = textDrawerHeight
        self.queueHeight = queueHeight
        self.panels = panels
    }

    private enum LegacyKeys: String, CodingKey {
        case tagPanelWidth, textPanelWidth, showsQueue
    }

    /// Per-key tolerant, like AppSettings itself — a stored layout from
    /// before a field existed must not throw the whole file back to
    /// defaults.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let legacy = try? decoder.container(keyedBy: LegacyKeys.self)
        let defaults = PlayerLayoutSettings()
        railWidth = try container.decodeIfPresent(Double.self, forKey: .railWidth)
            ?? (legacy.flatMap { (try? $0.decodeIfPresent(Double.self, forKey: .tagPanelWidth)) ?? nil })
            ?? defaults.railWidth
        textDrawerHeight = try container.decodeIfPresent(Double.self, forKey: .textDrawerHeight)
            ?? defaults.textDrawerHeight
        queueHeight = try container.decodeIfPresent(Double.self, forKey: .queueHeight)
            ?? defaults.queueHeight
        if let panels = try container.decodeIfPresent(PlayerPanels.self, forKey: .panels) {
            self.panels = panels
        } else {
            var panels = defaults.panels
            if let showsQueue = legacy.flatMap({
                (try? $0.decodeIfPresent(Bool.self, forKey: .showsQueue)) ?? nil
            }) {
                panels.queue = showsQueue
            }
            self.panels = panels
        }
    }
}

/// The seven anchor positions for the fitted video (#92). Raw strings —
/// settings.json stays hand-editable.
public enum VideoAnchor: String, Codable, Sendable, CaseIterable {
    case topLeft, topCenter, topRight
    case bottomLeft, bottomCenter, bottomRight
    case center

    public var displayName: String {
        switch self {
        case .topLeft: "Top Left"
        case .topCenter: "Top Center"
        case .topRight: "Top Right"
        case .bottomLeft: "Bottom Left"
        case .bottomCenter: "Bottom Center"
        case .bottomRight: "Bottom Right"
        case .center: "Centered"
        }
    }
}

/// The store: loads `settings.json` once, hands out the current value,
/// saves on update. Consumers read `AppSettingsStore.shared.current` at
/// use time, so changes apply to the next operation without relaunch.
public final class AppSettingsStore: @unchecked Sendable {
    /// The app's store — and, in a test run, a scratch one. Nearly every
    /// model reads `shared`, so tests ran with whatever the developer had
    /// set (muted, loop, skip distances, the key map, a custom thumbnail
    /// folder) and any test that called `update` would have rewritten the
    /// real file. Tests get defaults and a file of their own.
    public static let shared: AppSettingsStore = {
        let store = AppSettingsStore(
            fileURL: isUnderTest ? testScratch.appendingPathComponent("settings.json") : nil)
        store.drivesLogFile = true
        AppLog.shared.setFileDirectory(store.current.logDirectory)
        return store
    }()

    /// Only the app's store decides where the log file goes; a scratch
    /// store in a test must not move it.
    private var drivesLogFile = false

    /// True when this process is a test runner. XCTest is loaded into
    /// every test process (swift-testing runs through its helper too) and
    /// never into the app.
    public static let isUnderTest: Bool =
        NSClassFromString("XCTestCase") != nil
        || ProcessInfo.processInfo.processName == "swiftpm-testing-helper"

    /// Where a test run keeps what the app keeps in Application Support
    /// and Caches: one folder per process, under the temp directory.
    public static let testScratch: URL = FileManager.default.temporaryDirectory
        .appendingPathComponent("sas-test-run-\(ProcessInfo.processInfo.processIdentifier)", isDirectory: true)

    private let lock = NSLock()
    /// One save at a time, each writing the NEWEST value — so the file
    /// always ends on what is in memory, whatever order saves finish in.
    private let saveLock = NSLock()
    private var settings: AppSettings
    let fileURL: URL

    public var current: AppSettings {
        lock.lock()
        defer { lock.unlock() }
        return settings
    }

    init(fileURL: URL? = nil) {
        self.fileURL = fileURL ?? Self.defaultFileURL()
        settings = Self.load(from: self.fileURL) ?? AppSettings()
    }

    public static func defaultFileURL() -> URL {
        let base = FileManager.default.urls(
            for: .applicationSupportDirectory, in: .userDomainMask).first!
        return base.appendingPathComponent("SightsAndSounds/settings.json")
    }

    static func load(from url: URL) -> AppSettings? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        do {
            return try JSONDecoder().decode(AppSettings.self, from: data)
        } catch {
            let aside = setAside(invalidFile: url)
            AppLog.shared.error(
                "settings",
                "settings.json is invalid — using defaults"
                    + (aside.map { ", the file was kept as \($0.lastPathComponent)" } ?? "")
                    + ": \(error)")
            return nil
        }
    }

    /// Keep a copy of a settings file that would not decode. Defaults
    /// are about to take its place in memory, and the first save writes
    /// them over the file — a typo in a hand edit must not cost every
    /// setting that was in it.
    private static func setAside(invalidFile url: URL) -> URL? {
        let stamp = DateFormatter()
        stamp.dateFormat = "yyyyMMdd-HHmmss"
        stamp.locale = Locale(identifier: "en_US_POSIX")
        let aside = url.deletingLastPathComponent().appendingPathComponent(
            "\(url.deletingPathExtension().lastPathComponent).invalid-\(stamp.string(from: Date())).\(url.pathExtension)")
        do {
            if FileManager.default.fileExists(atPath: aside.path) { return aside }
            try FileManager.default.copyItem(at: url, to: aside)
            return aside
        } catch {
            return nil
        }
    }

    /// Mutate-and-save. The JSON is written pretty-printed and stable so
    /// hand edits diff cleanly.
    public func update(_ mutate: (inout AppSettings) -> Void) {
        lock.lock()
        var updated = settings
        mutate(&updated)
        settings = updated
        // Under the same lock, so two quick updates move the log in the
        // order they changed the settings; set after unlocking, the older
        // one could land last and leave the log in a folder the settings
        // no longer name. The log never asks the store, so the lock order
        // is always store, then log.
        if drivesLogFile { AppLog.shared.setFileDirectory(updated.logDirectory) }
        lock.unlock()

        // Saves used to run unordered after the lock was released: two
        // quick updates could write A after B, leaving the file behind
        // memory and losing B at the next launch.
        saveLock.lock()
        defer { saveLock.unlock() }
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(current)
            try FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: fileURL, options: .atomic)
        } catch {
            AppLog.shared.error("settings", "could not save settings.json: \(error)")
        }
    }

    /// One-time migration of the pre-settings seek-distance preference.
    public func migrateLegacySkip(from appDatabase: AppDatabase) {
        migrateLegacySkipForTesting(from: appDatabase)
    }

    func migrateLegacySkipForTesting(from appDatabase: AppDatabase) {
        guard !FileManager.default.fileExists(atPath: fileURL.path),
              let raw = try? appDatabase.preference("playbackSkips"),
              let legacy = try? JSONDecoder().decode(SkipSettings.self, from: Data(raw.utf8))
        else { return }
        update { $0.skip = legacy }
        AppLog.shared.info("settings", "migrated seek distances into settings.json")
    }
}

/// The Tag Analysis candidate table's fixed columns, points. Per-key
/// tolerant like every setting: a file from before a column existed
/// keeps that column's default, and a hand-edited value is clamped so
/// no column can vanish or swallow the window.
public struct TagAnalysisColumnWidths: Codable, Equatable, Sendable {
    public static let minimum: Double = 32
    public static let maximum: Double = 600

    public var key: Double
    public var readers: Double
    public var seen: Double
    public var suggestion: Double

    public init(key: Double = 110, readers: Double = 96, seen: Double = 48, suggestion: Double = 190) {
        self.key = key
        self.readers = readers
        self.seen = seen
        self.suggestion = suggestion
    }

    public static func clamped(_ width: Double) -> Double {
        min(maximum, max(minimum, width))
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = TagAnalysisColumnWidths()
        key = Self.clamped(try container.decodeIfPresent(Double.self, forKey: .key) ?? defaults.key)
        readers = Self.clamped(
            try container.decodeIfPresent(Double.self, forKey: .readers) ?? defaults.readers)
        seen = Self.clamped(try container.decodeIfPresent(Double.self, forKey: .seen) ?? defaults.seen)
        suggestion = Self.clamped(
            try container.decodeIfPresent(Double.self, forKey: .suggestion) ?? defaults.suggestion)
    }
}

/// A value this build cannot read costs that one setting, not the file.
/// `decodeIfPresent` tolerates a MISSING key but throws on a value it
/// does not recognise — a case a newer build added, a hand-edit typo —
/// and one throw here used to reset every setting to its default.
struct LenientDecodable<T: Decodable>: Decodable {
    let value: T?
    init(from decoder: Decoder) throws {
        value = try? T(from: decoder)
    }
}

extension KeyedDecodingContainer {
    func lenient<T: Decodable>(_ type: T.Type, forKey key: Key) -> T? {
        do {
            return try decodeIfPresent(type, forKey: key)
        } catch {
            AppLog.shared.warning(
                "settings", "settings.json: \(key.stringValue) could not be read, using its default: \(error)")
            return nil
        }
    }
}
