import Observation
import SightsAndSoundsKit
import SwiftUI

/// Which pane the Settings window and each library's properties show.
/// Outside those windows, so the command palette can open one at the
/// right pane, also when it is open already.
@Observable @MainActor
final class PaneRequests {
    static let shared = PaneRequests()

    var settingsTab: SettingsTab = .general
    var propertiesTabs: [UUID: LibraryPropertiesView.Tab] = [:]
}

/// The panes of Settings: the app's own first, then a library's.
enum SettingsTab: CaseIterable {
    case general, importing, playback, jobs, repair, remoteAccess, categories, searchString, libraryImport

    var title: String {
        switch self {
        case .general: "General"
        case .importing: "Import"
        case .playback: "Playback"
        case .jobs: "Jobs"
        case .repair: "Repair"
        case .remoteAccess: "Remote Access"
        case .categories: "Tag Category Configuration"
        case .searchString: "Search String"
        case .libraryImport: "Library Import"
        }
    }

    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .importing: "square.and.arrow.down"
        case .playback: "play.circle"
        case .jobs: "gearshape.2"
        case .repair: "bandage"
        case .remoteAccess: "lock.laptopcomputer"
        case .categories: "tag"
        case .searchString: "magnifyingglass"
        case .libraryImport: "square.and.arrow.down.on.square"
        }
    }

    /// What is set there, by the names it has there, for the palette.
    var settings: [String] {
        switch self {
        case .general:
            ["Pasted title case gets its spaces back", "Open libraries sorted by", "Backups folder",
             "Log files folder", "Thumbnail cache folder"]
        case .importing: ["File types imported into libraries"]
        case .playback:
            ["Start videos muted", "Video position", "Loop videos", "Move to the next item after marking",
             "Move to the next item after clearing", "Keyboard map", "Laptop numpad",
             "Top-row digits stamp their bound tags", "Player chrome", "Seek distances", "Fixed keys"]
        case .jobs: ["OCR text scanning", "What Vision is told"]
        case .repair: ["Repair tools", "Repair recipes"]
        case .remoteAccess: ["Pair a Mac", "Approved Macs"]
        case .categories: []
        case .searchString: ["Web search URL", "Firefox profile"]
        case .libraryImport: ["Use MD5 for duplicate detection", "Imported file extensions"]
        }
    }
}
