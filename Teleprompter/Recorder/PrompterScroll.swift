import Foundation

/// Where the script is, as a fraction from 0 (first line) to 1 (past the last line).
/// Position is derived from time, so dropped frames never slow the reading speed.
struct PrompterScroll: Equatable {
    private var anchor = 0.0
    private var runningSince: Date?
    private(set) var ratePerSecond = 0.0

    var isRunning: Bool { runningSince != nil }

    func progress(at now: Date) -> Double {
        let elapsed = runningSince.map { max(0, now.timeIntervalSince($0)) } ?? 0
        return min(1, max(0, anchor + elapsed * ratePerSecond))
    }

    mutating func setSpeed(wordsPerMinute: Double, words: Int, at now: Date) {
        anchor = progress(at: now)
        if isRunning { runningSince = now }
        ratePerSecond = words > 0 ? wordsPerMinute / 60 / Double(words) : 0
    }

    mutating func start(at now: Date) {
        if !isRunning { runningSince = now }
    }

    mutating func pause(at now: Date) {
        anchor = progress(at: now)
        runningSince = nil
    }

    mutating func move(to progress: Double) {
        anchor = min(1, max(0, progress))
        if isRunning { runningSince = .now }
    }

    mutating func reset() {
        anchor = 0
        runningSince = nil
    }
}
