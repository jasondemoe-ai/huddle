import Foundation

/// Phone number helpers. Numbers are stored as E.164 (+15415551234).
public enum Phone {
    /// Returns E.164 for US/Canada style numbers, or a `+` international number. Nil if it doesn't look like a phone.
    public static func normalize(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let digits = String(trimmed.unicodeScalars.filter { $0.value >= 48 && $0.value <= 57 }.map(Character.init))
        if trimmed.hasPrefix("+"), !digits.hasPrefix("1") {
            return digits.count >= 8 && digits.count <= 15 ? "+" + digits : nil
        }
        if digits.count == 10 { return "+1" + digits }
        if digits.count == 11, digits.hasPrefix("1") { return "+" + digits }
        return nil
    }

    /// Last 10 digits — used to compare numbers written different ways.
    public static func key(_ raw: String) -> String {
        let digits = raw.unicodeScalars.filter { $0.value >= 48 && $0.value <= 57 }.map(Character.init)
        return String(String(digits).suffix(10))
    }

    /// The ways Messages may have stored this number in its database.
    public static func variants(_ raw: String) -> [String] {
        var out: [String] = []
        func add(_ s: String) { if !s.isEmpty, !out.contains(s) { out.append(s) } }
        add(raw)
        if let e164 = normalize(raw) {
            add(e164)
            let digits = String(e164.dropFirst())
            add(digits)
            if digits.count == 11, digits.hasPrefix("1") { add(String(digits.dropFirst())) }
        }
        return out
    }

    /// (541) 555-1234 for US numbers, otherwise the raw value.
    public static func pretty(_ raw: String) -> String {
        guard let e164 = normalize(raw), e164.hasPrefix("+1"), e164.count == 12 else { return raw }
        let d = Array(e164.dropFirst(2))
        return "(\(String(d[0..<3]))) \(String(d[3..<6]))-\(String(d[6..<10]))"
    }
}
