import SightsAndSoundsKit
import SwiftUI

/// Every side panel with a divider to drag. The raw value is the name its
/// width is kept under in settings.json.
enum SidePanel: String, CaseIterable {
    case organiseFolders, organisePlan
    case jobDetails
    case importFolders, importStaging
    case operationList, operationDetails
    case tagManagerCategories, tagManagerInspector
    case playbackIssues
    case maintenance
    case newLibrarySteps
    case playerQueueRail

    /// The width it has until it is dragged, and after a double-click.
    var standardWidth: CGFloat {
        switch self {
        case .organiseFolders: 320
        case .organisePlan: 300
        case .jobDetails: 322
        case .importFolders: 264
        case .importStaging: 340
        case .operationList: 250
        case .operationDetails: 296
        case .tagManagerCategories: 246
        case .tagManagerInspector: 326
        case .playbackIssues: 262
        case .maintenance: 310
        case .newLibrarySteps: 250
        case .playerQueueRail: 200
        }
    }

    var floor: CGFloat { self == .playerQueueRail ? 140 : 220 }

    /// What is left for the rest of the window. A panel with another on
    /// the far side leaves room for that one too.
    var restFloor: CGFloat {
        switch self {
        case .importStaging: 280
        case .importFolders: 280 + SidePanel.importStaging.floor
        case .operationList: 320 + SidePanel.operationDetails.floor
        case .tagManagerCategories: 320 + SidePanel.tagManagerInspector.floor
        case .jobDetails, .maintenance: 400
        default: 320
        }
    }

    /// The width that leaves both sides usable. One saved in a large
    /// window can be more than a small one has room for.
    func fitted(_ width: CGFloat, total: CGFloat) -> CGFloat {
        max(floor, min(width, total - restFloor))
    }

    var savedWidth: CGFloat {
        AppSettingsStore.shared.current.panelWidths[rawValue].map { CGFloat($0) } ?? standardWidth
    }

    func save(_ width: CGFloat) {
        AppSettingsStore.shared.update { $0.panelWidths[rawValue] = Double(width) }
    }
}

/// A side panel, a divider to drag, and the rest of the window. The panel
/// keeps the width it was dragged to; the rest takes what is left. For a
/// panel on each side, one of these goes in the other's rest.
struct SidePanelSplit<Panel: View, Rest: View>: View {
    let panel: SidePanel
    let side: HorizontalEdge
    @ViewBuilder let content: Panel
    @ViewBuilder let rest: Rest

    @State private var width: CGFloat
    @State private var drag = SidePanelDrag()

    init(
        _ panel: SidePanel, side: HorizontalEdge,
        @ViewBuilder content: () -> Panel, @ViewBuilder rest: () -> Rest
    ) {
        self.panel = panel
        self.side = side
        self.content = content()
        self.rest = rest()
        _width = State(initialValue: panel.savedWidth)
    }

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
        content
            .frame(width: panel.fitted(width, total: total))
            .frame(maxHeight: .infinity)
    }

    private func handle(_ total: CGFloat) -> some View {
        VerticalResizeHandle(
            onDrag: { width = drag.width(of: panel, from: width, translation: $0, side: side, total: total) },
            onEnd: {
                // The end of the drag is the moment to save, not each pixel.
                drag.end()
                panel.save(width)
            },
            onDoubleClick: {
                width = panel.standardWidth
                panel.save(width)
            })
            .help("Drag to resize; double-click for the usual width")
    }
}

/// One drag of a divider. The translation counts from where the drag
/// began, so the width it began at is kept until it ends.
struct SidePanelDrag {
    private var base: CGFloat?

    mutating func width(
        of panel: SidePanel, from current: CGFloat, translation: CGFloat, side: HorizontalEdge, total: CGFloat
    ) -> CGFloat {
        let start = base ?? panel.fitted(current, total: total)
        base = start
        return panel.fitted(start + (side == .leading ? translation : -translation), total: total).rounded()
    }

    mutating func end() { base = nil }
}
