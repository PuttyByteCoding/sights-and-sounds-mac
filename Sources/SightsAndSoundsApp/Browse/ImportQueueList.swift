import SightsAndSoundsKit
import SwiftUI

/// Every import asked for in this library: what is running and how far
/// it is, what waits behind it, and how the others ended. It sits at the
/// foot of the Import window on every step.
struct ImportQueueList: View {
    let queue: ImportQueue
    let onRetry: (ImportQueue.Entry) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Rectangle().fill(Theme.Border.standard).frame(height: 1)
            header
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(queue.entries) { entry in
                        ImportQueueRow(
                            entry: entry,
                            onCancel: { queue.cancel(entry.id) },
                            onRetry: { onRetry(entry) })
                    }
                }
            }
            .frame(maxHeight: 132)
            .fixedSize(horizontal: false, vertical: true)
        }
        .background(Theme.Surface.raised)
    }

    private var header: some View {
        HStack(spacing: 8) {
            Text("Imports").modifier(Theme.sectionLabel())
            Text(Self.summary(active: queue.active.count, settled: queue.settledIDs.count))
                .font(Theme.ui(11))
                .foregroundStyle(Theme.Text.meta)
            Spacer()
            Button("Clear Finished") { queue.clearSettled() }
                .buttonStyle(SecondaryButtonStyle(compact: true))
                .disabled(queue.settledIDs.isEmpty)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
    }

    static func summary(active: Int, settled: Int) -> String {
        guard active > 0 else { return "all done" }
        return settled > 0 ? "\(active) to go · \(settled) done" : "\(active) to go"
    }
}

private struct ImportQueueRow: View {
    let entry: ImportQueue.Entry
    let onCancel: () -> Void
    let onRetry: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Text(entry.title)
                .font(Theme.ui(12))
                .foregroundStyle(Theme.Text.primary)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(width: 260, alignment: .leading)
                .help(entry.title)
            status
                .frame(maxWidth: .infinity, alignment: .leading)
            action
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 4)
    }

    @ViewBuilder private var status: some View {
        if let outcome = entry.outcome {
            Text(outcome.line)
                .font(Theme.ui(11.5))
                .foregroundStyle(entry.landed ? Theme.Status.green : Theme.Status.orange)
                .lineLimit(1)
                .truncationMode(.tail)
                .help(outcome.line)
        } else if entry.run.isCancelled {
            Text("Stopping…").font(Theme.ui(11.5)).foregroundStyle(Theme.Text.meta)
        } else if entry.run.hasStarted, let progress = entry.run.progress {
            HStack(spacing: 8) {
                ThemeProgressBar.determinate(progress.current, of: progress.total, running: true)
                    .frame(maxWidth: 220)
                Text("\(progress.current) of \(progress.total)")
                    .font(Theme.mono(11))
                    .foregroundStyle(Theme.Text.quaternary)
            }
        } else {
            Text("Waiting · \(entry.paths.count) files")
                .font(Theme.ui(11.5))
                .foregroundStyle(Theme.Text.meta)
        }
    }

    @ViewBuilder private var action: some View {
        if entry.isActive {
            Button("Stop", action: onCancel)
                .buttonStyle(SecondaryButtonStyle(compact: true))
                .disabled(entry.run.isCancelled)
                .help("Stops this import between files. What is already in stays in.")
        } else if !entry.landed {
            Button("Try Again", action: onRetry)
                .buttonStyle(SecondaryButtonStyle(compact: true))
                .help("Import the same files again, with the same tags")
        }
    }
}
