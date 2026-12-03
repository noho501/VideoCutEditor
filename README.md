# VideoCutEditor

Swift Package `VideoCutEditor` + iOS demo app (`Demo/VideoCutEditorDemo.xcodeproj`).

## Package public API

```swift
public struct VideoCut {
    public var startTime: TimeInterval
    public var endTime: TimeInterval
}

let editor = VideoCutViewController(videoURL: videoURL, cuts: cuts)
editor.onExportCompleted = { outputURL in
    // tmp/VideoCutEditor/<UUID>.mp4
}

VideoCutFileManager.remove(outputURL)
VideoCutFileManager.clearTemporaryFiles()
```

## Built-in languages and theme

The library includes English, Vietnamese, Arabic, Simplified Chinese, Czech,
French, German, Hindi, Indonesian, Italian, Japanese, Korean, Malay, Polish,
Brazilian Portuguese, Russian, Slovak, Spanish, Thai, Turkish, and Ukrainian.

```swift
let configuration = VideoCutEditorConfiguration(
    language: "vi", // Also accepts "zh-Hans", "pt-BR", etc.
    theme: VideoCutEditorTheme(primary: .systemBlue, onPrimary: .white)
)
let editor = VideoCutViewController(
    videoURL: videoURL,
    cuts: cuts,
    configuration: configuration
)
```

Translations live in `Sources/VideoCutEditor/Resources/<language>.lproj/Localizable.strings`.
SwiftPM processes them into `Bundle.module`; no translations or resource setup
are required in the host app. Missing entries fall back to English, then the key.
You can also look up library keys directly:

```swift
VideoCutEditorLocalization.language = "vi" // e.g. Cache.shared.language.rawValue
let previewTitle = "preview".localized
```

The host supplies a language code as a String. `String.localized` uses the
shared `VideoCutEditorLocalization.language` on the main actor. Editor
configuration accepts its own String language code and captures translations
when initialized. The default language is "en"; unsupported codes fall back to
English. The library uses `Bundle.module`, not the host's `Bundle.main`.

Arabic uses right-to-left editor layout while the playback timeline keeps time
progressing left-to-right. Numbers and durations use the selected locale.

Optional overrides remain available:
```swift
var configuration = VideoCutEditorConfiguration(language: "fr")
configuration.strings.preview = "Votre aperçu"
```

Configuration is a snapshot per editor. Recreate the editor to change language
or theme. `VideoTimelineView(asset:configuration:)` accepts the same configuration.
Colors include `primary`, `onPrimary`, `background`, `surface`, `textPrimary`,
`textSecondary`, and `destructive`. Use `interfaceStyle` to select light/dark
appearance or follow the system with adaptive colors.

Native AVKit controls and system permission dialogs still follow iOS/app
localization. Library alerts use translated messages; override `errorMessage`
to display application-specific error details.

The demo language menu exposes all 21 languages; its theme selector demonstrates
yellow/dark and blue/light appearances. See `makeEditorConfiguration()`.

## Demo app

Open:
`/home/runner/work/VideoCutEditor/VideoCutEditor/Demo/VideoCutEditorDemo.xcodeproj`

Flow:
- Select Video (PHPicker)
- Open Video Cut Editor
- Done -> export MP4 -> play result with `AVPlayerViewController`
- Clear Temporary Files
