import Foundation

#if canImport(AVFoundation)
@preconcurrency import AVFoundation

@MainActor
public final class VideoCutExporter {
    public enum ExportError: LocalizedError {
        case missingVideoTrack
        case cannotCreateExportSession
        case noOutputContent
        case unsupportedOutputType

        public var errorDescription: String? {
            switch self {
            case .missingVideoTrack:
                return "The source video doesn’t contain a video track."
            case .cannotCreateExportSession:
                return "The export session couldn’t be created."
            case .noOutputContent:
                return "Add at least one valid cut before exporting."
            case .unsupportedOutputType:
                return "The source can’t be exported as MP4."
            }
        }
    }

    private let merger = VideoMerger()
    private var exportTask: Task<Void, Never>?

    public init() {}

    deinit {
        exportTask?.cancel()
    }

    public func cancel() {
        exportTask?.cancel()
        merger.cancelMerge()
        exportTask = nil
    }

    public func export(
        sourceURL: URL,
        cuts: [VideoCut],
        outputURL: URL,
        progress: @escaping @Sendable (Float) -> Void,
        completion: @escaping @Sendable (Result<URL, Error>) -> Void
    ) {
        export(
            sourceURL: sourceURL,
            cuts: cuts,
            transitionSettings: VideoTransitionSettings(),
            outputURL: outputURL,
            progress: progress,
            completion: completion
        )
    }

    public func export(
        sourceURL: URL,
        cuts: [VideoCut],
        transitionSettings: VideoTransitionSettings,
        outputURL: URL,
        progress: @escaping @Sendable (Float) -> Void,
        completion: @escaping @Sendable (Result<URL, Error>) -> Void
    ) {
        cancel()
        exportTask = Task { [weak self] in
            guard let self else { return }

            defer { self.exportTask = nil }

            do {
                progress(0)
                let asset = AVURLAsset(url: sourceURL)
                let duration = try await asset.load(.duration).seconds
                let selectedCuts = VideoCutValidator.clampedCuts(
                    cuts,
                    duration: duration
                )
                guard !selectedCuts.isEmpty else {
                    throw ExportError.noOutputContent
                }

                let videoTracks = try await asset.loadTracks(withMediaType: .video)
                guard !videoTracks.isEmpty else {
                    throw ExportError.missingVideoTrack
                }

                // One composition straight from the source: every cut becomes a
                // clip time range, so the video is encoded once instead of twice.
                let clips = selectedCuts.map { cut in
                    TransitionClip(
                        asset: asset,
                        timeRange: CMTimeRange(
                            start: CMTime(seconds: cut.startTime, preferredTimescale: 600),
                            end: CMTime(seconds: cut.endTime, preferredTimescale: 600)
                        )
                    )
                }

                try Task.checkCancellation()
                let url = try await merger.mergeClips(
                    clips,
                    outputURL: outputURL,
                    transitionSettings: transitionSettings,
                    estimatedOutputBytes: Self.estimatedOutputBytes(
                        sourceURL: sourceURL,
                        sourceDuration: duration,
                        cuts: selectedCuts
                    ),
                    progress: progress
                )

                try Task.checkCancellation()
                progress(1)
                completion(.success(url))
            } catch {
                VideoCutFileManager.remove(outputURL)
                completion(.failure(error))
            }
        }
    }

    /// Rough output size: source file size scaled by the fraction of the video kept.
    private nonisolated static func estimatedOutputBytes(
        sourceURL: URL,
        sourceDuration: TimeInterval,
        cuts: [VideoCut]
    ) -> Int64 {
        guard sourceDuration > 0,
              let values = try? sourceURL.resourceValues(forKeys: [.fileSizeKey]),
              let fileSize = values.fileSize else { return 0 }
        let keptDuration = cuts.reduce(0) { $0 + max(0, $1.endTime - $1.startTime) }
        let fraction = min(1, keptDuration / sourceDuration)
        return Int64(Double(fileSize) * fraction)
    }
}
#endif
