import Foundation

public enum Service: String, Codable, CaseIterable, Hashable {
    case iMessage = "iMessage"
    case sms = "SMS"
    case rcs = "RCS"

    /// Blue bubble vs green bubble.
    public var isBlue: Bool { self == .iMessage }
    /// iMessage goes straight from the Mac; SMS and RCS are relayed through the iPhone.
    public var isRelayed: Bool { self != .iMessage }
    public var label: String {
        switch self {
        case .iMessage: return "iMessage"
        case .sms: return "Text (SMS)"
        case .rcs: return "RCS"
        }
    }
}

/// How fast to send. Human-looking gaps: uneven, with a long tail and the odd longer break.
public struct PacingProfile: Codable, Equatable, Hashable {
    public var name: String
    public var blueGap: ClosedRange<Double>
    public var greenGap: ClosedRange<Double>
    public var breakEvery: ClosedRange<Int>
    public var breakLength: ClosedRange<Double>
    public var maxPerHour: Int

    public static let normal = PacingProfile(name: "Normal", blueGap: 12...28, greenGap: 30...60,
                                             breakEvery: 12...20, breakLength: 90...240, maxPerHour: 60)
    public static let gentle = PacingProfile(name: "Gentle", blueGap: 25...50, greenGap: 50...100,
                                             breakEvery: 8...14, breakLength: 180...420, maxPerHour: 35)
    public static let all: [PacingProfile] = [.normal, .gentle]

    public static func named(_ name: String) -> PacingProfile { all.first { $0.name == name } ?? .normal }

    /// Seconds until the last text is handed off. Uses `learned` average gaps (from your own past sends,
    /// breaks included) when there are any; otherwise the pacing formula plus Messages' hand-off time.
    public func estimateSeconds(blue: Int, green: Int, learned: LearnedPace? = nil) -> Double {
        let total = blue + green
        guard total > 0 else { return 0 }
        let mid: (ClosedRange<Double>) -> Double = { $0.lowerBound + ($0.upperBound - $0.lowerBound) * 0.42 }
        let breakShare = mid(breakLength) / Double((breakEvery.lowerBound + breakEvery.upperBound) / 2)
        // Handing a green text to the iPhone takes Messages noticeably longer (measured Nov 24 2026).
        let blueGapAvg = learned?.blue ?? (mid(blueGap) + 4 + breakShare)
        let greenGapAvg = learned?.green ?? (mid(greenGap) + 30 + breakShare)
        // The first text goes right away; every text after it waits a gap.
        let gaps = Double(max(0, blue - (green == 0 ? 1 : 0))) * blueGapAvg + Double(max(0, green - (green > 0 ? 1 : 0))) * greenGapAvg
        // The hourly limit is a rolling window: the first `maxPerHour` go at normal speed, then each later text
        // waits for the one sent an hour before it to age out. (Nov 25 2026: 113 blue took ~95 min, not ~53.)
        let n = total - 1
        guard n >= maxPerHour, n > 0 else { return gaps }
        let perGap = gaps / Double(n)
        let capped = Double(n / maxPerHour) * 3600 + Double(n % maxPerHour) * perGap
        return max(gaps, capped)
    }
}

public struct Pacer {
    public var profile: PacingProfile
    var sentSinceBreak = 0
    var nextBreakAfter: Int
    var rng: any RandomNumberGenerator

    public init(profile: PacingProfile, rng: any RandomNumberGenerator = SystemRandomNumberGenerator()) {
        self.profile = profile
        self.rng = rng
        nextBreakAfter = 0
        nextBreakAfter = Int.random(in: profile.breakEvery, using: &self.rng)
    }

    /// Seconds to wait after sending a text through `service`, and whether this is a longer break.
    public mutating func gap(after service: Service) -> (seconds: Double, isBreak: Bool) {
        sentSinceBreak += 1
        if sentSinceBreak >= nextBreakAfter {
            sentSinceBreak = 0
            nextBreakAfter = Int.random(in: profile.breakEvery, using: &rng)
            return (Double.random(in: profile.breakLength, using: &rng), true)
        }
        let range = service.isRelayed ? profile.greenGap : profile.blueGap
        // Skewed toward the short end with a long tail, like a person working through a list.
        let r = pow(Double.random(in: 0...1, using: &rng), 1.6)
        var seconds = range.lowerBound + (range.upperBound - range.lowerBound) * r
        if Double.random(in: 0...1, using: &rng) < 0.08 { seconds += Double.random(in: 15...45, using: &rng) }
        return (seconds, false)
    }
}

/// Average seconds between texts at one pace, learned from your past sends (breaks included).
public struct LearnedPace: Equatable {
    public var blue: Double?
    public var green: Double?
    public var samples: Int
    public init(blue: Double?, green: Double?, samples: Int) { self.blue = blue; self.green = green; self.samples = samples }
}

/// When a send will finish, given Huddle only sends inside the daily window (e.g. 8am–8pm).
public enum SendingWindow {
    public static func finish(start: Date, workSeconds: Double, startHour: Int, endHour: Int,
                              calendar: Calendar = .current) -> (finish: Date, crossesNight: Bool) {
        var t = start
        var remaining = max(0, workSeconds)
        var crossed = false
        for _ in 0..<30 {
            let dayStart = calendar.date(bySettingHour: startHour, minute: 0, second: 0, of: t)!
            let dayEnd = calendar.date(bySettingHour: endHour, minute: 0, second: 0, of: t)!
            if t < dayStart { t = dayStart }
            if t >= dayEnd {
                t = calendar.date(byAdding: .day, value: 1, to: dayStart)!
                if remaining > 0 { crossed = true }
                continue
            }
            let available = dayEnd.timeIntervalSince(t)
            if remaining <= available { return (t.addingTimeInterval(remaining), crossed) }
            remaining -= available
            t = calendar.date(byAdding: .day, value: 1, to: dayStart)!
            crossed = true
        }
        return (t, crossed)
    }
}
