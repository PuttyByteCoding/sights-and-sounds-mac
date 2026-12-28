import SightsAndSoundsKit
import Testing

@testable import SightsAndSoundsApp

/// The Library menu is where the app's windows are opened from: the grid
/// toolbar carried an icon for each and had no room left for the grid's
/// own controls.
@Suite @MainActor struct LibraryMenuTests {
    @Test func everyDestinationIsInTheMenuOnce() {
        let listed = LibraryMenu.entries.map(\.destination)
        #expect(Set(listed) == Set(Destination.allCases))
        #expect(listed.count == Destination.allCases.count)
    }

    @Test func noTwoEntriesShareAKeyAndMacOSsOwnIsLeftAlone() {
        let keys = LibraryMenu.entries.compactMap(\.key)
        #expect(Set(keys).count == keys.count, "\(keys)")
        // ⌥⌘8 is Accessibility Zoom.
        #expect(!keys.contains("8"))
    }

    /// Background Tasks and the log are the app's, not a library's: they
    /// open with no library in front.
    @Test func onlyTheAppsOwnWindowsOpenWithoutALibrary() {
        let free = LibraryMenu.entries.map(\.destination).filter { !$0.needsALibrary }
        #expect(Set(free) == [.backgroundTasks, .log])
        #expect(Destination.log.title == "Log Viewer")
    }
}
