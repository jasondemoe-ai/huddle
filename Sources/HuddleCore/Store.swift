import Foundation

public struct Person: Identifiable, Hashable {
    public var id: Int64
    public var firstName: String
    public var lastName: String
    public var phone: String
    public var service: Service?
    public var blocked: Bool
    public var blockedReason: String
    public var notes: String
    public var contactID: String?
    public var lastTextedAt: Date?

    public var displayName: String {
        let full = [firstName, lastName].filter { !$0.isEmpty }.joined(separator: " ")
        return full.isEmpty ? Phone.pretty(phone) : full
    }

    /// First year written in their notes, e.g. 1998 from "Past state officer 1998-1999".
    public var yearServed: Int? { Self.firstYear(in: notes) }

    /// The year as written in their notes, e.g. "1998-1999" (or just "1998").
    public var yearServedLabel: String? {
        notes.range(of: #"(?<!\d)(19|20)\d{2}(\s*[-–]\s*(19|20)\d{2})?(?!\d)"#, options: .regularExpression).map { String(notes[$0]) }
    }

    public static func firstYear(in text: String) -> Int? {
        guard let r = text.range(of: #"(?<!\d)(19|20)\d{2}(?!\d)"#, options: .regularExpression) else { return nil }
        return Int(text[r])
    }
}

public struct PersonList: Identifiable, Hashable {
    public var id: Int64
    public var name: String
    public var memberIDs: Set<Int64>
    /// A personal list (friends, family): left out of "Everyone" and never added to the men's Contacts group.
    public var personal: Bool = false
}

public enum CampaignStatus: String {
    case scheduled, running, paused, done, stopped
}

public struct Campaign: Identifiable, Hashable {
    public var id: Int64
    public var name: String
    public var createdAt: Date
    public var scheduledAt: Date?
    public var startedAt: Date?
    public var finishedAt: Date?
    public var status: CampaignStatus
    public var versions: [String]
    public var practice: Bool
    public var addToContacts: Bool
    public var pacing: String
}

public struct SendItem: Identifiable, Hashable {
    public var id: Int64
    public var campaignID: Int64
    public var personID: Int64
    public var firstName: String
    public var phone: String
    public var body: String
    public var status: SendStatus
    public var service: Service
    public var tries: Int
    public var totalTries: Int
    public var firstSentAt: Date?
    public var lastSentAt: Date?
    public var chatRowID: Int64?
    public var lastError: String
    public var nextActionAt: Date?
    public var note: String
    public var updatedAt: Date
}

/// Huddle's own data: people, lists, sends. Lives in ~/Library/Application Support/Huddle.
public final class Store {
    public let db: SQLiteDB
    public let folder: URL

    /// Once a day: a full copy in Backups/huddle-YYYY-MM-DD.sqlite, keeping the newest `keep`.
    /// Returns the new file, or nil if today's already exists.
    @discardableResult
    public func dailyBackup(keep: Int = 14, now: Date = Date()) throws -> URL? {
        let dir = folder.appendingPathComponent("Backups", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; f.locale = Locale(identifier: "en_US_POSIX")
        let target = dir.appendingPathComponent("huddle-\(f.string(from: now)).sqlite")
        guard !FileManager.default.fileExists(atPath: target.path) else { return nil }
        try db.execute("VACUUM INTO ?", [target.path])
        let old = try FileManager.default.contentsOfDirectory(atPath: dir.path)
            .filter { $0.hasPrefix("huddle-") && $0.hasSuffix(".sqlite") }.sorted(by: >)
        for name in old.dropFirst(keep) { try? FileManager.default.removeItem(at: dir.appendingPathComponent(name)) }
        return target
    }

    public static func defaultFolder() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("Huddle", isDirectory: true)
    }

    public init(folder: URL = Store.defaultFolder()) throws {
        self.folder = folder
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        db = try SQLiteDB(path: folder.appendingPathComponent("huddle.sqlite").path)
        try migrate()
    }

    func migrate() throws {
        try db.execute("""
        PRAGMA journal_mode = WAL;
        CREATE TABLE IF NOT EXISTS people (
            id INTEGER PRIMARY KEY, first_name TEXT NOT NULL DEFAULT '', last_name TEXT NOT NULL DEFAULT '',
            phone TEXT NOT NULL UNIQUE, service TEXT, blocked INTEGER NOT NULL DEFAULT 0,
            blocked_reason TEXT NOT NULL DEFAULT '', notes TEXT NOT NULL DEFAULT '', contact_id TEXT,
            last_texted_at REAL, created_at REAL NOT NULL, updated_at REAL NOT NULL);
        CREATE TABLE IF NOT EXISTS lists (id INTEGER PRIMARY KEY, name TEXT NOT NULL UNIQUE, created_at REAL NOT NULL);
        CREATE TABLE IF NOT EXISTS list_members (list_id INTEGER NOT NULL, person_id INTEGER NOT NULL,
            PRIMARY KEY (list_id, person_id));
        CREATE TABLE IF NOT EXISTS campaigns (
            id INTEGER PRIMARY KEY, name TEXT NOT NULL, created_at REAL NOT NULL, scheduled_at REAL,
            started_at REAL, finished_at REAL, status TEXT NOT NULL, versions TEXT NOT NULL,
            practice INTEGER NOT NULL DEFAULT 0, add_to_contacts INTEGER NOT NULL DEFAULT 1, pacing TEXT NOT NULL);
        CREATE TABLE IF NOT EXISTS sends (
            id INTEGER PRIMARY KEY, campaign_id INTEGER NOT NULL, person_id INTEGER NOT NULL,
            first_name TEXT NOT NULL, phone TEXT NOT NULL, body TEXT NOT NULL, status TEXT NOT NULL,
            service TEXT NOT NULL, tries INTEGER NOT NULL DEFAULT 0, total_tries INTEGER NOT NULL DEFAULT 0,
            first_sent_at REAL, last_sent_at REAL, chat_rowid INTEGER, last_error TEXT NOT NULL DEFAULT '',
            next_action_at REAL, note TEXT NOT NULL DEFAULT '', updated_at REAL NOT NULL);
        CREATE INDEX IF NOT EXISTS sends_campaign ON sends(campaign_id);
        CREATE TABLE IF NOT EXISTS event_history (event_key TEXT NOT NULL, phone_key TEXT NOT NULL, sent_at REAL NOT NULL,
            PRIMARY KEY (event_key, phone_key));
        CREATE TABLE IF NOT EXISTS meta (key TEXT PRIMARY KEY, value TEXT);
        CREATE TABLE IF NOT EXISTS confirmed_texts (chat_rowid INTEGER PRIMARY KEY, phone TEXT NOT NULL, confirmed_at REAL NOT NULL);
        """)
        let listCols = try db.query("PRAGMA table_info(lists)").compactMap { $0.string("name") }
        if !listCols.contains("personal") { try db.execute("ALTER TABLE lists ADD COLUMN personal INTEGER NOT NULL DEFAULT 0") }
    }

    // MARK: meta

    public func meta(_ key: String) -> String? { try? db.query("SELECT value FROM meta WHERE key = ?", [key]).first?.string("value") }
    public func setMeta(_ key: String, _ value: String?) {
        try? db.execute("INSERT INTO meta(key, value) VALUES(?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value", [key, value])
    }

    // MARK: people

    static func person(_ r: Row) -> Person {
        Person(id: r.int("id") ?? 0, firstName: r.string("first_name") ?? "", lastName: r.string("last_name") ?? "",
               phone: r.string("phone") ?? "", service: r.string("service").flatMap(Service.init(rawValue:)),
               blocked: r.bool("blocked"), blockedReason: r.string("blocked_reason") ?? "", notes: r.string("notes") ?? "",
               contactID: r.string("contact_id"), lastTextedAt: r.date("last_texted_at"))
    }

    public func people() throws -> [Person] {
        try db.query("SELECT * FROM people ORDER BY first_name COLLATE NOCASE, last_name COLLATE NOCASE").map(Self.person)
    }

    public func person(id: Int64) throws -> Person? {
        try db.query("SELECT * FROM people WHERE id = ?", [id]).first.map(Self.person)
    }

    public func person(phone: String) throws -> Person? {
        guard let e164 = Phone.normalize(phone) else { return nil }
        return try db.query("SELECT * FROM people WHERE phone = ?", [e164]).first.map(Self.person)
    }

    /// Adds a person, or fills in a missing name on someone already saved. Returns their id.
    @discardableResult
    public func upsertPerson(first: String, last: String, phone: String, service: Service? = nil) throws -> Int64 {
        guard let e164 = Phone.normalize(phone) else { throw SQLiteError.step("\(phone) isn't a valid phone number") }
        let now = Date()
        if let existing = try person(phone: e164) {
            try db.execute("""
                UPDATE people SET first_name = CASE WHEN first_name = '' THEN ? ELSE first_name END,
                  last_name = CASE WHEN last_name = '' THEN ? ELSE last_name END,
                  service = COALESCE(service, ?), updated_at = ? WHERE id = ?
                """, [first, last, service?.rawValue, now, existing.id])
            return existing.id
        }
        try db.execute("INSERT INTO people(first_name, last_name, phone, service, created_at, updated_at) VALUES(?,?,?,?,?,?)",
                       [first, last, e164, service?.rawValue, now, now])
        return db.lastInsertID
    }

    public func savePerson(_ p: Person) throws {
        guard let e164 = Phone.normalize(p.phone) else { throw SQLiteError.step("\(p.phone) isn't a valid phone number") }
        try db.execute("""
            UPDATE people SET first_name=?, last_name=?, phone=?, blocked=?, blocked_reason=?, notes=?, updated_at=? WHERE id=?
            """, [p.firstName, p.lastName, e164, p.blocked, p.blockedReason, p.notes, Date(), p.id])
    }

    public func deletePerson(id: Int64) throws {
        try db.execute("DELETE FROM list_members WHERE person_id = ?", [id])
        try db.execute("DELETE FROM people WHERE id = ?", [id])
    }

    public func setService(personID: Int64, _ service: Service) throws {
        try db.execute("UPDATE people SET service = ?, updated_at = ? WHERE id = ?", [service.rawValue, Date(), personID])
    }

    public func setBlocked(personID: Int64, _ blocked: Bool, reason: String) throws {
        try db.execute("UPDATE people SET blocked = ?, blocked_reason = ?, updated_at = ? WHERE id = ?", [blocked, reason, Date(), personID])
    }

    public func setContactID(personID: Int64, _ id: String) throws {
        try db.execute("UPDATE people SET contact_id = ? WHERE id = ?", [id, personID])
    }

    public func markTexted(personID: Int64, at date: Date) throws {
        try db.execute("UPDATE people SET last_texted_at = ? WHERE id = ?", [date, personID])
    }

    // MARK: texts you confirmed on your iPhone

    /// Messages rows the Mac marked Not Delivered that you checked on your iPhone and found delivered.
    public func confirmDelivered(_ texts: [(rowID: Int64, phone: String)]) throws {
        try db.transaction {
            for t in texts {
                try db.execute("INSERT OR REPLACE INTO confirmed_texts(chat_rowid, phone, confirmed_at) VALUES(?,?,?)", [t.rowID, t.phone, Date()])
            }
        }
    }

    public func confirmedRowIDs() throws -> Set<Int64> {
        Set(try db.query("SELECT chat_rowid FROM confirmed_texts").compactMap { $0.int("chat_rowid") })
    }

    public func clearConfirmed() throws { try db.execute("DELETE FROM confirmed_texts") }

    // MARK: lists

    public func lists() throws -> [PersonList] {
        let lists = try db.query("SELECT * FROM lists ORDER BY name COLLATE NOCASE")
        let members = try db.query("SELECT * FROM list_members")
        var map: [Int64: Set<Int64>] = [:]
        for m in members { map[m.int("list_id") ?? 0, default: []].insert(m.int("person_id") ?? 0) }
        return lists.map { r in
            let id = r.int("id") ?? 0
            return PersonList(id: id, name: r.string("name") ?? "", memberIDs: map[id] ?? [], personal: r.bool("personal"))
        }
    }

    @discardableResult
    public func createList(name: String, personal: Bool = false) throws -> Int64 {
        let clean = name.trimmingCharacters(in: .whitespaces)
        if let existing = try db.query("SELECT id FROM lists WHERE name = ? COLLATE NOCASE", [clean]).first?.int("id") { return existing }
        try db.execute("INSERT INTO lists(name, created_at, personal) VALUES(?, ?, ?)", [clean, Date(), personal ? 1 : 0])
        return db.lastInsertID
    }

    /// People who are only on personal lists (friends, family) — not part of the men's group.
    public func personalOnlyIDs() throws -> Set<Int64> {
        Set(try db.query("""
            SELECT DISTINCT lm.person_id AS id FROM list_members lm JOIN lists l ON l.id = lm.list_id WHERE l.personal = 1
              AND lm.person_id NOT IN (SELECT lm2.person_id FROM list_members lm2 JOIN lists l2 ON l2.id = lm2.list_id WHERE l2.personal = 0)
            """).compactMap { $0.int("id") })
    }

    public func renameList(id: Int64, to name: String) throws {
        try db.execute("UPDATE lists SET name = ? WHERE id = ?", [name.trimmingCharacters(in: .whitespaces), id])
    }

    public func deleteList(id: Int64) throws {
        try db.execute("DELETE FROM list_members WHERE list_id = ?", [id])
        try db.execute("DELETE FROM lists WHERE id = ?", [id])
    }

    public func addToList(listID: Int64, personIDs: [Int64]) throws {
        try db.transaction {
            for p in personIDs { try db.execute("INSERT OR IGNORE INTO list_members(list_id, person_id) VALUES(?, ?)", [listID, p]) }
        }
    }

    public func removeFromList(listID: Int64, personIDs: [Int64]) throws {
        for p in personIDs { try db.execute("DELETE FROM list_members WHERE list_id = ? AND person_id = ?", [listID, p]) }
    }

    // MARK: event history (no doubles)

    public static func eventKey(_ name: String) -> String {
        name.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }.joined(separator: "-")
    }

    public func recordEvent(_ name: String, phone: String, at date: Date = Date()) throws {
        let key = Self.eventKey(name)
        guard !key.isEmpty else { return }
        try db.execute("INSERT INTO event_history(event_key, phone_key, sent_at) VALUES(?,?,?) ON CONFLICT DO UPDATE SET sent_at = excluded.sent_at",
                       [key, Phone.key(phone), date])
    }

    /// Phones (last-10-digit keys) that already got this event in the last `days` days.
    public func alreadyGot(event name: String, withinDays days: Int = 14) throws -> Set<String> {
        let key = Self.eventKey(name)
        guard !key.isEmpty else { return [] }
        let since = Date().addingTimeInterval(-Double(days) * 86400)
        return Set(try db.query("SELECT phone_key FROM event_history WHERE event_key = ? AND sent_at >= ?", [key, since])
            .compactMap { $0.string("phone_key") })
    }

    /// Phones (last-10-digit keys) that got any reminder at or after `since`, whatever it was called.
    public func textedSince(_ since: Date) throws -> Set<String> {
        Set(try db.query("SELECT DISTINCT phone_key FROM event_history WHERE sent_at >= ?", [since]).compactMap { $0.string("phone_key") })
    }

    // MARK: campaigns

    static func campaign(_ r: Row) -> Campaign {
        let versions = (try? JSONDecoder().decode([String].self, from: Data((r.string("versions") ?? "[]").utf8))) ?? []
        return Campaign(id: r.int("id") ?? 0, name: r.string("name") ?? "", createdAt: r.date("created_at") ?? Date(),
                        scheduledAt: r.date("scheduled_at"), startedAt: r.date("started_at"), finishedAt: r.date("finished_at"),
                        status: CampaignStatus(rawValue: r.string("status") ?? "") ?? .done, versions: versions,
                        practice: r.bool("practice"), addToContacts: r.bool("add_to_contacts"), pacing: r.string("pacing") ?? "Normal")
    }

    public func campaigns() throws -> [Campaign] {
        try db.query("SELECT * FROM campaigns ORDER BY created_at DESC").map(Self.campaign)
    }

    public func campaign(id: Int64) throws -> Campaign? {
        try db.query("SELECT * FROM campaigns WHERE id = ?", [id]).first.map(Self.campaign)
    }

    public struct NewSend {
        public var person: Person
        public var body: String
        public var service: Service
        public init(person: Person, body: String, service: Service) { self.person = person; self.body = body; self.service = service }
    }

    public func createCampaign(name: String, versions: [String], sends: [NewSend], scheduledAt: Date?,
                               practice: Bool, addToContacts: Bool, pacing: String) throws -> Int64 {
        var id: Int64 = 0
        try db.transaction {
            let json = String(data: try JSONEncoder().encode(versions), encoding: .utf8) ?? "[]"
            let now = Date()
            try db.execute("""
                INSERT INTO campaigns(name, created_at, scheduled_at, status, versions, practice, add_to_contacts, pacing)
                VALUES(?,?,?,?,?,?,?,?)
                """, [name, now, scheduledAt, (scheduledAt.map { $0 > now } ?? false) ? CampaignStatus.scheduled.rawValue : CampaignStatus.running.rawValue,
                      json, practice, addToContacts, pacing])
            id = db.lastInsertID
            for s in sends {
                try db.execute("""
                    INSERT INTO sends(campaign_id, person_id, first_name, phone, body, status, service, updated_at)
                    VALUES(?,?,?,?,?,?,?,?)
                    """, [id, s.person.id, s.person.firstName, s.person.phone, s.body, SendStatus.queued.rawValue, s.service.rawValue, now])
            }
        }
        return id
    }

    public func updateCampaign(_ c: Campaign) throws {
        try db.execute("UPDATE campaigns SET status=?, started_at=?, finished_at=?, scheduled_at=? WHERE id=?",
                       [c.status.rawValue, c.startedAt, c.finishedAt, c.scheduledAt, c.id])
    }

    public func deleteCampaign(id: Int64) throws {
        try db.execute("DELETE FROM sends WHERE campaign_id = ?", [id])
        try db.execute("DELETE FROM campaigns WHERE id = ?", [id])
    }

    // MARK: sends

    static func send(_ r: Row) -> SendItem {
        SendItem(id: r.int("id") ?? 0, campaignID: r.int("campaign_id") ?? 0, personID: r.int("person_id") ?? 0,
                 firstName: r.string("first_name") ?? "", phone: r.string("phone") ?? "", body: r.string("body") ?? "",
                 status: SendStatus(rawValue: r.string("status") ?? "") ?? .queued,
                 service: Service(rawValue: r.string("service") ?? "") ?? .iMessage,
                 tries: Int(r.int("tries") ?? 0), totalTries: Int(r.int("total_tries") ?? 0),
                 firstSentAt: r.date("first_sent_at"), lastSentAt: r.date("last_sent_at"), chatRowID: r.int("chat_rowid"),
                 lastError: r.string("last_error") ?? "", nextActionAt: r.date("next_action_at"), note: r.string("note") ?? "",
                 updatedAt: r.date("updated_at") ?? Date())
    }

    public func sends(campaignID: Int64) throws -> [SendItem] {
        try db.query("SELECT * FROM sends WHERE campaign_id = ? ORDER BY id", [campaignID]).map(Self.send)
    }

    public func saveSend(_ s: SendItem) throws {
        try db.execute("""
            UPDATE sends SET status=?, service=?, tries=?, total_tries=?, first_sent_at=?, last_sent_at=?, chat_rowid=?,
              last_error=?, next_action_at=?, note=?, body=?, updated_at=? WHERE id=?
            """, [s.status.rawValue, s.service.rawValue, s.tries, s.totalTries, s.firstSentAt, s.lastSentAt, s.chatRowID,
                  s.lastError, s.nextActionAt, s.note, s.body, Date(), s.id])
    }

    /// Texts handed to Messages in the last hour (for the hourly cap) across all runs.
    /// When the oldest text counted by `attemptsSince` went out (so you know when the hourly window frees up).
    public func oldestAttemptSince(_ date: Date) throws -> Date? {
        try db.query("""
            SELECT MIN(s.last_sent_at) AS t FROM sends s JOIN campaigns c ON c.id = s.campaign_id
            WHERE s.last_sent_at >= ? AND c.practice = 0 AND s.note != 'Sent from your iPhone'
            """, [date]).first?.date("t")
    }

    public func attemptsSince(_ date: Date) throws -> Int {
        Int(try db.query("""
            SELECT COUNT(*) AS n FROM sends s JOIN campaigns c ON c.id = s.campaign_id
            WHERE s.last_sent_at >= ? AND c.practice = 0 AND s.note != 'Sent from your iPhone'
            """, [date]).first?.int("n") ?? 0)   // the iPhone's own texts don't use up the Mac's hourly allowance
    }

    /// Average gap after blue and after green texts at a pace, from your real (non-practice) sends.
    /// Gaps over 10 minutes (pauses, quiet hours) are ignored. Needs at least 3 of a kind to count.
    public func learnedPace(_ pacing: String) -> LearnedPace {
        let rows = (try? db.query("""
            SELECT s.campaign_id AS c, s.service AS service, s.first_sent_at AS t
            FROM sends s JOIN campaigns c ON c.id = s.campaign_id
            WHERE c.practice = 0 AND c.pacing = ? AND s.first_sent_at IS NOT NULL
            ORDER BY s.campaign_id, s.first_sent_at
            """, [pacing])) ?? []
        var blue: [Double] = [], green: [Double] = []
        var prev: (c: Int64, service: Service, t: Double)?
        for r in rows {
            guard let c = r.int("c"), let t = r.double("t"), let svc = r.string("service").flatMap(Service.init(rawValue:)) else { continue }
            if let p = prev, p.c == c {
                let gap = t - p.t
                if gap > 0, gap < 600 { if p.service.isRelayed { green.append(gap) } else { blue.append(gap) } }
            }
            prev = (c, svc, t)
        }
        func avg(_ a: [Double]) -> Double? { a.count >= 3 ? a.reduce(0, +) / Double(a.count) : nil }
        return LearnedPace(blue: avg(blue), green: avg(green), samples: blue.count + green.count)
    }

    public struct CampaignCounts: Hashable {
        public var total = 0, delivered = 0, sent = 0, retrying = 0, needsAttention = 0, checkPhone = 0, waiting = 0, skipped = 0
        public init() {}
        public var done: Int { delivered + sent + needsAttention + checkPhone + skipped }
        public var succeeded: Int { delivered + sent }
    }

    public func counts(campaignID: Int64) throws -> CampaignCounts {
        var c = CampaignCounts()
        for r in try db.query("SELECT status, COUNT(*) AS n FROM sends WHERE campaign_id = ? GROUP BY status", [campaignID]) {
            let n = Int(r.int("n") ?? 0)
            c.total += n
            switch SendStatus(rawValue: r.string("status") ?? "") {
            case .delivered: c.delivered += n
            case .sent: c.sent += n
            case .retrying: c.retrying += n
            case .needsAttention: c.needsAttention += n
            case .checkPhone: c.checkPhone += n
            case .skipped, .cancelled: c.skipped += n
            default: c.waiting += n
            }
        }
        return c
    }
}
