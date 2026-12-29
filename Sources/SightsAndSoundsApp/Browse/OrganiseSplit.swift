import SwiftUI

/// Two columns with a divider to drag: one keeps the width it was
/// dragged to, the other takes the rest.
struct OrganiseSplit<Column: View, Rest: View>: View {
    /// Which side of the divider the sized column is on.
    let side: HorizontalEdge
    @Binding var width: Double
    let standardWidth: Double
    /// The drag ended: the moment to save, not once per pixel.
    let onSettled: () -> Void
    @ViewBuilder let column: Column
    @ViewBuilder let rest: Rest

    @State private var drag = OrganiseSplitDrag()

    var body: some View {
        GeometryReader { proxy in
            HStack(spacing: 0) {
                if side == .leading {
                    sized(proxy.size.width)
                    handle(proxy.size.width)
                }
                rest.frame(maxWidth: .infinity, maxHeight: .infinity)
                if side == .trailing {
                    handle(proxy.size.width)
                    sized(proxy.size.width)
                }
            }
        }
    }

    private func sized(_ total: CGFloat) -> some View {
        column
            .frame(width: OrganiseSplitDrag.fitted(width, total: total))
            .frame(maxHeight: .infinity)
            .background(Theme.Surface.raised)
    }

    private func handle(_ total: CGFloat) -> some View {
        VerticalResizeHandle(
            onDrag: { width = drag.width(from: width, translation: $0, side: side, total: total) },
            onEnd: {
                drag.end()
                onSettled()
            },
            onDoubleClick: {
                width = standardWidth
                onSettled()
            })
            .help("Drag to see longer names; double-click for the usual width")
    }
}

/// One drag of the divider. The translation counts from where the drag
/// began, so the width it began at is kept until it ends.
struct OrganiseSplitDrag {
    static let columnFloor: CGFloat = 220
    static let restFloor: CGFloat = 320

    private var base: CGFloat?

    /// The width that leaves both columns usable. A width saved in a large
    /// window can be more than a small one has room for.
    static func fitted(_ width: CGFloat, total: CGFloat) -> CGFloat {
        max(columnFloor, min(width, total - restFloor))
    }

    mutating func width(
        from current: CGFloat, translation: CGFloat, side: HorizontalEdge, total: CGFloat
    ) -> CGFloat {
        let start = base ?? Self.fitted(current, total: total)
        base = start
        return Self.fitted(start + (side == .leading ? translation : -translation), total: total).rounded()
    }

    mutating func end() { base = nil }
}
