import Foundation

#if canImport(UIKit) && canImport(AVFoundation) && canImport(Accelerate)
import AVFoundation
import Accelerate
import CoreMedia

public struct AudioWaveformBin: Codable, Equatable, Sendable {
    public let rmsDb: Float
    public let peakDb: Float

    public init(rmsDb: Float, peakDb: Float) {
        self.rmsDb = rmsDb
        self.peakDb = peakDb
    }
}

public struct AudioWaveformChunk: Codable, Equatable, Sendable {
    public let index: Int
    public let startTime: TimeInterval
    public let duration: TimeInterval
    public let bins: [AudioWaveformBin]

    public init(index: Int, startTime: TimeInterval, duration: TimeInterval, bins: [AudioWaveformBin]) {
        self.index = index
        self.startTime = startTime
        self.duration = duration
        self.bins = bins
    }
}

public struct AudioWaveformClimax: Codable, Equatable, Sendable {
    public let startTime: TimeInterval
    public let endTime: TimeInterval

    public init(startTime: TimeInterval, endTime: TimeInterval) {
        self.startTime = startTime
        self.endTime = endTime
    }
}

public actor TimelineAudioWaveformProvider {
    public static let chunkDuration: TimeInterval = 10
    private let samplesPerSecond: Double = 20
    private let assetURL: URL
    private let duration: TimeInterval
    private let cacheDirectory: URL
    private let cacheKey: String
    private var onChunkReady: @Sendable (AudioWaveformChunk) -> Void
    private var onClimaxesChanged: @Sendable ([AudioWaveformClimax]) -> Void

    private var inFlight: [Int: Task<AudioWaveformChunk?, Never>] = [:]
    private var memoryCache: [Int: AudioWaveformChunk] = [:]
    private var processedThroughIndex = -1
    private var queuedChunks: [Int: AudioWaveformChunk] = [:]
    private var recentRms: [Float] = []
    private var climaxes: [AudioWaveformClimax] = []
    private var potentialStart: TimeInterval?
    private var potentialEnd: TimeInterval?
    private var backgroundTask: Task<Void, Never>?
    private var analysisPaused = false

    public init(assetURL: URL, duration: TimeInterval,
                onChunkReady: @escaping @Sendable (AudioWaveformChunk) -> Void = { _ in },
                onClimaxesChanged: @escaping @Sendable ([AudioWaveformClimax]) -> Void = { _ in }) {
        self.assetURL = assetURL
        self.duration = max(duration, 0)
        self.onChunkReady = onChunkReady
        self.onClimaxesChanged = onClimaxesChanged

        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("VideoCutEditor", isDirectory: true)
            .appendingPathComponent("AudioWaveforms", isDirectory: true)
        cacheDirectory = base
        cacheKey = Self.cacheKey(for: assetURL, duration: duration)
        try? FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true, attributes: nil)
    }

    public func setCallbacks(onChunkReady: @escaping @Sendable (AudioWaveformChunk) -> Void,
                             onClimaxesChanged: @escaping @Sendable ([AudioWaveformClimax]) -> Void) {
        self.onChunkReady = onChunkReady
        self.onClimaxesChanged = onClimaxesChanged
    }

    public func requestVisibleRange(start: TimeInterval, end: TimeInterval) async {
        guard duration > 0 else { return }
        let startIndex = max(0, Int(floor(start / Self.chunkDuration)))
        let endIndex = max(startIndex, Int(ceil(end / Self.chunkDuration)) - 1)
        let visible = Set(startIndex...endIndex)

        for (index, task) in inFlight where !visible.contains(index) {
            task.cancel()
            inFlight[index] = nil
        }

        let firstIndex = max(0, startIndex - 2)
        let lastIndex = min(chunkCount - 1, endIndex + 2)
        let requested = Set(firstIndex...lastIndex)
        for index in requested.sorted() {
            await requestChunk(index)
        }
        await ensureBackgroundAnalysis()
    }

    public func setBackgroundAnalysisPaused(_ paused: Bool) {
        analysisPaused = paused
    }

    public func cancelPendingRequests() {
        backgroundTask?.cancel()
        backgroundTask = nil
        inFlight.values.forEach { $0.cancel() }
        inFlight.removeAll()
        memoryCache.removeAll()
        queuedChunks.removeAll()
        recentRms.removeAll()
        climaxes.removeAll()
        potentialStart = nil
        potentialEnd = nil
        processedThroughIndex = -1
    }

    public func clearCache() {
        memoryCache.removeAll()
        queuedChunks.removeAll()
        recentRms.removeAll()
        climaxes.removeAll()
        let sourceDirectory = cacheDirectory.appendingPathComponent(cacheKey, isDirectory: true)
        try? FileManager.default.removeItem(at: sourceDirectory)
    }

    private var chunkCount: Int {
        max(1, Int(ceil(duration / Self.chunkDuration)))
    }

    private func ensureBackgroundAnalysis() async {
        guard !analysisPaused, backgroundTask == nil else { return }
        backgroundTask = Task { [weak self] in
            await self?.runBackgroundAnalysis()
        }
    }

    private func runBackgroundAnalysis() async {
        guard !Task.isCancelled else { return }
        for index in 0..<chunkCount {
            if Task.isCancelled || analysisPaused { break }
            if memoryCache[index] == nil && inFlight[index] == nil {
                await requestChunk(index)
            }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        backgroundTask = nil
    }

    private func requestChunk(_ index: Int) async {
        guard index >= 0, index < chunkCount, inFlight[index] == nil else { return }
        if let cached = memoryCache[index] {
            publish(cached)
            return
        }

        let url = assetURL
        let cacheDirectory = cacheDirectory
        let cacheKey = cacheKey
        let start = TimeInterval(index) * Self.chunkDuration
        let duration = min(Self.chunkDuration, self.duration - start)
        guard duration > 0 else { return }

        let task = Task { () -> AudioWaveformChunk? in
            if let disk = await Self.loadChunkFromDisk(directory: cacheDirectory, sourceKey: cacheKey, index: index) {
                return disk
            }
            guard !Task.isCancelled else { return nil }
            let chunk = await Self.analyzeChunk(assetURL: url, index: index, startTime: start, duration: duration)
            if let chunk {
                await Self.saveChunkToDisk(chunk, directory: cacheDirectory, sourceKey: cacheKey)
            }
            return chunk
        }
        inFlight[index] = task

        let chunk = await task.value
        inFlight[index] = nil
        guard let chunk, !Task.isCancelled else { return }
        if memoryCache.count >= 64, let oldest = memoryCache.keys.first {
            memoryCache.removeValue(forKey: oldest)
        }
        memoryCache[index] = chunk
        publish(chunk)
    }

    private func publish(_ chunk: AudioWaveformChunk) {
        onChunkReady(chunk)
        queuedChunks[chunk.index] = chunk
        processQueuedChunks()
    }

    private func processQueuedChunks() {
        while let chunk = queuedChunks[processedThroughIndex + 1] {
            queuedChunks.removeValue(forKey: chunk.index)
            process(chunk)
            processedThroughIndex = chunk.index
        }
    }

    private func process(_ chunk: AudioWaveformChunk) {
        let binDuration = chunk.duration / Double(max(chunk.bins.count, 1))
        for (binIndex, bin) in chunk.bins.enumerated() {
            let time = chunk.startTime + Double(binIndex) * binDuration
            recentRms.append(bin.rmsDb)
            if recentRms.count > 300 { recentRms.removeFirst(recentRms.count - 300) }

            let previous = Array(recentRms.dropLast(1))
            let baselineDb = previous.isEmpty ? bin.rmsDb : previous.reduce(0) { $0 + pow(10, $1 / 10) } / Float(previous.count)
            let baselineDbLog = 10 * log10(max(baselineDb, 1e-12))

            if bin.rmsDb >= baselineDbLog + 10 {
                if potentialStart == nil { potentialStart = time }
                potentialEnd = time + binDuration
            } else if let start = potentialStart, let end = potentialEnd,
                      end - start >= 1 {
                addClimax(start: start, end: end)
                potentialStart = nil
                potentialEnd = nil
            } else {
                potentialStart = nil
                potentialEnd = nil
            }
        }

        if let start = potentialStart, let end = potentialEnd, end - start >= 1 {
            addClimax(start: start, end: end)
        }
        onClimaxesChanged(climaxes)
    }

    private func addClimax(start: TimeInterval, end: TimeInterval) {
        if let lastIndex = climaxes.indices.last,
           start <= climaxes[lastIndex].endTime + 5 {
            climaxes[lastIndex] = AudioWaveformClimax(
                startTime: climaxes[lastIndex].startTime,
                endTime: max(climaxes[lastIndex].endTime, end)
            )
        } else {
            climaxes.append(AudioWaveformClimax(startTime: start, endTime: end))
        }
    }

    private static func analyzeChunk(assetURL: URL, index: Int, startTime: TimeInterval, duration: TimeInterval) async -> AudioWaveformChunk? {
        let asset = AVURLAsset(url: assetURL)
        guard let track = asset.tracks(withMediaType: .audio).first else { return nil }

        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
            AVSampleRateKey: 48000
        ])
        let timeRange = CMTimeRange(
            start: CMTime(seconds: startTime, preferredTimescale: 600),
            duration: CMTime(seconds: duration, preferredTimescale: 600)
        )
        guard let reader = try? AVAssetReader(asset: asset) else { return nil }
        reader.timeRange = timeRange
        reader.add(output)
        guard reader.startReading() else { return nil }

        var floats: [Float] = []
        while let buffer = output.copyNextSampleBuffer() {
            guard let blockBuffer = CMSampleBufferGetDataBuffer(buffer) else { continue }
            let length = CMBlockBufferGetDataLength(blockBuffer)
            var bytes = [UInt8](repeating: 0, count: length)
            let status = CMBlockBufferCopyDataBytes(blockBuffer, atOffset: 0, dataLength: length, destination: &bytes)
            guard status == kCMBlockBufferNoErr else { continue }
            bytes.withUnsafeBytes { raw in
                let samples = raw.bindMemory(to: Float.self)
                floats.append(contentsOf: samples)
            }
        }

        guard reader.status != .failed, !floats.isEmpty else { return nil }

        let binCount = max(1, Int(ceil(duration * 20)))
        let sampleCount = floats.count
        let framesPerBin = max(1, sampleCount / binCount)
        var bins: [AudioWaveformBin] = []
        bins.reserveCapacity(binCount)

        for binIndex in 0..<binCount {
            let start = binIndex * framesPerBin
            let count = min(framesPerBin, sampleCount - start)
            guard count > 0 else { break }
            var rms: Float = 0
            var peak: Float = 0
            floats.withUnsafeBufferPointer { buffer in
                vDSP_rmsqv(buffer.baseAddress!.advanced(by: start), 1, &rms, vDSP_Length(count))
                vDSP_maxmgv(buffer.baseAddress!.advanced(by: start), 1, &peak, vDSP_Length(count))
            }
            bins.append(AudioWaveformBin(
                rmsDb: rmsToDb(rms),
                peakDb: rmsToDb(peak)
            ))
        }

        return AudioWaveformChunk(index: index, startTime: startTime, duration: duration, bins: bins)
    }

    private static func rmsToDb(_ value: Float) -> Float {
        guard value.isFinite else { return -120 }
        return 20 * log10(max(value, 0.000001))
    }

    private static func cacheKey(for url: URL, duration: TimeInterval) -> String {
        var hash: UInt64 = 1469598103934665603
        let resourceValues = try? url.resourceValues(forKeys: [
            .fileSizeKey,
            .contentModificationDateKey
        ])
        let fileSize = resourceValues?.fileSize ?? 0
        let modification = resourceValues?.contentModificationDate?.timeIntervalSinceReferenceDate ?? 0
        let text = "\(url.path)|\(duration)|\(fileSize)|\(modification)|\(url.absoluteString)"
        for byte in text.utf8 {
            hash ^= UInt64(byte)
            hash &*= 1099511628211
        }
        return String(format: "%016llx", hash)
    }

    private static func diskURL(directory: URL, sourceKey: String, index: Int) -> URL {
        directory.appendingPathComponent(sourceKey, isDirectory: true)
            .appendingPathComponent("chunk-\(index).plist")
    }

    private static func loadChunkFromDisk(directory: URL, sourceKey: String, index: Int) async -> AudioWaveformChunk? {
        let url = diskURL(directory: directory, sourceKey: sourceKey, index: index)
        guard let data = try? Data(contentsOf: url, options: [.mappedIfSafe]) else { return nil }
        return try? PropertyListDecoder().decode(AudioWaveformChunk.self, from: data)
    }

    private static func saveChunkToDisk(_ chunk: AudioWaveformChunk, directory: URL, sourceKey: String) async {
        let sourceDirectory = directory.appendingPathComponent(sourceKey, isDirectory: true)
        try? FileManager.default.createDirectory(at: sourceDirectory, withIntermediateDirectories: true, attributes: nil)
        guard let data = try? PropertyListEncoder().encode(chunk) else { return }
        try? data.write(to: diskURL(directory: directory, sourceKey: sourceKey, index: chunk.index), options: .atomic)
    }
}

#endif
