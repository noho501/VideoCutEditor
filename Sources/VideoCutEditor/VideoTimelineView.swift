import Foundation

#if canImport(UIKit) && canImport(AVFoundation)
import UIKit
import UIKit.UIGestureRecognizerSubclass
import AVFoundation

@MainActor
public final class VideoTimelineView: UIView {
    public enum Interaction: Equatable, Sendable {
        case idle
        case userScrubbing
        case draggingStartHandle
        case draggingEndHandle
    }

    public var cuts: [VideoCut] = [] {
        didSet { overlayView.cuts = cuts }
    }

    public var cutNumberOffset: Int = 0 {
        didSet { overlayView.cutNumberOffset = cutNumberOffset }
    }

    /// Select the cut under the playhead during user scrolling without opening its editor.
    public var automaticallySelectsCutsWhileScrubbing = false

    public var selectedCutIndex: Int? {
        didSet {
            overlayView.selectedIndex = selectedCutIndex
            if oldValue != selectedCutIndex {
                onSelectionChanged?(selectedCutIndex)
            }
        }
    }

    public private(set) var currentTime: TimeInterval = 0
    public private(set) var pointsPerSecond: CGFloat = 24
    public private(set) var interaction: Interaction = .idle
    public let minimumPointsPerSecond: CGFloat = 6
    public let maximumPointsPerSecond: CGFloat = 96

    public var canZoomIn: Bool { pointsPerSecond < maximumPointsPerSecond }
    public var canZoomOut: Bool { pointsPerSecond > minimumPointsPerSecond }

    public var onSeekRequested: ((TimeInterval) -> Void)?
    public var onFinalSeekRequested: ((TimeInterval) -> Void)?
    public var onCurrentTimeChanged: ((TimeInterval) -> Void)?
    public var onScrubbingChanged: ((Bool) -> Void)?
    /// Reports selection changes from taps, scrubbing, and programmatic selection.
    public var onSelectionChanged: ((Int?) -> Void)?
    public var onSelectedCutChanged: ((Int) -> Void)?
    public var onSelectedCutUpdated: ((VideoCut) -> Void)?
    public var onInteractionChanged: ((Interaction) -> Void)?
    public var onZoomChanged: ((CGFloat) -> Void)?

    private let duration: TimeInterval
    private let thumbnailProvider: TimelineThumbnailProvider?
    private let waveformProvider: TimelineAudioWaveformProvider?
    private let scrollView = TimelineScrollView()
    private let contentView = UIView()
    private var introView: UIView?
    private var outroView: UIView?
    private let bookendWidth: CGFloat = 64
    private let thumbnailsView = UIView()
    private let waveformView: AudioWaveformView
    private let overlayView: CutOverlayView
    private let editorConfiguration: VideoCutEditorConfiguration
    private var theme: VideoCutEditorTheme { editorConfiguration.theme }
    private let playheadView = UIView()
    private let timeBubble = UILabel()

    private var thumbnailWidth: CGFloat { pointsPerSecond * 3 }
    private var thumbnailViews: [Int: UIImageView] = [:]
    private var thumbnailTasks: [Int: Task<Void, Never>] = [:]
    private var timelineSpace = TimelineCoordinateSpace(duration: 1, pointsPerSecond: 24, viewportWidth: 1)
    private var isApplyingProgrammaticOffset = false
    private var hasPerformedInitialLayout = false
    private var visibleThumbnailRange: ClosedRange<Int>?
    private var thumbnailLayoutSize: CGSize = .zero
    private var thumbnailLayoutWidth: CGFloat = 0
    private var lastScrubPreviewUpdate: CFTimeInterval = 0
    private var isTouchingTimeline = false

    public init(asset: AVAsset, configuration: VideoCutEditorConfiguration = .init()) {
        editorConfiguration = configuration
        overlayView = CutOverlayView(configuration: configuration)
        duration = max(CMTimeGetSeconds(asset.duration), 0.1)
        thumbnailProvider = (asset as? AVURLAsset).map { TimelineThumbnailProvider(assetURL: $0.url) }
        waveformView = AudioWaveformView(duration: duration, pointsPerSecond: 24, theme: configuration.theme)
        if let urlAsset = asset as? AVURLAsset {
            waveformProvider = TimelineAudioWaveformProvider(assetURL: urlAsset.url, duration: duration)
        } else {
            waveformProvider = nil
        }
        super.init(frame: .zero)
        setupUI()
        configureOverlay()
        if let waveformProvider {
            let waveformView = waveformView
            Task { [weak waveformProvider, weak waveformView] in
                await waveformProvider?.setCallbacks(
                    onChunkReady: { [weak waveformView] chunk in
                        Task { @MainActor [weak waveformView] in
                            waveformView?.setChunk(chunk)
                        }
                    },
                    onClimaxesChanged: { [weak waveformView] climaxes in
                        Task { @MainActor [weak waveformView] in
                            waveformView?.setClimaxes(climaxes)
                        }
                    }
                )
            }
        }
    }

    required init?(coder: NSCoder) { nil }

    deinit {
        thumbnailTasks.values.forEach { $0.cancel() }
        let waveformProvider = waveformProvider
        Task { [weak waveformProvider] in
            await waveformProvider?.cancelPendingRequests()
        }
    }

    /// Keeps bookend controls adjacent to the video in the same scrolling coordinate space.
    func setBookendViews(intro: UIView?, outro: UIView?) {
        introView?.removeFromSuperview()
        outroView?.removeFromSuperview()
        introView = intro
        outroView = outro
        for view in [intro, outro].compactMap({ $0 }) {
            view.translatesAutoresizingMaskIntoConstraints = true
            scrollView.addSubview(view)
        }
        setNeedsLayout()
    }

    public override func layoutSubviews() {
        super.layoutSubviews()

        let previousViewportWidth = timelineSpace.viewportWidth
        timelineSpace = TimelineCoordinateSpace(
            duration: duration,
            pointsPerSecond: pointsPerSecond,
            viewportWidth: bounds.width
        )

        timeBubble.frame = CGRect(x: bounds.midX - 40, y: 0, width: 80, height: 24)
        let trackFrame = CGRect(x: 0, y: 28, width: bounds.width, height: max(36, bounds.height - 28))
        scrollView.frame = trackFrame
        scrollView.contentInset = UIEdgeInsets(
            top: 0,
            left: max(timelineSpace.horizontalInset, introView == nil ? 0 : bookendWidth),
            bottom: 0,
            right: max(timelineSpace.horizontalInset, outroView == nil ? 0 : bookendWidth)
        )
        scrollView.scrollIndicatorInsets = scrollView.contentInset

        contentView.frame = CGRect(x: 0, y: 0, width: timelineSpace.contentWidth, height: trackFrame.height)
        thumbnailsView.frame = CGRect(x: 0, y: 0, width: contentView.bounds.width, height: 36)
        waveformView.frame = CGRect(x: 0, y: 36, width: contentView.bounds.width, height: max(0, contentView.bounds.height - 36))
        waveformView.update(duration: duration, pointsPerSecond: pointsPerSecond)
        overlayView.frame = contentView.bounds
        scrollView.contentSize = contentView.bounds.size
        // Use the existing edge insets so video time zero stays at x = 0.
        introView?.frame = CGRect(x: -bookendWidth, y: 0, width: bookendWidth, height: trackFrame.height)
        outroView?.frame = CGRect(x: timelineSpace.contentWidth, y: 0, width: bookendWidth, height: trackFrame.height)

        playheadView.frame = CGRect(x: bounds.midX - 1, y: 24, width: 2, height: trackFrame.height + 4)

        if !hasPerformedInitialLayout || previousViewportWidth != bounds.width {
            hasPerformedInitialLayout = true
            setCurrentTime(currentTime, animated: false)
        }
        updateVisibleThumbnails()
        updateVisibleWaveform()
    }

    public func setCurrentTime(_ time: TimeInterval, animated: Bool = false) {
        currentTime = min(max(time, 0), duration)
        updateTimeBubble()
        guard bounds.width > 0 else { return }

        isApplyingProgrammaticOffset = true
        scrollView.setContentOffset(
            CGPoint(x: timelineSpace.contentOffset(for: currentTime), y: 0),
            animated: animated
        )
        if !animated {
            isApplyingProgrammaticOffset = false
        }
        updateVisibleThumbnails()
        updateVisibleWaveform()
        updateVisibleWaveform()
    }

    public func setWaveformAnalysisPaused(_ paused: Bool) {
        Task { await waveformProvider?.setBackgroundAnalysisPaused(paused) }
    }

    public func updatePlayhead(currentTime: TimeInterval) {
        guard interaction == .idle,
              !isTouchingTimeline,
              !scrollView.isTracking,
              !scrollView.isDragging,
              !scrollView.isDecelerating else { return }
        setCurrentTime(currentTime, animated: false)
    }

    public func zoomIn() {
        setPointsPerSecond(min(maximumPointsPerSecond, pointsPerSecond * 1.5))
    }

    public func zoomOut() {
        setPointsPerSecond(max(minimumPointsPerSecond, pointsPerSecond / 1.5))
    }

    public func scrollToCut(index: Int, animated: Bool) {
        guard cuts.indices.contains(index) else { return }
        scrollView.stopMomentum()
        if interaction == .userScrubbing {
            finishScrubbing()
        }
        selectedCutIndex = index
        setCurrentTime(cuts[index].startTime, animated: animated)
    }

    public func updateCut(at index: Int, with cut: VideoCut) {
        guard cuts.indices.contains(index) else { return }
        cuts[index] = cut
        overlayView.cuts = cuts
    }

    public func coordinateInteractivePopGesture(_ gestureRecognizer: UIGestureRecognizer?) {
        guard let gestureRecognizer else { return }
        gestureRecognizer.require(toFail: overlayView.startHandlePanGesture)
        gestureRecognizer.require(toFail: overlayView.endHandlePanGesture)
    }

    public func cancelThumbnailLoading() {
        thumbnailTasks.values.forEach { $0.cancel() }
        thumbnailTasks.removeAll()
        thumbnailViews.values.forEach { $0.removeFromSuperview() }
        thumbnailViews.removeAll()
        visibleThumbnailRange = nil
        waveformView.clear()
        Task {
            await waveformProvider?.cancelPendingRequests()
            await thumbnailProvider?.cancelPendingRequests()
        }
        setNeedsLayout()
    }

    private func setupUI() {
        // Time progresses left-to-right even when the editor uses a right-to-left language.
        semanticContentAttribute = .forceLeftToRight
        backgroundColor = .clear
        clipsToBounds = false

        scrollView.delegate = self
        scrollView.onMomentumInterrupted = { [weak self] in
            guard let self else { return }
            // Keep old deceleration callbacks from finalizing the new touch.
            self.isTouchingTimeline = true
            self.beginScrubbing()
        }
        scrollView.delaysContentTouches = false
        scrollView.canCancelContentTouches = true
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.alwaysBounceHorizontal = true
        scrollView.alwaysBounceVertical = false
        scrollView.isDirectionalLockEnabled = true
        scrollView.decelerationRate = .fast
        scrollView.scrollsToTop = false
        scrollView.accessibilityIdentifier = "videoCut.timeline.scroll"
        addSubview(scrollView)

        scrollView.addSubview(contentView)
        contentView.addSubview(thumbnailsView)
        contentView.addSubview(waveformView)
        contentView.addSubview(overlayView)
        waveformView.onSeekRequested = { [weak self] time in
            self?.onSeekRequested?(time)
            self?.setCurrentTime(time, animated: false)
        }

        playheadView.backgroundColor = theme.primary
        playheadView.layer.shadowColor = UIColor.black.cgColor
        playheadView.layer.shadowOpacity = 0.5
        playheadView.layer.shadowRadius = 2
        playheadView.isUserInteractionEnabled = false
        addSubview(playheadView)

        timeBubble.backgroundColor = theme.surface
        timeBubble.textColor = theme.textPrimary
        timeBubble.font = UIFontMetrics(forTextStyle: .caption1).scaledFont(
            for: .monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
        )
        timeBubble.textAlignment = .center
        timeBubble.layer.cornerRadius = 7
        timeBubble.layer.borderWidth = 1
        timeBubble.layer.borderColor = theme.textSecondary.withAlphaComponent(0.3).cgColor
        timeBubble.clipsToBounds = true
        timeBubble.adjustsFontForContentSizeCategory = true
        timeBubble.isAccessibilityElement = true
        addSubview(timeBubble)

        overlayView.scrollingPanGesture = scrollView.panGestureRecognizer

        let touchObserver = TimelineTouchObserver()
        touchObserver.cancelsTouchesInView = false
        touchObserver.delaysTouchesBegan = false
        touchObserver.delaysTouchesEnded = false
        touchObserver.onTrackingChanged = { [weak self] isTouching in
            guard let self else { return }
            self.isTouchingTimeline = isTouching
            if isTouching {
                guard self.scrollView.isDecelerating || self.isApplyingProgrammaticOffset
                        || self.interaction == .userScrubbing else { return }
                // Momentum was already stopped before UIKit delivered this touch.
                // Do not set contentOffset here: the new pan may already be tracking it.
                self.beginScrubbing()
            } else {
                // Let UIKit update its pan/deceleration state before finalizing a tap-to-stop.
                DispatchQueue.main.async { [weak self] in
                    self?.finishScrubbing()
                }
            }
        }
        scrollView.addGestureRecognizer(touchObserver)

        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(handlePinch(_:)))
        addGestureRecognizer(pinch)
        updateTimeBubble()
    }

    private func configureOverlay() {
        overlayView.shouldReceiveEditingTouch = { [weak self] in
            guard let self else { return false }
            return self.interaction != .userScrubbing
                && !self.scrollView.isDecelerating
                && !self.scrollView.isDragging
        }
        overlayView.duration = duration
        overlayView.pointsPerSecond = pointsPerSecond
        overlayView.onSelectCut = { [weak self] index in
            self?.selectedCutIndex = index
            self?.onSelectedCutChanged?(index)
        }
        overlayView.onUpdateSelectedCut = { [weak self] cut, handle in
            guard let self, let index = self.selectedCutIndex,
                  self.cuts.indices.contains(index) else { return }
            self.cuts[index] = cut
            self.onSelectedCutUpdated?(cut)
            let time = handle == .start ? cut.startTime : cut.endTime
            self.currentTime = time
            self.updateTimeBubble()
            self.onCurrentTimeChanged?(time)
            self.onSeekRequested?(time)
        }
        overlayView.onHandleDragStateChanged = { [weak self] handle, isDragging in
            guard let self else { return }
            self.interaction = isDragging
                ? (handle == .start ? .draggingStartHandle : .draggingEndHandle)
                : .idle
            if !isDragging {
                self.onFinalSeekRequested?(self.currentTime)
            }
            self.onInteractionChanged?(self.interaction)
        }
    }

    private func setPointsPerSecond(_ value: CGFloat) {
        let preservedTime = currentTime
        pointsPerSecond = min(max(value, minimumPointsPerSecond), maximumPointsPerSecond)
        overlayView.pointsPerSecond = pointsPerSecond
        timelineSpace = TimelineCoordinateSpace(
            duration: duration,
            pointsPerSecond: pointsPerSecond,
            viewportWidth: bounds.width
        )

        setNeedsLayout()
        layoutIfNeeded()
        setCurrentTime(preservedTime, animated: false)
        updateVisibleWaveform()
        onZoomChanged?(pointsPerSecond)
    }

    @objc private func handlePinch(_ recognizer: UIPinchGestureRecognizer) {
        guard recognizer.state == .changed else { return }
        let value = pointsPerSecond * recognizer.scale
        recognizer.scale = 1
        setPointsPerSecond(value)
    }

    private func updateTimeBubble() {
        let minutes = Int(currentTime) / 60
        let seconds = currentTime.truncatingRemainder(dividingBy: 60)
        let text = String(format: "%02d:%04.1f", minutes, seconds)
        guard timeBubble.text != text else { return }
        timeBubble.text = text
        timeBubble.accessibilityLabel = editorConfiguration.strings.currentTime
        timeBubble.accessibilityValue = timeBubble.text
    }

    private func updateVisibleWaveform() {
        guard waveformProvider != nil, scrollView.bounds.width > 0 else { return }
        let visibleMinX = max(0, scrollView.contentOffset.x)
        let visibleMaxX = min(timelineSpace.contentWidth,
                              scrollView.contentOffset.x + scrollView.bounds.width)
        let start = timelineSpace.time(forXPosition: visibleMinX)
        let end = timelineSpace.time(forXPosition: visibleMaxX)
        Task { [weak waveformProvider] in
            await waveformProvider?.requestVisibleRange(start: start, end: end)
        }
    }

    private func updateVisibleThumbnails() {
        guard scrollView.bounds.width > 0, thumbnailsView.bounds.height > 0, timelineSpace.contentWidth > 0 else { return }

        let visibleMinX = max(0, scrollView.contentOffset.x)
        let visibleMaxX = min(
            timelineSpace.contentWidth,
            scrollView.contentOffset.x + scrollView.bounds.width
        )
        let firstIndex = max(0, Int(floor(visibleMinX / thumbnailWidth)) - 2)
        let lastIndex = max(firstIndex, Int(ceil(visibleMaxX / thumbnailWidth)) + 2)
        let range = firstIndex...lastIndex
        let layoutChanged = thumbnailLayoutSize != thumbnailsView.bounds.size
            || thumbnailLayoutWidth != thumbnailWidth
        guard layoutChanged || visibleThumbnailRange != range else { return }
        visibleThumbnailRange = range
        thumbnailLayoutSize = thumbnailsView.bounds.size
        thumbnailLayoutWidth = thumbnailWidth

        if layoutChanged {
            for (index, imageView) in thumbnailViews {
                let x = CGFloat(index) * thumbnailWidth
                imageView.frame = CGRect(
                    x: x, y: 0,
                    width: max(0, min(thumbnailWidth, timelineSpace.contentWidth - x)),
                    height: thumbnailsView.bounds.height
                )
            }
        }
        let neededIndices = Set(range)

        for (index, imageView) in thumbnailViews where !neededIndices.contains(index) {
            imageView.removeFromSuperview()
            thumbnailViews[index] = nil
            thumbnailTasks[index]?.cancel()
            thumbnailTasks[index] = nil
        }

        for index in neededIndices.sorted() where thumbnailViews[index] == nil {
            let x = CGFloat(index) * thumbnailWidth
            guard x < timelineSpace.contentWidth else { continue }

            let imageView = UIImageView(frame: CGRect(
                x: x,
                y: 0,
                width: min(thumbnailWidth, timelineSpace.contentWidth - x),
                height: thumbnailsView.bounds.height
            ))
            imageView.contentMode = .scaleAspectFill
            imageView.clipsToBounds = true
            imageView.backgroundColor = theme.surface
            thumbnailsView.addSubview(imageView)
            thumbnailViews[index] = imageView

            let time = min(max(0, duration - 1.0 / 30.0), timelineSpace.time(forXPosition: x + imageView.bounds.width / 2))
            let cacheKey = Int((time * 10).rounded())
            thumbnailTasks[index] = Task { [weak self, weak imageView] in
                guard let self else { return }
                let image = await self.thumbnailProvider?.thumbnail(at: time, cacheKey: cacheKey)
                guard !Task.isCancelled, self.thumbnailViews[index] === imageView else { return }
                imageView?.image = image
                self.thumbnailTasks[index] = nil
            }
        }
    }
}

extension VideoTimelineView: UIScrollViewDelegate {
    public func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        beginScrubbing()
    }

    private func beginScrubbing() {
        isApplyingProgrammaticOffset = false
        lastScrubPreviewUpdate = 0
        guard interaction != .userScrubbing else { return }
        interaction = .userScrubbing
        onInteractionChanged?(interaction)
        onScrubbingChanged?(true)
    }

    public func scrollViewDidScroll(_ scrollView: UIScrollView) {
        updateVisibleThumbnails()
        updateVisibleWaveform()
        guard !isApplyingProgrammaticOffset, interaction == .userScrubbing else { return }

        currentTime = timelineSpace.time(forContentOffset: scrollView.contentOffset.x)
        selectCutUnderPlayheadIfNeeded()
        updateTimeBubble()
        // Keep scrolling native; limit video decoding and external UI work to 30 Hz.
        let now = CACurrentMediaTime()
        if now - lastScrubPreviewUpdate >= 1.0 / 30.0 {
            lastScrubPreviewUpdate = now
            onCurrentTimeChanged?(currentTime)
            onSeekRequested?(currentTime)
        }
    }

    public func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        if !decelerate {
            finishScrubbing()
        }
    }

    public func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        finishScrubbing()
    }

    public func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) {
        isApplyingProgrammaticOffset = false
    }

    private func selectCutUnderPlayheadIfNeeded() {
        guard automaticallySelectsCutsWhileScrubbing else { return }
        // Keep the active cut stable where ranges overlap.
        if let index = selectedCutIndex, cuts.indices.contains(index),
           currentTime >= cuts[index].startTime, currentTime < cuts[index].endTime {
            return
        }
        let index = cuts.firstIndex {
            currentTime >= $0.startTime && currentTime < $0.endTime
        }
        if selectedCutIndex != index {
            selectedCutIndex = index
        }
    }

    private func finishScrubbing() {
        // Deceleration from the previous swipe can end as the next drag begins.
        // Keep the new drag in control instead of issuing a final seek or enabling playback updates.
        guard interaction == .userScrubbing,
              !isTouchingTimeline,
              !scrollView.isTracking,
              !scrollView.isDragging,
              !scrollView.isDecelerating else { return }
        currentTime = timelineSpace.time(forContentOffset: scrollView.contentOffset.x)
        selectCutUnderPlayheadIfNeeded()
        interaction = .idle
        onInteractionChanged?(interaction)
        onCurrentTimeChanged?(currentTime)
        onFinalSeekRequested?(currentTime)
        onScrubbingChanged?(false)
    }
}

/// Stops the old motion before UIKit delivers the new touch to its pan recognizer.
@MainActor
private final class TimelineScrollView: UIScrollView {
    var onMomentumInterrupted: (() -> Void)?
    private var lastInterruptedEventTimestamp: TimeInterval?

    func stopMomentum() {
        if #available(iOS 17.4, *) {
            stopScrollingAndZooming()
        } else {
            setContentOffset(contentOffset, animated: false)
        }
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard !isHidden, isUserInteractionEnabled, alpha > 0.01,
              self.point(inside: point, with: event) else {
            return super.hitTest(point, with: event)
        }
        if let event, event.type == .touches, isDecelerating,
           event.timestamp != lastInterruptedEventTimestamp {
            // Hit testing may repeat for one event. Interrupt only once and preserve
            // the visible position; never toggle the pan recognizer or scrolling.
            lastInterruptedEventTimestamp = event.timestamp
            onMomentumInterrupted?()
            stopMomentum()
        }
        return super.hitTest(point, with: event)
    }
}

/// Observes touch lifetime without competing with scrolling, trimming, or pinching.
@MainActor
private final class TimelineTouchObserver: UIGestureRecognizer {
    var onTrackingChanged: ((Bool) -> Void)?
    private var activeTouches: Set<UITouch> = []

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        let wasEmpty = activeTouches.isEmpty
        activeTouches.formUnion(touches)
        if wasEmpty {
            onTrackingChanged?(true)
            state = .began
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        state = .changed
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        activeTouches.subtract(touches)
        if activeTouches.isEmpty {
            onTrackingChanged?(false)
            state = .ended
        }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        activeTouches.removeAll()
        onTrackingChanged?(false)
        state = .cancelled
    }

    override func reset() {
        super.reset()
        if !activeTouches.isEmpty {
            activeTouches.removeAll()
            onTrackingChanged?(false)
        }
    }

    override func canPrevent(_ preventedGestureRecognizer: UIGestureRecognizer) -> Bool { false }

    override func canBePrevented(by preventingGestureRecognizer: UIGestureRecognizer) -> Bool { false }
}
#endif
