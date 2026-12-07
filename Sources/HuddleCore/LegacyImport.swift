import Foundation

/// Brings over data from the old "iMessage Sender" app (read-only — the old files are never changed).
public enum LegacyImport {
    public static let folder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Documents/iMessage Sender")

    public struct Summary {
        public var people = 0
        public var lists: [String] = []
        public var blocked = 0
        public var services = 0
        public var history = 0
        public var notes: [String] = []
        public var isEmpty: Bool { people == 0 && blocked == 0 && history == 0 }
    }

    public static var isAvailable: Bool { FileManager.default.fileExists(atPath: folder.path) }

    public static func run(into store: Store, from folder: URL = LegacyImport.folder) throws -> Summary {
        var summary = Summary()
        let fm = FileManager.default

        // 1. Lists: groups.json + groups/*.csv, plus any top-level member CSVs.
        var listFiles: [(name: String, url: URL)] = []
        let groupsJSON = folder.appendingPathComponent("groups.json")
        if let data = try? Data(contentsOf: groupsJSON),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let groups = obj["groups"] as? [[String: Any]] {
            for g in groups {
                if let name = g["name"] as? String, let file = g["file"] as? String {
                    listFiles.append((name, folder.appendingPathComponent(file)))
                }
            }
        }
        if listFiles.isEmpty {
            let men = folder.appendingPathComponent("Men-Members_Reg_Attenders.csv")
            if fm.fileExists(atPath: men.path) { listFiles.append(("Men", men)) }
        }
        for (name, url) in listFiles {
            guard let text = try? String(contentsOf: url, encoding: .utf8) else { summary.notes.append("Couldn't read \(url.lastPathComponent)"); continue }
            let parsed = PeopleCSV.read(text)
            let listID = try store.createList(name: name)
            var ids: [Int64] = []
            for p in parsed.people {
                let before = try store.person(phone: p.phone)
                ids.append(try store.upsertPerson(first: p.firstName, last: p.lastName, phone: p.phone))
                if before == nil { summary.people += 1 }
            }
            try store.addToList(listID: listID, personIDs: ids)
            summary.lists.append("\(name) (\(ids.count))")
        }

        // 2. Do-not-send list.
        let dns = folder.appendingPathComponent("do_not_send.csv")
        if let text = try? String(contentsOf: dns, encoding: .utf8) {
            let rows = CSV.parse(text)
            let header = rows.first?.map { $0.lowercased() } ?? []
            let phoneCol = header.firstIndex { $0.contains("phone") } ?? 1
            let nameCol = header.firstIndex { $0.contains("first") } ?? 0
            let reasonCol = header.firstIndex { $0.contains("reason") }
            for row in rows.dropFirst() where phoneCol < row.count {
                guard let phone = Phone.normalize(row[phoneCol]) else { continue }
                let id = try store.upsertPerson(first: nameCol < row.count ? row[nameCol] : "", last: "", phone: phone)
                let reason = reasonCol.flatMap { $0 < row.count ? row[$0] : nil } ?? "From old app's do-not-send list"
                try store.setBlocked(personID: id, true, reason: reason)
                summary.blocked += 1
            }
        }

        // 3. Blue/green knowledge.
        let services = folder.appendingPathComponent("contact_services.db")
        if fm.fileExists(atPath: services.path), let db = try? SQLiteDB(path: services.path, readOnly: true),
           let rows = try? db.query("SELECT phone, first_name, service FROM contacts") {
            for r in rows {
                guard let phone = r.string("phone"), let service = r.string("service").flatMap(Service.init(rawValue:)),
                      let person = try store.person(phone: phone) else { continue }
                if person.service == nil { try store.setService(personID: person.id, service); summary.services += 1 }
            }
        }

        // 4. Who already got which event (keeps "no doubles" working across the switch).
        let campaigns = folder.appendingPathComponent("campaigns.json")
        if let data = try? Data(contentsOf: campaigns),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let map = obj["campaigns"] as? [String: Any] {
            for (_, value) in map {
                guard let entry = value as? [String: Any], let name = entry["name"] as? String,
                      let sent = entry["sent"] as? [String: Any] else { continue }
                for (phoneKey, stamp) in sent {
                    guard let t = (stamp as? Double) ?? (stamp as? NSNumber)?.doubleValue else { continue }
                    try store.recordEvent(name, phone: phoneKey, at: Date(timeIntervalSince1970: t))
                    summary.history += 1
                }
            }
        }
        store.setMeta("legacy_imported_at", String(Date().timeIntervalSince1970))
        return summary
    }
}
