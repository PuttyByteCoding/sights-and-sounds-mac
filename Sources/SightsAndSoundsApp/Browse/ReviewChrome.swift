import SwiftUI

/// What Items to Delete and Items with Playback issues draw alike: one
/// line saying how much is here, what this pass has done, and what the
/// window promises about your files.
struct ReviewHeader: View {
    let headline: String
    let resolved: Int
    let resolvedWord: String
    let safety: String

    var body: some View {
        HStack(spacing: 12) {
            Text(headline)
                .font(Theme.mono(11))
                .foregroundStyle(Theme.Text.quaternary)
            if resolved > 0 {
                Text("\(resolved) \(resolvedWord) this pass")
                    .font(Theme.mono(10.5))
                    .foregroundStyle(Theme.Status.green)
            }
            Spacer()
            // The promise of the screen, not decoration: readable.
            Text(safety)
                .font(Theme.ui(11.5))
                .foregroundStyle(Theme.Text.tertiary)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .overlay(alignment: .bottom) {
            Rectangle().fill(Theme.Border.standard).frame(height: 1)
        }
    }
}

/// The middle of either window when there is nothing to show.
struct ReviewEmpty: View {
    let title: String
    let detail: String

    var body: some View {
        VStack(spacing: 6) {
            Text(title)
                .font(Theme.ui(15, .semibold))
                .foregroundStyle(Theme.Text.quaternary)
            Text(detail)
                .font(Theme.ui(12.5))
                .foregroundStyle(Theme.Text.meta)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 460)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

extension View {
    /// The bar at the foot, with the window's one decision in it.
    func reviewFooter() -> some View {
        padding(.horizontal, 14)
            .frame(height: 62)
            .background(Theme.Surface.toolbar)
            .overlay(alignment: .top) {
                Rectangle().fill(Theme.Border.standard).frame(height: 1)
            }
    }
}
