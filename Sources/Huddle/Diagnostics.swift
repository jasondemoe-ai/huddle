import Contacts
import Foundation
import HuddleCore

/// Developer aid: `HUDDLE_DIAG_FILE=/path.tsv` writes a read-only report about recent outgoing texts
/// (one line per person) so delivery problems can be analysed, then quits.
enum Diagnostics {
    static func runIfRequested() -> Bool {
        if let out = ProcessInfo.processInfo.environment["HUDDLE_DIAG_RCS_FILE"] {
            // Read-only: how RCS conversations look in chat.db and to AppleScript. Phone digits are masked.
            var lines: [String] = []
            if let db = try? SQLiteDB(path: MessagesDB.defaultPath, readOnly: true) {
                let rows = (try? db.query("SELECT service_name AS s, substr(guid,1,instr(guid,';-;')+2) AS prefix, COUNT(*) AS n FROM chat WHERE style = 45 GROUP BY 1,2")) ?? []
                for r in rows { lines.append("chat.db: service=\(r.string("s") ?? "") guidPrefix=\(r.string("prefix") ?? "") count=\(r.int("n") ?? 0)") }
            }
            let script = """
            tell application "Messages"
                set out to ""
                repeat with a in accounts
                    try
                        set out to out & "account: " & ((service type of a) as text) & " enabled=" & ((enabled of a) as text) & linefeed
                    end try
                end repeat
                set ids to id of every chat
                set rcsCount to 0
                set smsCount to 0
                set sample to ""
                repeat with i in ids
                    set s to i as text
                    if s starts with "RCS" then
                        set rcsCount to rcsCount + 1
                        if sample is "" then set sample to (text 1 thru 6 of s)
                    end if
                    if s starts with "SMS" then set smsCount to smsCount + 1
                end repeat
                return out & "applescript chats: RCS=" & rcsCount & " SMS=" & smsCount & " total=" & (count of ids) & " sampleRCSprefix=" & sample
            end tell
            """
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            p.arguments = ["-e", script]
            let pipe = Pipe(), err = Pipe()
            p.standardOutput = pipe; p.standardError = err
            try? p.run(); p.waitUntilExit()
            lines.append(String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? "")
            lines.append("stderr: " + (String(data: err.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""))
            try? lines.joined(separator: "\n").write(toFile: out, atomically: true, encoding: .utf8)
            return true
        }
        // HUDDLE_DIAG_NAMES_IN: lines "First|Last|+1..."; HUDDLE_DIAG_NAMES_APPLY=1 to change Contacts (else dry run).
        if let out = ProcessInfo.processInfo.environment["HUDDLE_DIAG_NAMES_FILE"],
           let input = ProcessInfo.processInfo.environment["HUDDLE_DIAG_NAMES_IN"],
           let text = try? String(contentsOfFile: input, encoding: .utf8) {
            let apply = ProcessInfo.processInfo.environment["HUDDLE_DIAG_NAMES_APPLY"] == "1"
            var lines: [String] = []
            do {
                let sync = ContactsSync()
                let group = try sync.ensureGroup(named: AppSettings.contactsGroup)
                for line in text.split(separator: "\n") {
                    let p = line.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
                    guard p.count >= 3 else { continue }
                    do {
                        let r = try sync.ensureNamed(first: p[0], last: p[1], phone: p[2], group: group, apply: apply)
                        lines.append("\(r)\t\(p[0]) \(p[1])\t\(p[2])")
                    } catch {
                        let ns = error as NSError
                        lines.append("ERROR \(ns.code)\t\(p[0]) \(p[1])\t\(p[2])\t\(ns.localizedDescription)")
                    }
                }
            } catch { lines.append("ERROR \(error.localizedDescription)") }
            try? lines.joined(separator: "\n").write(toFile: out, atomically: true, encoding: .utf8)
            return true
        }
        if let out = ProcessInfo.processInfo.environment["HUDDLE_DIAG_ADD_FILE"],
           let spec = ProcessInfo.processInfo.environment["HUDDLE_DIAG_ADD"] {   // "First|Last|+1..."
            let parts = spec.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
            var result = ""
            do {
                let sync = ContactsSync()
                let group = try sync.ensureGroup(named: AppSettings.contactsGroup)
                let r = try sync.upsert(first: parts[0], last: parts[1], phone: parts[2], group: group)
                result = "ok outcome=\(r.outcome) id=\(r.identifier)"
            } catch {
                let ns = error as NSError
                result = "ERROR \(ns.domain) \(ns.code): \(ns.localizedDescription) \(ns.userInfo)"
            }
            try? result.write(toFile: out, atomically: true, encoding: .utf8)
            return true
        }
        if let out = ProcessInfo.processInfo.environment["HUDDLE_DIAG_CONTACTS_FILE"],
           let phones = ProcessInfo.processInfo.environment["HUDDLE_DIAG_PHONES"] {
            contactsReport(phones: phones.split(separator: ",").map(String.init), out: out)
            return true
        }
        guard let out = ProcessInfo.processInfo.environment["HUDDLE_DIAG_FILE"] else { return false }
        var lines = ["phone\tlast_service\tlast_error\tlast_delivered\tlast_sent_at\tthread_services\trcs_msgs_ever\treplies_after\treply_services\tchat_service\ttext"]
        do {
            let db = try SQLiteDB(path: MessagesDB.defaultPath, readOnly: true)
            let since = Calendar.current.startOfDay(for: Date()).addingTimeInterval(-86400 * 6)
            let raw = Int64((since.timeIntervalSince1970 - 978_307_200) * 1e9)
            let latest = try db.query("""
                SELECT h.id AS handle, m.ROWID AS rowid, m.service AS service, m.error AS error, m.is_delivered AS delivered,
                       m.date AS date, substr(coalesce(m.text,''),1,40) AS text
                FROM message m JOIN handle h ON h.ROWID = m.handle_id
                WHERE m.is_from_me = 1 AND m.date >= ? AND m.handle_id != 0
                ORDER BY m.date DESC
                """, [raw])
            var seen = Set<String>()
            for r in latest {
                let handle = r.string("handle") ?? ""
                let key = Phone.key(handle)
                guard key.count == 10, seen.insert(key).inserted else { continue }
                let variants = Phone.variants(handle)
                let ph = Array(repeating: "?", count: variants.count).joined(separator: ",")
                let services = try db.query("""
                    SELECT m.service AS s, COUNT(*) AS n FROM message m JOIN handle h ON h.ROWID = m.handle_id
                    WHERE h.id IN (\(ph)) GROUP BY m.service
                    """, variants).map { "\($0.string("s") ?? "?")=\($0.int("n") ?? 0)" }.joined(separator: ",")
                let rcs = try db.query("""
                    SELECT COUNT(*) AS n FROM message m JOIN handle h ON h.ROWID = m.handle_id
                    WHERE h.id IN (\(ph)) AND m.service = 'RCS'
                    """, variants).first?.int("n") ?? 0
                let replies = try db.query("""
                    SELECT m.service AS s FROM message m JOIN handle h ON h.ROWID = m.handle_id
                    WHERE h.id IN (\(ph)) AND m.is_from_me = 0 AND m.date > ?
                    """, variants + [r.int("date") ?? 0])
                let chatService = try db.query("SELECT service_name AS s FROM chat WHERE chat_identifier IN (\(ph)) ORDER BY ROWID DESC LIMIT 1", variants)
                    .first?.string("s") ?? ""
                let sentAt = Date(timeIntervalSince1970: Double(r.int("date") ?? 0) / 1e9 + 978_307_200)
                lines.append([Phone.pretty(handle), r.string("service") ?? "", String(r.int("error") ?? 0),
                              String(r.int("delivered") ?? 0), sentAt.formatted(date: .abbreviated, time: .shortened),
                              services, String(rcs), String(replies.count),
                              Set(replies.compactMap { $0.string("s") }).sorted().joined(separator: ","), chatService,
                              (r.string("text") ?? "").replacingOccurrences(of: "\t", with: " ").replacingOccurrences(of: "\n", with: " ")]
                    .joined(separator: "\t"))
            }
        } catch {
            lines.append("ERROR\t\(error.localizedDescription)")
        }
        try? lines.joined(separator: "\n").write(toFile: out, atomically: true, encoding: .utf8)
        return true
    }
}

extension Diagnostics {
    /// Read-only: which contacts hold these numbers, under what names, in which groups.
    static func contactsReport(phones: [String], out: String) {
        var lines: [String] = ["authorized=\(ContactsSync.isAuthorized)"]
        let store = CNContactStore()
        let keys: [CNKeyDescriptor] = [CNContactIdentifierKey, CNContactGivenNameKey, CNContactFamilyNameKey,
                                       CNContactOrganizationNameKey, CNContactPhoneNumbersKey].map { $0 as CNKeyDescriptor }
        let groups = (try? store.groups(matching: nil)) ?? []
        var groupMembers: [String: Set<String>] = [:]
        for g in groups {
            let ids = (try? store.unifiedContacts(matching: CNContact.predicateForContactsInGroup(withIdentifier: g.identifier),
                                                 keysToFetch: [CNContactIdentifierKey as CNKeyDescriptor]).map(\.identifier)) ?? []
            groupMembers[g.name] = Set(ids)
        }
        lines.append("groups=" + groups.map { "\($0.name)(\(groupMembers[$0.name]?.count ?? 0))" }.joined(separator: ", "))
        for g in groups where g.name == AppSettings.contactsGroup {
            let box = (try? store.containers(matching: CNContainer.predicateForContainerOfGroup(withIdentifier: g.identifier)))?.first
            lines.append("group '\(g.name)' container=\(box?.name ?? "?")/type\(box?.type.rawValue ?? -1)")
        }
        let containers = (try? store.containers(matching: nil)) ?? []
        lines.append("containers=" + containers.map { "\($0.name)/type\($0.type.rawValue)" }.joined(separator: ", ")
                     + " default=\(store.defaultContainerIdentifier())")
        for phone in phones {
            let key = Phone.key(phone)
            do {
                let matches = try store.unifiedContacts(matching: CNContact.predicateForContacts(matching: CNPhoneNumber(stringValue: phone)), keysToFetch: keys)
                if matches.isEmpty { lines.append("\(Phone.pretty(phone)): NO CONTACT") }
                for c in matches {
                    let exact = c.phoneNumbers.contains { Phone.key($0.value.stringValue) == key }
                    let inGroups = groupMembers.filter { $0.value.contains(c.identifier) }.map(\.key).sorted()
                    let box = (try? store.containers(matching: CNContainer.predicateForContainerOfContact(withIdentifier: c.identifier)))?.first
                    lines.append("   container=\(box?.name ?? "?")/type\(box?.type.rawValue ?? -1)")
                    lines.append("\(Phone.pretty(phone)): '\(c.givenName)' '\(c.familyName)' org='\(c.organizationName)' exact=\(exact) groups=\(inGroups) phones=\(c.phoneNumbers.map { $0.value.stringValue })")
                }
            } catch {
                lines.append("\(Phone.pretty(phone)): ERROR \(error.localizedDescription)")
            }
        }
        try? lines.joined(separator: "\n").write(toFile: out, atomically: true, encoding: .utf8)
    }
}
