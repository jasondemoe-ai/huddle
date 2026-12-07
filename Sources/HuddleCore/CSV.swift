import Foundation

public enum CSV {
    /// RFC-4180-ish parser: quotes, doubled quotes, commas and newlines inside quotes.
    public static func parse(_ text: String) -> [[String]] {
        var rows: [[String]] = []
        var row: [String] = []
        var field = ""
        var inQuotes = false
        var chars = Array(text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n"))
        if chars.first == "\u{FEFF}" { chars.removeFirst() }
        var i = 0
        while i < chars.count {
            let c = chars[i]
            if inQuotes {
                if c == "\"" {
                    if i + 1 < chars.count, chars[i + 1] == "\"" { field.append("\""); i += 1 } else { inQuotes = false }
                } else { field.append(c) }
            } else {
                switch c {
                case "\"": inQuotes = true
                case ",": row.append(field); field = ""
                case "\n": row.append(field); rows.append(row); row = []; field = ""
                default: field.append(c)
                }
            }
            i += 1
        }
        if !field.isEmpty || !row.isEmpty { row.append(field); rows.append(row) }
        return rows.filter { !$0.allSatisfy { $0.trimmingCharacters(in: .whitespaces).isEmpty } }
    }

    public static func escape(_ s: String) -> String {
        s.contains(where: { $0 == "," || $0 == "\"" || $0 == "\n" }) ? "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : s
    }
}

public struct ImportedPerson: Equatable, Hashable {
    public var firstName: String
    public var lastName: String
    public var phone: String
    public init(firstName: String, lastName: String, phone: String) {
        self.firstName = firstName; self.lastName = lastName; self.phone = phone
    }
}

public struct PeopleImport {
    public var people: [ImportedPerson] = []
    public var badRows: [String] = []
}

public enum PeopleCSV {
    /// Reads a spreadsheet export. Finds the name and phone columns by their headings.
    public static func read(_ text: String) -> PeopleImport {
        var result = PeopleImport()
        let rows = CSV.parse(text)
        guard let header = rows.first else { return result }
        let h = header.map { $0.lowercased().trimmingCharacters(in: .whitespaces) }
        func col(_ names: [String]) -> Int? { h.firstIndex { name in names.contains(name) } }
        func colContaining(_ word: String) -> Int? { h.firstIndex { $0.contains(word) } }
        let phoneCol = col(["phone number", "phone", "mobile", "cell", "mobile phone", "cell phone", "number"]) ?? colContaining("phone") ?? colContaining("mobile")
        let firstCol = col(["first name", "first", "firstname", "given name"])
        let lastCol = col(["last name", "last", "lastname", "surname", "family name"])
        let fullCol = col(["full name", "name", "display name"])
        guard let phoneCol else {
            result.badRows.append("Couldn't find a phone number column. Name one of the columns \"Phone Number\".")
            return result
        }
        var seen = Set<String>()
        for (index, row) in rows.dropFirst().enumerated() {
            func cell(_ c: Int?) -> String { c.flatMap { $0 < row.count ? row[$0].trimmingCharacters(in: .whitespaces) : nil } ?? "" }
            let rawPhone = cell(phoneCol)
            guard let phone = Phone.normalize(rawPhone) else {
                if !rawPhone.isEmpty || !row.joined().trimmingCharacters(in: .whitespaces).isEmpty {
                    result.badRows.append("Row \(index + 2): \"\(rawPhone)\" isn't a phone number")
                }
                continue
            }
            var first = cell(firstCol), last = cell(lastCol)
            if first.isEmpty {
                let parts = cell(fullCol).split(separator: " ").map(String.init)
                first = parts.first ?? ""
                if last.isEmpty, parts.count > 1 { last = parts.dropFirst().joined(separator: " ") }
            }
            guard seen.insert(Phone.key(phone)).inserted else { continue }
            result.people.append(ImportedPerson(firstName: first, lastName: last, phone: phone))
        }
        return result
    }
}
