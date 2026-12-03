import UIKit
import PhotosUI
import AVFoundation
import AVKit
import UniformTypeIdentifiers
import VideoCutEditor

final class MainViewController: UIViewController {
    private let selectVideoButton = UIButton(type: .system)
    private let openEditorButton = UIButton(type: .system)
    private let clearFilesButton = UIButton(type: .system)
    private let statusLabel = UILabel()
    private let languageButton = UIButton(type: .system)
    private var editorLanguage = "vi"
    private let supportedLanguages = ["en", "vi", "ar", "zh-Hans", "cs", "fr", "de", "hi", "id", "it", "ja", "ko", "ms", "pl", "pt-BR", "ru", "sk", "es", "th", "tr", "uk"]
    private let themeControl = UISegmentedControl(items: ["Yellow / Dark", "Blue / Light"])

    private var selectedVideoURL: URL?
    private var demoCuts: [VideoCut] = []

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        title = "VideoCutEditor Demo"
        setupUI()
        configureBundledVideo()
    }

    private func setupUI() {
        selectVideoButton.setTitle("Select Video", for: .normal)
        openEditorButton.setTitle("Open Video Cut Editor", for: .normal)
        clearFilesButton.setTitle("Clear Temporary Files", for: .normal)

        [selectVideoButton, openEditorButton, clearFilesButton].forEach {
            $0.configuration = .filled()
            $0.addTarget(self, action: #selector(buttonTapped(_:)), for: .touchUpInside)
        }

        openEditorButton.isEnabled = false

        statusLabel.numberOfLines = 0
        statusLabel.textAlignment = .center
        statusLabel.text = "No video selected"

        languageButton.configuration = .bordered()
        languageButton.showsMenuAsPrimaryAction = true
        languageButton.accessibilityLabel = "Editor language"
        updateLanguageMenu()
        themeControl.selectedSegmentIndex = 0
        themeControl.accessibilityLabel = "Editor theme"
        let stack = UIStackView(arrangedSubviews: [
            languageButton, themeControl, selectVideoButton, openEditorButton, clearFilesButton, statusLabel
        ])
        stack.axis = .vertical
        stack.spacing = 16
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)

        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -20),
            stack.centerYAnchor.constraint(equalTo: view.centerYAnchor)
        ])
    }

    @objc private func buttonTapped(_ sender: UIButton) {
        switch sender {
        case selectVideoButton:
            var config = PHPickerConfiguration(photoLibrary: .shared())
            config.filter = .videos
            config.selectionLimit = 1
            let picker = PHPickerViewController(configuration: config)
            picker.delegate = self
            present(picker, animated: true)
        case openEditorButton:
            openEditor()
        case clearFilesButton:
            switch VideoCutFileManager.clearTemporaryFiles() {
            case .success:
                statusLabel.text = "Temporary files cleared"
            case .failure(let error):
                statusLabel.text = "Cleanup failed: \(error.localizedDescription)"
            }
        default:
            break
        }
    }

    private func configureBundledVideo() {
        guard let url = Bundle.main.url(
            forResource: "test-video",
            withExtension: "MP4"
        ) else {
            statusLabel.text = "Bundled test-video.MP4 was not found"
            return
        }

        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let asset = AVURLAsset(url: url)
                let duration = try await asset.load(.duration).seconds
                guard duration.isFinite, duration > 0 else {
                    throw CocoaError(.fileReadCorruptFile)
                }

                let cuts = generateDemoCuts(duration: duration)
                selectedVideoURL = url
                demoCuts = cuts
                openEditorButton.isEnabled = true
                statusLabel.text = "Default: test-video.MP4\nCuts: \(cuts.count)"
            } catch {
                statusLabel.text = "Unable to read test-video.MP4: \(error.localizedDescription)"
            }
        }
    }


    private func updateLanguageMenu() {
        languageButton.configuration?.title = Locale(identifier: editorLanguage).localizedString(forIdentifier: editorLanguage)
        languageButton.menu = UIMenu(children: supportedLanguages.map { language in
            UIAction(title: Locale(identifier: language).localizedString(forIdentifier: language) ?? language, state: language == editorLanguage ? .on : .off) { [weak self] _ in
                self?.editorLanguage = language
                self?.updateLanguageMenu()
            }
        })
    }

    /// Translations are provided by the library; the app only selects a language and theme.
    private func makeEditorConfiguration() -> VideoCutEditorConfiguration {
        let theme: VideoCutEditorTheme
        if themeControl.selectedSegmentIndex == 1 {
            theme = VideoCutEditorTheme(
                primary: .systemBlue,
//                onPrimary: .white,
//                background: .systemBackground,
//                surface: .secondarySystemBackground,
                textPrimary: .white,
//                textSecondary: .secondaryLabel,
//                interfaceStyle: .light
            )
        } else {
            theme = VideoCutEditorTheme()
        }
        // In a real app: VideoCutEditorLocalization.language = Cache.shared.language.rawValue
        VideoCutEditorLocalization.language = editorLanguage
        openEditorButton.setTitle("title".localized, for: .normal)
        return VideoCutEditorConfiguration(language: editorLanguage, theme: theme)
    }

    private func openEditor() {
        guard let selectedVideoURL else { return }
        let editor = VideoCutViewController(
            videoURL: selectedVideoURL,
            cuts: demoCuts,
            configuration: makeEditorConfiguration()
        )
        editor.onExportCompleted = { [weak self] outputURL in
            self?.playResult(url: outputURL)
        }

        let navigationController = UINavigationController(rootViewController: editor)
        navigationController.modalPresentationStyle = .fullScreen
        present(navigationController, animated: true)
    }

    private func playResult(url: URL) {
        statusLabel.text = "Exported: \(url.lastPathComponent)"
        let playerVC = AVPlayerViewController()
        playerVC.player = AVPlayer(url: url)
        present(playerVC, animated: true) {
            playerVC.player?.play()
        }
    }

    private func generateDemoCuts(duration: TimeInterval) -> [VideoCut] {
        let candidates: [VideoCut] = [
            VideoCut(startTime: 3, endTime: 8),
            VideoCut(startTime: 14, endTime: 20),
            VideoCut(startTime: 27, endTime: 34),
            VideoCut(startTime: 43, endTime: 50),
            VideoCut(startTime: 61, endTime: 69)
        ]

        return VideoCutValidator.normalizedCuts(candidates, duration: duration)
    }
}

extension MainViewController: PHPickerViewControllerDelegate {
    func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        picker.dismiss(animated: true)

        guard let itemProvider = results.first?.itemProvider,
              itemProvider.hasItemConformingToTypeIdentifier(UTType.movie.identifier) else {
            return
        }

        itemProvider.loadFileRepresentation(
            forTypeIdentifier: UTType.movie.identifier
        ) { [weak self] url, providerError in
            guard let self else { return }

            do {
                if let providerError {
                    throw providerError
                }
                guard let url else {
                    throw CocoaError(.fileNoSuchFile)
                }

                let tempURL = FileManager.default.temporaryDirectory
                    .appendingPathComponent("demo-selected-video-\(UUID().uuidString).mov")
                try FileManager.default.copyItem(at: url, to: tempURL)

                Task { @MainActor [weak self] in
                    guard let self else { return }
                    do {
                        let asset = AVURLAsset(url: tempURL)
                        let duration = try await asset.load(.duration).seconds
                        let cuts = self.generateDemoCuts(duration: duration)
                        self.selectedVideoURL = tempURL
                        self.demoCuts = cuts
                        self.openEditorButton.isEnabled = true
                        self.statusLabel.text = "Selected: \(tempURL.lastPathComponent)\nCuts: \(cuts.count)"
                    } catch {
                        self.statusLabel.text = "Unable to read the selected video"
                    }
                }
            } catch {
                Task { @MainActor [weak self] in
                    self?.statusLabel.text = "Failed to copy selected video: \(error.localizedDescription)"
                }
            }
        }
    }
}
