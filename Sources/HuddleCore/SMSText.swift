import Foundation

/// Works out how many SMS pieces ("segments") a text will be split into.
///
/// Plain texts (GSM-7 alphabet) fit 160 characters in one SMS. A single curly
/// quote, emoji or other special character switches the whole text to UCS-2,
/// which only fits 70 per SMS (67 per piece once split). Multi-piece SMS fail
/// more often when relayed through an iPhone, so keeping to one piece matters.
public struct SegmentInfo: Equatable {
    public enum Encoding: String { case gsm7, ucs2 }
    public let encoding: Encoding
    public let units: Int
    public let segments: Int
    public let perSegmentLimit: Int
    /// Characters that forced the switch to the 70-character mode.
    public let specialCharacters: [Character]

    public var singleLimit: Int { encoding == .gsm7 ? 160 : 70 }
}

public enum SMSText {
    static let gsmBasic: Set<Character> = Set(
        "@£$¥èéùìòÇ\nØø\rÅåΔ_ΦΓΛΩΠΨΣΘΞÆæßÉ !\"#¤%&'()*+,-./0123456789:;<=>?¡ABCDEFGHIJKLMNOPQRSTUVWXYZÄÖÑÜ§¿abcdefghijklmnopqrstuvwxyzäöñüà"
    )
    static let gsmExtended: Set<Character> = Set("^{}\\[~]|€\u{0C}")

    public static func analyze(_ text: String) -> SegmentInfo {
        var units = 0
        var special: [Character] = []
        for ch in text {
            if ch == "\r\n" { units += 2 }
            else if gsmBasic.contains(ch) { units += 1 }
            else if gsmExtended.contains(ch) { units += 2 }
            else if !special.contains(ch) { special.append(ch) }
        }
        if special.isEmpty {
            let segments = units == 0 ? 0 : (units <= 160 ? 1 : Int((Double(units) / 153).rounded(.up)))
            return SegmentInfo(encoding: .gsm7, units: units, segments: segments,
                               perSegmentLimit: segments <= 1 ? 160 : 153, specialCharacters: [])
        }
        let u = text.utf16.count
        let segments = u <= 70 ? 1 : Int((Double(u) / 67).rounded(.up))
        return SegmentInfo(encoding: .ucs2, units: u, segments: segments,
                           perSegmentLimit: segments <= 1 ? 70 : 67, specialCharacters: special)
    }

    /// Characters that the Mac's auto-correct sneaks in and that have plain equivalents.
    static let replacements: [(String, String)] = [
        ("\u{2019}", "'"), ("\u{2018}", "'"), ("\u{201B}", "'"), ("\u{2032}", "'"),
        ("\u{201C}", "\""), ("\u{201D}", "\""), ("\u{201F}", "\""), ("\u{2033}", "\""),
        ("\u{2013}", "-"), ("\u{2014}", "-"), ("\u{2012}", "-"), ("\u{2010}", "-"), ("\u{2011}", "-"),
        ("\u{2026}", "..."), ("\u{00A0}", " "), ("\u{2009}", " "), ("\u{202F}", " "), ("\u{200B}", ""),
        ("\u{2022}", "-"),
    ]

    /// Swaps curly quotes, long dashes, "…" and odd spaces for plain ones. Emoji are left alone.
    public static func straighten(_ text: String) -> String {
        var out = text
        for (from, to) in replacements { out = out.replacingOccurrences(of: from, with: to) }
        return out
    }

    /// True if `straighten` would change the text.
    public static func hasFixableCharacters(_ text: String) -> Bool { straighten(text) != text }

    /// True if any special character is an emoji (which can't be fixed automatically).
    public static func containsEmoji(_ text: String) -> Bool {
        text.unicodeScalars.contains { $0.properties.isEmojiPresentation || ($0.properties.isEmoji && $0.value > 0x2000) }
    }

    /// Links in SMS are the #1 thing carrier spam filters look at.
    public static func links(in text: String) -> [String] {
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return [] }
        let range = NSRange(text.startIndex..., in: text)
        return detector.matches(in: text, range: range).compactMap { m in
            Range(m.range, in: text).map { String(text[$0]) }
        }
    }

    static let shortenerHosts = ["bit.ly", "tinyurl.com", "t.co", "goo.gl", "ow.ly", "is.gd", "buff.ly", "rebrand.ly", "cutt.ly", "shorturl.at"]

    public static func hasShortenedLink(_ text: String) -> Bool {
        let lower = text.lowercased()
        return shortenerHosts.contains { lower.contains($0 + "/") }
    }
}
