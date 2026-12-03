import Foundation

#if canImport(UIKit)
import UIKit

@MainActor
final class CutOverlayView: UIView, UIGestureRecognizerDelegate {
    enum Handle: Sendable {
        case start
        case end
    }

    var cuts: [VideoCut] = [] {
        didSet { setNeedsLayout() }
    }
    var cutNumberOffset = 0 {
        didSet { setNeedsLayout() }
    }
    var duration: TimeInterval = 1 {
        didSet { setNeedsLayout() }
    }
    var pointsPerSecond: CGFloat = 24 {
        didSet { setNeedsLayout() }
    }
    var selectedIndex: Int? {
        didSet { setNeedsLayout() }
    }

    /// A touch arriving during timeline momentum belongs to scrolling, not trimming.
    var shouldReceiveEditingTouch: (() -> Bool)?
    var onSelectCut: ((Int) -> Void)?
    var onUpdateSelectedCut: ((VideoCut, Handle) -> Void)?
    var onHandleDragStateChanged: ((Handle, Bool) -> Void)?

    weak var scrollingPanGesture: UIPanGestureRecognizer?

    let startHandlePanGesture = UIPanGestureRecognizer()
    let endHandlePanGesture = UIPanGestureRecognizer()

    private let dimmedLayer = CAShapeLayer()
    private var cutLabels: [CATextLayer] = []
    private var cutLayers: [CAShapeLayer] = []
    private let startHandle: HandleView
    private let endHandle: HandleView
    private let configuration: VideoCutEditorConfiguration
    private var theme: VideoCutEditorTheme { configuration.theme }
    private var activeHandle: Handle?

    init(configuration: VideoCutEditorConfiguration) {
        self.configuration = configuration
        startHandle = HandleView(theme: configuration.theme)
        endHandle = HandleView(theme: configuration.theme)
        super.init(frame: .zero)
        isUserInteractionEnabled = true
        accessibilityIdentifier = "videoCut.timeline.overlay"
        dimmedLayer.fillColor = UIColor.black.withAlphaComponent(0.55).cgColor
        layer.addSublayer(dimmedLayer)
        startHandle.accessibilityLabel = configuration.strings.cutStart
        endHandle.accessibilityLabel = configuration.strings.cutEnd
        startHandlePanGesture.maximumNumberOfTouches = 1
        endHandlePanGesture.maximumNumberOfTouches = 1

        [startHandle, endHandle].forEach {
            $0.isHidden = true
            addSubview($0)
        }

        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap(_:)))
        tap.delegate = self
        addGestureRecognizer(tap)

        startHandlePanGesture.addTarget(self, action: #selector(handleStartPan(_:)))
        endHandlePanGesture.addTarget(self, action: #selector(handleEndPan(_:)))
        startHandlePanGesture.delegate = self
        endHandlePanGesture.delegate = self
        startHandle.addGestureRecognizer(startHandlePanGesture)
        endHandle.addGestureRecognizer(endHandlePanGesture)
    }

    required init?(coder: NSCoder) { nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        synchronizeLayers()
        // Dim only the gaps; preserve the original colors inside every cut.
        let gaps = UIBezierPath()
        var cursor: CGFloat = 0
        for cut in cuts.sorted(by: { $0.startTime < $1.startTime }) {
            let cutFrame = frame(for: cut)
            if cutFrame.minX > cursor {
                gaps.append(UIBezierPath(rect: CGRect(x: cursor, y: 0, width: cutFrame.minX - cursor, height: bounds.height)))
            }
            cursor = max(cursor, cutFrame.maxX)
        }
        if cursor < bounds.width {
            gaps.append(UIBezierPath(rect: CGRect(x: cursor, y: 0, width: bounds.width - cursor, height: bounds.height)))
        }
        dimmedLayer.path = gaps.cgPath

        for (index, cut) in cuts.enumerated() {
            let cutFrame = frame(for: cut)
            let path = UIBezierPath(roundedRect: cutFrame, cornerRadius: 5)
            let layer = cutLayers[index]
            layer.path = path.cgPath
            layer.fillColor = UIColor.clear.cgColor
            layer.strokeColor = (index == selectedIndex ? theme.primary : theme.textPrimary).cgColor
            layer.lineWidth = index == selectedIndex ? 3 : 1.5
            let label = cutLabels[index]
            label.string = cutFrame.width >= 88
                ? "\(index + cutNumberOffset + 1). [\(configuration.strings.duration(cut.endTime - cut.startTime))]"
                : "\(index + cutNumberOffset + 1)"
            label.frame = CGRect(x: cutFrame.minX + 5, y: 6, width: min(78, max(0, cutFrame.width - 10)), height: 18)
            label.isHidden = cutFrame.width < 25
            label.foregroundColor = (index == selectedIndex ? theme.onPrimary : theme.textPrimary).cgColor
            label.backgroundColor = (index == selectedIndex ? theme.primary : UIColor.black.withAlphaComponent(0.75)).cgColor
        }

        guard let selectedIndex, cuts.indices.contains(selectedIndex) else {
            startHandle.isHidden = true
            endHandle.isHidden = true
            return
        }

        let selectedFrame = frame(for: cuts[selectedIndex])
        let hitWidth: CGFloat = 44
        startHandle.frame = CGRect(
            x: selectedFrame.minX - hitWidth / 2,
            y: 0,
            width: hitWidth,
            height: bounds.height
        )
        endHandle.frame = CGRect(
            x: selectedFrame.maxX - hitWidth / 2,
            y: 0,
            width: hitWidth,
            height: bounds.height
        )
        startHandle.isHidden = false
        endHandle.isHidden = false
        bringSubviewToFront(startHandle)
        bringSubviewToFront(endHandle)
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        shouldReceiveEditingTouch?() ?? true
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        // Only an actual handle touch takes priority. Permanent failure dependencies
        // can hold up a new scroll while an unused handle recognizer is still possible.
        otherGestureRecognizer === scrollingPanGesture
            && (gestureRecognizer === startHandlePanGesture || gestureRecognizer === endHandlePanGesture)
            && gestureRecognizer.numberOfTouches > 0
    }

    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard let pan = gestureRecognizer as? UIPanGestureRecognizer else { return true }
        let velocity = pan.velocity(in: self)
        return abs(velocity.x) > abs(velocity.y)
    }

    private func synchronizeLayers() {
        guard cutLayers.count != cuts.count else { return }
        cutLayers.forEach { $0.removeFromSuperlayer() }
        cutLayers = cuts.map { _ in CAShapeLayer() }
        cutLayers.forEach { layer.addSublayer($0) }
        cutLabels.forEach { $0.removeFromSuperlayer() }
        cutLabels = cuts.map { _ in
            let label = CATextLayer()
            label.fontSize = 11
            label.alignmentMode = .center
            label.contentsScale = window?.screen.scale ?? 3
            label.cornerRadius = 4
            label.masksToBounds = true
            layer.addSublayer(label)
            return label
        }
    }

    @objc private func handleTap(_ recognizer: UITapGestureRecognizer) {
        let point = recognizer.location(in: self)
        if let index = cuts.firstIndex(where: { frame(for: $0).insetBy(dx: -6, dy: -8).contains(point) }) {
            onSelectCut?(index)
        }
    }

    @objc private func handleStartPan(_ recognizer: UIPanGestureRecognizer) {
        handlePan(recognizer, handle: .start)
    }

    @objc private func handleEndPan(_ recognizer: UIPanGestureRecognizer) {
        handlePan(recognizer, handle: .end)
    }

    private func handlePan(_ recognizer: UIPanGestureRecognizer, handle: Handle) {
        guard let selectedIndex, cuts.indices.contains(selectedIndex) else { return }

        switch recognizer.state {
        case .began:
            activeHandle = handle
            onHandleDragStateChanged?(handle, true)
        case .changed:
            guard activeHandle == handle else { return }
            let deltaX = recognizer.translation(in: self).x
            recognizer.setTranslation(.zero, in: self)
            let deltaTime = TimeInterval(deltaX / max(pointsPerSecond, 0.001))
            var cut = cuts[selectedIndex]

            switch handle {
            case .start:
                cut.startTime = min(max(0, cut.startTime + deltaTime), cut.endTime - VideoCut.minimumEditingDuration)
            case .end:
                cut.endTime = max(min(duration, cut.endTime + deltaTime), cut.startTime + VideoCut.minimumEditingDuration)
            }

            cuts[selectedIndex] = cut
            onUpdateSelectedCut?(cut, handle)
        case .ended, .cancelled, .failed:
            activeHandle = nil
            onHandleDragStateChanged?(handle, false)
        default:
            break
        }
    }

    private func frame(for cut: VideoCut) -> CGRect {
        let startX = CGFloat(cut.startTime) * pointsPerSecond
        let endX = CGFloat(cut.endTime) * pointsPerSecond
        return CGRect(
            x: startX,
            y: 2,
            width: max(2, endX - startX),
            height: max(1, bounds.height - 4)
        )
    }
}

@MainActor
private final class HandleView: UIView {
    private let visualBar = UIView()
    private let grip = UIView()

    init(theme: VideoCutEditorTheme) {
        super.init(frame: .zero)
        isUserInteractionEnabled = true
        visualBar.backgroundColor = theme.primary
        visualBar.layer.cornerRadius = 2.5
        visualBar.isUserInteractionEnabled = false
        addSubview(visualBar)
        grip.backgroundColor = theme.onPrimary
        grip.layer.cornerRadius = 1
        grip.isUserInteractionEnabled = false
        addSubview(grip)
        accessibilityTraits = .adjustable
    }

    required init?(coder: NSCoder) { nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        visualBar.frame = CGRect(x: bounds.midX - 5, y: 2, width: 10, height: bounds.height - 4)
        grip.frame = CGRect(x: bounds.midX - 1, y: bounds.midY - 9, width: 2, height: 18)
    }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        bounds.contains(point)
    }
}
#endif
