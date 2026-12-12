#if canImport(UIKit)
import UIKit

/// Built-in translations with optional per-string overrides.
/// Closures let the host handle plural rules, number formatting, and error localization.
public struct VideoCutEditorStrings {
    public var title = "Cut Highlights"
    public var cancel = "Cancel"
    public var cancelExport = "Cancel Export"
    public var playPause = "Play or pause video"
    public var addCut = "Add Cut"
    public var preview = "Preview"
    public var previewAllCuts = "Preview all cuts"
    public var videoTooShort = "Video Too Short"
    public var minimumCutDuration = "A cut must be at least 3 seconds long."
    public var nothingToPreview = "Nothing to Preview"
    public var addValidCut = "Add at least one valid cut first."
    public var previewError = "Preview Error"
    public var cancelPreview = "Cancel Preview"
    public var preparingPreview = "Preparing Preview…"
    public var exportError = "Export Error"
    public var saved = "Saved"
    public var savedMessage = "The highlight video was saved to your Photos Library."
    public var saveError = "Save Error"
    public var ok = "OK"
    public var delete = "Delete"
    public var clone = "Clone"
    public var copyName: (Int) -> String = { "Copy \($0)" }
    public var close = "Close"
    public var unableToPreview = "Unable to play this preview."
    public var save = "Save"
    public var previewSegment = "Preview Segment"
    public var selectedSegment = "Selected Segment"
    public var startTime = "Start Time"
    public var endTime = "End Time"
    public var done = "Done"
    public var currentTime = "Current time"
    public var cutStart = "Cut start"
    public var cutEnd = "Cut end"
    public var doneWithCount: (Int) -> String = { "Done (\($0))" }
    public var cutTitle: (Int, Int) -> String = { "Cut \($0) of \($1)" }
    public var cutName: (Int) -> String = { "Cut \($0)" }
    public var duration: (TimeInterval) -> String = { String(format: "%.1fs", $0) }
    public var transitionName: (VideoTransition) -> String = { $0.rawValue }
    /// Override to translate errors from the exporter, Photos, or AVFoundation.
    public var errorMessage: (Error) -> String = { $0.localizedDescription }

    public init() {}
}

/// Semantic colors for the editor. Video pixels retain their original colors.
public struct VideoCutEditorTheme {
    public var primary: UIColor
    public var onPrimary: UIColor
    public var background: UIColor
    public var surface: UIColor
    public var textPrimary: UIColor
    public var textSecondary: UIColor
    public var destructive: UIColor
    public var interfaceStyle: UIUserInterfaceStyle

    public init(
        primary: UIColor = .systemYellow,
        onPrimary: UIColor = .black,
        background: UIColor = UIColor(red: 0.025, green: 0.045, blue: 0.055, alpha: 1),
        surface: UIColor = UIColor(white: 0.12, alpha: 1),
        textPrimary: UIColor = .white,
        textSecondary: UIColor = .lightGray,
        destructive: UIColor = .systemRed,
        interfaceStyle: UIUserInterfaceStyle = .dark
    ) {
        self.primary = primary
        self.onPrimary = onPrimary
        self.background = background
        self.surface = surface
        self.textPrimary = textPrimary
        self.textSecondary = textSecondary
        self.destructive = destructive
        self.interfaceStyle = interfaceStyle
    }
}

/// A snapshot applied when creating an editor; no global language or appearance state.
public struct VideoCutEditorConfiguration {
    public var introEnabled = true
    public var outroEnabled = true
    public var intro: VideoBookendConfiguration?
    public var outro: VideoBookendConfiguration?
    public let language: String
    public var strings: VideoCutEditorStrings
    public var theme: VideoCutEditorTheme

    public init(language: String = "en", theme: VideoCutEditorTheme = .init()) {
        self.language = language
        self.strings = VideoCutEditorStrings(language: language)
        self.theme = theme
    }

    /// Use custom strings if the host needs to override the built-in translations.
    public init(strings: VideoCutEditorStrings, theme: VideoCutEditorTheme = .init(), language: String = "en") {
        self.language = language
        self.strings = strings
        self.theme = theme
    }
}
#endif
