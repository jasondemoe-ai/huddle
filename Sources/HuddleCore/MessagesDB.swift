import Foundation

/// One row from Messages' own database (~/Library/Messages/chat.db).
public struct ChatMessage: Equatable {
    public let rowID: Int64
    public let text: String
    public let date: Date
    public let isFromMe: Bool
    public let service: Service?
    public let serviceRaw: String
    public let error: Int
    public let isDelivered: Bool
    public let isSent: Bool
    public let handle: String
    public let dateDelivered: Date?

    public init(rowID: Int64, text: String, date: Date, isFromMe: Bool, serviceRaw: String, error: Int,
                isDelivered: Bool, isSent: Bool, handle: String, dateDelivered: Date? = nil) {
        self.rowID = rowID; self.text = text; self.date = date; self.isFromMe = isFromMe
        self.serviceRaw = serviceRaw; self.service = Service(rawValue: serviceRaw); self.error = error
        self.isDelivered = isDelivered; self.isSent = isSent; self.handle = handle; self.dateDelivered = dateDelivered
    }
}

/// Read-only access to Messages history. Needs Full Disk Access for Huddle.
public final class MessagesDB {
    public static let defaultPath = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Messages/chat.db").path
    static let appleEpoch: TimeInterval = 978_307_200

    let path: String

    public init(path: String = MessagesDB.defaultPath) { self.path = path }

    public func canRead() -> Bool {
        guard let db = try? SQLiteDB(path: path, readOnly: true) else { return false }
        return (try? db.query("SELECT ROWID FROM message ORDER BY ROWID DESC LIMIT 1")) != nil
    }

    private func open() throws -> SQLiteDB { try SQLiteDB(path: path, readOnly: true) }

    // Messages stores dates as nanoseconds since 2001 (older macOS: seconds).
    static func toDate(_ raw: Int64?) -> Date? {
        guard let raw, raw != 0 else { return nil }
        let seconds = raw > 1_000_000_000_000 ? Double(raw) / 1e9 : Double(raw)
        return Date(timeIntervalSince1970: seconds + appleEpoch)
    }
    static func toRaw(_ date: Date) -> Int64 { Int64((date.timeIntervalSince1970 - appleEpoch) * 1e9) }

    static let columns = """
        m.ROWID AS rowid, m.text AS text, m.attributedBody AS body, m.date AS date, m.is_from_me AS from_me,
        m.service AS service, m.error AS error, m.is_delivered AS delivered, m.is_sent AS sent,
        m.date_delivered AS date_delivered, h.id AS handle
        """

    static func parse(_ r: Row) -> ChatMessage {
        var text = r.string("text") ?? ""
        if text.isEmpty, let body = r.data("body") { text = Self.textFromAttributedBody(body) ?? "" }
        return ChatMessage(
            rowID: r.int("rowid") ?? 0,
            text: text,
            date: toDate(r.int("date")) ?? .distantPast,
            isFromMe: r.bool("from_me"),
            serviceRaw: r.string("service") ?? "",
            error: Int(r.int("error") ?? 0),
            isDelivered: r.bool("delivered"),
            isSent: r.bool("sent"),
            handle: r.string("handle") ?? "",
            dateDelivered: toDate(r.int("date_delivered"))
        )
    }

    /// Messages on newer macOS keep the text only inside `attributedBody` (an archived NSAttributedString).
    /// Parsed by hand so a malformed blob can never crash the app.
    public static func textFromAttributedBody(_ data: Data) -> String? {
        let bytes = [UInt8](data)
        let marker = Array("NSString".utf8)
        guard bytes.count > marker.count else { return nil }
        var start: Int?
        for i in 0...(bytes.count - marker.count) where bytes[i] == marker[0] {
            if Array(bytes[i..<(i + marker.count)]) == marker { start = i + marker.count; break }
        }
        guard var i = start else { return nil }
        // Skip the class-version bytes up to the '+' that introduces the string.
        let limit = min(bytes.count, i + 12)
        while i < limit, bytes[i] != 0x2B { i += 1 }
        guard i < limit else { return nil }
        i += 1
        guard i < bytes.count else { return nil }
        var length = Int(bytes[i]); i += 1
        if length == 0x81 {
            guard i + 1 < bytes.count else { return nil }
            length = Int(bytes[i]) | (Int(bytes[i + 1]) << 8); i += 2
        } else if length == 0x82 {
            guard i + 3 < bytes.count else { return nil }
            length = Int(bytes[i]) | (Int(bytes[i + 1]) << 8) | (Int(bytes[i + 2]) << 16) | (Int(bytes[i + 3]) << 24); i += 4
        }
        guard length > 0, i + length <= bytes.count else { return nil }
        return String(decoding: bytes[i..<(i + length)], as: UTF8.self)
    }

    private func handleClause(_ handles: [String]) -> (String, [Any?]) {
        let ph = Array(repeating: "?", count: handles.count).joined(separator: ",")
        let sql = """
            (m.handle_id IN (SELECT ROWID FROM handle WHERE id IN (\(ph)))
             OR m.ROWID IN (SELECT cmj.message_id FROM chat_message_join cmj
                            JOIN chat c ON c.ROWID = cmj.chat_id
                            WHERE c.chat_identifier IN (\(ph)) AND c.style = 45))
            """
        return (sql, handles + handles)
    }

    /// Outgoing messages to this person since a moment in time, newest first.
    public func outgoing(to phone: String, since: Date, limit: Int = 25) throws -> [ChatMessage] {
        let handles = Phone.variants(phone)
        guard !handles.isEmpty else { return [] }
        let (clause, params) = handleClause(handles)
        let rows = try open().query("""
            SELECT \(Self.columns) FROM message m LEFT JOIN handle h ON h.ROWID = m.handle_id
            WHERE m.is_from_me = 1 AND m.date >= ? AND \(clause)
            ORDER BY m.date DESC LIMIT \(limit)
            """, [Self.toRaw(since)] + params)
        return rows.map(Self.parse)
    }

    public func message(rowID: Int64) throws -> ChatMessage? {
        try open().query("""
            SELECT \(Self.columns) FROM message m LEFT JOIN handle h ON h.ROWID = m.handle_id WHERE m.ROWID = ?
            """, [rowID]).first.map(Self.parse)
    }

    /// Several rows at once (used by the delivery watcher every few seconds).
    public func messages(rowIDs: [Int64]) throws -> [Int64: ChatMessage] {
        guard !rowIDs.isEmpty else { return [:] }
        let ph = Array(repeating: "?", count: rowIDs.count).joined(separator: ",")
        let rows = try open().query("""
            SELECT \(Self.columns) FROM message m LEFT JOIN handle h ON h.ROWID = m.handle_id WHERE m.ROWID IN (\(ph))
            """, rowIDs.map { $0 as Any? })
        var out: [Int64: ChatMessage] = [:]
        for r in rows { let m = Self.parse(r); out[m.rowID] = m }
        return out
    }

    /// Replies from this person since a moment in time, oldest first.
    public func incoming(from phone: String, since: Date, limit: Int = 30) throws -> [ChatMessage] {
        let handles = Phone.variants(phone)
        guard !handles.isEmpty else { return [] }
        let (clause, params) = handleClause(handles)
        let rows = try open().query("""
            SELECT \(Self.columns) FROM message m LEFT JOIN handle h ON h.ROWID = m.handle_id
            WHERE m.is_from_me = 0 AND m.date >= ? AND \(clause)
            ORDER BY m.date ASC LIMIT \(limit)
            """, [Self.toRaw(since)] + params)
        return rows.map(Self.parse)
    }

    /// All incoming one-to-one texts after a row id (for spotting STOP replies).
    public func incoming(afterRowID: Int64, limit: Int = 500) throws -> [ChatMessage] {
        try open().query("""
            SELECT \(Self.columns) FROM message m LEFT JOIN handle h ON h.ROWID = m.handle_id
            WHERE m.is_from_me = 0 AND m.ROWID > ? AND m.handle_id != 0
            ORDER BY m.ROWID ASC LIMIT \(limit)
            """, [afterRowID]).map(Self.parse)
    }

    public func maxRowID() throws -> Int64 {
        try open().query("SELECT MAX(ROWID) AS m FROM message").first?.int("m") ?? 0
    }

    /// The service that last worked when texting this person (blue/green/RCS), from your Messages history.
    public func lastWorkingService(for phone: String) throws -> Service? {
        let handles = Phone.variants(phone)
        guard !handles.isEmpty else { return nil }
        let (clause, params) = handleClause(handles)
        let rows = try open().query("""
            SELECT m.service AS service, m.is_delivered AS delivered, m.is_from_me AS from_me, m.error AS error
            FROM message m WHERE \(clause) AND m.service IN ('iMessage','SMS','RCS')
            ORDER BY m.date DESC LIMIT 40
            """, params)
        // Prefer: a recent delivered/received message; otherwise any message without an error.
        if let r = rows.first(where: { ($0.bool("delivered") || !$0.bool("from_me")) && ($0.int("error") ?? 0) == 0 }) {
            return r.string("service").flatMap(Service.init(rawValue:))
        }
        return rows.first(where: { ($0.int("error") ?? 0) == 0 })?.string("service").flatMap(Service.init(rawValue:))
    }
}

/// A person whose most recent text from you is still "Not Delivered".
public struct FailedText: Identifiable, Hashable {
    public var id: Int64 { rowID }
    public let rowID: Int64
    public let phone: String
    public let text: String
    public let date: Date
    public let service: Service?
    public let error: Int
    /// How many failed copies of this text there are (each Try Again that failed again adds one).
    public let failedCopies: Int
    /// Messages marked it sent before flagging it. On Nov 24 2026 every one of these had really gone through
    /// (the Mac just lost the delivery receipt), while the never-sent ones truly hadn't.
    public let wasSent: Bool
}

extension MessagesDB {
    /// Scans your Messages history for people whose latest text from you is stuck on Not Delivered.
    /// Skips anyone who has a delivered/sent copy of that same text, so nobody is texted twice.
    public func failedOutgoing(since: Date, limit: Int = 4000) throws -> [FailedText] {
        let rows = try SQLiteDB(path: path, readOnly: true).query("""
            SELECT \(Self.columns) FROM message m JOIN handle h ON h.ROWID = m.handle_id
            WHERE m.date >= ? AND m.handle_id != 0
            ORDER BY m.date DESC LIMIT \(limit)
            """, [Self.toRaw(since)]).map(Self.parse)
        return Self.findFailures(in: rows)
    }

    /// The service of this person's 1-to-1 conversation (iMessage, SMS or RCS), from the chat holding the newest message.
    /// When macOS has upgraded an Android friend's conversation to RCS, sending plain SMS into it fails far more often.
    public func conversationService(for phone: String) throws -> Service? {
        let handles = Phone.variants(phone)
        guard !handles.isEmpty else { return nil }
        let ph = Array(repeating: "?", count: handles.count).joined(separator: ",")
        return try open().query("""
            SELECT c.service_name AS s FROM chat c JOIN chat_message_join cmj ON cmj.chat_id = c.ROWID
            WHERE c.chat_identifier IN (\(ph)) AND c.style = 45
            ORDER BY cmj.message_date DESC LIMIT 1
            """, handles).first?.string("s").flatMap(Service.init(rawValue:))
    }

    /// Did this person text you after a moment? If so, they got your text, whatever Messages says.
    public func repliedSince(_ phone: String, since: Date) throws -> Bool {
        try !incoming(from: phone, since: since, limit: 1).isEmpty
    }

    /// `rows` newest first, both directions. Pure so it can be tested.
    public static func findFailures(in rows: [ChatMessage]) -> [FailedText] {
        var byPerson: [String: [ChatMessage]] = [:]
        var order: [String] = []
        for r in rows {
            let key = Phone.key(r.handle)
            guard key.count == 10 || r.handle.hasPrefix("+") else { continue }   // skip emails / short codes
            if byPerson[key] == nil { order.append(key) }
            byPerson[key, default: []].append(r)
        }
        var out: [FailedText] = []
        for key in order {
            guard let all = byPerson[key] else { continue }
            let msgs = all.filter(\.isFromMe)
            guard let latest = msgs.first, latest.error != 0 else { continue }
            let text = latest.text
            let sameText = msgs.filter { text.isEmpty ? $0.rowID == latest.rowID : TextMatch.matches(sent: text, stored: $0.text) }
            if sameText.contains(where: { $0.error == 0 }) { continue }   // a copy went through
            // They texted back after it → they got it, even if this Mac never heard back (seen with RCS threads).
            let firstTry = sameText.map(\.date).min() ?? latest.date
            if all.contains(where: { !$0.isFromMe && $0.date > firstTry }) { continue }
            out.append(FailedText(rowID: latest.rowID, phone: Phone.normalize(latest.handle) ?? latest.handle, text: text,
                                  date: latest.date, service: latest.service, error: latest.error,
                                  failedCopies: sameText.filter { $0.error != 0 }.count, wasSent: latest.isSent))
        }
        return out
    }
}

public enum TextMatch {
    /// Compare what we sent with what Messages stored, ignoring quote style, spacing and case.
    public static func normalize(_ s: String) -> String {
        SMSText.straighten(s).lowercased().split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }

    public static func matches(sent: String, stored: String) -> Bool {
        let a = normalize(sent), b = normalize(stored)
        guard !a.isEmpty, !b.isEmpty else { return false }
        if a == b { return true }
        let prefix = min(48, a.count)
        return prefix >= 16 && b.hasPrefix(String(a.prefix(prefix)))
    }
}


/// How often someone has written to you one-on-one (tapbacks and group chats don't count).
public struct ReplyStat: Equatable {
    public var count: Int
    public var last: Date
    public init(count: Int, last: Date) { self.count = count; self.last = last }
}

/// Someone you've texted with both ways.
public struct TwoWayContact: Equatable {
    public var handle: String
    public var theirs: Int
    public var mine: Int
    public var last: Date
}

extension MessagesDB {
    /// Phone key (last 10 digits) → how often they've written to you, ever, in a 1-to-1 conversation.
    public func replyStats(since: Date? = nil) throws -> [String: ReplyStat] {
        let rows = try SQLiteDB(path: path, readOnly: true).query("""
            SELECT h.id AS handle, COUNT(*) AS n, MAX(m.date) AS last
            FROM message m JOIN handle h ON h.ROWID = m.handle_id
            JOIN chat_message_join j ON j.message_id = m.ROWID JOIN chat c ON c.ROWID = j.chat_id AND c.style = 45
            WHERE m.is_from_me = 0 AND m.associated_message_type = 0 AND m.date >= ?
            GROUP BY h.id
            """, [since.map(Self.toRaw) ?? 0])
        var out: [String: ReplyStat] = [:]
        for r in rows {
            let key = Phone.key(r.string("handle") ?? "")
            guard key.count == 10, let last = Self.toDate(r.int("last")) else { continue }
            let n = Int(r.int("n") ?? 0)
            if let e = out[key] { out[key] = ReplyStat(count: e.count + n, last: max(e.last, last)) }
            else { out[key] = ReplyStat(count: n, last: last) }
        }
        return out
    }

    /// Phone numbers you've texted with both ways (one-on-one) since `since`, by phone key.
    public func twoWayContacts(since: Date) throws -> [String: TwoWayContact] {
        let rows = try SQLiteDB(path: path, readOnly: true).query("""
            SELECT h.id AS handle, SUM(m.is_from_me = 0) AS theirs, SUM(m.is_from_me = 1) AS mine, MAX(m.date) AS last
            FROM message m JOIN handle h ON h.ROWID = m.handle_id
            JOIN chat_message_join j ON j.message_id = m.ROWID JOIN chat c ON c.ROWID = j.chat_id AND c.style = 45
            WHERE m.date >= ? AND m.associated_message_type = 0
            GROUP BY h.id
            """, [Self.toRaw(since)])
        var out: [String: TwoWayContact] = [:]
        for r in rows {
            let handle = r.string("handle") ?? ""
            let key = Phone.key(handle)
            guard key.count == 10, let last = Self.toDate(r.int("last")) else { continue }
            var c = out[key] ?? TwoWayContact(handle: Phone.normalize(handle) ?? handle, theirs: 0, mine: 0, last: last)
            c.theirs += Int(r.int("theirs") ?? 0); c.mine += Int(r.int("mine") ?? 0); c.last = max(c.last, last)
            out[key] = c
        }
        return out.filter { $0.value.theirs > 0 && $0.value.mine > 0 }
    }
}

extension MessagesDB {
    /// Phone numbers in group chats that had messages since `since` (by phone key → number).
    public func groupChatPeople(since: Date) throws -> [String: String] {
        let rows = try SQLiteDB(path: path, readOnly: true).query("""
            SELECT DISTINCT h.id AS handle FROM chat c
            JOIN chat_handle_join ch ON ch.chat_id = c.ROWID JOIN handle h ON h.ROWID = ch.handle_id
            WHERE c.style = 43 AND EXISTS (SELECT 1 FROM chat_message_join j JOIN message m ON m.ROWID = j.message_id
                                           WHERE j.chat_id = c.ROWID AND m.date >= ?)
            """, [Self.toRaw(since)])
        var out: [String: String] = [:]
        for r in rows {
            let h = r.string("handle") ?? ""
            let key = Phone.key(h)
            if key.count == 10, let n = Phone.normalize(h) { out[key] = n }
        }
        return out
    }
}
