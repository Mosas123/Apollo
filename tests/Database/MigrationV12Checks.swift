import Foundation
import SQLite3

@main
struct MigrationV12Checks {
    static func main() {
        var db: OpaquePointer?
        precondition(sqlite3_open(":memory:", &db) == SQLITE_OK)
        defer { sqlite3_close(db) }

        precondition(exec(db, "CREATE TABLE song (id TEXT PRIMARY KEY)") == SQLITE_OK)
        precondition(exec(db, DatabaseSchema.addSongExplicitColumn) == SQLITE_OK)

        var statement: OpaquePointer?
        precondition(sqlite3_prepare_v2(db, "PRAGMA table_info(song)", -1, &statement, nil) == SQLITE_OK)
        defer { sqlite3_finalize(statement) }
        var found = false
        while sqlite3_step(statement) == SQLITE_ROW {
            let name = String(cString: sqlite3_column_text(statement, 1))
            if name == "is_explicit" {
                found = true
                precondition(sqlite3_column_int(statement, 3) == 1) // NOT NULL
                let defaultValue = sqlite3_column_text(statement, 4).map { String(cString: $0) }
                precondition(defaultValue == "0")
            }
        }
        precondition(found, "is_explicit column missing")

        precondition(exec(db, "INSERT INTO song (id) VALUES ('x')") == SQLITE_OK)
        var select: OpaquePointer?
        precondition(sqlite3_prepare_v2(db, "SELECT is_explicit FROM song", -1, &select, nil) == SQLITE_OK)
        defer { sqlite3_finalize(select) }
        precondition(sqlite3_step(select) == SQLITE_ROW)
        precondition(sqlite3_column_int(select, 0) == 0)

        print("MigrationV12Checks passed")
    }

    private static func exec(_ db: OpaquePointer?, _ sql: String) -> Int32 {
        sqlite3_exec(db, sql, nil, nil, nil)
    }
}
