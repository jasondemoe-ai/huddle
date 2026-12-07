import Foundation

/// Spots replies that mean "please stop texting me". Kept narrow on purpose:
/// friends reply "cancel" or "end" about plans, so those words alone don't count.
public enum StopDetector {
    static let exact: Set<String> = ["stop", "stop please", "please stop", "unsubscribe", "stopall", "stop all",
                                     "opt out", "optout", "opt-out", "remove me", "remove", "stop texting",
                                     "stop texting me", "please remove me", "take me off", "take me off the list",
                                     "take me off your list", "remove me from the list", "remove me from this list",
                                     "do not text", "dont text me", "don't text me", "do not text me", "no more texts"]

    public static func isOptOut(_ text: String) -> Bool {
        let cleaned = SMSText.straighten(text).lowercased()
            .components(separatedBy: CharacterSet.letters.union(.whitespaces).union(CharacterSet(charactersIn: "-'")).inverted)
            .joined(separator: " ")
        let compact = cleaned.split(separator: " ").joined(separator: " ")
        guard !compact.isEmpty, compact.count <= 40 else { return false }
        if exact.contains(compact) { return true }
        let starters = ["stop texting", "please stop texting", "remove me from", "take me off", "unsubscribe", "please unsubscribe", "opt me out"]
        return compact.count <= 32 && starters.contains { compact.hasPrefix($0) }
    }
}
