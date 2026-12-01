import Foundation
import SQLite3

/// One bounded read-only query against another app's SQLite database.
///
/// The connection is opened read-only for each read and closed right after, with a short busy
/// timeout, so the owning app's writes are never held up and its WAL checkpoints are not pinned.
enum SQLiteSnapshot {
    enum Failure: Error { case open, schema, busy }

    struct Row {
        fileprivate let statement: OpaquePointer
        func text(_ index: Int32) -> String? { sqlite3_column_text(statement, index).map { String(cString: $0) } }
        func integer(_ index: Int32) -> Int64? {
            sqlite3_column_type(statement, index) == SQLITE_NULL ? nil : sqlite3_column_int64(statement, index)
        }
    }

    /// `query` takes one parameter, the row limit.
    static func rows<T>(_ file: URL, query: String, limit: Int, map: (Row) -> T) throws -> [T] {
        var database: OpaquePointer?
        guard sqlite3_open_v2(file.path, &database, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK,
              let database else {
            sqlite3_close(database)
            throw Failure.open
        }
        defer { sqlite3_close(database) }
        sqlite3_busy_timeout(database, 200)
        var statement: OpaquePointer?
        let prepared = sqlite3_prepare_v2(database, query, -1, &statement, nil)
        guard prepared == SQLITE_OK, let statement else {
            sqlite3_finalize(statement)
            // A missing table or column means another schema; a lock is temporary.
            throw prepared == SQLITE_BUSY || prepared == SQLITE_LOCKED ? Failure.busy : Failure.schema
        }
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_int(statement, 1, Int32(clamping: limit))
        var result: [T] = []
        while true {
            let step = sqlite3_step(statement)
            if step == SQLITE_DONE { return result }
            guard step == SQLITE_ROW else { throw Failure.busy }
            result.append(map(Row(statement: statement)))
        }
    }
}
