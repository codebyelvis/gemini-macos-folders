import Foundation
import SQLite3

public enum DatabaseSchema {
    public static let currentVersion: Int32 = 1
    public static let defaultProfileID = "default"
    public static let defaultProfileName = "Default"

    public static func migrate(db: OpaquePointer) throws {
        try exec(db: db, sql: "PRAGMA journal_mode = WAL;")
        try exec(db: db, sql: "PRAGMA busy_timeout = 3000;")

        let version = try readUserVersion(db: db)
        if version < 1 {
            try exec(db: db, sql: "BEGIN IMMEDIATE;")
            do {
                try exec(db: db, sql: """
                CREATE TABLE IF NOT EXISTS profiles (
                    profile_id TEXT PRIMARY KEY,
                    display_name TEXT NOT NULL,
                    created_at INTEGER NOT NULL
                );

                CREATE TABLE IF NOT EXISTS folders (
                    profile_id TEXT NOT NULL,
                    folder_id TEXT NOT NULL,
                    parent_id TEXT,
                    name TEXT NOT NULL,
                    icon_emoji TEXT,
                    match_prefix TEXT,
                    sort_order INTEGER NOT NULL DEFAULT 0,
                    PRIMARY KEY (profile_id, folder_id)
                );

                CREATE TABLE IF NOT EXISTS conversations (
                    profile_id TEXT NOT NULL,
                    chat_id TEXT NOT NULL,
                    robin_id TEXT,
                    folder_id TEXT,
                    display_title TEXT NOT NULL,
                    created_at INTEGER NOT NULL,
                    last_seen_at INTEGER NOT NULL,
                    last_opened_at INTEGER,
                    unavailable_since INTEGER,
                    PRIMARY KEY (profile_id, chat_id)
                );

                CREATE INDEX IF NOT EXISTS idx_folders_profile_parent
                    ON folders (profile_id, parent_id, sort_order, folder_id);

                CREATE INDEX IF NOT EXISTS idx_conversations_profile_folder
                    ON conversations (profile_id, folder_id, last_opened_at DESC, created_at DESC, chat_id);
                """)
                let now = Int64(Date().timeIntervalSince1970)
                try exec(
                    db: db,
                    sql: "INSERT OR IGNORE INTO profiles (profile_id, display_name, created_at) VALUES ('\(defaultProfileID)', '\(defaultProfileName)', \(now));"
                )
                try exec(db: db, sql: "PRAGMA user_version = \(currentVersion);")
                try exec(db: db, sql: "COMMIT;")
            } catch {
                _ = sqlite3_exec(db, "ROLLBACK;", nil, nil, nil)
                throw error
            }
        }
    }

    private static func readUserVersion(db: OpaquePointer) throws -> Int32 {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "PRAGMA user_version;", -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw FolderStoreError.sqlite(code: sqlite3_errcode(db), message: String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_step(stmt) == SQLITE_ROW else { return 0 }
        return sqlite3_column_int(stmt, 0)
    }

    static func exec(db: OpaquePointer, sql: String) throws {
        var errMsg: UnsafeMutablePointer<CChar>?
        let rc = sqlite3_exec(db, sql, nil, nil, &errMsg)
        if rc != SQLITE_OK {
            let msg = errMsg.map { String(cString: $0) } ?? String(cString: sqlite3_errmsg(db))
            if let errMsg { sqlite3_free(errMsg) }
            throw FolderStoreError.sqlite(code: rc, message: msg)
        }
    }
}
