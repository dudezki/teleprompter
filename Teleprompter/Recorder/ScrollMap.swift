import CoreGraphics

/// Turns "how many words have been spoken" into "how far to scroll".
/// Lines hold different numbers of words, so moving at a steady height per second would drift
/// away from the voice, most of all in a narrow column.
struct ScrollMap {
    /// `words` is how many words come before the line and `top` is where the line starts.
    typealias Line = (words: Int, top: CGFloat)

    private var progress: [Double] = [0, 1]
    private var offsets: [Double] = [0, 0]

    init() {}

    /// Lines without words, such as blank ones, are left out; they pass by with the line above.
    init(lines: [Line], words: Int, height: CGFloat) {
        guard words > 0, let first = lines.first else { return }
        progress = [0] + lines.dropFirst().map { Double($0.words) / Double(words) } + [1]
        offsets = [Double(first.top)] + lines.dropFirst().map { Double($0.top) } + [Double(height)]
    }

    func offset(at value: Double) -> CGFloat {
        CGFloat(Self.interpolate(value, from: progress, to: offsets))
    }

    func progress(at offset: CGFloat) -> Double {
        Self.interpolate(Double(offset), from: offsets, to: progress)
    }

    private static func interpolate(_ value: Double, from: [Double], to: [Double]) -> Double {
        var low = 0
        var high = from.count - 1
        if value <= from[low] { return to[low] }
        if value >= from[high] { return to[high] }
        while high - low > 1 {
            let middle = (low + high) / 2
            if from[middle] <= value { low = middle } else { high = middle }
        }
        let span = from[high] - from[low]
        return span > 0 ? to[low] + (to[high] - to[low]) * (value - from[low]) / span : to[low]
    }
}
