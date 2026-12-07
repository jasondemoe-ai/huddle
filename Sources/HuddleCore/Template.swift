import Foundation

public enum Template {
    /// Tokens accepted for the first name. `{first}` is what the app inserts; the rest keep old messages working.
    static let firstTokens = ["{first}", "{First}", "{firstName}", "{{firstName}}", "{{firstname}}", "{{first_name}}",
                              "{{First Name}}", "{{name}}", "{{Name}}", "{name}", "{Name}"]
    static let lastTokens = ["{last}", "{Last}", "{lastName}", "{{lastName}}", "{{last_name}}"]

    public static let firstNameToken = "{first}"

    public static func render(_ template: String, first: String, last: String = "") -> String {
        var out = template
        let firstName = first.trimmingCharacters(in: .whitespaces)
        for t in firstTokens.sorted(by: { $0.count > $1.count }) { out = out.replacingOccurrences(of: t, with: firstName) }
        for t in lastTokens.sorted(by: { $0.count > $1.count }) { out = out.replacingOccurrences(of: t, with: last) }
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static func usesFirstName(_ template: String) -> Bool {
        firstTokens.contains { template.contains($0) }
    }

    /// Curly-brace words we don't recognise, e.g. a typo like `{frist}`.
    public static func unknownTokens(_ template: String) -> [String] {
        let known = Set(firstTokens + lastTokens)
        guard let regex = try? NSRegularExpression(pattern: "\\{\\{?[^{}]{1,30}\\}?\\}") else { return [] }
        let ns = template as NSString
        return regex.matches(in: template, range: NSRange(location: 0, length: ns.length))
            .map { ns.substring(with: $0.range) }
            .filter { !known.contains($0) }
    }

    /// Spreads versions across recipients so neighbours in the queue never get the same wording.
    public static func assignVersions(count: Int, versions: Int, seed: UInt64? = nil) -> [Int] {
        guard versions > 1 else { return Array(repeating: 0, count: count) }
        var rng: any RandomNumberGenerator = seed.map { SeededRandom(seed: $0) as any RandomNumberGenerator } ?? SystemRandomNumberGenerator()
        var out: [Int] = []
        var bag: [Int] = []
        while out.count < count {
            if bag.isEmpty {
                bag = Array(0..<versions).shuffled(using: &rng)
                if let last = out.last, bag.first == last, bag.count > 1 { bag.swapAt(0, bag.count - 1) }
            }
            out.append(bag.removeFirst())
        }
        return out
    }
}

/// Small deterministic generator for tests and repeatable shuffles.
public struct SeededRandom: RandomNumberGenerator {
    var state: UInt64
    public init(seed: UInt64) { state = seed &+ 0x9E3779B97F4A7C15 }
    public mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
}
