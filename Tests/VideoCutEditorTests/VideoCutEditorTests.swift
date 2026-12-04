import Foundation
import Testing
@testable import VideoCutEditor

@Test func normalizedCutsClampSortAndMerge() async throws {
    let input = [
        VideoCut(startTime: 20, endTime: 25),
        VideoCut(startTime: -2, endTime: 2),
        VideoCut(startTime: 1, endTime: 5),
        VideoCut(startTime: 24, endTime: 40),
        VideoCut(startTime: 8, endTime: 8)
    ]

    let result = VideoCutValidator.normalizedCuts(input, duration: 30)

    #expect(result.count == 2)
    #expect(result[0] == VideoCut(startTime: 0, endTime: 5))
    #expect(result[1] == VideoCut(startTime: 20, endTime: 30))
}

@Test func selectedCutsRemainTheExportRanges() async throws {
    let cuts = [
        VideoCut(startTime: 15, endTime: 18),
        VideoCut(startTime: 5, endTime: 10)
    ]

    let ranges = VideoCutValidator.clampedCuts(cuts, duration: 20)

    #expect(ranges == cuts)
}

@Test func clampedCutsPreserveDistinctSourceOfTruthEntries() {
    let cuts = [
        VideoCut(startTime: 5, endTime: 10),
        VideoCut(startTime: 8, endTime: 12)
    ]

    let result = VideoCutValidator.clampedCuts(cuts, duration: 20)

    #expect(result.count == 2)
    #expect(result == cuts)
}

@Test func normalizedCutsHandleAdjacentAndNonFiniteValues() {
    let cuts = [
        VideoCut(startTime: 0, endTime: 1),
        VideoCut(startTime: 1, endTime: 2),
        VideoCut(startTime: .nan, endTime: 5),
        VideoCut(startTime: 9, endTime: 20)
    ]

    let result = VideoCutValidator.normalizedCuts(cuts, duration: 10)

    #expect(result == [
        VideoCut(startTime: 0, endTime: 2),
        VideoCut(startTime: 9, endTime: 10)
    ])
}

@Test func playbackRangesPreserveOverlapAdjacencyDuplicatesAndListOrder() {
    let cuts = [
        VideoCut(startTime: 8, endTime: 12),
        VideoCut(startTime: 3, endTime: 8),
        VideoCut(startTime: 6, endTime: 10),
        VideoCut(startTime: 6, endTime: 10),
        VideoCut(startTime: .nan, endTime: 5),
        VideoCut(startTime: 15, endTime: 40)
    ]

    let ranges = VideoCutValidator.clampedCuts(cuts, duration: 20)

    #expect(ranges == [
        VideoCut(startTime: 8, endTime: 12),
        VideoCut(startTime: 3, endTime: 8),
        VideoCut(startTime: 6, endTime: 10),
        VideoCut(startTime: 6, endTime: 10),
        VideoCut(startTime: 15, endTime: 20)
    ])
    #expect(ranges.reduce(0) { $0 + $1.endTime - $1.startTime } == 22)
}

@Test func clampedCutsSupportMoreThanFiftyDistinctEntries() {
    let cuts = (0..<55).map {
        VideoCut(startTime: Double($0), endTime: Double($0) + 0.75)
    }

    let result = VideoCutValidator.clampedCuts(cuts, duration: 60)

    #expect(result.count == 55)
    #expect(result.first == cuts.first)
    #expect(result.last == cuts.last)
}

@Test func timelineCoordinateConversionsRemainStableForLongVideo() {
    let coordinateSpace = TimelineCoordinateSpace(
        duration: 3_600,
        pointsPerSecond: 24,
        viewportWidth: 390
    )
    let time = 2_245.375

    let x = coordinateSpace.xPosition(for: time)
    let offset = coordinateSpace.contentOffset(for: time)

    #expect(abs(coordinateSpace.time(forXPosition: x) - time) < 0.000_001)
    #expect(abs(coordinateSpace.time(forContentOffset: offset) - time) < 0.000_001)
    #expect(coordinateSpace.contentWidth == 86_400)
}

@Test func temporaryFilePathAndCleanup() async throws {
    let outputURL = try VideoCutFileManager.makeOutputURL()
    #expect(outputURL.path.contains("/VideoCutEditor/"))
    #expect(outputURL.pathExtension == "mp4")

    let data = Data("test".utf8)
    try data.write(to: outputURL)
    #expect(FileManager.default.fileExists(atPath: outputURL.path))

    VideoCutFileManager.remove(outputURL)
    #expect(FileManager.default.fileExists(atPath: outputURL.path) == false)

    let anotherURL = try VideoCutFileManager.makeOutputURL()
    try data.write(to: anotherURL)
    VideoCutFileManager.clearTemporaryFiles()
    #expect(FileManager.default.fileExists(atPath: anotherURL.path) == false)
}

@Test func cleanupRejectsFilesOutsideManagedDirectory() throws {
    let outsideURL = FileManager.default.temporaryDirectory
        .appendingPathComponent("unrelated-\(UUID().uuidString).tmp")
    try Data("keep".utf8).write(to: outsideURL)
    defer { try? FileManager.default.removeItem(at: outsideURL) }

    let result = VideoCutFileManager.remove(outsideURL)

    if case .success = result {
        Issue.record("Expected removal outside the managed directory to fail")
    }
    #expect(FileManager.default.fileExists(atPath: outsideURL.path))
}


#if canImport(UIKit)
private let editorLanguageCodes = ["en", "vi", "ar", "zh-Hans", "cs", "fr", "de", "hi", "id", "it", "ja", "ko", "ms", "pl", "pt-BR", "ru", "sk", "es", "th", "tr", "uk"]

@Test func everyEditorLanguageHasCompleteTranslations() throws {
    let englishURL = try #require(Bundle.module.url(forResource: "Localizable", withExtension: "strings", subdirectory: "en.lproj"))
    let english = try #require(PropertyListSerialization.propertyList(from: Data(contentsOf: englishURL), format: nil) as? [String: String])
    #expect(english["Intro"] != nil)
    #expect(english["Animation Duration"] != nil)
    for language in editorLanguageCodes {
        let url = try #require(Bundle.module.url(forResource: "Localizable", withExtension: "strings", subdirectory: "\(language).lproj"))
        let values = try #require(PropertyListSerialization.propertyList(from: Data(contentsOf: url), format: nil) as? [String: String])
        #expect(Set(values.keys) == Set(english.keys))
        #expect(values.values.allSatisfy { !$0.isEmpty })
        let strings = VideoCutEditorStrings(language: language)
        #expect(!strings.cutTitle(2, 10).contains("%"))
        #expect(!strings.duration(3.5).contains("%"))
    }
}

@Test @MainActor func stringKeysUseHostLanguageAndFallback() {
    let previous = VideoCutEditorLocalization.language
    defer { VideoCutEditorLocalization.language = previous }
    VideoCutEditorLocalization.language = "vi"
    #expect("preview".localized == "Xem trước")
    let editor = VideoCutEditorConfiguration(language: "vi")
    VideoCutEditorLocalization.language = "en"
    #expect("preview".localized == "Preview")
    #expect(editor.strings.preview == "Xem trước")
    VideoCutEditorLocalization.language = "unsupported"
    #expect("preview".localized == "Preview")
    #expect("missing.key".localized == "missing.key")
}
#endif

@Test func bookendValidationRejectsNonFiniteAndOutOfRangeSettings() {
    var config = VideoBookendConfiguration()
    config.duration = .nan
    config.animationDuration = 100
    config.logoSize = -1
    config.audioVolume = .infinity
    config.title.fontSize = .nan
    let value = config.validated
    #expect(value.duration == 3)
    #expect(value.animationDuration <= value.duration / 2)
    #expect(value.logoSize > 0)
    #expect(value.audioVolume == 1)
    #expect(value.title.fontSize.isFinite)
}

@Test func bookendDraftAndUnicodeRoundTrip() throws {
    var original = VideoBookendConfiguration(template: .retro)
    original.title.text = "Vô địch • 日本語 • العربية"
    original.logoData = Data([0, 1, 2, 3])
    var draft = original
    draft.title.text = "Changed"
    draft.duration = 5
    #expect(original.title.text != draft.title.text)
    #expect(original.duration == 3)
    let decoded = try JSONDecoder().decode(VideoBookendConfiguration.self, from: JSONEncoder().encode(original))
    #expect(decoded == original)
}

#if canImport(UIKit)
import UIKit
import AVFoundation

@Test func bookendFramesRespectAspectRatioAndTiming() throws {
    for template in VideoBookendTemplate.allCases {
        var c = VideoBookendConfiguration(template: template)
        c.title.text = "Vô địch • 日本語"
        for size in [CGSize(width: 320, height: 180), CGSize(width: 180, height: 320)] {
            let renderer = VideoBookendRenderer(configuration: c, size: size)
            #expect(renderer.frame(at: 0).extent == CGRect(origin: .zero, size: size))
            let start = try #require(renderer.thumbnail(at: 0)?.pngData())
            let middle = try #require(renderer.thumbnail(at: 1.5)?.pngData())
            #expect(start != middle)
            #expect(renderer.thumbnail(at: 1.5)?.pngData() == middle)
        }
    }
}
#endif
