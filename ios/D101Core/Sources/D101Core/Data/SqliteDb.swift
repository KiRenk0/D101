import Foundation
import SQLite3

private let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

public struct SqlRow {
    fileprivate let stmt: OpaquePointer

    public func string(_ index: Int32) -> String {
        guard let c = sqlite3_column_text(stmt, index) else { return "" }
        return String(cString: c)
    }

    public func long(_ index: Int32) -> Int64 {
        sqlite3_column_int64(stmt, index)
    }
}

public final class SqliteError: Error, LocalizedError {
    public let code: Int32
    public let message: String

    public init(code: Int32, message: String) {
        self.code = code
        self.message = message
    }

    public var errorDescription: String? { "SQLite 错误 (\(code)): \(message)" }

    /// SQLite 错误码 11 (SQLITE_CORRUPT) 或 26 (SQLITE_NOTADB) 才判定为文件损坏。
    public var isDamaged: Bool { code == SQLITE_CORRUPT || code == SQLITE_NOTADB }
}

public final class SqliteDb {
    private var db: OpaquePointer?
    private let lock = NSRecursiveLock()

    public init(path: String) throws {
        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX
        let rc = sqlite3_open_v2(path, &handle, flags, nil)
        guard rc == SQLITE_OK, let handle else {
            let msg = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "无法打开数据库"
            if let handle { sqlite3_close(handle) }
            throw SqliteError(code: rc, message: msg)
        }
        self.db = handle
        sqlite3_busy_timeout(handle, 5000)
        _ = try? exec("PRAGMA journal_mode = WAL")
        _ = try? exec("PRAGMA synchronous = NORMAL")
    }

    deinit {
        close()
    }

    public func close() {
        lock.lock()
        defer { lock.unlock() }
        if let db {
            sqlite3_close(db)
            self.db = nil
        }
    }

    private func bind(_ stmt: OpaquePointer, args: [Any]) throws {
        for (i, arg) in args.enumerated() {
            let idx = Int32(i + 1)
            let rc: Int32
            if let s = arg as? String {
                rc = sqlite3_bind_text(stmt, idx, s, -1, sqliteTransient)
            } else if let n = arg as? Int64 {
                rc = sqlite3_bind_int64(stmt, idx, n)
            } else if let n = arg as? Int {
                rc = sqlite3_bind_int64(stmt, idx, Int64(n))
            } else {
                rc = sqlite3_bind_null(stmt, idx)
            }
            if rc != SQLITE_OK {
                throw SqliteError(code: rc, message: String(cString: sqlite3_errmsg(db!)))
            }
        }
    }

    @discardableResult
    public func exec(_ sql: String, _ args: Any...) throws -> Int {
        try exec(sql, args: args)
    }

    @discardableResult
    public func exec(_ sql: String, args: [Any]) throws -> Int {
        lock.lock()
        defer { lock.unlock() }
        guard let db else { throw SqliteError(code: SQLITE_MISUSE, message: "数据库已关闭") }
        var stmt: OpaquePointer?
        var rc = sqlite3_prepare_v2(db, sql, -1, &stmt, nil)
        guard rc == SQLITE_OK, let stmt else {
            throw SqliteError(code: rc, message: String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(stmt) }
        try bind(stmt, args: args)
        rc = sqlite3_step(stmt)
        if rc != SQLITE_DONE && rc != SQLITE_ROW {
            throw SqliteError(code: rc, message: String(cString: sqlite3_errmsg(db)))
        }
        return Int(sqlite3_changes(db))
    }

    public func query<T>(_ sql: String, _ args: Any..., map: (SqlRow) -> T) throws -> [T] {
        try query(sql, args: args, map: map)
    }

    public func query<T>(_ sql: String, args: [Any], map: (SqlRow) -> T) throws -> [T] {
        lock.lock()
        defer { lock.unlock() }
        guard let db else { throw SqliteError(code: SQLITE_MISUSE, message: "数据库已关闭") }
        var stmt: OpaquePointer?
        var rc = sqlite3_prepare_v2(db, sql, -1, &stmt, nil)
        guard rc == SQLITE_OK, let stmt else {
            throw SqliteError(code: rc, message: String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(stmt) }
        try bind(stmt, args: args)
        var out: [T] = []
        while true {
            rc = sqlite3_step(stmt)
            if rc == SQLITE_ROW {
                out.append(map(SqlRow(stmt: stmt)))
            } else if rc == SQLITE_DONE {
                break
            } else {
                throw SqliteError(code: rc, message: String(cString: sqlite3_errmsg(db)))
            }
        }
        return out
    }
}
