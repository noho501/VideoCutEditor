import Foundation

enum VideoCutFormatting {
    static func preciseTime(_ value: TimeInterval) -> String {
        let tenths = max(0, Int((value * 10).rounded()))
        return String(format: "%02d:%02d.%d", tenths / 600, (tenths / 10) % 60, tenths % 10)
    }

    static func shortTime(_ value: TimeInterval) -> String {
        let total = max(0, Int(value.rounded()))
        let minutes = total / 60
        let seconds = total % 60
        return String(format: "%02d:%02d", minutes, seconds)
    }
}
