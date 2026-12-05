import Foundation

public enum VideoBookendTemplate: String, CaseIterable, Codable, Sendable {
    case sportsDynamic = "Sports Dynamic", minimal = "Minimal", broadcast = "Broadcast"
    case championship = "Championship", energy = "Energy", retro = "Retro"
}
public enum VideoBookendLayout: String, CaseIterable, Codable, Sendable {
    case templateDefault = "Template Default", above = "Logo above text", below = "Logo below text"
    case left = "Logo on the left", right = "Logo on the right", logoOnly = "Logo only", textOnly = "Text only"
}
public enum VideoBookendEffect: String, CaseIterable, Codable, Sendable {
    case templateDefault = "Template Default", none = "None", fade = "Fade", zoom = "Zoom"
    case slideUp = "Slide Up", slideDown = "Slide Down", slideLeft = "Slide Left", slideRight = "Slide Right"
    case reveal = "Reveal", wipe = "Wipe", glitch = "Glitch", bounce = "Bounce"
}
public enum VideoBookendBackground: String, CaseIterable, Codable, Sendable {
    case templateDefault = "Template Default", solid = "Solid Color", gradient = "Gradient Color", image = "Custom Image"
}
public enum VideoBookendGradient: String, CaseIterable, Codable, Sendable {
    case vertical = "Vertical", horizontal = "Horizontal", diagonal = "Diagonal"
}
public enum VideoBookendAlignment: String, CaseIterable, Codable, Sendable {
    case left = "Left", center = "Center", right = "Right"
}
public enum VideoBookendFont: String, CaseIterable, Codable, Sendable {
    case templateDefault = "Template Default", system = "System", rounded = "Rounded", serif = "Serif", monospaced = "Monospaced"
}
public struct VideoBookendColor: Codable, Hashable, Sendable {
    public var red: Double
    public var green: Double
    public var blue: Double
    public var alpha: Double
    public init(red: Double, green: Double, blue: Double, alpha: Double = 1) {
        self.red = red; self.green = green; self.blue = blue; self.alpha = alpha
    }
    public static let white = Self(red: 1, green: 1, blue: 1)
    public static let black = Self(red: 0, green: 0, blue: 0)
}
public struct VideoBookendText: Codable, Hashable, Sendable {
    public var text: String
    public var isVisible = true
    public var font: VideoBookendFont = .templateDefault
    /// Font size in a reference canvas whose short edge is 1080 points.
    public var fontSize: Double
    /// Weight from -1 (ultralight) to 1 (black).
    public var weight: Double = 0.6
    public var color: VideoBookendColor = .white
    public var alignment: VideoBookendAlignment = .center
    public var shadow = false
    public init(text: String = "", fontSize: Double = 96) {
        self.text = text; self.fontSize = fontSize
    }
}
/// Value semantics make Cancel transactional. Image/audio bytes are owned by the
/// configuration, so imported Files assets survive security-scoped access ending.
public struct VideoBookendConfiguration: Codable, Hashable, Sendable {
    public var template: VideoBookendTemplate = .sportsDynamic
    public var duration: Double = 3
    public var title = VideoBookendText(text: "", fontSize: 96)
    public var subtitle = VideoBookendText(text: "", fontSize: 42)
    public var logoData: Data?
    public var logoSize: Double = 0.24
    public var layout: VideoBookendLayout = .templateDefault
    public var background: VideoBookendBackground = .templateDefault
    public var backgroundColor: VideoBookendColor = .black
    public var gradientColor: VideoBookendColor = .init(red: 0.1, green: 0.2, blue: 0.35)
    public var gradientDirection: VideoBookendGradient = .diagonal
    public var backgroundImageData: Data?
    public var imageAspectFill = true
    public var imageScale: Double = 1
    public var imagePositionX: Double = 0
    public var imagePositionY: Double = 0
    public var blur: Double = 0
    public var darkOverlay: Double = 0.25
    public var primaryColor: VideoBookendColor?
    public var secondaryColor: VideoBookendColor?
    public var entrance: VideoBookendEffect = .templateDefault
    public var exit: VideoBookendEffect = .templateDefault
    public var animationDuration: Double = 0.6
    public var audioData: Data?
    public var audioFileExtension: String = "m4a"
    public var audioVolume: Double = 1
    public var audioFadeIn: Double = 0.2
    public var audioFadeOut: Double = 0.4
    public init(template: VideoBookendTemplate = .sportsDynamic) { self.template = template }

    public var validated: Self {
        var copy = self
        func clamp(_ v: Double, _ low: Double, _ high: Double, _ fallback: Double) -> Double {
            v.isFinite ? min(high, max(low, v)) : fallback
        }
        copy.duration = clamp(duration, 1, 10, 3)
        copy.animationDuration = clamp(animationDuration, 0.1, copy.duration / 2, 0.4)
        copy.logoSize = clamp(logoSize, 0.08, 0.6, 0.24)
        copy.imageScale = clamp(imageScale, 0.5, 3, 1)
        copy.imagePositionX = clamp(imagePositionX, -1, 1, 0)
        copy.imagePositionY = clamp(imagePositionY, -1, 1, 0)
        copy.blur = clamp(blur, 0, 40, 0)
        copy.darkOverlay = clamp(darkOverlay, 0, 1, 0.25)
        copy.audioVolume = clamp(audioVolume, 0, 1, 1)
        copy.audioFadeIn = clamp(audioFadeIn, 0, copy.duration / 2, 0)
        copy.audioFadeOut = clamp(audioFadeOut, 0, copy.duration / 2, 0)
        copy.title.fontSize = clamp(title.fontSize, 20, 200, 96)
        copy.subtitle.fontSize = clamp(subtitle.fontSize, 16, 120, 42)
        copy.title.weight = clamp(title.weight, -1, 1, 0.6)
        copy.subtitle.weight = clamp(subtitle.weight, -1, 1, 0.6)
        return copy
    }
}

/// Store media-containing preferences in Application Support rather than UserDefaults.
enum VideoBookendPreferences {
    static func load(isIntro: Bool) -> VideoBookendConfiguration? {
        guard let url = try? fileURL(isIntro: isIntro),
              let data = try? Data(contentsOf: url),
              let configuration = try? JSONDecoder().decode(VideoBookendConfiguration.self, from: data) else {
            return nil
        }
        return configuration.validated
    }

    static func save(_ configuration: VideoBookendConfiguration?, isIntro: Bool) throws {
        let url = try fileURL(isIntro: isIntro)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        // Encoding nil records removal so a previous selection cannot return.
        let data = try JSONEncoder().encode(configuration?.validated)
        try data.write(to: url, options: .atomic)
    }

    private static func fileURL(isIntro: Bool) throws -> URL {
        let directory = try FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        return directory.appendingPathComponent("VideoCutEditor/BookendPreferences", isDirectory: true)
            .appendingPathComponent(isIntro ? "intro.json" : "outro.json")
    }
}
