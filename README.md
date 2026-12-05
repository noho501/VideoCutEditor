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

## Intro and Outro

Intro and Outro are independent optional title clips. Their list rows and timeline
buttons stay outside highlight numbering and reordering. Editing uses a draft:
Cancel discards it; Done applies it. Removing a title clip does not change any
source cut timestamps.

```swift
var intro = VideoBookendConfiguration(template: .championship)
intro.title.text = "Season highlights"
intro.subtitle.text = "The final"
intro.duration = 3
intro.logoData = logoPNGData // Optional; transparent PNG is supported.

var configuration = VideoCutEditorConfiguration(language: "en")
configuration.introEnabled = true
configuration.outroEnabled = true
configuration.intro = intro
configuration.outro = nil

let editor = VideoCutViewController(
    videoURL: videoURL, cuts: cuts, configuration: configuration
)
editor.onBookendsChanged = { intro, outro in
    // Value snapshots, including imported media bytes.
}
// Also available as editor.introConfiguration and editor.outroConfiguration.
```

The existing exporter accepts the same configurations:

```swift
let exporter = VideoCutExporter() // Retain until completion.
exporter.export(
    sourceURL: videoURL,
    cuts: cuts,
    transitionSettings: .init(transition: .fade, duration: 0.5),
    intro: intro,
    outro: nil,
    outputURL: outputURL,
    progress: { progress in /* Update UI on MainActor. */ },
    completion: { result in /* Handle success or failure. */ }
)
// exporter.cancel() cancels title rendering and the final export.
```

Six native templates share a deterministic `VideoBookendRenderer.frame(at:)`
engine for preview and offline export. Text and image layers are cached per
renderer. A session caches generated title videos by visual configuration, output
size, frame rate, and color settings, and removes its temporary files on release.
Imported images and audio are copied into the value configuration; they do not
depend on a security-scoped URL remaining accessible.

The composition sequence is Intro → cuts and their existing transitions → Outro.
Title boundaries are hard cuts; each title's own entrance/exit animation controls
its opening and closing. Source cuts are inserted directly into one composition
and encoded once in the final export. Title audio is trimmed to available media
and title duration, with separate volume and fade envelopes. SDR, P3, HLG, and PQ
color metadata are carried into generated clips and the final composition;
HDR title clips use HEVC Main 10. Actual encoder support depends on the device.

New controls use the package's existing localization lookup. English and
Vietnamese title-editor strings are supplied; other bundled languages currently
use English fallback values for these new keys. No host permissions are needed
for the system photo picker or Files import. Saving the final video keeps the
existing Photos authorization flow.

All existing initializers and export call sites remain source-compatible.
The minimum deployment target remains iOS 15, with no added dependencies.
