import Foundation

/// Where a single text stands.
public enum SendStatus: String, Codable, CaseIterable {
    case queued        // waiting its turn
    case sending       // being handed to Messages right now
    case checking      // handed off; watching Messages for Delivered / Not Delivered
    case retrying      // failed, will resend automatically
    case delivered     // Messages shows Delivered
    case sent          // watched long enough with no error (green texts often never say Delivered)
    case needsAttention
    /// Green text the Mac marked Not Delivered. Usually the iPhone actually sent it and the Mac just
    /// never heard back, so Huddle doesn't resend on its own (that caused doubles). Check the iPhone.
    case checkPhone
    case skipped
    case cancelled
    /// Green text handed to the iPhone's "Huddle Send" Shortcut; waiting to see it go out in Messages.
    case onIPhone

    public var isFinished: Bool { [.delivered, .sent, .needsAttention, .checkPhone, .skipped, .cancelled].contains(self) }
    public var isSuccess: Bool { self == .delivered || self == .sent }
    public var label: String {
        switch self {
        case .queued: return "Waiting"
        case .sending: return "Sending"
        case .checking: return "Checking"
        case .retrying: return "Retrying"
        case .delivered: return "Delivered"
        case .sent: return "Sent"
        case .needsAttention: return "Needs you"
        case .checkPhone: return "Check iPhone"
        case .skipped: return "Skipped"
        case .cancelled: return "Cancelled"
        case .onIPhone: return "On iPhone"
        }
    }
}

public struct DeliverySettings: Equatable {
    /// How long to keep watching a text for a late "Not Delivered". Your failures showed up 2–5 minutes later.
    public var watchWindow: TimeInterval = 12 * 60
    /// If a text never shows up in Messages' history by then, assume it didn't go.
    public var notFoundGrace: TimeInterval = 120
    /// Total tries per service (first send + automatic resends).
    public var maxTriesPerService = 3
    public init() {}
}

public enum DeliveryDecision: Equatable {
    case keepWatching
    case delivered
    case sentOK
    /// Resend after `delay` seconds through `service`. `switchService` means fall back (e.g. iMessage → SMS).
    case retry(delay: TimeInterval, service: Service, reason: String)
    case giveUp(reason: String)
    /// The Mac says Not Delivered for a text relayed through the iPhone. Don't resend automatically.
    case checkPhone(reason: String)
}

/// Pure decision logic for one text, so it can be tested without Messages.
public enum DeliveryPolicy {
    public static func decide(service: Service, tries: Int, lastSentAt: Date, row: ChatMessage?,
                              now: Date, settings: DeliverySettings = DeliverySettings(),
                              random: (ClosedRange<Double>) -> Double = { Double.random(in: $0) }) -> DeliveryDecision {
        let age = now.timeIntervalSince(lastSentAt)
        guard let row else {
            if age < settings.notFoundGrace { return .keepWatching }
            return failure(service: service, tries: tries, reason: "It never showed up in Messages", settings: settings, random: random)
        }
        if row.error != 0 {
            // iMessage goes straight from the Mac, so its error is trustworthy → fall back to a text.
            // SMS/RCS are relayed through the iPhone; the Mac's "Not Delivered (error 4)" was wrong for most
            // of the Nov 24 2026 sends (the iPhone showed them delivered). Resending would make doubles.
            if service.isRelayed {
                return .checkPhone(reason: row.isSent
                    ? "Probably went: Mac lost the receipt (error \(row.error)). Check your iPhone to be sure."
                    : "Didn't go out: your iPhone never sent it (error \(row.error)). Check your iPhone, then Retry.")
            }
            return failure(service: service, tries: tries, reason: "Not Delivered (error \(row.error))", settings: settings, random: random)
        }
        if row.isDelivered { return .delivered }
        if age >= settings.watchWindow { return .sentOK }
        return .keepWatching
    }

    static func failure(service: Service, tries: Int, reason: String, settings: DeliverySettings,
                        random: (ClosedRange<Double>) -> Double) -> DeliveryDecision {
        switch service {
        case .iMessage:
            // Not on iMessage (Android, or switched phones): go green right away.
            return .retry(delay: random(5...15), service: .sms, reason: "\(reason) as iMessage — sending as a text instead")
        case .rcs:
            return .retry(delay: random(20...40), service: .sms, reason: "\(reason) as RCS — sending as a plain text instead")
        case .sms:
            if tries >= settings.maxTriesPerService {
                return .giveUp(reason: "\(reason) after \(tries) tries")
            }
            // Only reached when the text never made it into Messages at all, so a resend can't double up.
            let delay = tries <= 1 ? random(60...100) : random(150...240)
            return .retry(delay: delay, service: .sms, reason: "\(reason) — resending automatically")
        }
    }
}

/// Watches the green-text relay (Mac → iPhone → carrier). When it hiccups, green texts pause briefly
/// while blue ones keep going, instead of burning through the list and failing every one.
public struct RelayHealth {
    public private(set) var consecutiveFailures = 0
    public private(set) var cooldownUntil: Date?
    public private(set) var cooldownsInARow = 0

    public init() {}

    public func isCoolingDown(at now: Date) -> Bool { (cooldownUntil ?? .distantPast) > now }

    /// Returns the cooldown length if one just started.
    @discardableResult
    public mutating func recordFailure(at now: Date, scale: Double = 1) -> TimeInterval? {
        consecutiveFailures += 1
        guard consecutiveFailures >= 2 else { return nil }
        consecutiveFailures = 0
        cooldownsInARow += 1
        let length: TimeInterval = (cooldownsInARow == 1 ? 4 * 60 : (cooldownsInARow == 2 ? 8 * 60 : 15 * 60)) * scale
        cooldownUntil = now.addingTimeInterval(length)
        return length
    }

    public mutating func recordSuccess() {
        consecutiveFailures = 0
        cooldownsInARow = 0
    }

    /// After three cooldowns in a row the iPhone likely isn't relaying at all — stop and tell the person.
    public var shouldPauseEverything: Bool { cooldownsInARow >= 3 }

    public mutating func reset() { self = RelayHealth() }
}
