#if canImport(AVFoundation)
import Foundation
import CoreGraphics
import VideoToolbox
@preconcurrency import AVFoundation

struct VideoBookendOutputColor: Hashable, Sendable {
    var primaries: String = AVVideoColorPrimaries_ITU_R_709_2
    var transfer: String = AVVideoTransferFunction_ITU_R_709_2
    var matrix: String = AVVideoYCbCrMatrix_ITU_R_709_2
    var isHDR: Bool { transfer == AVVideoTransferFunction_ITU_R_2100_HLG || transfer == AVVideoTransferFunction_SMPTE_ST_2084_PQ }
    var properties: [String: Any] {
        [AVVideoColorPrimariesKey: primaries, AVVideoTransferFunctionKey: transfer, AVVideoYCbCrMatrixKey: matrix]
    }
    var colorSpace: CGColorSpace? {
        if transfer == AVVideoTransferFunction_ITU_R_2100_HLG { return CGColorSpace(name: CGColorSpace.itur_2100_HLG) }
        if transfer == AVVideoTransferFunction_SMPTE_ST_2084_PQ { return CGColorSpace(name: CGColorSpace.itur_2100_PQ) }
        if primaries == AVVideoColorPrimaries_P3_D65 { return CGColorSpace(name: CGColorSpace.displayP3) }
        if primaries == AVVideoColorPrimaries_ITU_R_2020 { return CGColorSpace(name: CGColorSpace.itur_2020) }
        return CGColorSpace(name: CGColorSpace.itur_709)
    }
    static func load(from track: AVAssetTrack) async throws -> Self {
        var result = Self()
        if let format = try await track.load(.formatDescriptions).first {
            let values = (CMFormatDescriptionGetExtensions(format) as NSDictionary?) ?? [:]
            result.primaries = values[kCMFormatDescriptionExtension_ColorPrimaries] as? String ?? result.primaries
            result.transfer = values[kCMFormatDescriptionExtension_TransferFunction] as? String ?? result.transfer
            result.matrix = values[kCMFormatDescriptionExtension_YCbCrMatrix] as? String ?? result.matrix
        }
        return result
    }
}

#if canImport(UIKit)
import UIKit

/// Session-owned cache. No persistent presets or global media storage.
@MainActor
final class VideoBookendSession {
    private struct Key: Hashable {
        let configuration: VideoBookendConfiguration
        let width: Int
        let height: Int
        let fps: Double
        let color: VideoBookendOutputColor
    }
    private var cache: [Key: URL] = [:]
    private var files: [URL] = []
    deinit { for url in files { try? FileManager.default.removeItem(at: url) } }

    func addingBookends(to clips: [TransitionClip], source: AVAsset,
                        intro: VideoBookendConfiguration?, outro: VideoBookendConfiguration?,
                        progress: @escaping @Sendable (Float) -> Void = { _ in }) async throws -> [TransitionClip] {
        guard intro != nil || outro != nil else { return clips }
        guard let track = try await source.loadTracks(withMediaType: .video).first else { throw VideoCutExporter.ExportError.missingVideoTrack }
        let natural = try await track.load(.naturalSize)
        let transform = try await track.load(.preferredTransform)
        let bounds = CGRect(origin: .zero, size: natural).applying(transform).standardized
        let color = try await VideoBookendOutputColor.load(from: track)
        let rate = Double(try await track.load(.nominalFrameRate))
        let fps = rate.isFinite && rate > 0 ? rate : 30
        let size = CGSize(width: max(2, (bounds.width / 2).rounded() * 2), height: max(2, (bounds.height / 2).rounded() * 2))
        var result = clips
        if let intro { result.insert(try await clip(intro, size: size, fps: fps, color: color, progress: { progress($0 * 0.5) }), at: 0) }
        if let outro { result.append(try await clip(outro, size: size, fps: fps, color: color, progress: { progress(0.5 + $0 * 0.5) })) }
        progress(1)
        return result
    }

    private func clip(_ value: VideoBookendConfiguration, size: CGSize, fps: Double, color: VideoBookendOutputColor,
                      progress: @escaping @Sendable (Float) -> Void) async throws -> TransitionClip {
        let c = value.validated
        var visual = c
        visual.audioData = nil
        visual.audioVolume = 1; visual.audioFadeIn = 0; visual.audioFadeOut = 0
        let key = Key(configuration: visual, width: Int(size.width), height: Int(size.height), fps: fps, color: color)
        let url: URL
        if let existing = cache[key], FileManager.default.fileExists(atPath: existing.path) { url = existing }
        else {
            url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathExtension("mp4")
            files.append(url)
            let task = Task.detached(priority: .userInitiated) {
                try await Self.render(visual, size: size, fps: fps, color: color, to: url, progress: progress)
            }
            try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
            cache[key] = url
        }
        var audioURL: URL?
        if let data = c.audioData {
            let ext = c.audioFileExtension.filter { $0.isLetter || $0.isNumber }
            let audio = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathExtension(ext.isEmpty ? "m4a" : ext)
            try data.write(to: audio, options: .atomic)
            files.append(audio)
            guard !(try await AVURLAsset(url: audio).loadTracks(withMediaType: .audio)).isEmpty else {
                throw VideoCutExporter.ExportError.noOutputContent
            }
            audioURL = audio
        }
        return TransitionClip(asset: AVURLAsset(url: url),
                              timeRange: CMTimeRange(start: .zero, duration: CMTime(seconds: c.duration, preferredTimescale: 60000)),
                              isBookend: true, audioURL: audioURL, audioVolume: Float(c.audioVolume),
                              audioFadeIn: c.audioFadeIn, audioFadeOut: c.audioFadeOut)
    }

    private nonisolated static func render(_ c: VideoBookendConfiguration, size: CGSize, fps: Double, color: VideoBookendOutputColor, to url: URL,
                                          progress: @escaping @Sendable (Float) -> Void) async throws {
        let renderer = VideoBookendRenderer(configuration: c, size: size)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        var settings: [String: Any] = [
            AVVideoCodecKey: color.isHDR ? AVVideoCodecType.hevc : AVVideoCodecType.h264,
            AVVideoWidthKey: Int(size.width), AVVideoHeightKey: Int(size.height),
            AVVideoColorPropertiesKey: color.properties
        ]
        if color.isHDR {
            settings[AVVideoCompressionPropertiesKey] = [AVVideoProfileLevelKey: kVTProfileLevel_HEVC_Main10_AutoLevel]
        }
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: color.isHDR ? kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange : kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: Int(size.width), kCVPixelBufferHeightKey as String: Int(size.height),
            kCVPixelBufferIOSurfacePropertiesKey as String: [:]
        ])
        guard writer.canAdd(input) else { throw VideoCutExporter.ExportError.cannotCreateExportSession }
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? VideoCutExporter.ExportError.cannotCreateExportSession }
        writer.startSession(atSourceTime: .zero)
        do {
            let count = Int(ceil(c.duration * fps))
            for index in 0..<count {
                try Task.checkCancellation()
                while !input.isReadyForMoreMediaData {
                    try Task.checkCancellation()
                    guard writer.status == .writing else { throw writer.error ?? VideoCutExporter.ExportError.cannotCreateExportSession }
                    try await Task.sleep(nanoseconds: 2_000_000)
                }
                try autoreleasepool {
                    guard let pool = adaptor.pixelBufferPool else { throw VideoCutExporter.ExportError.cannotCreateExportSession }
                    var buffer: CVPixelBuffer?
                    guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer) == kCVReturnSuccess, let buffer else { throw VideoCutExporter.ExportError.cannotCreateExportSession }
                    let image = renderer.frame(at: Double(index) / fps)
                    VideoBookendRenderer.context.render(image, to: buffer, bounds: image.extent, colorSpace: color.colorSpace)
                    guard adaptor.append(buffer, withPresentationTime: CMTime(seconds: Double(index) / fps, preferredTimescale: 60000)) else {
                        throw writer.error ?? VideoCutExporter.ExportError.cannotCreateExportSession
                    }
                }
                if index % 10 == 0 { progress(Float(index + 1) / Float(count)) }
            }
            writer.endSession(atSourceTime: CMTime(seconds: c.duration, preferredTimescale: 60000))
            input.markAsFinished()
            await writer.finishWriting()
            try Task.checkCancellation()
            guard writer.status == .completed else { throw writer.error ?? VideoCutExporter.ExportError.cannotCreateExportSession }
        } catch {
            writer.cancelWriting()
            try? FileManager.default.removeItem(at: url)
            throw error
        }
    }
}
#endif

#endif
