import Foundation

enum ReadingTime {
    static let defaultWordsPerMinute = 140.0

    static func wordCount(_ text: String) -> Int {
        var count = 0
        text.enumerateSubstrings(in: text.startIndex..., options: [.byWords, .substringNotRequired]) { _, _, _, _ in
            count += 1
        }
        return count
    }

    static func seconds(words: Int, wordsPerMinute: Double) -> Int {
        guard wordsPerMinute > 0 else { return 0 }
        return Int((Double(words) / wordsPerMinute * 60).rounded())
    }

    /// "45 s", "1 min 32 s", "2 min"
    static func label(seconds: Int) -> String {
        let (minutes, rest) = seconds.quotientAndRemainder(dividingBy: 60)
        if minutes == 0 { return "\(rest) s" }
        return rest == 0 ? "\(minutes) min" : "\(minutes) min \(rest) s"
    }

    /// "0:14", "12:05"
    static func clock(_ seconds: TimeInterval) -> String {
        let total = seconds.isFinite ? max(0, Int(seconds)) : 0
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}
