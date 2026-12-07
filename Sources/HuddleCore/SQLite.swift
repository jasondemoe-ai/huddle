import Foundation
import SQLite3

private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

public enum SQLiteError: Error, LocalizedError {
    case open(String), prepare(String), step(String)
    public var errorDescription: String? {
        switch self {
        case .open(let m): return "Couldn't open database: \(m)"
        case .prepare(let m), .step(let m): return "Database error: \(m)"
        }
    }
}

public struct Row {
    let columns: [String: Int]
    let values: [Any?]

    public subscript(_ name: String) -> Any? { columns[name].flatMap { values[$0] } }
    public func string(_ name: String) -> String? {
        switch self[name] {
        case let s as String: return s
        case let i as Int64: return String(i)
        case let d as Data: return String(data: d, encoding: .utf8)
        default: return nil
        }
    }
    public func int(_ name: String) -> Int64? {
        switch self[name] {
        case let i as Int64: return i
        case let d as Double: return Int64(d)
        case let s as String: return Int64(s)
        default: return nil
        }
    }
    public func double(_ name: String) -> Double? {
        switch self[name] {
        case let d as Double: return d
        case let i as Int64: return Double(i)
        case let s as String: return Double(s)
        default: return nil
        }
    }
    public func bool(_ name: String) -> Bool { (int(name) ?? 0) != 0 }
    public func data(_ name: String) -> Data? { self[name] as? Data }
    public func date(_ name: String) -> Date? { double(name).map { Date(timeIntervalSince1970: $0) } }
}

/// Tiny SQLite wrapper — enough for this app, nothing more.
public final class SQLiteDB {
    let handle: OpaquePointer

    public init(path: String, readOnly: Bool = false) throws {
        var db: OpaquePointer?
        let flags: Int32
        let target: String
        if readOnly {
            flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_URI | SQLITE_OPEN_NOMUTEX
            target = "file:\(path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? path)?mode=ro"
        } else {
            flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
            target = path
        }
        let rc = sqlite3_open_v2(target, &db, flags, nil)
        guard rc == SQLITE_OK, let db else {
            let msg = db.map { String(cString: sqlite3_errmsg($0)) } ?? "code \(rc)"
            if let db { sqlite3_close(db) }
            throw SQLiteError.open(msg)
        }
        handle = db
        sqlite3_busy_timeout(db, 3000)
    }

    deinit { sqlite3_close(handle) }

    public var lastInsertID: Int64 { sqlite3_last_insert_rowid(handle) }

    private func prepare(_ sql: String, _ params: [Any?]) throws -> OpaquePointer {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw SQLiteError.prepare(String(cString: sqlite3_errmsg(handle)))
        }
        for (i, p) in params.enumerated() {
            let idx = Int32(i + 1)
            switch p {
            case nil: sqlite3_bind_null(stmt, idx)
            case let v as Int: sqlite3_bind_int64(stmt, idx, Int64(v))
            case let v as Int64: sqlite3_bind_int64(stmt, idx, v)
            case let v as Bool: sqlite3_bind_int64(stmt, idx, v ? 1 : 0)
            case let v as Double: sqlite3_bind_double(stmt, idx, v)
            case let v as Date: sqlite3_bind_double(stmt, idx, v.timeIntervalSince1970)
            case let v as String: sqlite3_bind_text(stmt, idx, v, -1, SQLITE_TRANSIENT)
            case let v as Data:
                _ = v.withUnsafeBytes { sqlite3_bind_blob(stmt, idx, $0.baseAddress, Int32(v.count), SQLITE_TRANSIENT) }
            default: sqlite3_bind_text(stmt, idx, String(describing: p!), -1, SQLITE_TRANSIENT)
            }
        }
        return stmt
    }

    public func execute(_ sql: String, _ params: [Any?] = []) throws {
        if params.isEmpty, sql.contains(";") {
            var err: UnsafeMutablePointer<CChar>?
            if sqlite3_exec(handle, sql, nil, nil, &err) != SQLITE_OK {
                let msg = err.map { String(cString: $0) } ?? "unknown"
                sqlite3_free(err)
                throw SQLiteError.step(msg)
            }
            return
        }
        let stmt = try prepare(sql, params)
        defer { sqlite3_finalize(stmt) }
        let rc = sqlite3_step(stmt)
        guard rc == SQLITE_DONE || rc == SQLITE_ROW else { throw SQLiteError.step(String(cString: sqlite3_errmsg(handle))) }
    }

    public func query(_ sql: String, _ params: [Any?] = []) throws -> [Row] {
        let stmt = try prepare(sql, params)
        defer { sqlite3_finalize(stmt) }
        var columns: [String: Int] = [:]
        let count = Int(sqlite3_column_count(stmt))
        for i in 0..<count { columns[String(cString: sqlite3_column_name(stmt, Int32(i)))] = i }
        var rows: [Row] = []
        while true {
            let rc = sqlite3_step(stmt)
            if rc == SQLITE_DONE { break }
            guard rc == SQLITE_ROW else { throw SQLiteError.step(String(cString: sqlite3_errmsg(handle))) }
            var values: [Any?] = []
            values.reserveCapacity(count)
            for i in 0..<Int32(count) {
                switch sqlite3_column_type(stmt, i) {
                case SQLITE_INTEGER: values.append(sqlite3_column_int64(stmt, i))
                case SQLITE_FLOAT: values.append(sqlite3_column_double(stmt, i))
                case SQLITE_TEXT: values.append(String(cString: sqlite3_column_text(stmt, i)))
                case SQLITE_BLOB:
                    let n = Int(sqlite3_column_bytes(stmt, i))
                    if let p = sqlite3_column_blob(stmt, i), n > 0 { values.append(Data(bytes: p, count: n)) } else { values.append(Data()) }
                default: values.append(nil)
                }
            }
            rows.append(Row(columns: columns, values: values))
        }
        return rows
    }

    public func transaction(_ body: () throws -> Void) throws {
        try execute("BEGIN IMMEDIATE")
        do { try body(); try execute("COMMIT") } catch { try? execute("ROLLBACK"); throw error }
    }
}
