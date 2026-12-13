import Foundation

#if canImport(UIKit) && canImport(AVFoundation)
import UIKit
import AVKit
@preconcurrency import AVFoundation
@preconcurrency import Photos

@MainActor
private extension UIViewController {
    func prepareVideoAudio(strings: VideoCutEditorStrings) -> Bool {
        do {
            // Activate only when playback is requested, so opening the editor
            // does not interrupt other audio. Playback must work in Silent mode.
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .moviePlayback)
            try session.setActive(true)
            return true
        } catch {
            let alert = UIAlertController(
                title: strings.previewError,
                message: strings.errorMessage(error),
                preferredStyle: .alert
            )
            alert.addAction(UIAlertAction(title: strings.ok, style: .default))
            present(alert, animated: true)
            return false
        }
    }
}

@MainActor
public final class VideoCutViewController: UIViewController {
    public private(set) var introConfiguration: VideoBookendConfiguration?
    public private(set) var outroConfiguration: VideoBookendConfiguration?
    public var onBookendsChanged: ((VideoBookendConfiguration?, VideoBookendConfiguration?) -> Void)?
    private var bookendOutputSize = CGSize(width: 1920, height: 1080)
    private let introTimelineButton = UIButton(type: .system)
    private let outroTimelineButton = UIButton(type: .system)
    public var onExportCompleted: ((URL) -> Void)?

    private let editorConfiguration: VideoCutEditorConfiguration
    private var strings: VideoCutEditorStrings { editorConfiguration.strings }
    private var theme: VideoCutEditorTheme { editorConfiguration.theme }

    private let videoURL: URL
    private let asset: AVURLAsset
    private var cuts: [VideoCut]
    // Session-stable source labels survive reordering, trimming and source deletion.
    private struct CutLabel {
        let source: Int
        let copy: Int
    }
    private var cutLabels: [CutLabel]
    private var nextSourceNumber: Int
    private var copyCounts: [Int: Int] = [:]

    private func cutName(at index: Int) -> String {
        let label = cutLabels[index]
        let name = strings.cutName(label.source)
        return label.copy == 0 ? name : "\(name) · \(strings.copyName(label.copy))"
    }

    private enum InteractionState {
        case idle
        case playing
        case userScrubbing
        case exporting
    }

    private let player = AVPlayer()
    private let playerLayer = AVPlayerLayer()
    private var timeObserver: Any?
    private var interactionState: InteractionState = .idle
    private var transitionSettings = VideoTransitionSettings()
    private var previewBuildTask: Task<Void, Never>?
    private var previewRequestID: UUID?
    private struct PreviewCache {
        let cuts: [VideoCut]
        let settings: VideoTransitionSettings
        let composition: TransitionComposition
    }
    private var previewCache: PreviewCache?
    private var pendingScrubTime: TimeInterval?
    private var scrubSeekInFlight = false
    private var scrubSeekGeneration = 0

    private let exporter = VideoCutExporter()
    private let videoContainer = UIView()
    private let playPauseButton = UIButton(type: .system)
    private let timeLabel = UILabel()
    private let timelineContainer = UIView()
    private var timelineView: VideoTimelineView?
    private let addCutButton = UIButton(type: .system)
    private let previewButton = UIButton(type: .system)
    private let transitionButton = UIButton(type: .system)
    private let transitionDurationSlider = UISlider()
    private let transitionDurationLabel = UILabel()
    private let transitionControls = UIStackView()
    private let cutsTableView = UITableView(frame: .zero, style: .plain)
    private let progressContainer = UIStackView()
    private let progressView = UIProgressView(progressViewStyle: .default)
    private let previewProgressLabel = UILabel()
    private let cancelExportButton = UIButton(type: .system)
    private var compactLayoutConstraints: [NSLayoutConstraint] = []
    private var wideLayoutConstraints: [NSLayoutConstraint] = []
    private var videoAspectConstraint: NSLayoutConstraint?
    private var isUsingWideLayout = false

    public init(videoURL: URL, cuts: [VideoCut], configuration: VideoCutEditorConfiguration = .init()) {
        self.editorConfiguration = configuration
        self.introConfiguration = configuration.intro ?? VideoBookendPreferences.load(isIntro: true)
        self.outroConfiguration = configuration.outro ?? VideoBookendPreferences.load(isIntro: false)
        self.videoURL = videoURL
        self.asset = AVURLAsset(url: videoURL)
        self.cuts = cuts
        self.cutLabels = cuts.indices.map { CutLabel(source: $0 + 1, copy: 0) }
        self.nextSourceNumber = cuts.count + 1
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { nil }

    public override func viewDidLoad() {
        super.viewDidLoad()
        normalizeCuts()
        setupUI()
        configurePlayer()
        configureTimeline()
        loadVideoAspectRatio()
    }

    public override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        player.pause()
        removeTimeObserver()
        timelineView?.cancelThumbnailLoading()
        cancelPreviewPreparation()
        if interactionState == .exporting {
            exporter.cancel()
        }
    }

    public override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        installTimeObserverIfNeeded()
        timelineView?.coordinateInteractivePopGesture(
            navigationController?.interactivePopGestureRecognizer
        )
    }

    public override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        updateAdaptiveLayout(for: view.bounds.size)
        view.layoutIfNeeded()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        playerLayer.frame = videoContainer.bounds
        CATransaction.commit()
    }

    private func setupUI() {
        overrideUserInterfaceStyle = theme.interfaceStyle
        view.tintColor = theme.primary
        view.semanticContentAttribute = editorConfiguration.language == "ar" ? .forceRightToLeft : .forceLeftToRight
        view.backgroundColor = theme.background
        let navigationAppearance = UINavigationBarAppearance()
        navigationAppearance.configureWithOpaqueBackground()
        navigationAppearance.backgroundColor = view.backgroundColor
        navigationAppearance.titleTextAttributes = [.foregroundColor: theme.textPrimary]
        navigationItem.standardAppearance = navigationAppearance
        navigationItem.scrollEdgeAppearance = navigationAppearance
        navigationItem.title = self.strings.title
        navigationItem.leftBarButtonItem = UIBarButtonItem(title: self.strings.cancel, style: .plain, target: self, action: #selector(cancelTapped))

        let doneButton = UIButton(type: .system)
        doneButton.configuration = .filled()
        doneButton.configuration?.title = self.strings.doneWithCount(cuts.count)
        doneButton.configuration?.baseBackgroundColor = theme.primary
        doneButton.configuration?.baseForegroundColor = theme.onPrimary
        doneButton.configuration?.cornerStyle = .capsule
        doneButton.titleLabel?.font = .preferredFont(forTextStyle: .headline)
        doneButton.addTarget(self, action: #selector(doneTapped), for: .touchUpInside)
        navigationItem.rightBarButtonItem = UIBarButtonItem(customView: doneButton)

        videoContainer.backgroundColor = .black
        videoContainer.clipsToBounds = true
        videoContainer.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(videoContainer)
        playerLayer.videoGravity = .resizeAspect
        videoContainer.layer.addSublayer(playerLayer)

        configurePlayerControls()
        configureActionButtons()
        configureTransitionControls()

        timelineContainer.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(timelineContainer)

        cutsTableView.dataSource = self
        cutsTableView.delegate = self
        cutsTableView.dragDelegate = self
        cutsTableView.dragInteractionEnabled = true
        cutsTableView.backgroundColor = .clear
        cutsTableView.separatorStyle = .none
        cutsTableView.rowHeight = 88
        cutsTableView.contentInset = UIEdgeInsets(top: 4, left: 0, bottom: 12, right: 0)
        cutsTableView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(cutsTableView)

        progressView.progressTintColor = theme.primary
        progressView.trackTintColor = theme.textPrimary.withAlphaComponent(0.15)
        cancelExportButton.setTitle(self.strings.cancelExport, for: .normal)
        cancelExportButton.tintColor = theme.primary
        cancelExportButton.addTarget(self, action: #selector(cancelExportTapped), for: .touchUpInside)
        progressContainer.axis = .vertical
        progressContainer.spacing = 6
        previewProgressLabel.font = .preferredFont(forTextStyle: .subheadline)
        previewProgressLabel.adjustsFontForContentSizeCategory = true
        previewProgressLabel.textColor = theme.textPrimary
        previewProgressLabel.textAlignment = .center
        previewProgressLabel.isHidden = true
        progressContainer.addArrangedSubview(previewProgressLabel)
        progressContainer.addArrangedSubview(progressView)
        progressContainer.addArrangedSubview(cancelExportButton)
        progressContainer.isHidden = true
        progressContainer.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(progressContainer)

        let safe = view.safeAreaLayoutGuide
        videoAspectConstraint = videoContainer.heightAnchor.constraint(
            equalTo: videoContainer.widthAnchor,
            multiplier: 9.0 / 16.0
        )
        videoAspectConstraint?.isActive = true

        let compactVideoWidth = videoContainer.widthAnchor.constraint(equalTo: safe.widthAnchor)
        compactVideoWidth.priority = .defaultHigh
        compactLayoutConstraints = [
            videoContainer.topAnchor.constraint(equalTo: safe.topAnchor),
            videoContainer.centerXAnchor.constraint(equalTo: safe.centerXAnchor),
            videoContainer.widthAnchor.constraint(lessThanOrEqualTo: safe.widthAnchor),
            videoContainer.heightAnchor.constraint(lessThanOrEqualTo: safe.heightAnchor, multiplier: 0.42),
            compactVideoWidth,
            timelineContainer.topAnchor.constraint(equalTo: videoContainer.bottomAnchor, constant: 12),
            timelineContainer.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: 12),
            timelineContainer.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -12),
            transitionControls.topAnchor.constraint(equalTo: timelineContainer.bottomAnchor, constant: 8),
            transitionControls.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: 12),
            transitionControls.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -12),
            addCutButton.topAnchor.constraint(equalTo: transitionControls.bottomAnchor, constant: 8),
            addCutButton.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: 12),
            previewButton.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -12),
            cutsTableView.topAnchor.constraint(equalTo: addCutButton.bottomAnchor, constant: 8),
            cutsTableView.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: 12),
            cutsTableView.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -12),
            cutsTableView.bottomAnchor.constraint(equalTo: safe.bottomAnchor)
        ]

        let wideVideoWidth = videoContainer.widthAnchor.constraint(equalTo: safe.widthAnchor, multiplier: 0.58)
        wideVideoWidth.priority = .defaultHigh
        wideLayoutConstraints = [
            videoContainer.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: 12),
            videoContainer.centerYAnchor.constraint(equalTo: safe.centerYAnchor),
            videoContainer.topAnchor.constraint(greaterThanOrEqualTo: safe.topAnchor, constant: 8),
            videoContainer.bottomAnchor.constraint(lessThanOrEqualTo: safe.bottomAnchor, constant: -8),
            wideVideoWidth,
            timelineContainer.topAnchor.constraint(equalTo: safe.topAnchor, constant: 8),
            timelineContainer.leadingAnchor.constraint(equalTo: videoContainer.trailingAnchor, constant: 12),
            timelineContainer.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -12),
            transitionControls.topAnchor.constraint(equalTo: timelineContainer.bottomAnchor, constant: 8),
            transitionControls.leadingAnchor.constraint(equalTo: timelineContainer.leadingAnchor),
            transitionControls.trailingAnchor.constraint(equalTo: timelineContainer.trailingAnchor),
            addCutButton.topAnchor.constraint(equalTo: transitionControls.bottomAnchor, constant: 8),
            addCutButton.leadingAnchor.constraint(equalTo: timelineContainer.leadingAnchor),
            previewButton.trailingAnchor.constraint(equalTo: timelineContainer.trailingAnchor),
            cutsTableView.topAnchor.constraint(equalTo: addCutButton.bottomAnchor, constant: 8),
            cutsTableView.leadingAnchor.constraint(equalTo: timelineContainer.leadingAnchor),
            cutsTableView.trailingAnchor.constraint(equalTo: timelineContainer.trailingAnchor),
            cutsTableView.bottomAnchor.constraint(equalTo: safe.bottomAnchor)
        ]

        NSLayoutConstraint.activate([
            timelineContainer.heightAnchor.constraint(equalToConstant: 90),
            transitionControls.heightAnchor.constraint(equalToConstant: 44),
            addCutButton.heightAnchor.constraint(equalToConstant: 48),
            addCutButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 112),
            previewButton.centerYAnchor.constraint(equalTo: addCutButton.centerYAnchor),
            previewButton.heightAnchor.constraint(equalToConstant: 44),
            previewButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 100),
            previewButton.leadingAnchor.constraint(greaterThanOrEqualTo: addCutButton.trailingAnchor, constant: 12),
            progressContainer.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: 24),
            progressContainer.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -24),
            progressContainer.bottomAnchor.constraint(equalTo: safe.bottomAnchor, constant: -12)
        ])
        updateAdaptiveLayout(for: view.bounds.size, force: true)
    }

    private func updateAdaptiveLayout(for size: CGSize, force: Bool = false) {
        guard !compactLayoutConstraints.isEmpty else { return }
        let useWideLayout = size.width >= 700 && size.width > size.height * 1.15
        guard force || useWideLayout != isUsingWideLayout else { return }
        isUsingWideLayout = useWideLayout
        NSLayoutConstraint.deactivate(useWideLayout ? compactLayoutConstraints : wideLayoutConstraints)
        NSLayoutConstraint.activate(useWideLayout ? wideLayoutConstraints : compactLayoutConstraints)
        cutsTableView.rowHeight = useWideLayout ? 76 : 88
    }

    private func loadVideoAspectRatio() {
        Task { [weak self, asset] in
            guard let track = try? await asset.loadTracks(withMediaType: .video).first,
                  let naturalSize = try? await track.load(.naturalSize),
                  let transform = try? await track.load(.preferredTransform) else { return }
            let transformedSize = naturalSize.applying(transform)
            let width = abs(transformedSize.width)
            let height = abs(transformedSize.height)
            guard width > 0, height > 0, let self else { return }
            self.bookendOutputSize = CGSize(width: width, height: height)
            self.videoAspectConstraint?.isActive = false
            self.videoAspectConstraint = self.videoContainer.heightAnchor.constraint(
                equalTo: self.videoContainer.widthAnchor,
                multiplier: height / width
            )
            self.videoAspectConstraint?.isActive = true
            self.view.setNeedsLayout()
        }
    }

    private func configurePlayerControls() {
        var configuration = UIButton.Configuration.plain()
        configuration.image = UIImage(
            systemName: "play.fill",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 17, weight: .semibold)
        )
        configuration.baseForegroundColor = .white
        configuration.contentInsets = NSDirectionalEdgeInsets(top: 10, leading: 10, bottom: 10, trailing: 10)
        configuration.background.backgroundColor = UIColor.black.withAlphaComponent(0.4)
        configuration.background.cornerRadius = 22
        playPauseButton.configuration = configuration
        playPauseButton.addTarget(self, action: #selector(playPauseTapped), for: .touchUpInside)
        playPauseButton.accessibilityLabel = self.strings.playPause
        playPauseButton.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(playPauseButton)

        // Keep video-overlay text readable against the black player background in either theme.
        timeLabel.textColor = .white
        timeLabel.font = UIFontMetrics(forTextStyle: .subheadline).scaledFont(
            for: .monospacedDigitSystemFont(ofSize: 15, weight: .semibold)
        )
        timeLabel.adjustsFontForContentSizeCategory = true
        timeLabel.adjustsFontSizeToFitWidth = true
        timeLabel.minimumScaleFactor = 0.6
        timeLabel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(timeLabel)

        NSLayoutConstraint.activate([
            playPauseButton.trailingAnchor.constraint(equalTo: videoContainer.trailingAnchor, constant: -20),
            playPauseButton.bottomAnchor.constraint(equalTo: videoContainer.bottomAnchor, constant: -12),
            playPauseButton.widthAnchor.constraint(equalToConstant: 44),
            playPauseButton.heightAnchor.constraint(equalToConstant: 44),
            timeLabel.leadingAnchor.constraint(equalTo: videoContainer.leadingAnchor, constant: 20),
            timeLabel.centerYAnchor.constraint(equalTo: playPauseButton.centerYAnchor),
            timeLabel.trailingAnchor.constraint(lessThanOrEqualTo: playPauseButton.leadingAnchor, constant: -12)
        ])
    }

    private func configureActionButtons() {
        addCutButton.configuration = .bordered()
        addCutButton.configuration?.title = self.strings.addCut
        addCutButton.configuration?.image = UIImage(systemName: "plus.circle")
        addCutButton.configuration?.imagePadding = 10
        addCutButton.configuration?.baseForegroundColor = theme.textPrimary
        addCutButton.configuration?.cornerStyle = .capsule
        addCutButton.layer.borderColor = theme.textPrimary.withAlphaComponent(0.45).cgColor
        addCutButton.layer.borderWidth = 1
        addCutButton.layer.cornerRadius = 24
        addCutButton.titleLabel?.adjustsFontSizeToFitWidth = true
        addCutButton.titleLabel?.minimumScaleFactor = 0.7
        addCutButton.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        addCutButton.addTarget(self, action: #selector(addCutTapped), for: .touchUpInside)
        addCutButton.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(addCutButton)

        previewButton.configuration = .bordered()
        previewButton.configuration?.title = self.strings.preview
        previewButton.titleLabel?.adjustsFontSizeToFitWidth = true
        previewButton.titleLabel?.minimumScaleFactor = 0.7
        previewButton.accessibilityLabel = self.strings.previewAllCuts
        previewButton.configuration?.baseForegroundColor = theme.textPrimary
        previewButton.configuration?.cornerStyle = .capsule
        previewButton.layer.borderColor = theme.textPrimary.withAlphaComponent(0.2).cgColor
        previewButton.layer.borderWidth = 1
        previewButton.layer.cornerRadius = 24
        previewButton.addTarget(self, action: #selector(previewFinalTapped), for: .touchUpInside)
        previewButton.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(previewButton)

    }

    private func configureTransitionControls() {
        transitionButton.configuration = .bordered()
        transitionButton.configuration?.title = self.strings.transitionName(transitionSettings.transition)
        transitionButton.configuration?.image = UIImage(systemName: "rectangle.2.swap")
        transitionButton.configuration?.imagePadding = 6
        transitionButton.configuration?.baseForegroundColor = theme.textPrimary
        transitionButton.configuration?.cornerStyle = .capsule
        transitionButton.showsMenuAsPrimaryAction = true
        updateTransitionMenu()

        transitionDurationSlider.minimumValue = 0.1
        transitionDurationSlider.maximumValue = 2
        transitionDurationSlider.value = Float(transitionSettings.duration)
        transitionDurationSlider.minimumValueImage = UIImage(systemName: "timer")
        transitionDurationSlider.tintColor = theme.primary
        transitionDurationSlider.addTarget(
            self,
            action: #selector(transitionDurationChanged),
            for: .valueChanged
        )

        transitionDurationLabel.textColor = theme.textPrimary
        transitionDurationLabel.font = .monospacedDigitSystemFont(ofSize: 13, weight: .semibold)
        transitionDurationLabel.textAlignment = .right
        transitionDurationLabel.widthAnchor.constraint(greaterThanOrEqualToConstant: 42).isActive = true
        transitionDurationLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        updateTransitionDurationUI()

        transitionControls.axis = .horizontal
        transitionControls.alignment = .center
        transitionControls.spacing = 10
        transitionControls.addArrangedSubview(transitionButton)
        transitionControls.addArrangedSubview(transitionDurationSlider)
        transitionControls.addArrangedSubview(transitionDurationLabel)
        transitionControls.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(transitionControls)
    }

    private func updateTransitionMenu() {
        transitionButton.menu = UIMenu(children: VideoTransition.allCases.map { transition in
            UIAction(
                title: self.strings.transitionName(transition),
                state: transition == transitionSettings.transition ? .on : .off
            ) { [weak self] _ in
                guard let self else { return }
                self.transitionSettings.transition = transition
                self.transitionButton.configuration?.title = self.strings.transitionName(transition)
                self.updateTransitionMenu()
                self.updateTransitionDurationUI()
            }
        })
    }

    @objc private func transitionDurationChanged() {
        transitionSettings.duration = TimeInterval(transitionDurationSlider.value)
        updateTransitionDurationUI()
    }

    private func updateTransitionDurationUI() {
        let enabled = transitionSettings.transition != .none
        transitionDurationSlider.isEnabled = enabled
        transitionDurationLabel.text = self.strings.duration(transitionSettings.duration)
        transitionDurationLabel.alpha = enabled ? 1 : 0.45
    }

    private func configurePlayer() {
        player.replaceCurrentItem(with: AVPlayerItem(asset: asset))
        playerLayer.player = player
        installTimeObserverIfNeeded()
        refreshPlaybackUI()
    }

    private func installTimeObserverIfNeeded() {
        guard timeObserver == nil else { return }
        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 1.0 / 30.0, preferredTimescale: 600),
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.refreshPlaybackUI()
            }
        }
    }

    private func removeTimeObserver() {
        guard let timeObserver else { return }
        player.removeTimeObserver(timeObserver)
        self.timeObserver = nil
    }

    private func configureTimeline() {
        let timeline = VideoTimelineView(asset: asset, configuration: editorConfiguration)
        timeline.translatesAutoresizingMaskIntoConstraints = false
        timeline.cuts = cuts
        timeline.automaticallySelectsCutsWhileScrubbing = true
        timeline.onSelectionChanged = { [weak self] index in
            guard let self else { return }
            self.synchronizeSelectedCell(
                index,
                scroll: self.timelineView?.interaction != .userScrubbing
            )
        }
        timeline.onSelectedCutChanged = { [weak self] index in
            self?.selectedHigligh(for: index)
        }
        timeline.selectedCutIndex = nil
        timeline.onSeekRequested = { [weak self] time in
            self?.requestScrubSeek(to: time)
        }
        timeline.onFinalSeekRequested = { [weak self] time in
            self?.finishScrubSeek(at: time)
        }
        timeline.onCurrentTimeChanged = { [weak self] time in
            self?.updateTimeLabel(for: time)
        }
        timeline.onScrubbingChanged = { [weak self] isScrubbing in
            guard let self else { return }
            if isScrubbing {
                self.player.pause()
                self.interactionState = .userScrubbing
            } else {
                self.interactionState = .idle
                self.synchronizeSelectedCell(self.timelineView?.selectedCutIndex, scroll: true)
            }
            self.updatePlayButton()
        }
        timeline.onSelectedCutUpdated = { [weak self] cut in
            guard let self, let index = self.timelineView?.selectedCutIndex,
                  self.cuts.indices.contains(index) else { return }
            self.cuts[index] = cut
            self.cutsTableView.reloadRows(at: [IndexPath(row: index, section: 1)], with: .none)
            self.synchronizeSelectedCell(index, scroll: false)
        }
        timeline.onInteractionChanged = { [weak self] interaction in
            guard let self else { return }
            if interaction != .idle {
                self.player.pause()
                self.interactionState = .userScrubbing
            } else {
                self.interactionState = .idle
            }
            self.updatePlayButton()
        }
        // Both timeline taps and table taps select the same cut.
        timelineContainer.addSubview(timeline)
        for (button, isIntro) in [(introTimelineButton, true), (outroTimelineButton, false)] {
            button.translatesAutoresizingMaskIntoConstraints = false
            button.configuration = .tinted()
            button.configuration?.imagePlacement = .top
            button.configuration?.cornerStyle = .medium
            button.addAction(UIAction { [weak self] _ in self?.editBookend(isIntro: isIntro) }, for: .touchUpInside)
        }
        timeline.setBookendViews(
            intro: editorConfiguration.introEnabled ? introTimelineButton : nil,
            outro: editorConfiguration.outroEnabled ? outroTimelineButton : nil
        )
        refreshBookends()
        NSLayoutConstraint.activate([
            timeline.topAnchor.constraint(equalTo: timelineContainer.topAnchor),
            timeline.leadingAnchor.constraint(equalTo: timelineContainer.leadingAnchor),
            timeline.trailingAnchor.constraint(equalTo: timelineContainer.trailingAnchor),
            timeline.bottomAnchor.constraint(equalTo: timelineContainer.bottomAnchor)
        ])
        timelineView = timeline
    }


    private func editBookend(isIntro: Bool) {
        guard interactionState != .exporting else { return }
        player.pause()
        let editor = VideoBookendEditor(configuration: isIntro ? introConfiguration : outroConfiguration,
                                       isIntro: isIntro, outputSize: bookendOutputSize, editor: editorConfiguration)
        editor.onDone = { [weak self] value in
            guard let self else { return }
            if isIntro { self.introConfiguration = value } else { self.outroConfiguration = value }
            do {
                try VideoBookendPreferences.save(value, isIntro: isIntro)
            } catch {
                NSLog("Unable to save bookend preference: %@", error.localizedDescription)
            }
            self.previewCache = nil
            self.refreshBookends()
            self.cutsTableView.reloadData()
            self.onBookendsChanged?(self.introConfiguration, self.outroConfiguration)
        }
        let navigation = UINavigationController(rootViewController: editor)
        navigation.modalPresentationStyle = .fullScreen
        present(navigation, animated: true)
    }

    private func refreshBookends() {
        for (button, value, isIntro) in [(introTimelineButton, introConfiguration, true), (outroTimelineButton, outroConfiguration, false)] {
            let enabled = isIntro ? editorConfiguration.introEnabled : editorConfiguration.outroEnabled
            button.isHidden = !enabled
            button.configuration?.title = (value == nil ? (isIntro ? "+ Add Intro" : "+ Add Outro") : (isIntro ? "Intro" : "Outro")).localized(in: editorConfiguration.language)
            button.configuration?.image = value.flatMap {
                VideoBookendRenderer(configuration: $0, size: CGSize(width: 56, height: 32)).thumbnail(at: $0.duration / 2)
            }
            button.configuration?.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
                var result = incoming; result.font = .preferredFont(forTextStyle: .caption2); return result
            }
        }
    }

    private func bookendCell(isIntro: Bool) -> UITableViewCell {
        let cell = UITableViewCell(style: .subtitle, reuseIdentifier: nil)
        let value = isIntro ? introConfiguration : outroConfiguration
        var content = cell.defaultContentConfiguration()
        content.text = (value == nil ? (isIntro ? "+ Add Intro" : "+ Add Outro") : (isIntro ? "Intro" : "Outro")).localized(in: editorConfiguration.language)
        content.secondaryText = value.map { $0.template.rawValue.localized(in: editorConfiguration.language) + " · " + strings.duration($0.validated.duration) }
        content.image = value.flatMap { VideoBookendRenderer(configuration: $0, size: CGSize(width: 100, height: 56)).thumbnail(at: $0.duration / 2) } ?? UIImage(systemName: "plus.rectangle")
        content.imageProperties.maximumSize = CGSize(width: 80, height: 50)
        content.textProperties.color = theme.textPrimary
        content.secondaryTextProperties.color = theme.textSecondary
        cell.contentConfiguration = content
        cell.backgroundColor = .clear
        cell.tintColor = theme.primary
        content.textProperties.font = .preferredFont(forTextStyle: .headline)
        content.imageProperties.cornerRadius = 8
        cell.contentConfiguration = content
        var background = UIBackgroundConfiguration.clear()
        background.backgroundColor = value == nil ? theme.surface : theme.primary.withAlphaComponent(0.12)
        background.cornerRadius = 14
        background.strokeColor = value == nil ? theme.textSecondary.withAlphaComponent(0.25) : theme.primary
        background.strokeWidth = value == nil ? 0.5 : 1
        background.backgroundInsets = .init(top: 2, leading: 0, bottom: 8, trailing: 0)
        cell.backgroundConfiguration = background
        cell.accessoryType = .disclosureIndicator
        return cell
    }

    private func normalizeCuts() {
        let duration = CMTimeGetSeconds(asset.duration)
        guard duration.isFinite, duration >= VideoCut.minimumEditingDuration else {
            cuts = []
            cutLabels = []
            return
        }
        var validCuts: [VideoCut] = []
        var validLabels: [CutLabel] = []
        for (cut, label) in zip(cuts, cutLabels) {
            guard var clamped = VideoCutValidator.clampedCuts([cut], duration: duration).first else { continue }
            if clamped.endTime - clamped.startTime < VideoCut.minimumEditingDuration {
                clamped.startTime = min(clamped.startTime, duration - VideoCut.minimumEditingDuration)
                clamped.endTime = clamped.startTime + VideoCut.minimumEditingDuration
            }
            validCuts.append(clamped)
            validLabels.append(label)
        }
        cuts = validCuts
        cutLabels = validLabels
    }

    private func refreshData() {
        normalizeCuts()
        timelineView?.cuts = cuts
        cutsTableView.reloadData()
        synchronizeSelectedCell(timelineView?.selectedCutIndex, scroll: false)
        if let button = navigationItem.rightBarButtonItem?.customView as? UIButton {
            button.configuration?.title = self.strings.doneWithCount(cuts.count)
        }
    }

    private func cloneCut(at index: Int) {
        guard interactionState != .exporting, previewRequestID == nil,
              cuts.indices.contains(index) else { return }
        player.pause()
        interactionState = .idle
        let source = cutLabels[index].source
        let copy = (copyCounts[source] ?? 0) + 1
        copyCounts[source] = copy
        let insertionIndex = index + 1
        cuts.insert(cuts[index], at: insertionIndex)
        cutLabels.insert(CutLabel(source: source, copy: copy), at: insertionIndex)
        previewCache = nil
        refreshData()
        timelineView?.selectedCutIndex = insertionIndex
        timelineView?.scrollToCut(index: insertionIndex, animated: false)
        finishScrubSeek(at: cuts[insertionIndex].startTime)
        synchronizeSelectedCell(insertionIndex, scroll: true)
        updatePlayButton()
    }

    private func deleteCut(at index: Int) {
        guard cuts.indices.contains(index) else { return }
        let previousSelection = timelineView?.selectedCutIndex

        cuts.remove(at: index)
        cutLabels.remove(at: index)
        timelineView?.cuts = cuts

        // Keep the timeline selection pointing at the same cut after removal.
        if let previousSelection {
            if previousSelection == index {
                timelineView?.selectedCutIndex = nil
            } else if previousSelection > index {
                timelineView?.selectedCutIndex = previousSelection - 1
            }
        }

        if let button = navigationItem.rightBarButtonItem?.customView as? UIButton {
            button.configuration?.title = self.strings.doneWithCount(cuts.count)
        }

        cutsTableView.performBatchUpdates({
            cutsTableView.deleteRows(at: [IndexPath(row: index, section: 1)], with: .automatic)
        }, completion: { [weak self] _ in
            guard let self else { return }
            // Refresh remaining rows so their numbering ("1.", "2.", ...) stays correct.
            self.cutsTableView.reloadData()
            self.synchronizeSelectedCell(self.timelineView?.selectedCutIndex, scroll: false)
        })
    }

    private func synchronizeSelectedCell(_ index: Int?, scroll: Bool) {
        guard let index, cuts.indices.contains(index) else {
            if let selectedRow = cutsTableView.indexPathForSelectedRow {
                cutsTableView.deselectRow(at: selectedRow, animated: false)
            }
            return
        }
        let indexPath = IndexPath(row: index, section: 1)
        cutsTableView.selectRow(at: indexPath, animated: false, scrollPosition: .none)
        if scroll {
            cutsTableView.scrollToRow(at: indexPath, at: .none, animated: true)
        }
    }

    private func selectedHigligh(for index: Int, draft: VideoCut? = nil) {
        guard draft != nil || cuts.indices.contains(index) else { return }
        timelineView?.selectedCutIndex = index
        timelineView?.scrollToCut(index: index, animated: false)
        finishScrubSeek(at: draft?.startTime ?? cuts[index].startTime)
        interactionState = .idle
        player.pause()
        updatePlayButton()
    }

    @objc private func playPauseTapped() {
        if player.timeControlStatus == .playing {
            player.pause()
            interactionState = .idle
        } else {
            guard prepareVideoAudio(strings: strings) else { return }
            player.play()
            interactionState = .playing
        }
        updatePlayButton()
    }

    @objc private func addCutTapped() {
        let duration = CMTimeGetSeconds(asset.duration)
        guard duration.isFinite, duration >= VideoCut.minimumEditingDuration else {
            presentAlert(title: self.strings.videoTooShort, message: self.strings.minimumCutDuration)
            return
        }

        let defaultDuration = min(5, duration)
        let center = timelineView?.currentTime ?? currentTime
        var start = center - defaultDuration / 2
        var end = center + defaultDuration / 2
        if start < 0 {
            end = min(duration, end - start)
            start = 0
        }
        if end > duration {
            start = max(0, start - (end - duration))
            end = duration
        }
        guard end > start else { return }

        player.pause()
        interactionState = .idle
        cuts.append(VideoCut(startTime: start, endTime: end))
        cutLabels.append(CutLabel(source: nextSourceNumber, copy: 0))
        nextSourceNumber += 1
        refreshData()
        let index = cuts.count - 1
        timelineView?.selectedCutIndex = index
        timelineView?.setCurrentTime(center)
        finishScrubSeek(at: center)
        updatePlayButton()
        cutsTableView.scrollToRow(at: IndexPath(row: index, section: 1), at: .bottom, animated: true)
    }

    @objc private func previewFinalTapped() {
        guard previewRequestID == nil, interactionState != .exporting,
              view.window != nil, presentedViewController == nil else { return }
        // Keep every highlight, including overlapping ranges, in the list's order.
        let selectedCuts = VideoCutValidator.clampedCuts(cuts, duration: CMTimeGetSeconds(asset.duration))
        guard !selectedCuts.isEmpty else {
            presentAlert(title: self.strings.nothingToPreview, message: self.strings.addValidCut)
            return
        }

        player.pause()
        scrubSeekGeneration += 1
        pendingScrubTime = nil
        scrubSeekInFlight = false
        player.currentItem?.cancelPendingSeeks()
        interactionState = .idle
        updatePlayButton()
        let settings = transitionSettings
        if let cache = previewCache, cache.cuts == selectedCuts, cache.settings == settings {
            presentPreview(cache.composition)
            return
        }
        previewCache = nil

        let requestID = UUID()
        previewRequestID = requestID
        setPreviewPreparing(true)
        let sourceAsset = asset
        previewBuildTask = Task { [weak self] in
            // Do not hold the editor alive while composition/export is suspended.
            defer { self?.finishPreviewPreparation(requestID) }
            do {
                var clips = selectedCuts.map { cut in
                    TransitionClip(
                        asset: sourceAsset,
                        timeRange: CMTimeRange(
                            start: CMTime(seconds: cut.startTime, preferredTimescale: 600),
                            end: CMTime(seconds: cut.endTime, preferredTimescale: 600)
                        )
                    )
                }
                guard let owner = self else { return }
                clips = try await owner.exporter.bookendSession.addingBookends(
                    to: clips, source: sourceAsset,
                    intro: owner.editorConfiguration.introEnabled ? owner.introConfiguration : nil,
                    outro: owner.editorConfiguration.outroEnabled ? owner.outroConfiguration : nil)
                let result = try await TransitionCompositionBuilder.build(clips: clips, settings: settings)
                try Task.checkCancellation()
                // Play the composition directly: no render-to-file step, so the
                // preview starts as soon as the composition is built.
                guard let self, self.canPresentPreview(requestID) else { return }
                self.previewCache = PreviewCache(
                    cuts: selectedCuts,
                    settings: settings,
                    composition: result
                )
                self.finishPreviewPreparation(requestID)
                self.presentPreview(result)
            } catch {
                guard !Task.isCancelled, let self, self.canPresentPreview(requestID) else { return }
                self.finishPreviewPreparation(requestID)
                self.presentAlert(title: self.strings.previewError, message: self.strings.errorMessage(error))
            }
        }
    }

    private func canPresentPreview(_ requestID: UUID) -> Bool {
        previewRequestID == requestID && viewIfLoaded?.window != nil
            && presentedViewController == nil && !isBeingDismissed
            && navigationController?.isBeingDismissed != true
    }

    private func presentPreview(_ composition: TransitionComposition) {
        let item = AVPlayerItem(asset: composition.composition)
        item.videoComposition = composition.videoComposition
        item.audioMix = composition.audioMix
        let preview = CutPreviewViewController(configuration: editorConfiguration)
        preview.player = AVPlayer(playerItem: item)
        preview.modalPresentationStyle = .fullScreen
        present(preview, animated: true)
    }

    private func setPreviewPreparing(_ preparing: Bool) {
        previewButton.isEnabled = !preparing
        previewButton.configuration?.showsActivityIndicator = preparing
        playPauseButton.isEnabled = !preparing
        addCutButton.isEnabled = !preparing
        transitionControls.isUserInteractionEnabled = !preparing
        timelineContainer.isUserInteractionEnabled = !preparing
        cutsTableView.isHidden = preparing
        navigationItem.rightBarButtonItem?.isEnabled = !preparing
        progressContainer.isHidden = !preparing
        previewProgressLabel.isHidden = !preparing
        // Building the composition has no measurable progress; export reuses this bar.
        progressView.isHidden = preparing
        cancelExportButton.setTitle(preparing ? self.strings.cancelPreview : self.strings.cancelExport, for: .normal)
        if preparing {
            progressView.progress = 0
            previewProgressLabel.text = self.strings.preparingPreview
        }
    }

    private func finishPreviewPreparation(_ requestID: UUID) {
        // An older cancelled task must never clear or enable a newer request's UI.
        guard previewRequestID == requestID else { return }
        previewRequestID = nil
        previewBuildTask = nil
        setPreviewPreparing(false)
    }

    private func cancelPreviewPreparation() {
        guard let requestID = previewRequestID else { return }
        previewBuildTask?.cancel()
        finishPreviewPreparation(requestID)
    }

    @objc private func cancelTapped() {
        cancelPreviewPreparation()
        dismiss(animated: true)
    }

    @objc private func doneTapped() {
        guard previewRequestID == nil else { return }
        normalizeCuts()
        guard !cuts.isEmpty else {
            presentAlert(title: self.strings.nothingToPreview, message: self.strings.addValidCut)
            return
        }
        let outputURL: URL
        do {
            outputURL = try VideoCutFileManager.makeOutputURL()
            VideoCutFileManager.remove(outputURL)
        } catch {
            presentAlert(title: self.strings.exportError, message: self.strings.errorMessage(error))
            return
        }

        interactionState = .exporting
        timelineView?.setWaveformAnalysisPaused(true)
        player.pause()
        progressContainer.isHidden = false
        cutsTableView.isHidden = true
        navigationItem.rightBarButtonItem?.isEnabled = false
        exporter.export(
            sourceURL: videoURL,
            cuts: cuts,
            transitionSettings: transitionSettings,
            intro: editorConfiguration.introEnabled ? introConfiguration : nil,
            outro: editorConfiguration.outroEnabled ? outroConfiguration : nil,
            outputURL: outputURL,
            progress: { [weak self] value in
                Task { @MainActor in self?.progressView.progress = value }
            },
            completion: { [weak self] result in
                Task { @MainActor in
                    guard let self else { return }
                    self.interactionState = .idle
                    self.timelineView?.setWaveformAnalysisPaused(false)
                    self.progressContainer.isHidden = true
                    self.cutsTableView.isHidden = false
                    self.navigationItem.rightBarButtonItem?.isEnabled = true
                    switch result {
                    case .success(let url):
                        do {
                            try await self.saveExportToPhotos(url)
                            self.presentAlert(
                                title: self.strings.saved,
                                message: self.strings.savedMessage
                            ) {
                                self.dismiss(animated: true) {
                                    self.onExportCompleted?(url)
                                }
                            }
                        } catch {
                            self.presentAlert(title: self.strings.saveError, message: self.strings.errorMessage(error))
                        }
                    case .failure(let error):
                        self.presentAlert(title: self.strings.exportError, message: self.strings.errorMessage(error))
                    }
                }
            }
        )
    }

    @objc private func cancelExportTapped() {
        if previewRequestID != nil {
            cancelPreviewPreparation()
            return
        }
        exporter.cancel()
        interactionState = .idle
        timelineView?.setWaveformAnalysisPaused(false)
        progressContainer.isHidden = true
        cutsTableView.isHidden = false
        navigationItem.rightBarButtonItem?.isEnabled = true
    }

    private func seek(
        to time: TimeInterval,
        precise: Bool = true,
        completion: (@MainActor @Sendable (Bool) -> Void)? = nil
    ) {
        player.currentItem?.cancelPendingSeeks()
        let tolerance = precise
            ? CMTime.zero
            : CMTime(seconds: 1.0 / 15.0, preferredTimescale: 600)
        player.seek(
            to: CMTime(seconds: time, preferredTimescale: 600),
            toleranceBefore: tolerance,
            toleranceAfter: tolerance,
            completionHandler: { finished in
                Task { @MainActor in completion?(finished) }
            }
        )
    }

    private func requestScrubSeek(to time: TimeInterval) {
        guard previewRequestID == nil else { return }
        pendingScrubTime = time
        guard !scrubSeekInFlight else { return }
        performNextScrubSeek()
    }

    private func performNextScrubSeek() {
        guard let time = pendingScrubTime else {
            scrubSeekInFlight = false
            return
        }

        pendingScrubTime = nil
        scrubSeekInFlight = true
        let generation = scrubSeekGeneration
        let tolerance = CMTime(seconds: 1.0 / 12.0, preferredTimescale: 600)
        player.seek(
            to: CMTime(seconds: time, preferredTimescale: 600),
            toleranceBefore: tolerance,
            toleranceAfter: tolerance
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self, generation == self.scrubSeekGeneration else { return }
                self.scrubSeekInFlight = false
                self.performNextScrubSeek()
            }
        }
    }

    private func finishScrubSeek(at time: TimeInterval) {
        scrubSeekGeneration += 1
        pendingScrubTime = nil
        scrubSeekInFlight = false
        seek(to: time, precise: true)
    }

    private func updateTimeLabel(for time: TimeInterval) {
        let duration = CMTimeGetSeconds(asset.duration)
        timeLabel.text = "\(VideoCutFormatting.shortTime(time)) / \(VideoCutFormatting.shortTime(duration))"
    }

    private var currentTime: TimeInterval {
        let seconds = CMTimeGetSeconds(player.currentTime())
        return seconds.isFinite ? seconds : 0
    }

    private func refreshPlaybackUI() {
        guard previewRequestID == nil, interactionState != .userScrubbing else { return }
        let playbackTime = currentTime

        let duration = CMTimeGetSeconds(asset.duration)
        timeLabel.text = "\(VideoCutFormatting.shortTime(playbackTime)) / \(VideoCutFormatting.shortTime(duration))"
        if interactionState != .userScrubbing {
            timelineView?.updatePlayhead(currentTime: playbackTime)
        }
        updatePlayButton()
    }

    private func updatePlayButton() {
        let imageName = player.timeControlStatus == .playing ? "pause.fill" : "play.fill"
        playPauseButton.configuration?.image = UIImage(
            systemName: imageName,
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 17, weight: .semibold)
        )
    }

    private func saveExportToPhotos(_ url: URL) async throws {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        switch status {
        case .authorized, .limited:
            break
        case .denied:
            throw PhotoSaveError.denied
        case .restricted:
            throw PhotoSaveError.restricted
        case .notDetermined:
            throw PhotoSaveError.notDetermined
        @unknown default:
            throw PhotoSaveError.unavailable
        }

        try await Self.addVideoToPhotos(url)
    }

    private nonisolated static func addVideoToPhotos(_ url: URL) async throws {
        try await PHPhotoLibrary.shared().performChanges {
            let request = PHAssetCreationRequest.forAsset()
            request.addResource(with: .video, fileURL: url, options: nil)
        }
    }

    private func presentAlert(
        title: String,
        message: String,
        completion: (() -> Void)? = nil
    ) {
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: self.strings.ok, style: .default) { _ in completion?() })
        present(alert, animated: true)
    }
}

extension VideoCutViewController: UITableViewDataSource, UITableViewDelegate, UITableViewDragDelegate {
    public func numberOfSections(in tableView: UITableView) -> Int { 3 }
    public func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        if section == 0 { return editorConfiguration.introEnabled ? 1 : 0 }
        if section == 2 { return editorConfiguration.outroEnabled ? 1 : 0 }
        return cuts.count
    }

    public func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        if indexPath.section != 1 { return bookendCell(isIntro: indexPath.section == 0) }
        let identifier = "CutCell"
        let cell = tableView.dequeueReusableCell(withIdentifier: identifier)
            ?? UITableViewCell(style: .subtitle, reuseIdentifier: identifier)
        let cut = cuts[indexPath.row]

        var configuration = cell.defaultContentConfiguration()
        configuration.text = cutName(at: indexPath.row)
        configuration.secondaryText = "\(VideoCutFormatting.shortTime(cut.startTime)) - \(VideoCutFormatting.shortTime(cut.endTime)) · \(strings.duration(max(0, cut.endTime - cut.startTime)))"
        configuration.secondaryTextProperties.color = theme.textSecondary
        configuration.textProperties.color = theme.textPrimary
        configuration.textProperties.font = .preferredFont(forTextStyle: .headline)
        configuration.secondaryTextProperties.color = theme.textSecondary
        configuration.image = UIImage(systemName: cutLabels[indexPath.row].copy == 0 ? "film" : "doc.on.doc")
        configuration.imageProperties.tintColor = theme.primary
        configuration.imageProperties.maximumSize = CGSize(width: 58, height: 58)
        cell.contentConfiguration = configuration
        cell.accessoryType = .disclosureIndicator
        cell.tintColor = theme.primary
        cell.backgroundColor = .clear
        var background = UIBackgroundConfiguration.clear()
        background.backgroundColor = theme.surface
        background.cornerRadius = 14
        background.strokeColor = theme.textPrimary.withAlphaComponent(0.08)
        background.strokeWidth = 1
        background.backgroundInsets = NSDirectionalEdgeInsets(top: 2, leading: 0, bottom: 8, trailing: 0)
        cell.backgroundConfiguration = background
        cell.configurationUpdateHandler = { [theme] cell, state in
            var background = UIBackgroundConfiguration.clear()
            background.backgroundColor = state.isSelected
                ? theme.primary.withAlphaComponent(0.18)
                : theme.surface
            background.cornerRadius = 14
            background.strokeColor = state.isSelected
                ? theme.primary
                : theme.textPrimary.withAlphaComponent(0.08)
            background.strokeWidth = state.isSelected ? 2 : 1
            background.backgroundInsets = NSDirectionalEdgeInsets(top: 2, leading: 0, bottom: 8, trailing: 0)
            cell.backgroundConfiguration = background
        }
        return cell
    }

    public func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        if indexPath.section != 1 { editBookend(isIntro: indexPath.section == 0); return }
        selectedHigligh(for: indexPath.row)
    }

    public func tableView(
        _ tableView: UITableView,
        leadingSwipeActionsConfigurationForRowAt indexPath: IndexPath
    ) -> UISwipeActionsConfiguration? {
        guard indexPath.section == 1, cuts.indices.contains(indexPath.row),
              interactionState != .exporting, previewRequestID == nil else { return nil }
        let action = UIContextualAction(style: .normal, title: strings.clone) { [weak self] _, _, completion in
            guard let self else { completion(false); return }
            self.cloneCut(at: indexPath.row)
            completion(true)
        }
        action.image = UIImage(systemName: "doc.on.doc")
        action.backgroundColor = theme.primary
        let configuration = UISwipeActionsConfiguration(actions: [action])
        configuration.performsFirstActionWithFullSwipe = false
        return configuration
    }

    // Swipe left (trailing edge) to delete a cut.
    public func tableView(
        _ tableView: UITableView,
        trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath
    ) -> UISwipeActionsConfiguration? {
        guard indexPath.section == 1, cuts.indices.contains(indexPath.row) else { return nil }
        let deleteAction = UIContextualAction(style: .destructive, title: self.strings.delete) { [weak self] _, _, completion in
            self?.deleteCut(at: indexPath.row)
            completion(true)
        }
        deleteAction.image = UIImage(systemName: "trash")
        deleteAction.backgroundColor = theme.destructive
        let configuration = UISwipeActionsConfiguration(actions: [deleteAction])
        configuration.performsFirstActionWithFullSwipe = true
        return configuration
    }

    public func tableView(_ tableView: UITableView, targetIndexPathForMoveFromRowAt sourceIndexPath: IndexPath, toProposedIndexPath proposedDestinationIndexPath: IndexPath) -> IndexPath {
        guard proposedDestinationIndexPath.section != 1 else { return proposedDestinationIndexPath }
        return IndexPath(row: proposedDestinationIndexPath.section == 0 ? 0 : max(0, cuts.count - 1), section: 1)
    }

    // MARK: - Drag to reorder (long-press a cell, then drag)

    public func tableView(_ tableView: UITableView, canMoveRowAt indexPath: IndexPath) -> Bool {
        indexPath.section == 1
    }

    public func tableView(
        _ tableView: UITableView,
        moveRowAt sourceIndexPath: IndexPath,
        to destinationIndexPath: IndexPath
    ) {
        let source = sourceIndexPath.row
        let destination = destinationIndexPath.row
        guard sourceIndexPath.section == 1, destinationIndexPath.section == 1, source != destination,
              cuts.indices.contains(source),
              cuts.indices.contains(destination) else { return }

        let previousSelection = timelineView?.selectedCutIndex
        let moved = cuts.remove(at: source)
        cuts.insert(moved, at: destination)
        let movedLabel = cutLabels.remove(at: source)
        cutLabels.insert(movedLabel, at: destination)
        timelineView?.cuts = cuts

        // Keep the selection on the same cut after it (or its neighbours) moved.
        if let previousSelection {
            let newSelection: Int
            if previousSelection == source {
                newSelection = destination
            } else if source < previousSelection && previousSelection <= destination {
                newSelection = previousSelection - 1
            } else if destination <= previousSelection && previousSelection < source {
                newSelection = previousSelection + 1
            } else {
                newSelection = previousSelection
            }
            timelineView?.selectedCutIndex = newSelection
        }
    }

    public func tableView(
        _ tableView: UITableView,
        itemsForBeginning session: UIDragSession,
        at indexPath: IndexPath
    ) -> [UIDragItem] {
        guard indexPath.section == 1, cuts.indices.contains(indexPath.row) else { return [] }
        let provider = NSItemProvider(object: cutName(at: indexPath.row) as NSString)
        let item = UIDragItem(itemProvider: provider)
        item.localObject = cuts[indexPath.row]
        return [item]
    }

    public func tableView(
        _ tableView: UITableView,
        dragPreviewParametersForRowAt indexPath: IndexPath
    ) -> UIDragPreviewParameters? {
        guard let cell = tableView.cellForRow(at: indexPath) else { return nil }
        // Match the card shape (the cell background is inset 2pt top / 8pt bottom).
        let rect = cell.bounds.inset(by: UIEdgeInsets(top: 2, left: 0, bottom: 8, right: 0))
        let parameters = UIDragPreviewParameters()
        parameters.visiblePath = UIBezierPath(roundedRect: rect, cornerRadius: 14)
        return parameters
    }

    // Reordering is only meaningful inside this list; don't allow dropping into other apps.
    public func tableView(_ tableView: UITableView, dragSessionIsRestrictedToDraggingApplication session: UIDragSession) -> Bool {
        true
    }

    public func tableView(_ tableView: UITableView, dragSessionDidEnd session: UIDragSession) {
        // Refresh the "1.", "2.", ... numbering now that the order changed.
        tableView.reloadData()
        synchronizeSelectedCell(timelineView?.selectedCutIndex, scroll: false)
    }
}

@MainActor
private final class CutPreviewViewController: UIViewController {
    private let editorConfiguration: VideoCutEditorConfiguration
    private var strings: VideoCutEditorStrings { editorConfiguration.strings }
    private var theme: VideoCutEditorTheme { editorConfiguration.theme }

    init(configuration: VideoCutEditorConfiguration) {
        editorConfiguration = configuration
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { nil }

    private let playerController = AVPlayerViewController()
    private var statusObservation: NSKeyValueObservation?

    var player: AVPlayer? {
        get { playerController.player }
        set { playerController.player = newValue }
    }

    override var supportedInterfaceOrientations: UIInterfaceOrientationMask { .all }

    override var preferredInterfaceOrientationForPresentation: UIInterfaceOrientation {
        // Preserve the presenting scene's orientation instead of choosing one from the video.
        presentingViewController?.view.window?.windowScene?.interfaceOrientation ?? .portrait
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = theme.background
        overrideUserInterfaceStyle = theme.interfaceStyle
        view.tintColor = theme.primary
        view.semanticContentAttribute = editorConfiguration.language == "ar" ? .forceRightToLeft : .forceLeftToRight

        let closeButton = UIButton(type: .system)
        closeButton.configuration = .tinted()
        closeButton.configuration?.title = self.strings.close
        closeButton.configuration?.baseForegroundColor = theme.textPrimary
        closeButton.addTarget(self, action: #selector(closePreview), for: .touchUpInside)
        closeButton.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(closeButton)

        // Containment lets this screen control rotation without subclassing AVPlayerViewController.
        addChild(playerController)
        playerController.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(playerController.view)
        playerController.didMove(toParent: self)

        let safe = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            closeButton.topAnchor.constraint(equalTo: safe.topAnchor),
            closeButton.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: 12),
            closeButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
            playerController.view.topAnchor.constraint(equalTo: closeButton.bottomAnchor),
            playerController.view.leadingAnchor.constraint(equalTo: safe.leadingAnchor),
            playerController.view.trailingAnchor.constraint(equalTo: safe.trailingAnchor),
            playerController.view.bottomAnchor.constraint(equalTo: safe.bottomAnchor)
        ])
    }

    @objc private func closePreview() {
        dismiss(animated: true)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        statusObservation = player?.currentItem?.observe(\.status, options: [.initial, .new]) { [weak self] item, _ in
            guard item.status == .failed else { return }
            let error = item.error
            Task { @MainActor in
                guard let self, self.presentedViewController == nil else { return }
                let message = error.map(self.strings.errorMessage) ?? self.strings.unableToPreview
                let alert = UIAlertController(title: self.strings.previewError, message: message, preferredStyle: .alert)
                alert.addAction(UIAlertAction(title: self.strings.close, style: .default) { [weak self] _ in
                    self?.dismiss(animated: true)
                })
                self.present(alert, animated: true)
            }
        }
        guard prepareVideoAudio(strings: strings) else { return }
        player?.play()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        player?.pause()
        statusObservation?.invalidate()
        statusObservation = nil
    }
}

enum PhotoSaveError: LocalizedError {
    case denied
    case restricted
    case notDetermined
    case unavailable

    var errorDescription: String? {
        switch self {
        case .denied:
            return "Photos access was denied. Enable Add Photos Only access in Settings and try again."
        case .restricted:
            return "Photos access is restricted on this device."
        case .notDetermined:
            return "Photos permission wasn’t resolved. Please try again."
        case .unavailable:
            return "The Photos Library isn’t available."
        }
    }
}

@MainActor
private final class CutDetailViewController: UIViewController {
    private let editorConfiguration: VideoCutEditorConfiguration
    private var strings: VideoCutEditorStrings { editorConfiguration.strings }
    private var theme: VideoCutEditorTheme { editorConfiguration.theme }

    var onCutChanged: ((VideoCut) -> Void)?
    var onDelete: (() -> Void)?
    var onSave: ((VideoCut) -> Void)?
    private let isAdding: Bool

    private let asset: AVAsset
    private var cut: VideoCut
    private let cutIndex: Int
    private let totalCount: Int

    private enum InteractionState {
        case idle
        case playing
        case userScrubbing
        case draggingStartHandle
        case draggingEndHandle
        case previewingSegment
    }

    private let player = AVPlayer()
    private let playerLayer = AVPlayerLayer()
    private var timeObserver: Any?
    private var interactionState: InteractionState = .idle
    private var pendingScrubTime: TimeInterval?
    private var scrubSeekInFlight = false
    private var scrubSeekGeneration = 0
    private let videoContainer = UIView()
    private let playButton = UIButton(type: .system)
    private let timeLabel = UILabel()
    private let timelineContainer = UIView()
    private var timelineView: VideoTimelineView?
    private let detailScrollView = UIScrollView()
    private let startField = UITextField()
    private let endField = UITextField()
    private let durationLabel = UILabel()
    private var videoAspectConstraint: NSLayoutConstraint?
    private var compactPreviewHeightConstraint: NSLayoutConstraint?
    private var widePreviewHeightConstraint: NSLayoutConstraint?
    private var isUsingWideDetailLayout = false

    init(asset: AVAsset, cut: VideoCut, cutIndex: Int, totalCount: Int, isAdding: Bool = false, configuration: VideoCutEditorConfiguration = .init()) {
        self.editorConfiguration = configuration
        self.asset = asset
        self.cut = cut
        self.cutIndex = cutIndex
        self.totalCount = totalCount
        self.isAdding = isAdding
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        setupUI()
        configurePlayer()
        configureTimeline()
        loadVideoAspectRatio()
        refreshFields()
        seek(to: cut.startTime)
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        installTimeObserverIfNeeded()
        timelineView?.coordinateInteractivePopGesture(
            navigationController?.interactivePopGestureRecognizer
        )
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        player.pause()
        removeTimeObserver()
        timelineView?.cancelThumbnailLoading()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        updateDetailLayout(for: view.bounds.size)
        playerLayer.frame = videoContainer.bounds
    }

    private func setupUI() {
        overrideUserInterfaceStyle = theme.interfaceStyle
        view.tintColor = theme.primary
        view.semanticContentAttribute = editorConfiguration.language == "ar" ? .forceRightToLeft : .forceLeftToRight
        view.backgroundColor = theme.background
        let navigationAppearance = UINavigationBarAppearance()
        navigationAppearance.configureWithOpaqueBackground()
        navigationAppearance.backgroundColor = view.backgroundColor
        navigationAppearance.titleTextAttributes = [.foregroundColor: theme.textPrimary]
        navigationItem.standardAppearance = navigationAppearance
        navigationItem.scrollEdgeAppearance = navigationAppearance
        title = self.strings.cutTitle(cutIndex + 1, totalCount)
        navigationItem.rightBarButtonItem = UIBarButtonItem(
            title: isAdding ? self.strings.save : self.strings.delete,
            style: .plain,
            target: self,
            action: isAdding ? #selector(saveTapped) : #selector(deleteTapped)
        )
        navigationItem.rightBarButtonItem?.tintColor = isAdding ? theme.primary : theme.destructive

        let scrollView = detailScrollView
        scrollView.keyboardDismissMode = .interactive
        NotificationCenter.default.addObserver(self, selector: #selector(revealTimeField), name: UIResponder.keyboardDidShowNotification, object: nil)
        let contentView = UIView()
        scrollView.alwaysBounceVertical = true
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        contentView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scrollView)
        scrollView.addSubview(contentView)

        videoContainer.backgroundColor = .black
        videoContainer.clipsToBounds = true
        videoContainer.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(videoContainer)
        playerLayer.videoGravity = .resizeAspect
        videoContainer.layer.addSublayer(playerLayer)

        var playConfiguration = UIButton.Configuration.plain()
        playConfiguration.image = UIImage(
            systemName: "play.fill",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 17, weight: .semibold)
        )
        playConfiguration.baseForegroundColor = .white
        playConfiguration.contentInsets = NSDirectionalEdgeInsets(top: 10, leading: 10, bottom: 10, trailing: 10)
        playConfiguration.background.backgroundColor = UIColor.black.withAlphaComponent(0.4)
        playConfiguration.background.cornerRadius = 22
        playButton.configuration = playConfiguration
        playButton.addTarget(self, action: #selector(playTapped), for: .touchUpInside)
        playButton.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(playButton)

        // Keep video-overlay text readable against the black player background in either theme.
        timeLabel.textColor = .white
        timeLabel.font = UIFontMetrics(forTextStyle: .subheadline).scaledFont(
            for: .monospacedDigitSystemFont(ofSize: 15, weight: .semibold)
        )
        timeLabel.adjustsFontForContentSizeCategory = true
        timeLabel.adjustsFontSizeToFitWidth = true
        timeLabel.minimumScaleFactor = 0.6
        timeLabel.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(timeLabel)

        timelineContainer.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(timelineContainer)

        let card = makeTimeCard()
        card.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(card)

        let previewButton = UIButton(type: .system)
        previewButton.configuration = .filled()
        previewButton.configuration?.title = self.strings.previewSegment
        previewButton.configuration?.image = UIImage(systemName: "play.fill")
        previewButton.configuration?.imagePadding = 8
        previewButton.configuration?.baseBackgroundColor = theme.primary
        previewButton.configuration?.baseForegroundColor = theme.onPrimary
        previewButton.configuration?.cornerStyle = .capsule
        previewButton.addTarget(self, action: #selector(previewTapped), for: .touchUpInside)
        previewButton.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(previewButton)

        let safe = view.safeAreaLayoutGuide
        let detailVideoWidth = videoContainer.widthAnchor.constraint(equalTo: contentView.widthAnchor)
        detailVideoWidth.priority = .defaultHigh
        compactPreviewHeightConstraint = videoContainer.heightAnchor.constraint(
            lessThanOrEqualTo: scrollView.frameLayoutGuide.heightAnchor,
            multiplier: 0.46
        )
        widePreviewHeightConstraint = videoContainer.heightAnchor.constraint(
            lessThanOrEqualTo: scrollView.frameLayoutGuide.heightAnchor,
            multiplier: 0.72
        )
        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: safe.topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor),
            contentView.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor),
            contentView.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor),
            contentView.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor),
            contentView.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor),
            contentView.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor),

            videoContainer.topAnchor.constraint(equalTo: contentView.topAnchor),
            videoContainer.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
            videoContainer.leadingAnchor.constraint(greaterThanOrEqualTo: contentView.leadingAnchor),
            videoContainer.trailingAnchor.constraint(lessThanOrEqualTo: contentView.trailingAnchor),
            detailVideoWidth,

            playButton.trailingAnchor.constraint(equalTo: videoContainer.trailingAnchor, constant: -20),
            playButton.bottomAnchor.constraint(equalTo: videoContainer.bottomAnchor, constant: -12),
            playButton.widthAnchor.constraint(equalToConstant: 44),
            playButton.heightAnchor.constraint(equalToConstant: 44),
            timeLabel.leadingAnchor.constraint(equalTo: videoContainer.leadingAnchor, constant: 20),
            timeLabel.centerYAnchor.constraint(equalTo: playButton.centerYAnchor),
            timeLabel.trailingAnchor.constraint(lessThanOrEqualTo: playButton.leadingAnchor, constant: -12),

            timelineContainer.topAnchor.constraint(equalTo: videoContainer.bottomAnchor, constant: 16),
            timelineContainer.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 16),
            timelineContainer.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -16),
            timelineContainer.heightAnchor.constraint(equalToConstant: 86),

            card.topAnchor.constraint(equalTo: timelineContainer.bottomAnchor, constant: 24),
            card.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 20),
            card.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -20),

            previewButton.topAnchor.constraint(equalTo: card.bottomAnchor, constant: 18),
            previewButton.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 40),
            previewButton.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -40),
            previewButton.heightAnchor.constraint(equalToConstant: 50),
            previewButton.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -28)
        ])
        updateDetailLayout(for: view.bounds.size, force: true)
    }

    private func updateDetailLayout(for size: CGSize, force: Bool = false) {
        let useWideLayout = size.width > size.height * 1.15
        guard force || useWideLayout != isUsingWideDetailLayout else { return }
        isUsingWideDetailLayout = useWideLayout
        compactPreviewHeightConstraint?.isActive = !useWideLayout
        widePreviewHeightConstraint?.isActive = useWideLayout
    }

    private func loadVideoAspectRatio() {
        videoAspectConstraint = videoContainer.heightAnchor.constraint(
            equalTo: videoContainer.widthAnchor,
            multiplier: 9.0 / 16.0
        )
        videoAspectConstraint?.isActive = true

        Task { [weak self, asset] in
            guard let track = try? await asset.loadTracks(withMediaType: .video).first,
                  let naturalSize = try? await track.load(.naturalSize),
                  let transform = try? await track.load(.preferredTransform) else { return }
            let transformedSize = naturalSize.applying(transform)
            let width = abs(transformedSize.width)
            let height = abs(transformedSize.height)
            guard width > 0, height > 0, let self else { return }
            self.videoAspectConstraint?.isActive = false
            self.videoAspectConstraint = self.videoContainer.heightAnchor.constraint(
                equalTo: self.videoContainer.widthAnchor,
                multiplier: height / width
            )
            self.videoAspectConstraint?.isActive = true
        }
    }

    private func makeTimeCard() -> UIView {
        let card = UIView()
        card.backgroundColor = theme.surface
        card.layer.cornerRadius = 16
        card.layer.borderWidth = 1
        card.layer.borderColor = theme.textPrimary.withAlphaComponent(0.08).cgColor

        let heading = UILabel()
        heading.text = self.strings.selectedSegment
        heading.textColor = theme.textPrimary
        heading.font = .preferredFont(forTextStyle: .headline)

        durationLabel.textColor = theme.textPrimary
        durationLabel.font = .monospacedDigitSystemFont(ofSize: 16, weight: .medium)
        durationLabel.textAlignment = .right

        configureTimeField(startField, placeholder: self.strings.startTime)
        configureTimeField(endField, placeholder: self.strings.endTime)

        let titleRow = UIStackView(arrangedSubviews: [heading, durationLabel])
        titleRow.distribution = .fill
        titleRow.spacing = 12
        heading.numberOfLines = 0
        durationLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        let fields = UIStackView(arrangedSubviews: [
            labeledField(title: self.strings.startTime, field: startField),
            labeledField(title: self.strings.endTime, field: endField)
        ])
        fields.axis = .horizontal
        fields.spacing = 14
        fields.distribution = .fillEqually

        let stack = UIStackView(arrangedSubviews: [titleRow, fields])
        stack.axis = .vertical
        stack.spacing = 18
        stack.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: card.topAnchor, constant: 18),
            stack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 18),
            stack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -18),
            stack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -18)
        ])
        return card
    }

    private func configureTimeField(_ field: UITextField, placeholder: String) {
        field.placeholder = placeholder
        field.keyboardType = .numbersAndPunctuation
        field.accessibilityLabel = placeholder
        field.adjustsFontSizeToFitWidth = true
        field.minimumFontSize = 16
        let toolbar = UIToolbar()
        toolbar.sizeToFit()
        toolbar.items = [
            UIBarButtonItem(systemItem: .flexibleSpace),
            UIBarButtonItem(title: self.strings.done, style: .done, target: self, action: #selector(finishTimeEditing))
        ]
        field.inputAccessoryView = toolbar
        field.textColor = theme.textPrimary
        field.font = UIFontMetrics(forTextStyle: .title2).scaledFont(
            for: .monospacedDigitSystemFont(ofSize: 22, weight: .semibold)
        )
        field.adjustsFontForContentSizeCategory = true
        field.textAlignment = .center
        field.backgroundColor = theme.textPrimary.withAlphaComponent(0.08)
        field.layer.cornerRadius = 12
        field.layer.borderWidth = 1
        field.layer.borderColor = theme.textPrimary.withAlphaComponent(0.12).cgColor
        field.addTarget(self, action: #selector(timeChanged(_:)), for: .editingDidEnd)
        field.heightAnchor.constraint(equalToConstant: 60).isActive = true
    }

    private func labeledField(title: String, field: UITextField) -> UIView {
        let label = UILabel()
        label.text = title
        label.textColor = theme.textSecondary
        label.font = .preferredFont(forTextStyle: .subheadline)
        let stack = UIStackView(arrangedSubviews: [label, field])
        stack.axis = .vertical
        stack.spacing = 8
        return stack
    }

    private func configurePlayer() {
        player.replaceCurrentItem(with: AVPlayerItem(asset: asset))
        playerLayer.player = player
        installTimeObserverIfNeeded()
    }

    private func installTimeObserverIfNeeded() {
        guard timeObserver == nil else { return }
        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 1.0 / 30.0, preferredTimescale: 600),
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.refreshPlaybackUI()
            }
        }
    }

    private func removeTimeObserver() {
        guard let timeObserver else { return }
        player.removeTimeObserver(timeObserver)
        self.timeObserver = nil
    }

    private func configureTimeline() {
        let timeline = VideoTimelineView(asset: asset, configuration: editorConfiguration)
        timeline.translatesAutoresizingMaskIntoConstraints = false
        timeline.cuts = [cut]
        timeline.cutNumberOffset = cutIndex
        timeline.selectedCutIndex = 0
        timeline.onSeekRequested = { [weak self] time in
            self?.requestScrubSeek(to: time)
        }
        timeline.onFinalSeekRequested = { [weak self] time in
            self?.finishScrubSeek(at: time)
        }
        timeline.onCurrentTimeChanged = { [weak self] time in
            guard let self else { return }
            self.timeLabel.text = "\(VideoCutFormatting.shortTime(time)) / \(VideoCutFormatting.shortTime(CMTimeGetSeconds(self.asset.duration)))"
        }
        timeline.onInteractionChanged = { [weak self] interaction in
            guard let self else { return }
            switch interaction {
            case .idle:
                self.interactionState = .idle
            case .userScrubbing:
                self.player.pause()
                self.interactionState = .userScrubbing
            case .draggingStartHandle:
                self.player.pause()
                self.interactionState = .draggingStartHandle
            case .draggingEndHandle:
                self.player.pause()
                self.interactionState = .draggingEndHandle
            }
            self.updatePlayButton()
        }
        timeline.onSelectedCutUpdated = { [weak self] updatedCut in
            self?.apply(updatedCut)
        }
        timelineContainer.addSubview(timeline)
        NSLayoutConstraint.activate([
            timeline.topAnchor.constraint(equalTo: timelineContainer.topAnchor),
            timeline.leadingAnchor.constraint(equalTo: timelineContainer.leadingAnchor),
            timeline.trailingAnchor.constraint(equalTo: timelineContainer.trailingAnchor),
            timeline.bottomAnchor.constraint(equalTo: timelineContainer.bottomAnchor)
        ])
        timelineView = timeline
        timeline.setCurrentTime(cut.startTime)
    }

    private func apply(_ updatedCut: VideoCut) {
        cut = updatedCut
        timelineView?.cuts = [cut]
        timelineView?.selectedCutIndex = 0
        refreshFields()
        if !isAdding { onCutChanged?(cut) }
    }

    private func refreshFields() {
        startField.text = VideoCutFormatting.preciseTime(cut.startTime)
        endField.text = VideoCutFormatting.preciseTime(cut.endTime)
        durationLabel.text = self.strings.duration(cut.endTime - cut.startTime)
    }

    @objc private func finishTimeEditing() {
        view.endEditing(true)
    }

    @objc private func revealTimeField() {
        let field = startField.isFirstResponder ? startField : endField
        guard field.isFirstResponder else { return }
        view.layoutIfNeeded()
        detailScrollView.scrollRectToVisible(field.convert(field.bounds, to: detailScrollView).insetBy(dx: 0, dy: -16), animated: true)
    }

    @objc private func timeChanged(_ sender: UITextField) {
        let originalTime = sender === startField ? cut.startTime : cut.endTime
        guard sender.text != VideoCutFormatting.preciseTime(originalTime) else { return }
        guard let value = parseTime(sender.text ?? ""), value.isFinite else {
            refreshFields()
            return
        }
        let duration = CMTimeGetSeconds(asset.duration)
        var updatedCut = cut
        if sender === startField {
            updatedCut.startTime = max(0, min(updatedCut.endTime - VideoCut.minimumEditingDuration, value))
        } else {
            updatedCut.endTime = min(duration, max(updatedCut.startTime + VideoCut.minimumEditingDuration, value))
        }
        apply(updatedCut)
        seek(to: sender === startField ? updatedCut.startTime : updatedCut.endTime)
    }

    @objc private func playTapped() {
        if player.timeControlStatus == .playing {
            player.pause()
            interactionState = .idle
        } else {
            guard prepareVideoAudio(strings: strings) else { return }
            player.play()
            interactionState = .playing
        }
        updatePlayButton()
    }

    @objc private func previewTapped() {
        view.endEditing(true)
        player.pause()
        interactionState = .idle
        scrubSeekGeneration += 1
        pendingScrubTime = nil
        scrubSeekInFlight = false
        let generation = scrubSeekGeneration
        player.currentItem?.cancelPendingSeeks()
        player.seek(
            to: CMTime(seconds: cut.startTime, preferredTimescale: 600),
            toleranceBefore: .zero,
            toleranceAfter: .zero
        ) { [weak self] finished in
            Task { @MainActor in
                guard let self, finished, generation == self.scrubSeekGeneration,
                      self.view.window != nil else { return }
                guard self.prepareVideoAudio(strings: self.strings) else {
                    self.updatePlayButton()
                    return
                }
                self.interactionState = .previewingSegment
                self.timelineView?.setCurrentTime(self.cut.startTime)
                self.player.play()
                self.updatePlayButton()
            }
        }
    }

    @objc private func saveTapped() {
        view.endEditing(true)
        onSave?(cut)
        if let navigationController, navigationController.viewControllers.count > 1 {
            navigationController.popViewController(animated: true)
        } else {
            dismiss(animated: true)
        }
    }

    @objc private func deleteTapped() {
        onDelete?()
        navigationController?.popViewController(animated: true)
    }

    private func refreshPlaybackUI() {
        guard interactionState != .userScrubbing,
              interactionState != .draggingStartHandle,
              interactionState != .draggingEndHandle else { return }
        let current = CMTimeGetSeconds(player.currentTime())
        let safeCurrent = current.isFinite ? current : 0
        timeLabel.text = "\(VideoCutFormatting.shortTime(safeCurrent)) / \(VideoCutFormatting.shortTime(CMTimeGetSeconds(asset.duration)))"
        if interactionState != .userScrubbing,
           interactionState != .draggingStartHandle,
           interactionState != .draggingEndHandle {
            timelineView?.updatePlayhead(currentTime: safeCurrent)
        }
        if interactionState == .previewingSegment, safeCurrent >= cut.endTime - 0.02 {
            player.pause()
            interactionState = .idle
            seek(to: cut.endTime, precise: true)
            timelineView?.setCurrentTime(cut.endTime)
        }
        updatePlayButton()
    }

    private func updatePlayButton() {
        playButton.configuration?.image = UIImage(
            systemName: player.timeControlStatus == .playing ? "pause.fill" : "play.fill",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 17, weight: .semibold)
        )
    }

    private func seek(to time: TimeInterval, precise: Bool = true) {
        player.currentItem?.cancelPendingSeeks()
        let tolerance = precise
            ? CMTime.zero
            : CMTime(seconds: 1.0 / 15.0, preferredTimescale: 600)
        player.seek(
            to: CMTime(seconds: time, preferredTimescale: 600),
            toleranceBefore: tolerance,
            toleranceAfter: tolerance
        )
    }

    private func requestScrubSeek(to time: TimeInterval) {
        pendingScrubTime = time
        guard !scrubSeekInFlight else { return }
        performNextScrubSeek()
    }

    private func performNextScrubSeek() {
        guard let time = pendingScrubTime else {
            scrubSeekInFlight = false
            return
        }

        pendingScrubTime = nil
        scrubSeekInFlight = true
        let generation = scrubSeekGeneration
        let tolerance = CMTime(seconds: 1.0 / 12.0, preferredTimescale: 600)
        player.seek(
            to: CMTime(seconds: time, preferredTimescale: 600),
            toleranceBefore: tolerance,
            toleranceAfter: tolerance
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self, generation == self.scrubSeekGeneration else { return }
                self.scrubSeekInFlight = false
                self.performNextScrubSeek()
            }
        }
    }

    private func finishScrubSeek(at time: TimeInterval) {
        scrubSeekGeneration += 1
        pendingScrubTime = nil
        scrubSeekInFlight = false
        seek(to: time, precise: true)
    }

    private func parseTime(_ text: String) -> TimeInterval? {
        let parts = text.split(separator: ":")
        guard parts.count == 2,
              let minutes = Double(parts[0]),
              let seconds = Double(parts[1]) else {
            return Double(text)
        }
        return minutes * 60 + seconds
    }
}
#endif
