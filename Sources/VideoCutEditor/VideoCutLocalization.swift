#if canImport(UIKit)
import UIKit

/// Set this from the host app before using String.localized.
@MainActor
public enum VideoCutEditorLocalization {
    public static var language = "en"
}

extension VideoCutEditorStrings {
    public init(language: String) {
        self.init()
        let locale = Locale(identifier: language)
        let localization = VideoCutLocalization(language: language)
        let text: (String) -> String = { localization.string(forKey: $0) }
        let number: (Double, Int) -> String = { value, digits in
            let formatter = NumberFormatter()
            formatter.locale = locale
            formatter.numberStyle = .decimal
            formatter.minimumFractionDigits = digits
            formatter.maximumFractionDigits = digits
            formatter.usesGroupingSeparator = false
            return formatter.string(from: NSNumber(value: value)) ?? String(value)
        }
        title = text("title")
        cancel = text("cancel")
        cancelExport = text("cancelExport")
        playPause = text("playPause")
        addCut = text("addCut")
        preview = text("preview")
        previewAllCuts = text("previewAllCuts")
        videoTooShort = text("videoTooShort")
        minimumCutDuration = text("minimumCutDuration")
        nothingToPreview = text("nothingToPreview")
        addValidCut = text("addValidCut")
        previewError = text("previewError")
        cancelPreview = text("cancelPreview")
        preparingPreview = text("preparingPreview")
        exportError = text("exportError")
        saved = text("saved")
        savedMessage = text("savedMessage")
        saveError = text("saveError")
        ok = text("ok")
        delete = text("delete")
        clone = text("clone")
        copyName = { String(format: text("copyName"), locale: locale, number(Double($0), 0)) }
        close = text("close")
        unableToPreview = text("unableToPreview")
        save = text("save")
        previewSegment = text("previewSegment")
        selectedSegment = text("selectedSegment")
        startTime = text("startTime")
        endTime = text("endTime")
        done = text("done")
        currentTime = text("currentTime")
        cutStart = text("cutStart")
        cutEnd = text("cutEnd")
        doneWithCount = { String(format: text("doneWithCount"), locale: locale, number(Double($0), 0)) }
        cutTitle = { String(format: text("cutTitle"), locale: locale, number(Double($0), 0), number(Double($1), 0)) }
        cutName = { String(format: text("cutName"), locale: locale, number(Double($0), 0)) }
        duration = { String(format: text("duration"), locale: locale, number($0, 1)) }
        transitionName = {
            switch $0 {
            case .none: return text("transitionNone")
            case .fade: return text("transitionFade")
            case .slide: return text("transitionSlide")
            case .zoom: return text("transitionZoom")
            case .wipe: return text("transitionWipe")
            case .cube: return text("transitionCube")
            case .glitch: return text("transitionGlitch")
            }
        }
        errorMessage = { error in
            if let photoError = error as? PhotoSaveError {
                switch photoError {
                case .denied, .restricted, .notDetermined: return text("photosAccess")
                case .unavailable: return text("operationFailed")
                }
            }
            return text("operationFailed")
        }
    }
}

/// Resolves only this package's resources, independent of the host app's language.
struct VideoCutLocalization {
    private let selectedBundle: Bundle?
    private let englishBundle: Bundle?

    init(language: String, resourceBundle: Bundle = .module) {
        selectedBundle = resourceBundle.url(forResource: language, withExtension: "lproj")
            .flatMap(Bundle.init(url:))
        englishBundle = resourceBundle.url(forResource: "en", withExtension: "lproj")
            .flatMap(Bundle.init(url:))
    }

    func string(forKey key: String) -> String {
        let fallback = englishBundle?.localizedString(forKey: key, value: key, table: "Localizable") ?? key
        return selectedBundle?.localizedString(forKey: key, value: fallback, table: "Localizable") ?? fallback
    }
}

public extension String {
    /// Uses the language code supplied by the host app.
    @MainActor
    var localized: String {
        localized(in: VideoCutEditorLocalization.language)
    }

    /// Looks up a VideoCutEditor resource key in the requested language.
    /// Missing translations fall back to English, then to the key itself.
    func localized(in language: String) -> String {
        VideoCutLocalization(language: language).string(forKey: self)
    }
}
#endif
