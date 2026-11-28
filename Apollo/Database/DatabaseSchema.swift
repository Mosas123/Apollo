import Foundation

/// SQL shared by migrations and the migration checks. Keeping it here lets CI
/// execute the exact statement against a real SQLite database.
enum DatabaseSchema {
    static let addSongExplicitColumn =
        "ALTER TABLE song ADD COLUMN is_explicit BOOLEAN NOT NULL DEFAULT 0"
}
