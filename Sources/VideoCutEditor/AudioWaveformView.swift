import Foundation

#if canImport(UIKit)
import UIKit

public final class AudioWaveformView: UIView {
    private let placeholderColor: UIColor
    private let waveformColor: UIColor
    private let climaxColor: UIColor
    private let borderColor: UIColor

    private var chunks: [Int: AudioWaveformChunk] = [:]
    private var climaxes: [AudioWaveformClimax] = []
    private var duration: TimeInterval
    private var pointsPerSecond: CGFloat
    public var onSeekRequested: ((TimeInterval) -> Void)?

    public init(duration: TimeInterval, pointsPerSecond: CGFloat, theme: VideoCutEditorTheme) {
        self.duration = max(duration, 0.1)
        self.pointsPerSecond = pointsPerSecond
        placeholderColor = theme.textSecondary.withAlphaComponent(0.22)
        waveformColor = theme.textPrimary.withAlphaComponent(0.72)
        climaxColor = theme.primary
        borderColor = theme.textSecondary.withAlphaComponent(0.12)
        super.init(frame: .zero)
        backgroundColor = theme.surface
        clipsToBounds = true
        isAccessibilityElement = true
        accessibilityLabel = "Audio waveform"

        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap(_:)))
        addGestureRecognizer(tap)
    }

    required init?(coder: NSCoder) { nil }

    public func update(duration: TimeInterval, pointsPerSecond: CGFloat) {
        self.duration = max(duration, 0.1)
        self.pointsPerSecond = pointsPerSecond
        setNeedsDisplay()
    }

    public func setChunk(_ chunk: AudioWaveformChunk) {
        chunks[chunk.index] = chunk
        setNeedsDisplay()
    }

    public func setClimaxes(_ climaxes: [AudioWaveformClimax]) {
        self.climaxes = climaxes
        setNeedsDisplay()
    }

    public func clear() {
        chunks.removeAll()
        climaxes.removeAll()
        setNeedsDisplay()
    }

    public override func draw(_ rect: CGRect) {
        guard let context = UIGraphicsGetCurrentContext() else { return }
        context.setFillColor(borderColor.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: bounds.width, height: bounds.height))

        let contentWidth = CGFloat(duration) * pointsPerSecond
        let chunkDuration = TimelineAudioWaveformProvider.chunkDuration
        let chunkWidth = CGFloat(chunkDuration) * pointsPerSecond
        guard chunkWidth > 0 else { return }

        let chunkCount = max(1, Int(ceil(duration / chunkDuration)))
        for index in 0..<chunkCount where chunks[index] == nil {
            let x = CGFloat(index) * chunkWidth
            let width = min(chunkWidth, max(0, contentWidth - x))
            guard width > 0 else { continue }
            let frame = CGRect(x: x, y: 1, width: width, height: bounds.height - 2)
            context.setFillColor(placeholderColor.cgColor)
            context.fill(frame)
        }

        for (_, chunk) in chunks {
            let startX = CGFloat(chunk.startTime) * pointsPerSecond
            let chunkWidth = CGFloat(chunk.duration) * pointsPerSecond
            guard chunkWidth > 0 else { continue }

            context.saveGState()
            context.clip(to: CGRect(x: startX, y: 1, width: chunkWidth, height: bounds.height - 2))

            guard !chunk.bins.isEmpty else {
                context.restoreGState()
                continue
            }
            let binsPerPoint = CGFloat(chunk.bins.count) / chunkWidth
            let centerY = bounds.midY
            let usableHeight = bounds.height * 0.44

            var x = startX
            while x < startX + chunkWidth {
                let nextX = min(x + 1, startX + chunkWidth)
                // Map each column to its time interval, repeating bins when zoomed in
                // and including every overlapping bin when zoomed out.
                let binIndex = min(chunk.bins.count - 1, Int(floor((x - startX) * binsPerPoint)))
                let endBinIndex = min(chunk.bins.count, Int(ceil((nextX - startX) * binsPerPoint)))
                let intervalStart = (x - startX) * binsPerPoint
                let intervalEnd = (nextX - startX) * binsPerPoint
                var weightedPower: CGFloat = 0
                var totalWeight: CGFloat = 0
                var peakAmplitude: CGFloat = 0
                for index in binIndex..<endBinIndex {
                    // Average energy, weighted by the portion of each bin in this column.
                    // Taking the loudest RMS would hide quiet intervals when zooming out.
                    let weight = max(0, min(intervalEnd, CGFloat(index + 1)) - max(intervalStart, CGFloat(index)))
                    let amplitude = linearAmplitude(chunk.bins[index].rmsDb)
                    weightedPower += amplitude * amplitude * weight
                    totalWeight += weight
                    peakAmplitude = max(peakAmplitude, linearAmplitude(chunk.bins[index].peakDb))
                }

                let rmsHeight = sqrt(weightedPower / max(totalWeight, .leastNonzeroMagnitude)) * usableHeight
                let peakHeight = max(peakAmplitude * usableHeight, rmsHeight)
                let centerTime = (TimeInterval((x - startX) / max(chunkWidth, 1)) * chunk.duration) + chunk.startTime
                let isClimax = climaxes.contains { centerTime >= $0.startTime && centerTime <= $0.endTime }

                let color = isClimax ? climaxColor : waveformColor
                context.setLineWidth(1)
                // A faint peak envelope preserves transients; the solid body shows RMS.
                context.setStrokeColor(color.withAlphaComponent(0.25).cgColor)
                context.move(to: CGPoint(x: x + 0.5, y: centerY - peakHeight))
                context.addLine(to: CGPoint(x: x + 0.5, y: centerY + peakHeight))
                context.strokePath()
                context.setStrokeColor(color.cgColor)
                context.move(to: CGPoint(x: x + 0.5, y: centerY - rmsHeight))
                context.addLine(to: CGPoint(x: x + 0.5, y: centerY + rmsHeight))
                context.strokePath()

                x = nextX
            }
            context.restoreGState()
        }

        for climax in climaxes {
            let startX = CGFloat(climax.startTime) * pointsPerSecond
            let endX = CGFloat(climax.endTime) * pointsPerSecond
            let width = max(1, endX - startX)
            context.setFillColor(climaxColor.withAlphaComponent(0.16).cgColor)
            context.fill(CGRect(x: startX, y: 0, width: width, height: bounds.height))
        }
    }

    private func linearAmplitude(_ db: Float) -> CGFloat {
        guard db.isFinite, db > -60 else { return 0 }
        // One fixed full-scale reference for every chunk; no per-chunk normalization.
        return CGFloat(pow(10.0, Double(min(db, 0)) / 20.0))
    }

    @objc private func handleTap(_ recognizer: UITapGestureRecognizer) {
        guard recognizer.state == .ended else { return }
        let point = recognizer.location(in: self)
        let time = TimeInterval(point.x / max(pointsPerSecond, 0.001))
        guard let climax = climaxes.first(where: {
            time >= $0.startTime && time <= $0.endTime
        }) else { return }
        onSeekRequested?(climax.startTime)
    }
}
#endif
