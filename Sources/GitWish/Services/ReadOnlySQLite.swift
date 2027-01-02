import Foundation
import SQLite3

// MARK: - Error & Value Types

enum ReadOnlySQLiteError: Error, LocalizedError, Equatable, Sendable {
    case fileNotFound(String)
    case openFailed(code: Int32, message: String)
    case prepareFailed(code: Int32, message: String)
    case stepFailed(code: Int32, message: String)

    var errorDescription: String? {
        switch self {
        case let .fileNotFound(path):
            return "数据库文件不存在：\(path)"
        case let .openFailed(code, message):
            return "无法只读打开数据库（\(code)）：\(message)"
        case let .prepareFailed(code, message):
            return "SQL 编译失败（\(code)）：\(message)"
        case let .stepFailed(code, message):
            return "SQL 执行失败（\(code)）：\(message)"
        }
    }
}

enum SQLiteValue: Sendable, Equatable {
    case null
    case integer(Int64)
    case double(Double)
    case text(String)
    case blob(Data)

    var stringValue: String? {
        switch self {
        case let .text(s): return s
        case let .integer(i): return String(i)
        case let .double(d): return String(d)
        case .null, .blob: return nil
        }
    }

    var int64Value: Int64? {
        switch self {
        case let .integer(i): return i
        case let .double(d): return Int64(d)
        case let .text(s): return Int64(s.trimmingCharacters(in: .whitespacesAndNewlines))
        case .null, .blob: return nil
        }
    }

    var doubleValue: Double? {
        switch self {
        case let .double(d): return d
        case let .integer(i): return Double(i)
        case let .text(s): return Double(s.trimmingCharacters(in: .whitespacesAndNewlines))
        case .null, .blob: return nil
        }
    }
}

// MARK: - ReadOnlySQLite

/// Strictly read-only SQLite wrapper using `SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX`
/// and a 2000ms busy timeout. Prefers normal read-only mode (without `immutable=1`) so
/// live WAL commits are visible. When SQLite returns `SQLITE_CANTOPEN` (14) because a
/// WAL database lacks its `-shm` file after the writer exited, recovers via either a
/// `PRAGMA query_only = ON` read-write connection (when a non-empty `-wal` exists) or
/// a read-only `immutable=1` URI (when `-wal` is absent or empty).
struct ReadOnlySQLite: Sendable {
    static let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    static func withConnection<T>(
        at path: String,
        busyTimeoutMs: Int32 = 2000,
        _ body: (ReadOnlySQLiteConnection) throws -> T
    ) throws -> T {
        guard FileManager.default.fileExists(atPath: path) else {
            throw ReadOnlySQLiteError.fileNotFound(path)
        }

        do {
            return try openAndRun(
                target: path,
                flags: SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX,
                busyTimeoutMs: busyTimeoutMs,
                enforceQueryOnly: false,
                body
            )
        } catch where isCantOpenError(error) {
            if hasNonEmptyWAL(at: path) {
                do {
                    return try openAndRun(
                        target: path,
                        flags: SQLITE_OPEN_READWRITE | SQLITE_OPEN_NOMUTEX,
                        busyTimeoutMs: busyTimeoutMs,
                        enforceQueryOnly: true,
                        body
                    )
                } catch is ReadOnlySQLiteError {
                    // Fall through to read-only immutable URI below.
                }
            }

            return try openAndRun(
                target: immutableURI(for: path),
                flags: SQLITE_OPEN_READONLY | SQLITE_OPEN_URI | SQLITE_OPEN_NOMUTEX,
                busyTimeoutMs: busyTimeoutMs,
                enforceQueryOnly: false,
                body
            )
        }
    }

    private static func openAndRun<T>(
        target: String,
        flags: Int32,
        busyTimeoutMs: Int32,
        enforceQueryOnly: Bool,
        _ body: (ReadOnlySQLiteConnection) throws -> T
    ) throws -> T {
        var db: OpaquePointer?
        let openRC = sqlite3_open_v2(target, &db, flags, nil)
        guard openRC == SQLITE_OK, let handle = db else {
            let msg = db.map { String(cString: sqlite3_errmsg($0)) } ?? "unknown error"
            if let db {
                sqlite3_close(db)
            }
            throw ReadOnlySQLiteError.openFailed(code: openRC, message: msg)
        }

        defer {
            sqlite3_close(handle)
        }

        sqlite3_busy_timeout(handle, busyTimeoutMs)
        if enforceQueryOnly {
            let rc = sqlite3_exec(handle, "PRAGMA query_only = ON;", nil, nil, nil)
            guard rc == SQLITE_OK else {
                let msg = String(cString: sqlite3_errmsg(handle))
                throw ReadOnlySQLiteError.prepareFailed(code: rc, message: msg)
            }
        }
        let connection = ReadOnlySQLiteConnection(handle: handle)
        return try body(connection)
    }

    private static func isCantOpenError(_ error: Error) -> Bool {
        guard let sqliteError = error as? ReadOnlySQLiteError else { return false }
        switch sqliteError {
        case let .openFailed(code, _),
             let .prepareFailed(code, _),
             let .stepFailed(code, _):
            return code == SQLITE_CANTOPEN
        case .fileNotFound:
            return false
        }
    }

    private static func hasNonEmptyWAL(at path: String) -> Bool {
        let walPath = path + "-wal"
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: walPath),
              let size = attrs[.size] as? NSNumber else {
            return false
        }
        return size.int64Value > 0
    }

    private static func immutableURI(for path: String) -> String {
        URL(fileURLWithPath: path).absoluteString + "?immutable=1"
    }
}

final class ReadOnlySQLiteConnection {
    private let handle: OpaquePointer

    fileprivate init(handle: OpaquePointer) {
        self.handle = handle
    }

    func tableColumns(table: String) throws -> Set<String> {
        let escaped = table.replacingOccurrences(of: "\"", with: "\"\"")
        let rows = try query("PRAGMA table_info(\"\(escaped)\")")
        var columns: Set<String> = []
        for row in rows {
            if let name = row["name"]?.stringValue, !name.isEmpty {
                columns.insert(name)
            }
        }
        return columns
    }

    func query(_ sql: String, bindings: [SQLiteValue] = []) throws -> [[String: SQLiteValue]] {
        var stmt: OpaquePointer?
        let prepRC = sqlite3_prepare_v2(handle, sql, -1, &stmt, nil)
        guard prepRC == SQLITE_OK, let statement = stmt else {
            let msg = String(cString: sqlite3_errmsg(handle))
            throw ReadOnlySQLiteError.prepareFailed(code: prepRC, message: msg)
        }
        defer {
            sqlite3_finalize(statement)
        }

        for (offset, value) in bindings.enumerated() {
            let index = Int32(offset + 1)
            switch value {
            case .null:
                sqlite3_bind_null(statement, index)
            case let .integer(i):
                sqlite3_bind_int64(statement, index, i)
            case let .double(d):
                sqlite3_bind_double(statement, index, d)
            case let .text(s):
                sqlite3_bind_text(statement, index, s, -1, ReadOnlySQLite.sqliteTransient)
            case let .blob(data):
                _ = data.withUnsafeBytes { rawBuf in
                    sqlite3_bind_blob(statement, index, rawBuf.baseAddress, Int32(rawBuf.count), ReadOnlySQLite.sqliteTransient)
                }
            }
        }

        let colCount = sqlite3_column_count(statement)
        let colNames: [String] = (0..<colCount).map { idx in
            guard let ptr = sqlite3_column_name(statement, idx) else { return "col_\(idx)" }
            return String(cString: ptr)
        }

        var results: [[String: SQLiteValue]] = []
        while true {
            let rc = sqlite3_step(statement)
            if rc == SQLITE_DONE {
                break
            }
            if rc != SQLITE_ROW {
                let msg = String(cString: sqlite3_errmsg(handle))
                throw ReadOnlySQLiteError.stepFailed(code: rc, message: msg)
            }

            var row: [String: SQLiteValue] = Dictionary(minimumCapacity: Int(colCount))
            for idx in 0..<colCount {
                let colType = sqlite3_column_type(statement, idx)
                let val: SQLiteValue
                switch colType {
                case SQLITE_INTEGER:
                    val = .integer(sqlite3_column_int64(statement, idx))
                case SQLITE_FLOAT:
                    val = .double(sqlite3_column_double(statement, idx))
                case SQLITE_TEXT:
                    if let textPtr = sqlite3_column_text(statement, idx) {
                        val = .text(String(cString: textPtr))
                    } else {
                        val = .null
                    }
                case SQLITE_BLOB:
                    if let bytes = sqlite3_column_blob(statement, idx) {
                        let count = Int(sqlite3_column_bytes(statement, idx))
                        val = .blob(Data(bytes: bytes, count: count))
                    } else {
                        val = .blob(Data())
                    }
                default:
                    val = .null
                }
                row[colNames[Int(idx)]] = val
            }
            results.append(row)
        }

        return results
    }
}
