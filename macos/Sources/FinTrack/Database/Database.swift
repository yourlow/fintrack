import Foundation
import SQLite3

private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

struct SQLiteError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

/// A thin, synchronous wrapper over one SQLite connection.
final class Database {
    private var handle: OpaquePointer?

    init(path: String, readOnly: Bool = false) throws {
        let flags = readOnly ? SQLITE_OPEN_READONLY : (SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE)
        guard sqlite3_open_v2(path, &handle, flags, nil) == SQLITE_OK else {
            let message = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "Couldn't open \(path)"
            sqlite3_close_v2(handle)
            throw SQLiteError(message: message)
        }
        if !readOnly {
            try execute("PRAGMA foreign_keys = ON; PRAGMA journal_mode = WAL;")
        }
    }

    deinit { sqlite3_close_v2(handle) }

    /// Runs one or more statements without parameters.
    func execute(_ sql: String) throws {
        var error: UnsafeMutablePointer<CChar>?
        if sqlite3_exec(handle, sql, nil, nil, &error) != SQLITE_OK {
            let message = error.map { String(cString: $0) } ?? "SQL error"
            sqlite3_free(error)
            throw SQLiteError(message: message)
        }
    }

    /// Runs one statement. Parameters may be String, Int, Bool, Data or nil.
    func run(_ sql: String, _ parameters: Any?...) throws {
        try run(sql, parameters: parameters)
    }

    func run(_ sql: String, parameters: [Any?]) throws {
        let statement = try prepare(sql, parameters)
        defer { sqlite3_finalize(statement) }
        let result = sqlite3_step(statement)
        guard result == SQLITE_DONE || result == SQLITE_ROW else { throw lastError }
    }

    func query<T>(_ sql: String, _ parameters: Any?..., map: (Row) throws -> T) throws -> [T] {
        try query(sql, parameters: parameters, map: map)
    }

    func query<T>(_ sql: String, parameters: [Any?], map: (Row) throws -> T) throws -> [T] {
        let statement = try prepare(sql, parameters)
        defer { sqlite3_finalize(statement) }
        var results: [T] = []
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_ROW: results.append(try map(Row(statement: statement!)))
            case SQLITE_DONE: return results
            default: throw lastError
            }
        }
    }

    /// All-or-nothing: rolls back if `body` throws.
    func transaction<T>(_ body: () throws -> T) throws -> T {
        try execute("BEGIN IMMEDIATE")
        do {
            let result = try body()
            try execute("COMMIT")
            return result
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }

    var userVersion: Int {
        get { (try? query("PRAGMA user_version") { $0.int(0) }.first) ?? 0 }
        set { try? execute("PRAGMA user_version = \(newValue)") }
    }

    private func prepare(_ sql: String, _ parameters: [Any?]) throws -> OpaquePointer? {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK else { throw lastError }
        for (offset, parameter) in parameters.enumerated() {
            let index = Int32(offset + 1)
            switch parameter {
            case nil: sqlite3_bind_null(statement, index)
            case let value as String: sqlite3_bind_text(statement, index, value, -1, SQLITE_TRANSIENT)
            case let value as Int: sqlite3_bind_int64(statement, index, Int64(value))
            case let value as Bool: sqlite3_bind_int64(statement, index, value ? 1 : 0)
            case let value as Data:
                _ = value.withUnsafeBytes { sqlite3_bind_blob(statement, index, $0.baseAddress, Int32($0.count), SQLITE_TRANSIENT) }
            default:
                sqlite3_finalize(statement)
                throw SQLiteError(message: "Unsupported parameter \(String(describing: parameter))")
            }
        }
        return statement
    }

    private var lastError: SQLiteError {
        SQLiteError(message: String(cString: sqlite3_errmsg(handle)))
    }
}

struct Row {
    let statement: OpaquePointer

    func isNull(_ column: Int32) -> Bool { sqlite3_column_type(statement, column) == SQLITE_NULL }
    func int(_ column: Int32) -> Int { Int(sqlite3_column_int64(statement, column)) }
    func bool(_ column: Int32) -> Bool { int(column) != 0 }
    func string(_ column: Int32) -> String { optionalString(column) ?? "" }
    func optionalString(_ column: Int32) -> String? {
        sqlite3_column_text(statement, column).map { String(cString: $0) }
    }
    func data(_ column: Int32) -> Data? {
        guard let bytes = sqlite3_column_blob(statement, column) else { return nil }
        return Data(bytes: bytes, count: Int(sqlite3_column_bytes(statement, column)))
    }
    /// The column as Int, String or nil, whichever SQLite holds.
    func value(_ column: Int32) -> Any? {
        switch sqlite3_column_type(statement, column) {
        case SQLITE_NULL: nil
        case SQLITE_INTEGER: int(column)
        default: string(column)
        }
    }
}
