#if canImport(UIKit) && canImport(AVFoundation)
import UIKit
import PhotosUI
import UniformTypeIdentifiers
import AVFoundation

@MainActor
final class VideoBookendEditor: UIViewController, PHPickerViewControllerDelegate, UIDocumentPickerDelegate, UIColorPickerViewControllerDelegate {
    private var draft: VideoBookendConfiguration
    private let editor: VideoCutEditorConfiguration
    private let outputSize: CGSize
    var onDone: ((VideoBookendConfiguration?) -> Void)?
    private let preview = UIImageView()
    private let previewShade = CAGradientLayer()
    private let previewTimeLabel = UILabel()
    private let previewScrubber = UISlider()
    private let controls = UIStackView()
    private let scroll = UIScrollView()
    private var renderTask: Task<Void, Never>?
    private var generation = 0
    private var compactConstraints: [NSLayoutConstraint] = []
    private var wideConstraints: [NSLayoutConstraint] = []
    private var usesWideLayout = false
    private weak var activeTextField: UITextField?
    private var lastScrollViewport = CGSize.zero
    private var playing = true
    private weak var playbackButton: UIButton?
    private weak var loopButton: UIButton?
    private var looping = true
    private var time: Double = 0
    private var audio: AVAudioPlayer?
    private weak var selectAudioButton: UIButton?
    private weak var removeAudioButton: UIButton?
    private var importKind = "Logo"
    private weak var backgroundImageCard: UIButton?
    private var backgroundImageThumbnailTask: Task<Void, Never>?
    private var colorChange: ((VideoBookendColor) -> Void)?
    private var thumbnailTasks: [Task<Void, Never>] = []
    private var disclosureSummaries: [String: UILabel] = [:]
    private var expandedSections: Set<String> = []
    private var disclosureButtons: [String: UIButton] = [:]
    private var templateButtons: [VideoBookendTemplate: UIButton] = [:]

    init(configuration: VideoBookendConfiguration?, isIntro: Bool, outputSize: CGSize, editor: VideoCutEditorConfiguration) {
        draft = configuration ?? VideoBookendConfiguration()
        self.outputSize = outputSize
        self.editor = editor
        if configuration == nil {
            draft.title.text = (isIntro ? "Highlights" : "Thanks for watching").localized(in: editor.language)
            draft.subtitle.text = "Your subtitle".localized(in: editor.language)
        }
        super.init(nibName: nil, bundle: nil)
        title = (isIntro ? "Edit Intro" : "Edit Outro").localized(in: editor.language)
    }
    required init?(coder: NSCoder) { nil }
    private func text(_ key: String) -> String { key.localized(in: editor.language) }
    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = editor.theme.background
        view.semanticContentAttribute = editor.language == "ar" ? .forceRightToLeft : .forceLeftToRight
        view.tintColor = editor.theme.primary
        overrideUserInterfaceStyle = editor.theme.interfaceStyle
        let appearance = UINavigationBarAppearance()
        if #available(iOS 26.0, *) {
            appearance.configureWithDefaultBackground()
        } else {
            appearance.configureWithOpaqueBackground()
            appearance.backgroundColor = editor.theme.background
        }
        appearance.titleTextAttributes = [.foregroundColor: editor.theme.textPrimary]
        navigationItem.standardAppearance = appearance
        navigationItem.scrollEdgeAppearance = appearance
        navigationController?.navigationBar.tintColor = editor.theme.primary
        NotificationCenter.default.addObserver(self, selector: #selector(revealFocusedField), name: UIResponder.keyboardDidShowNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(revealFocusedField), name: UIResponder.keyboardDidChangeFrameNotification, object: nil)
        navigationItem.leftBarButtonItem = UIBarButtonItem(title: editor.strings.cancel, style: .plain, target: self, action: #selector(cancel))
        navigationItem.rightBarButtonItem = UIBarButtonItem(title: editor.strings.done, style: .done, target: self, action: #selector(done))
        preview.contentMode = .scaleAspectFit
        preview.backgroundColor = .black
        preview.layer.cornerRadius = 16
        preview.clipsToBounds = true
        preview.isUserInteractionEnabled = true
        previewShade.colors = [UIColor.clear.cgColor, UIColor.black.withAlphaComponent(0.7).cgColor]
        preview.layer.addSublayer(previewShade)
        preview.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(preview)
        let play = button("Play / Pause", symbol: "pause.fill") { [weak self] in self?.togglePlayback() }
        let loop = button("Loop", symbol: "repeat") { [weak self] in
            guard let self else { return }
            self.looping.toggle()
            self.loopButton?.configuration?.baseForegroundColor = self.looping ? self.editor.theme.primary : self.editor.theme.textSecondary
            self.loopButton?.isSelected = self.looping
        }
        playbackButton = play
        loopButton = loop
        loop.isSelected = true
        for button in [play, loop] {
            if #available(iOS 26.0, *) { button.configuration = .glass() }
            else { button.configuration = .tinted() }
            button.configuration?.image = UIImage(systemName: button === play ? "pause.fill" : "repeat")
            button.configuration?.baseForegroundColor = .white
            button.configuration?.cornerStyle = .capsule
            button.accessibilityLabel = text(button === play ? "Play / Pause" : "Loop")
            button.widthAnchor.constraint(equalToConstant: 44).isActive = true
        }
        previewTimeLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
        previewTimeLabel.textColor = .white
        previewTimeLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        let playback = UIStackView(arrangedSubviews: [previewTimeLabel, UIView(), play, loop])
        playback.spacing = 8
        playback.translatesAutoresizingMaskIntoConstraints = false
        preview.addSubview(playback)
        previewScrubber.translatesAutoresizingMaskIntoConstraints = false
        previewScrubber.minimumValue = 0
        previewScrubber.maximumValue = Float(draft.validated.duration)
        previewScrubber.accessibilityLabel = editor.strings.currentTime
        previewScrubber.tintColor = .white
        previewScrubber.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.playing = false
            self.time = Double(self.previewScrubber.value)
            self.audio?.pause()
            self.audio?.currentTime = self.time
            self.playbackButton?.configuration?.image = UIImage(systemName: "play.fill")
        }, for: .valueChanged)
        preview.addSubview(previewScrubber)
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.keyboardDismissMode = .interactive
        view.addSubview(scroll)
        controls.axis = .vertical; controls.spacing = 12
        controls.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(controls)
        let safe = view.safeAreaLayoutGuide
        compactConstraints = [
            preview.topAnchor.constraint(equalTo: safe.topAnchor, constant: 8),
            preview.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: 16),
            preview.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -16),
            preview.heightAnchor.constraint(equalTo: safe.heightAnchor, multiplier: 0.34),
            scroll.topAnchor.constraint(equalTo: preview.bottomAnchor, constant: 4),
            scroll.leadingAnchor.constraint(equalTo: safe.leadingAnchor)
        ]
        wideConstraints = [
            preview.topAnchor.constraint(equalTo: safe.topAnchor),
            preview.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: 12),
            preview.widthAnchor.constraint(equalTo: safe.widthAnchor, multiplier: 0.46),
            preview.bottomAnchor.constraint(equalTo: safe.bottomAnchor, constant: -12),
            scroll.topAnchor.constraint(equalTo: safe.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: preview.trailingAnchor, constant: 12)
        ]
        NSLayoutConstraint.activate(compactConstraints + [
            playback.heightAnchor.constraint(equalToConstant: 44),
            playback.leadingAnchor.constraint(equalTo: preview.leadingAnchor, constant: 12),
            playback.trailingAnchor.constraint(equalTo: preview.trailingAnchor, constant: -12),
            playback.bottomAnchor.constraint(equalTo: previewScrubber.topAnchor),
            previewScrubber.leadingAnchor.constraint(equalTo: preview.leadingAnchor, constant: 12),
            previewScrubber.trailingAnchor.constraint(equalTo: preview.trailingAnchor, constant: -12),
            previewScrubber.bottomAnchor.constraint(equalTo: preview.bottomAnchor, constant: -4),
            previewScrubber.heightAnchor.constraint(equalToConstant: 20),
            scroll.trailingAnchor.constraint(equalTo: safe.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor),
            controls.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 16),
            controls.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -24),
            controls.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 16),
            controls.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -16),
            controls.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -32)
        ])
        buildControls()
    }
    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        previewShade.frame = CGRect(x: 0, y: max(0, preview.bounds.height - 96), width: preview.bounds.width, height: 96)
        CATransaction.commit()
        let wide = view.bounds.width > view.bounds.height * 1.15
        if wide != usesWideLayout {
            usesWideLayout = wide
            NSLayoutConstraint.deactivate(wide ? compactConstraints : wideConstraints)
            NSLayoutConstraint.activate(wide ? wideConstraints : compactConstraints)
        }
        if scroll.bounds.size != lastScrollViewport {
            lastScrollViewport = scroll.bounds.size
            revealFocusedField()
        }
    }
    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        renderTask?.cancel(); audio?.pause()
        thumbnailTasks.forEach { $0.cancel() }
    }
    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        updatePreview()
    }
    @objc private func revealFocusedField() {
        func focused(in view: UIView) -> UIView? {
            if view.isFirstResponder { return view }
            return view.subviews.lazy.compactMap { focused(in: $0) }.first
        }
        if let field = activeTextField ?? focused(in: controls) as? UITextField {
            let rect = field.convert(field.bounds, to: scroll).insetBy(dx: 0, dy: -16)
            let visibleTop = scroll.contentOffset.y + scroll.adjustedContentInset.top
            let visibleBottom = scroll.contentOffset.y + scroll.bounds.height - scroll.adjustedContentInset.bottom
            var offset = scroll.contentOffset
            if rect.maxY > visibleBottom { offset.y += rect.maxY - visibleBottom }
            if rect.minY < visibleTop { offset.y -= visibleTop - rect.minY }
            offset.y = max(-scroll.adjustedContentInset.top, offset.y)
            scroll.setContentOffset(offset, animated: false)
        }
    }
    @objc private func cancel() { dismiss(animated: true) }
    @objc private func done() { onDone?(draft.validated); dismiss(animated: true) }

    private func button(_ title: String, symbol: String? = nil, action: @escaping () -> Void) -> UIButton {
        let b = UIButton(type: .system)
        b.configuration = .plain()
        b.configuration?.title = text(title)
        b.configuration?.image = symbol.flatMap(UIImage.init(systemName:))
        b.configuration?.imagePadding = 8
        b.configuration?.cornerStyle = .medium
        b.addAction(UIAction { _ in action() }, for: .touchUpInside)
        b.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        return b
    }
    private func label(_ title: String) -> UILabel {
        let l = UILabel(); l.text = text(title); l.textColor = editor.theme.textPrimary
        l.font = .preferredFont(forTextStyle: .subheadline); l.adjustsFontForContentSizeCategory = true
        l.numberOfLines = 0
        return l
    }
    private func section(_ title: String, views: [UIView], expanded: Bool = true, summary: String? = nil, symbol: String? = nil) {
        let body = UIStackView(arrangedSubviews: views)
        body.axis = .vertical
        body.spacing = 10
        body.isHidden = !(expanded || expandedSections.contains(title))
        let stack = UIStackView()
        stack.axis = .vertical
        stack.spacing = 8
        if expanded {
            stack.addArrangedSubview(label(title))
        } else {
            let heading = button(title, symbol: symbol ?? "slider.horizontal.3") {}
            heading.contentHorizontalAlignment = .leading
            heading.configuration?.baseForegroundColor = editor.theme.textPrimary
            heading.configuration?.contentInsets = .init(top: 8, leading: 0, bottom: 8, trailing: 0)
            let detail = UILabel()
            detail.text = summary.map(text)
            detail.textColor = editor.theme.textSecondary
            detail.font = .preferredFont(forTextStyle: .subheadline)
            detail.textAlignment = .right
            detail.lineBreakMode = .byTruncatingTail
            detail.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            let chevron = UIImageView(image: UIImage(systemName: body.isHidden ? "chevron.right" : "chevron.down"))
            chevron.tintColor = editor.theme.textSecondary
            chevron.contentMode = .scaleAspectFit
            chevron.widthAnchor.constraint(equalToConstant: 12).isActive = true
            let header = UIStackView(arrangedSubviews: [heading, detail, chevron])
            header.spacing = 8
            heading.setContentCompressionResistancePriority(.required, for: .horizontal)
            let toggle = UIAction { [weak self, weak body, weak chevron] _ in
                guard let body else { return }
                body.isHidden.toggle()
                if body.isHidden {
                    self?.expandedSections.remove(title)
                } else {
                    self?.expandedSections.insert(title)
                }
                chevron?.image = UIImage(systemName: body.isHidden ? "chevron.right" : "chevron.down")
            }
            heading.addAction(toggle, for: .touchUpInside)
            // The entire disclosure row is a tap target, including its summary.
            let cover = UIButton(type: .custom)
            cover.translatesAutoresizingMaskIntoConstraints = false
            heading.isAccessibilityElement = false
            detail.isAccessibilityElement = false
            cover.accessibilityLabel = text(title)
            cover.accessibilityValue = summary.map(text)
            cover.addAction(toggle, for: .touchUpInside)
            disclosureSummaries[title] = detail
            disclosureButtons[title] = cover
            header.addSubview(cover)
            NSLayoutConstraint.activate([
                cover.topAnchor.constraint(equalTo: header.topAnchor),
                cover.bottomAnchor.constraint(equalTo: header.bottomAnchor),
                cover.leadingAnchor.constraint(equalTo: header.leadingAnchor),
                cover.trailingAnchor.constraint(equalTo: header.trailingAnchor)
            ])
            stack.addArrangedSubview(header)
        }
        stack.addArrangedSubview(body)
        controls.addArrangedSubview(stack)
        let separator = UIView()
        separator.backgroundColor = editor.theme.textPrimary.withAlphaComponent(0.13)
        separator.heightAnchor.constraint(equalToConstant: 0.5).isActive = true
        controls.addArrangedSubview(separator)
    }
    private func updateSummary(_ title: String, value: String) {
        disclosureSummaries[title]?.text = text(value)
        disclosureButtons[title]?.accessibilityValue = text(value)
    }

    private func row(_ views: [UIView]) -> UIStackView {
        let row = UIStackView(arrangedSubviews: views); row.spacing = 8; row.distribution = .fillEqually
        return row
    }
    private func slider(_ title: String, value: Double, range: ClosedRange<Double>, action: @escaping (Double) -> Void) -> UIView {
        let s = UISlider(); s.minimumValue = Float(range.lowerBound); s.maximumValue = Float(range.upperBound); s.value = Float(value)
        s.accessibilityLabel = text(title)
        s.addAction(UIAction { [weak self, weak s] _ in guard let s else { return }; action(Double(s.value)); self?.updatePreview() }, for: .valueChanged)
        let stack = UIStackView(arrangedSubviews: [label(title), s]); stack.axis = .vertical
        return stack
    }
    private func toggle(_ title: String, value: Bool, action: @escaping (Bool) -> Void) -> UIView {
        let s = UISwitch(); s.isOn = value; s.accessibilityLabel = text(title)
        s.addAction(UIAction { [weak self, weak s] _ in guard let s else { return }; action(s.isOn); self?.updatePreview() }, for: .valueChanged)
        return row([label(title), s])
    }
    private func choices<T: RawRepresentable & CaseIterable & Equatable>(_ title: String, value: T, action: @escaping (T) -> Void) -> UIView where T.RawValue == String {
        let b = button(title) {}
        b.showsMenuAsPrimaryAction = true
        updateChoicesMenu(b, value: value, action: action)
        return b
    }

    private func updateChoicesMenu<T: RawRepresentable & CaseIterable & Equatable>(
        _ button: UIButton, value: T, action: @escaping (T) -> Void
    ) where T.RawValue == String {
        button.configuration?.subtitle = text(value.rawValue)
        button.menu = UIMenu(children: T.allCases.map { item in
            UIAction(title: text(item.rawValue), state: item == value ? .on : .off) { [weak self, weak button] _ in
                guard let self, let button else { return }
                action(item)
                // Rebuild checkmarks from the new selection before the next presentation.
                self.updateChoicesMenu(button, value: item, action: action)
                self.updatePreview()
            }
        })
    }
    private func swatch(_ title: String, color: VideoBookendColor, action: @escaping (VideoBookendColor) -> Void) -> UIView {
        var current = color
        let b = button(title, symbol: "circle.fill") {}
        b.configuration?.imageColorTransformer = UIConfigurationColorTransformer { _ in color.uiColor }
        b.addAction(UIAction { [weak self, weak b] _ in
            guard let self else { return }
            let picker = UIColorPickerViewController()
            picker.selectedColor = current.uiColor
            picker.delegate = self
            self.colorChange = { [weak self, weak b] value in
                current = value
                b?.configuration?.imageColorTransformer = UIConfigurationColorTransformer { _ in value.uiColor }
                action(value)
                self?.updatePreview()
            }
            self.present(picker, animated: true)
        }, for: .touchUpInside)
        return b
    }
    private func field(_ title: String, value: String, action: @escaping (String) -> Void) -> UIView {
        let f = UITextField(); f.text = value; f.placeholder = text(title); f.accessibilityLabel = text(title)
        f.borderStyle = .none
        f.font = .preferredFont(forTextStyle: .subheadline)
        f.textColor = editor.theme.textPrimary
        f.backgroundColor = editor.theme.surface
        f.layer.cornerRadius = 9
        f.layer.borderWidth = 1
        f.layer.borderColor = editor.theme.textSecondary.withAlphaComponent(0.35).cgColor
        f.leftView = UIView(frame: CGRect(x: 0, y: 0, width: 10, height: 1))
        f.leftViewMode = .always
        f.clearButtonMode = .whileEditing
        f.returnKeyType = .done
        f.addAction(UIAction { [weak f] _ in f?.resignFirstResponder() }, for: .editingDidEndOnExit)
        f.addAction(UIAction { [weak self, weak f] _ in
            self?.activeTextField = f
            self?.revealFocusedField()
        }, for: .editingDidBegin)
        f.addAction(UIAction { [weak self, weak f] _ in
            if self?.activeTextField === f { self?.activeTextField = nil }
        }, for: .editingDidEnd)
        f.addAction(UIAction { [weak self, weak f] _ in action(f?.text ?? ""); self?.updatePreview() }, for: .editingChanged)
        f.heightAnchor.constraint(equalToConstant: 44).isActive = true
        let heading = label(title)
        heading.widthAnchor.constraint(equalToConstant: 80).isActive = true
        let row = UIStackView(arrangedSubviews: [heading, f])
        row.spacing = 10
        row.alignment = .center
        return row
    }
    private func carousel(_ views: [UIView], height: CGFloat = 96) -> UIView {
        let scroll = UIScrollView(); scroll.showsHorizontalScrollIndicator = false
        let stack = UIStackView(arrangedSubviews: views); stack.spacing = 10; stack.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
            stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
            stack.heightAnchor.constraint(equalTo: scroll.frameLayoutGuide.heightAnchor),
            scroll.heightAnchor.constraint(equalToConstant: height)
        ])
        return scroll
    }
    private func visualChoice(_ title: String, config: VideoBookendConfiguration, selected: Bool, animated: Bool = false, placeholderSymbol: String? = nil, action: @escaping () -> Void) -> UIButton {
        let b = button(title) {}
        b.addAction(UIAction { [weak self, weak b] _ in
            guard let self, let b else { return }
            if let stack = b.superview as? UIStackView {
                for case let sibling as UIButton in stack.arrangedSubviews {
                    sibling.layer.borderWidth = sibling === b ? 2 : 0.5
                    sibling.layer.borderColor = sibling === b ? self.editor.theme.primary.cgColor : self.editor.theme.textSecondary.withAlphaComponent(0.3).cgColor
                }
            }
            action()
        }, for: .touchUpInside)
        b.configuration?.baseForegroundColor = editor.theme.textPrimary
        b.configuration?.contentInsets = .init(top: 5, leading: 4, bottom: 5, trailing: 4)
        b.configuration?.imagePadding = 4
        b.configuration?.titleAlignment = .center
        b.titleLabel?.numberOfLines = 2
        b.clipsToBounds = true
        b.backgroundColor = editor.theme.surface
        b.configuration?.imagePlacement = .top
        b.configuration?.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var out = incoming; out.font = .preferredFont(forTextStyle: .caption2); return out
        }
        b.widthAnchor.constraint(equalToConstant: 88).isActive = true
        b.layer.borderColor = selected ? editor.theme.primary.cgColor : editor.theme.textSecondary.withAlphaComponent(0.3).cgColor; b.layer.borderWidth = selected ? 2 : 0.5; b.layer.cornerRadius = 10
        let task = Task { [weak b] in
            let image = await Task.detached(priority: .utility) {
                if let placeholderSymbol {
                    return UIImage(systemName: placeholderSymbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 28, weight: .regular))
                }
                let renderer = VideoBookendRenderer(configuration: config, size: CGSize(width: 78, height: 44))
                if animated {
                    let frames = (0..<16).compactMap { renderer.thumbnail(at: Double($0) * config.duration / 16) }
                    return UIImage.animatedImage(with: frames, duration: config.duration)
                }
                return renderer.thumbnail(at: config.duration / 2)
            }.value
            guard !Task.isCancelled else { return }
            b?.configuration?.image = image
        }
        thumbnailTasks.append(task)
        return b
    }
    private func buildControls() {
        thumbnailTasks.forEach { $0.cancel() }
        thumbnailTasks.removeAll()
        controls.arrangedSubviews.forEach { $0.removeFromSuperview() }
        templateButtons.removeAll()
        disclosureSummaries.removeAll()
        disclosureButtons.removeAll()
        let templates = VideoBookendTemplate.allCases.map { template -> UIView in
            var c = VideoBookendConfiguration(template: template)
            c.primaryColor = template == .sportsDynamic ? VideoBookendColor(editor.theme.primary) : nil
            let b = visualChoice(template.rawValue, config: c, selected: draft.template == template) { [weak self] in
                guard let self else { return }
                self.draft.template = template
                for (key, button) in self.templateButtons { button.layer.borderWidth = key == template ? 2 : 0 }
                self.updatePreview()
            }
            // Selecting a card previews it in the draft; only Done commits it.
            templateButtons[template] = b
            return b
        }
        section("Template", views: [carousel(templates)])
        let logoButton = imageSelectionButton("Logo", symbol: "photo.badge.plus", kind: "Logo")
        logoButton.configuration?.subtitle = text(draft.logoData == nil ? "Select / Replace" : "Custom Image")
        logoButton.configuration?.baseForegroundColor = editor.theme.textPrimary
        logoButton.configuration?.image = draft.logoData.flatMap(UIImage.init(data:))?.preparingThumbnail(of: CGSize(width: 56, height: 56)) ?? UIImage(systemName: "photo.badge.plus")
        logoButton.configuration?.imagePadding = 14
        logoButton.configuration?.contentInsets = .init(top: 10, leading: 12, bottom: 10, trailing: 12)
        logoButton.contentHorizontalAlignment = .leading
        logoButton.backgroundColor = editor.theme.surface
        logoButton.layer.cornerRadius = 14
        logoButton.layer.borderWidth = 0.5
        logoButton.layer.borderColor = editor.theme.textSecondary.withAlphaComponent(0.3).cgColor
        controls.addArrangedSubview(logoButton)
        if draft.logoData != nil {
            section("Logo Size", views: [
                slider("Logo Size", value: draft.logoSize, range: 0.08...0.6) { [weak self] in self?.draft.logoSize = $0 },
                button("Remove Logo", symbol: "trash") { [weak self] in self?.draft.logoData = nil; self?.buildControls(); self?.updatePreview() }
            ], expanded: false, symbol: "photo")
        }
        controls.addArrangedSubview(
            field("Title", value: draft.title.text) { [weak self] in self?.draft.title.text = $0 }
        )
        textSettings("Title Settings", key: \.title)
        controls.addArrangedSubview(
            field("Subtitle", value: draft.subtitle.text) { [weak self] in self?.draft.subtitle.text = $0 }
        )
        textSettings("Subtitle Settings", key: \.subtitle)
        section("Layout", views: [carousel(VideoBookendLayout.allCases.map { layout in
            var c = draft; c.layout = layout
            if c.logoData == nil { c.logoData = UIImage(systemName: "star.circle.fill")?.pngData() }
            if c.title.text.isEmpty { c.title.text = text("Title") }
            return visualChoice(layout.rawValue, config: c, selected: draft.layout == layout) { [weak self] in
                self?.draft.layout = layout
                self?.updateSummary("Layout", value: layout.rawValue)
                self?.updatePreview()
            }
        })], expanded: false, summary: draft.layout.rawValue, symbol: "rectangle.3.group")
        let backgrounds = VideoBookendBackground.allCases.map { type -> UIView in
            var c = draft; c.background = type
            c.title.isVisible = false; c.subtitle.isVisible = false; c.logoData = nil
            let card = visualChoice(type.rawValue, config: c, selected: draft.background == type, placeholderSymbol: type == .image && draft.backgroundImageData == nil ? "photo.badge.plus" : nil) { [weak self] in
                self?.draft.background = type
                if type == .templateDefault {
                    self?.expandedSections.remove("Background Settings")
                } else {
                    self?.expandedSections.insert("Background Settings")
                }
                self?.buildControls()
                if type == .image, let self, self.draft.backgroundImageData == nil,
                   let source = self.backgroundImageCard {
                    // Rebuilding controls replaces the tapped card; anchor to its new instance.
                    self.view.layoutIfNeeded()
                    self.selectImage("Background", source: source)
                }
                self?.updatePreview()
            }
            if type == .image {
                backgroundImageCard = card
                backgroundImageThumbnailTask = thumbnailTasks.last
            }
            card.configuration?.title = nil
            card.accessibilityLabel = text(type.rawValue)
            return card
        }
        section("Background", views: [carousel(backgrounds, height: 58)])
        switch draft.background {
        case .templateDefault:
            break
        case .solid:
            section("Background Settings", views: [
                swatch("First Color", color: draft.backgroundColor) { [weak self] in self?.draft.backgroundColor = $0 }
            ], expanded: false, summary: draft.background.rawValue, symbol: "photo.on.rectangle")
        case .gradient:
            section("Background Settings", views: [
                row([
                    swatch("First Color", color: draft.backgroundColor) { [weak self] in self?.draft.backgroundColor = $0 },
                    swatch("Second Color", color: draft.gradientColor) { [weak self] in self?.draft.gradientColor = $0 }
                ])
            ], expanded: false, summary: draft.background.rawValue, symbol: "photo.on.rectangle")
        case .image:
            section("Background Settings", views: [
                row([
                    imageSelectionButton("Select Image", symbol: "photo", kind: "Background"),
                    button("Remove Image", symbol: "trash") { [weak self] in
                        guard let self else { return }
                        self.draft.backgroundImageData = nil
                        // Prevent a pending thumbnail from restoring the removed image.
                        self.backgroundImageThumbnailTask?.cancel()
                        self.backgroundImageThumbnailTask = nil
                        self.backgroundImageCard?.configuration?.image = UIImage(
                            systemName: "photo.badge.plus",
                            withConfiguration: UIImage.SymbolConfiguration(pointSize: 28, weight: .regular)
                        )
                        self.updatePreview()
                    }
                ]),
                slider("Blur", value: draft.blur, range: 0...40) { [weak self] in self?.draft.blur = $0 },
                slider("Dark Overlay", value: draft.darkOverlay, range: 0...1) { [weak self] in self?.draft.darkOverlay = $0 }
            ], expanded: false, summary: draft.background.rawValue, symbol: "photo.on.rectangle")
        }
        section("Theme Colors", views: [colorPalette()])
        section("Custom Colors", views: [
            row([swatch("Primary", color: draft.primaryColor ?? VideoBookendColor(draft.template.palette.0)) { [weak self] in self?.draft.primaryColor = $0 },
                 swatch("Secondary", color: draft.secondaryColor ?? VideoBookendColor(draft.template.palette.1)) { [weak self] in self?.draft.secondaryColor = $0 }]),
            button("Reset Colors", symbol: "arrow.counterclockwise") { [weak self] in self?.draft.primaryColor = nil; self?.draft.secondaryColor = nil; self?.buildControls(); self?.updatePreview() }
        ], expanded: false, symbol: "paintpalette")
        section("Entrance", views: [
            effectCarousel(entrance: true),
            slider("Animation Duration", value: draft.animationDuration, range: 0.1...2) { [weak self] in self?.draft.animationDuration = $0 }
        ], expanded: false, summary: draft.entrance.rawValue, symbol: "sparkles")
        section("Exit", views: [
            effectCarousel(entrance: false)
        ], expanded: false, summary: draft.exit.rawValue, symbol: "sparkles")
        let duration = label(editor.strings.duration(draft.duration))
        duration.textAlignment = .center
        duration.font = .monospacedDigitSystemFont(ofSize: 15, weight: .semibold)
        duration.widthAnchor.constraint(equalToConstant: 64).isActive = true
        let minus = button("−") { [weak self, weak duration] in
            guard let self else { return }
            self.draft.duration = max(1, self.draft.duration - 0.5)
            duration?.text = self.editor.strings.duration(self.draft.duration)
            self.updatePreview()
        }
        let plus = button("+") { [weak self, weak duration] in
            guard let self else { return }
            self.draft.duration = min(10, self.draft.duration + 0.5)
            duration?.text = self.editor.strings.duration(self.draft.duration)
            self.updatePreview()
        }
        for button in [minus, plus] {
            if #available(iOS 26.0, *) { button.configuration = .glass() }
            else { button.configuration = .tinted() }
            button.configuration?.title = button === minus ? "−" : "+"
            button.widthAnchor.constraint(equalToConstant: 44).isActive = true
        }
        let durationRow = UIStackView(arrangedSubviews: [label("Duration"), UIView(), minus, duration, plus])
        durationRow.spacing = 4
        controls.addArrangedSubview(durationRow)
        let selectAudio = button("Select Audio", symbol: "waveform") { [weak self] in self?.selectFile("Audio") }
        let removeAudio = button("Remove Audio", symbol: "trash") { [weak self] in
            guard let self else { return }
            self.draft.audioData = nil
            self.audio?.stop()
            self.audio = nil
            self.refreshAudioControls()
            self.updatePreview()
        }
        selectAudioButton = selectAudio
        removeAudioButton = removeAudio
        refreshAudioControls()
        section("Audio", views: [
            row([selectAudio, removeAudio]),
            slider("Volume", value: draft.audioVolume, range: 0...1) { [weak self] in self?.draft.audioVolume = $0 },
            slider("Fade In", value: draft.audioFadeIn, range: 0...2) { [weak self] in self?.draft.audioFadeIn = $0 },
            slider("Fade Out", value: draft.audioFadeOut, range: 0...2) { [weak self] in self?.draft.audioFadeOut = $0 }
        ], expanded: false)
        controls.addArrangedSubview(button("Remove", symbol: "trash") { [weak self] in self?.onDone?(nil); self?.dismiss(animated: true) })
    }
    private func refreshAudioControls() {
        let hasAudio = draft.audioData != nil
        selectAudioButton?.configuration?.title = text(hasAudio ? "Replace Audio" : "Select Audio")
        removeAudioButton?.isHidden = !hasAudio
    }

    private func colorPalette() -> UIView {
        let selected = draft.primaryColor?.uiColor ?? draft.template.palette.0
        let candidates: [UIColor] = [editor.theme.primary, .systemGreen, .systemRed, .systemBlue, .systemYellow, .systemPurple, .white]
        let colors = candidates.reduce(into: [UIColor]()) { result, color in
            if !result.contains(where: { VideoBookendColor($0) == VideoBookendColor(color) }) { result.append(color) }
        }
        var buttons: [UIView] = []
        for color in colors {
            let b = UIButton(type: .system)
            b.configuration = .plain()
            b.backgroundColor = color
            b.layer.cornerRadius = 20
            b.layer.borderWidth = (VideoBookendColor(color) == VideoBookendColor(selected)) ? 2.5 : 1
            b.layer.borderColor = UIColor.white.withAlphaComponent(0.85).cgColor
            b.tintColor = color == .white || color == .systemYellow ? .black : .white
            b.configuration?.image = (VideoBookendColor(color) == VideoBookendColor(selected)) ? UIImage(systemName: "checkmark") : nil
            b.widthAnchor.constraint(equalToConstant: 40).isActive = true
            b.heightAnchor.constraint(equalToConstant: 40).isActive = true
            b.accessibilityLabel = text("Primary")
            b.addAction(UIAction { [weak self, weak b] _ in
                guard let self else { return }
                self.draft.primaryColor = VideoBookendColor(color)
                if let stack = b?.superview as? UIStackView {
                    for case let item as UIButton in stack.arrangedSubviews {
                        item.configuration?.image = item === b ? UIImage(systemName: "checkmark") : nil
                        item.layer.borderWidth = item === b ? 2.5 : 1
                    }
                }
                self.updatePreview()
            }, for: .touchUpInside)
            buttons.append(b)
        }
        return carousel(buttons, height: 40)
    }

    private func effectCarousel(entrance: Bool) -> UIView {
        carousel(VideoBookendEffect.allCases.map { effect in
            var c = draft
            c.duration = 2
            c.title.text = text("Title")
            if entrance { c.entrance = effect } else { c.exit = effect }
            return visualChoice(effect.rawValue, config: c, selected: (entrance ? draft.entrance : draft.exit) == effect, animated: true) { [weak self] in
                guard let self else { return }
                if entrance { self.draft.entrance = effect } else { self.draft.exit = effect }
                self.updateSummary(entrance ? "Entrance" : "Exit", value: effect.rawValue)
                self.updatePreview()
            }
        })
    }
    private func textSettings(_ title: String, key: WritableKeyPath<VideoBookendConfiguration, VideoBookendText>) {
        let value = draft[keyPath: key]
        section(title, views: [
            toggle("Visible", value: value.isVisible) { [weak self] in self?.draft[keyPath: key].isVisible = $0 },
            row([
                choices("Font Family", value: value.font) { [weak self] in self?.draft[keyPath: key].font = $0; self?.updateSummary(title, value: $0.rawValue) },
                swatch("Text Color", color: value.color) { [weak self] in self?.draft[keyPath: key].color = $0 },
                choices("Alignment", value: value.alignment) { [weak self] in self?.draft[keyPath: key].alignment = $0 }
            ]),
            slider("Font Size", value: value.fontSize, range: 20...160) { [weak self] in self?.draft[keyPath: key].fontSize = $0 },
            slider("Font Weight", value: value.weight, range: -0.8...1) { [weak self] in self?.draft[keyPath: key].weight = $0 },
            toggle("Shadow", value: value.shadow) { [weak self] in self?.draft[keyPath: key].shadow = $0 }
        ], expanded: false, summary: value.font.rawValue, symbol: "textformat")
    }
    private func togglePlayback() {
        playing.toggle()
        playbackButton?.configuration?.image = UIImage(systemName: playing ? "pause.fill" : "play.fill")
        if time >= draft.duration { time = 0 }
        if playing { audio?.currentTime = time; audio?.play() } else { audio?.pause() }
    }
    private func updatePreview() {
        renderTask?.cancel(); generation += 1
        let request = generation
        let c = draft.validated
        previewScrubber.maximumValue = Float(c.duration)
        time = 0
        audio?.stop()
        if let data = c.audioData {
            audio = try? AVAudioPlayer(data: data)
            audio?.volume = c.audioFadeIn > 0 ? 0 : Float(c.audioVolume)
            audio?.prepareToPlay()
        } else {
            audio = nil
        }
        let scale = min(1, 720 / max(outputSize.width, outputSize.height))
        let size = CGSize(width: outputSize.width * scale, height: outputSize.height * scale)
        renderTask = Task { [weak self] in
            // Coalesce rapid slider/keyboard updates before rasterizing static layers.
            do { try await Task.sleep(nanoseconds: 16_000_000) } catch { return }
            let renderer = await Task.detached(priority: .userInitiated) { VideoBookendRenderer(configuration: c, size: size) }.value
            guard !Task.isCancelled else { return }
            if let self, self.generation == request, self.playing {
                self.audio?.currentTime = self.time
                self.audio?.play()
            }
            var previous = CACurrentMediaTime()
            while !Task.isCancelled {
                guard let self, self.generation == request else { return }
                let now = CACurrentMediaTime()
                if self.playing { self.time += now - previous }
                previous = now
                if self.time >= c.duration {
                    if self.looping { self.time = 0; self.audio?.currentTime = 0; if self.playing { self.audio?.play() } }
                    else { self.time = c.duration; self.playing = false; self.audio?.pause(); self.playbackButton?.configuration?.image = UIImage(systemName: "play.fill") }
                }
                let t = self.time
                let image = await Task.detached(priority: .userInitiated) { renderer.thumbnail(at: t) }.value
                guard !Task.isCancelled, self.generation == request else { return }
                self.preview.image = image
                if !self.previewScrubber.isTracking { self.previewScrubber.value = Float(t) }
                self.previewTimeLabel.text = VideoCutFormatting.shortTime(t) + " / " + VideoCutFormatting.shortTime(c.duration)
                let fadeIn = c.audioFadeIn > 0 ? min(1, t / c.audioFadeIn) : 1
                let fadeOut = c.audioFadeOut > 0 ? min(1, (c.duration - t) / c.audioFadeOut) : 1
                self.audio?.volume = Float(c.audioVolume * max(0, min(fadeIn, fadeOut)))
                try? await Task.sleep(nanoseconds: 33_333_333)
            }
        }
    }
    private func imageSelectionButton(_ title: String, symbol: String, kind: String) -> UIButton {
        let control = button(title, symbol: symbol) {}
        control.addAction(UIAction { [weak self, weak control] _ in
            guard let self, let control else { return }
            self.selectImage(kind, source: control)
        }, for: .touchUpInside)
        return control
    }

    private func selectImage(_ kind: String, source: UIView) {
        importKind = kind
        let alert = UIAlertController(title: text(kind), message: nil, preferredStyle: .actionSheet)
        alert.addAction(UIAlertAction(title: text("Photo Library"), style: .default) { [weak self] _ in
            guard let self else { return }
            var config = PHPickerConfiguration(); config.filter = .images; config.selectionLimit = 1
            let picker = PHPickerViewController(configuration: config); picker.delegate = self; self.present(picker, animated: true)
        })
        alert.addAction(UIAlertAction(title: text("Files"), style: .default) { [weak self] _ in self?.selectFile(kind) })
        alert.addAction(UIAlertAction(title: editor.strings.cancel, style: .cancel))
        alert.popoverPresentationController?.sourceView = source
        alert.popoverPresentationController?.sourceRect = source.bounds
        present(alert, animated: true)
    }
    private func selectFile(_ kind: String) {
        importKind = kind
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: kind == "Audio" ? [.audio] : [.image], asCopy: true)
        picker.delegate = self; present(picker, animated: true)
    }
    func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        picker.dismiss(animated: true)
        guard let provider = results.first?.itemProvider else { return }
        let kind = importKind
        provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { [weak self] data, _ in
            Task { @MainActor in self?.importData(data, kind: kind, extension: "png") }
        }
    }
    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard let url = urls.first else { return }
        let kind = importKind
        Task {
            let data = await Task.detached {
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                return try? Data(contentsOf: url)
            }.value
            importData(data, kind: kind, extension: url.pathExtension)
        }
    }
    private func importData(_ data: Data?, kind: String, extension ext: String) {
        guard let data, (kind == "Audio" ? (try? AVAudioPlayer(data: data)) != nil : UIImage(data: data) != nil) else {
            let alert = UIAlertController(title: editor.strings.previewError, message: text("Unable to read this asset."), preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: editor.strings.ok, style: .default)); present(alert, animated: true); return
        }
        if kind == "Audio" {
            draft.audioData = data
            draft.audioFileExtension = ext
            // Keep the existing controls, disclosure state, and scroll position.
            refreshAudioControls()
            updatePreview()
            return
        }
        if kind == "Logo" {
            draft.logoData = data
            expandedSections.insert("Logo Size")
        } else {
            draft.backgroundImageData = data
            draft.background = .image
            expandedSections.insert("Background Settings")
        }
        buildControls(); updatePreview()
    }
    func colorPickerViewControllerDidSelectColor(_ viewController: UIColorPickerViewController) {
        colorChange?(VideoBookendColor(viewController.selectedColor))
    }
}
#endif
