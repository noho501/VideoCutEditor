import Foundation

#if canImport(UIKit) && canImport(AVFoundation)
import UIKit
import AVFoundation

public actor TimelineThumbnailProvider {
    private let generator: AVAssetImageGenerator
    private let cache = NSCache<NSNumber, UIImage>()
    private let timescale: CMTimeScale = 600

    public init(assetURL: URL) {
        self.generator = Self.makeGenerator(assetURL: assetURL)
        cache.countLimit = 96
        cache.totalCostLimit = 24 * 1_024 * 1_024
    }

    public func thumbnail(at time: TimeInterval, cacheKey: Int? = nil) async -> UIImage? {
        guard !Task.isCancelled else { return nil }

        let key = NSNumber(value: cacheKey ?? Int((time * 10).rounded()))
        if let cached = cache.object(forKey: key) {
            return cached
        }

        let requestedTime = CMTime(seconds: max(0, time), preferredTimescale: timescale)
        // Reuse the decoder instead of opening the asset for every visible tile.
        let cgImage: CGImage? = await withCheckedContinuation { continuation in
            generator.generateCGImagesAsynchronously(forTimes: [NSValue(time: requestedTime)]) {
                _, image, _, result, _ in
                continuation.resume(returning: result == .succeeded ? image : nil)
            }
        }

        guard !Task.isCancelled, let cgImage else { return nil }
        let image = UIImage(cgImage: cgImage)
        cache.setObject(image, forKey: key, cost: imageCost(image))
        return image
    }

    public func cancelPendingRequests() {
        generator.cancelAllCGImageGeneration()
    }

    public func clearCache() {
        cache.removeAllObjects()
    }

    private nonisolated static func makeGenerator(assetURL: URL) -> AVAssetImageGenerator {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: assetURL))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 288, height: 288)
        let tolerance = CMTime(seconds: 0.25, preferredTimescale: 600)
        generator.requestedTimeToleranceBefore = tolerance
        generator.requestedTimeToleranceAfter = tolerance
        return generator
    }

    private func imageCost(_ image: UIImage) -> Int {
        guard let cgImage = image.cgImage else { return 0 }
        return cgImage.bytesPerRow * cgImage.height
    }
}
#endif
