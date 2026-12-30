import Foundation
import Testing

@testable import SightsAndSoundsApp

/// The draggable dividers beside every side panel, as arithmetic.
@Suite struct SidePanelSplitTests {
    @Test func draggingTheDividerWidensThePanelItBorders() {
        var left = SidePanelDrag()
        // Translation is measured from where the drag began, so two
        // reports of one drag do not add up.
        #expect(left.width(of: .organiseFolders, from: 320, translation: 100, side: .leading, total: 1200) == 420)
        #expect(left.width(of: .organiseFolders, from: 420, translation: 150, side: .leading, total: 1200) == 470)
        left.end()
        #expect(left.width(of: .organiseFolders, from: 470, translation: -50, side: .leading, total: 1200) == 420)

        var right = SidePanelDrag()
        #expect(right.width(of: .jobDetails, from: 322, translation: -100, side: .trailing, total: 1200) == 422)
    }

    @Test(arguments: SidePanel.allCases) func neitherSideCanBeDraggedAway(_ panel: SidePanel) {
        var drag = SidePanelDrag()
        #expect(drag.width(of: panel, from: 300, translation: -900, side: .leading, total: 1200) == panel.floor)
        #expect(drag.width(of: panel, from: 300, translation: 5000, side: .leading, total: 1200)
            == 1200 - panel.restFloor)
    }

    /// A width saved in a large window is narrowed in a small one, and in
    /// the smallest window each opens at, a panel still has its usual one.
    @Test func aSavedWidthFitsASmallerWindow() {
        #expect(SidePanel.jobDetails.fitted(1500, total: 2400) == 1500)
        #expect(SidePanel.jobDetails.fitted(1500, total: 900) == 500)
        #expect(SidePanel.jobDetails.fitted(1500, total: 100) == SidePanel.jobDetails.floor)
        let smallest: [(SidePanel, CGFloat)] = [
            (.organiseFolders, 940), (.organisePlan, 940), (.jobDetails, 900), (.importFolders, 900),
            (.importStaging, 900 - 264 - 5), (.operationList, 980), (.operationDetails, 980 - 250 - 5),
            (.tagManagerCategories, 980), (.tagManagerInspector, 980 - 246 - 5), (.playbackIssues, 860),
            (.maintenance, 960), (.newLibrarySteps, 900),
        ]
        for (panel, total) in smallest {
            #expect(panel.fitted(panel.standardWidth, total: total) == panel.standardWidth, "\(panel)")
        }
    }
}
