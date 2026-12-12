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
        for index in 0..<chunkCount {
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
                let sampleCount = max(1, endBinIndex - binIndex)
                var rmsDb: Float = -120
                var peakDb: Float = -120
                for offset in 0..<sampleCount {
                    rmsDb = max(rmsDb, chunk.bins[binIndex + offset].rmsDb)
                    peakDb = max(peakDb, chunk.bins[binIndex + offset].peakDb)
                }

                let rmsHeight = normalizedDb(rmsDb) * usableHeight
                let peakHeight = normalizedDb(peakDb) * usableHeight
                let centerTime = (TimeInterval((x - startX) / max(chunkWidth, 1)) * chunk.duration) + chunk.startTime
                let isClimax = climaxes.contains { centerTime >= $0.startTime && centerTime <= $0.endTime }

                context.setStrokeColor((isClimax ? climaxColor : waveformColor).cgColor)
                context.setLineWidth(1)
                context.move(to: CGPoint(x: x + 0.5, y: centerY - rmsHeight))
                context.addLine(to: CGPoint(x: x + 0.5, y: centerY + peakHeight))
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

    private func normalizedDb(_ db: Float) -> CGFloat {
        let clamped = CGFloat(min(max(db, -60), 0))
        return (clamped + 60) / 60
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
