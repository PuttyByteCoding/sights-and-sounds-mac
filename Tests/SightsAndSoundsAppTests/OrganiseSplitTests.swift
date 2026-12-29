import Foundation
import Testing

@testable import SightsAndSoundsApp

/// The Organise window's draggable dividers, as arithmetic.
@Suite struct OrganiseSplitTests {
    @Test func draggingTheDividerWidensTheColumnItBorders() {
        var left = OrganiseSplitDrag()
        // Translation is measured from where the drag began, so two
        // reports of one drag do not add up.
        #expect(left.width(from: 320, translation: 100, side: .leading, total: 1200) == 420)
        #expect(left.width(from: 420, translation: 150, side: .leading, total: 1200) == 470)
        left.end()
        #expect(left.width(from: 470, translation: -50, side: .leading, total: 1200) == 420)

        var right = OrganiseSplitDrag()
        #expect(right.width(from: 300, translation: -100, side: .trailing, total: 1200) == 400)
    }

    @Test func neitherSideCanBeDraggedAway() {
        var drag = OrganiseSplitDrag()
        #expect(drag.width(from: 320, translation: -900, side: .leading, total: 1200) == OrganiseSplitDrag.columnFloor)
        #expect(drag.width(from: 320, translation: 5000, side: .leading, total: 1200)
            == 1200 - OrganiseSplitDrag.restFloor)
    }

    /// A width saved in a large window is narrowed in a small one.
    @Test func aSavedWidthFitsASmallerWindow() {
        #expect(OrganiseSplitDrag.fitted(1500, total: 2400) == 1500)
        #expect(OrganiseSplitDrag.fitted(1500, total: 940) == 940 - OrganiseSplitDrag.restFloor)
        #expect(OrganiseSplitDrag.fitted(1500, total: 100) == OrganiseSplitDrag.columnFloor)
    }
}
