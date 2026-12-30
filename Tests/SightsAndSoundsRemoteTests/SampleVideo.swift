import Foundation
import SightsAndSoundsKit

/// A real video for a test to use, encoded the first time it is asked
/// for and copied after that.
///
/// Videos are encoded one at a time (`DemoMediaFactory`). Every test used
/// to encode its own, though most ask for the same few clips, so the
/// tests stood in a queue, and the ones with a time limit failed for
/// having stood in it: a different one each time, whenever the machine
/// was busy.
///
/// The one test of the encoder itself calls `DemoMediaFactory`.
enum SampleVideo {
    /// The same as `DemoMediaFactory.writeVideo`, a copy being a file of
    /// the test's own.
    static func write(
        to url: URL, seconds: Double = 4, variant: Int = 0, overlayText: String? = nil
    ) async throws {
        let made = try await Shelf.shared.video(
            Shelf.Clip(seconds: seconds, variant: variant, overlayText: overlayText))
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
        try FileManager.default.copyItem(at: made, to: url)
    }

    private actor Shelf {
        struct Clip: Hashable {
            let seconds: Double
            let variant: Int
            let overlayText: String?
        }

        static let shared = Shelf()
        /// This run's own, and gone with it.
        static let folder: URL = {
            let folder = FileManager.default.temporaryDirectory
                .appendingPathComponent("sas-sample-videos-\(UUID().uuidString)", isDirectory: true)
            atexit { try? FileManager.default.removeItem(at: Shelf.folder) }
            return folder
        }()

        private var clips: [Clip: Task<URL, any Error>] = [:]

        func video(_ clip: Clip) async throws -> URL {
            if let being = clips[clip] { return try await being.value }
            let url = Self.folder.appendingPathComponent("\(clips.count).mp4")
            // Its own task: a test that is stopped does not stop the clip
            // others are waiting for.
            let making = Task.detached {
                try await DemoMediaFactory.writeVideo(
                    to: url, seconds: clip.seconds, variant: clip.variant, overlayText: clip.overlayText)
                return url
            }
            clips[clip] = making
            return try await making.value
        }
    }
}
