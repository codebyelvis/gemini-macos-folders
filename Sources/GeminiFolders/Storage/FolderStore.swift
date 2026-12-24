import Foundation
import SQLite3

public enum FolderStoreError: Error, Equatable, LocalizedError {
    case sqlite(code: Int32, message: String)
    case emptyName, invalidConversationID, cannotDeleteLastProfile, cycleDetected
    case profileNotFound(String), folderNotFound(String), invalidBackup(String)

    public var errorDescription: String? {
        switch self {
        case .sqlite(_, let msg): return "Database error: \(msg)"
        case .emptyName: return "Name cannot be empty."
        case .invalidConversationID: return "Invalid conversation ID."
        case .profileNotFound(let id): return "Profile not found: \(id)"
        case .cannotDeleteLastProfile: return "At least one profile must remain."
        case .folderNotFound(let id): return "Folder not found: \(id)"
        case .cycleDetected: return "Cannot move a folder into itself or one of its descendants."
        case .invalidBackup(let reason): return "Invalid backup file: \(reason)"
        }
    }
}

public struct ProfileRecord: Equatable, Hashable, Codable, Identifiable, Sendable {
    public let profileID: String; public var displayName: String; public let createdAt: Int64
    public var id: String { profileID }
}

public struct FolderRecord: Equatable, Hashable, Codable, Identifiable, Sendable {
    public let profileID: String; public let folderID: String; public var parentID: String?
    public var name: String; public var iconEmoji: String?; public var matchPrefix: String?; public var sortOrder: Int
    public var id: String { folderID }
}

public struct ConversationRecord: Equatable, Hashable, Codable, Identifiable, Sendable {
    public let profileID: String; public let chatID: String; public var robinID: String?
    public var folderID: String?; public var displayTitle: String
    public let createdAt: Int64; public var lastSeenAt: Int64; public var lastOpenedAt: Int64?; public var unavailableSince: Int64?
    public var id: String { chatID }
}

public struct WorkspaceBackup: Codable, Equatable, Sendable {
    public let schemaVersion: Int; public let exportedAt: Int64
    public let profiles: [ProfileRecord]; public let folders: [FolderRecord]; public let conversations: [ConversationRecord]
}

public final class FolderStore: @unchecked Sendable {
    private enum SQLParam { case text(String?), int64(Int64?), int32(Int32) }
    private static let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    private static let folderCols = "profile_id, folder_id, parent_id, name, icon_emoji, match_prefix, sort_order"
    private static let convCols = "profile_id, chat_id, robin_id, folder_id, display_title, created_at, last_seen_at, last_opened_at, unavailable_since"

    public let databasePath: String
    private var db: OpaquePointer?
    private let lock = NSRecursiveLock()

    public static func defaultDatabaseURL() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent("GeminiFolders/folders.sqlite")
    }

    public init(path: String? = nil) throws {
        let resolved = path ?? Self.defaultDatabaseURL().path
        self.databasePath = resolved
        if resolved != ":memory:" {
            try FileManager.default.createDirectory(at: URL(fileURLWithPath: resolved).deletingLastPathComponent(), withIntermediateDirectories: true)
        }
        var handle: OpaquePointer?
        let rc = sqlite3_open_v2(resolved, &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil)
        guard rc == SQLITE_OK, let handle else {
            let msg = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "Unable to open SQLite database"
            if let handle { sqlite3_close(handle) }
            throw FolderStoreError.sqlite(code: rc, message: msg)
        }
        self.db = handle
        try DatabaseSchema.migrate(db: handle)
    }

    deinit { if let db { sqlite3_close(db) } }

    // MARK: - Profiles

    public func listProfiles() throws -> [ProfileRecord] {
        try withLock { try query($0, "SELECT profile_id, display_name, created_at FROM profiles ORDER BY created_at ASC, profile_id ASC;", map: readProfile) }
    }

    @discardableResult
    public func createProfile(displayName: String, profileID: String? = nil) throws -> ProfileRecord {
        let cleaned = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { throw FolderStoreError.emptyName }
        let id = profileID ?? UUID().uuidString.lowercased()
        let now = Self.nowEpoch()
        return try inTransaction { db in
            try run(db, "INSERT INTO profiles (profile_id, display_name, created_at) VALUES (?1, ?2, ?3);", [.text(id), .text(cleaned), .int64(now)])
            return ProfileRecord(profileID: id, displayName: cleaned, createdAt: now)
        }
    }

    public func renameProfile(profileID: String, displayName: String) throws {
        let cleaned = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { throw FolderStoreError.emptyName }
        try inTransaction { db in
            try run(db, "UPDATE profiles SET display_name = ?1 WHERE profile_id = ?2;", [.text(cleaned), .text(profileID)])
            if sqlite3_changes(db) == 0 { throw FolderStoreError.profileNotFound(profileID) }
        }
    }

    public func deleteProfile(profileID: String) throws {
        try inTransaction { db in
            let count = try query(db, "SELECT COUNT(*) FROM profiles;") { Int(sqlite3_column_int($0, 0)) }.first ?? 0
            guard count > 1 else { throw FolderStoreError.cannotDeleteLastProfile }
            try run(db, "DELETE FROM conversations WHERE profile_id = ?1;", [.text(profileID)])
            try run(db, "DELETE FROM folders WHERE profile_id = ?1;", [.text(profileID)])
            try run(db, "DELETE FROM profiles WHERE profile_id = ?1;", [.text(profileID)])
            if sqlite3_changes(db) == 0 { throw FolderStoreError.profileNotFound(profileID) }
        }
    }

    // MARK: - Folders

    public func listFolders(profileID: String) throws -> [FolderRecord] {
        try withLock {
            try query($0, "SELECT \(Self.folderCols) FROM folders WHERE profile_id = ?1 ORDER BY sort_order ASC, name COLLATE NOCASE ASC, folder_id ASC;", [.text(profileID)], map: readFolder)
        }
    }

    @discardableResult
    public func createFolder(profileID: String, name: String, parentID: String? = nil, iconEmoji: String? = nil, matchPrefix: String? = nil, sortOrder: Int? = nil, folderID: String? = nil) throws -> FolderRecord {
        let cleaned = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { throw FolderStoreError.emptyName }
        let id = folderID ?? UUID().uuidString.lowercased()
        let emoji = iconEmoji?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        let prefix = matchPrefix?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty

        return try inTransaction { db in
            guard try !query(db, "SELECT 1 FROM profiles WHERE profile_id = ?1 LIMIT 1;", [.text(profileID)], map: { _ in 1 }).isEmpty else {
                throw FolderStoreError.profileNotFound(profileID)
            }
            if let parentID, try fetchFolder(db, profileID: profileID, folderID: parentID) == nil { throw FolderStoreError.folderNotFound(parentID) }
            let order: Int = try sortOrder ?? {
                let sql = parentID == nil
                    ? "SELECT COALESCE(MAX(sort_order), -1) + 1 FROM folders WHERE profile_id = ?1 AND parent_id IS NULL;"
                    : "SELECT COALESCE(MAX(sort_order), -1) + 1 FROM folders WHERE profile_id = ?1 AND parent_id = ?2;"
                let p: [SQLParam] = parentID.map { [.text(profileID), .text($0)] } ?? [.text(profileID)]
                return try query(db, sql, p) { Int(sqlite3_column_int($0, 0)) }.first ?? 0
            }()
            try run(db, "INSERT INTO folders (\(Self.folderCols)) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7);",
                    [.text(profileID), .text(id), .text(parentID), .text(cleaned), .text(emoji), .text(prefix), .int32(Int32(order))])
            return FolderRecord(profileID: profileID, folderID: id, parentID: parentID, name: cleaned, iconEmoji: emoji, matchPrefix: prefix, sortOrder: order)
        }
    }

    public func updateFolder(profileID: String, folderID: String, name: String, iconEmoji: String?, matchPrefix: String?, newParentID: String?? = nil) throws {
        let cleaned = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { throw FolderStoreError.emptyName }
        try inTransaction { db in
            guard try fetchFolder(db, profileID: profileID, folderID: folderID) != nil else { throw FolderStoreError.folderNotFound(folderID) }
            if let targetParent = newParentID {
                try validateMoveLocked(db, profileID: profileID, folderID: folderID, newParentID: targetParent)
                try run(db, "UPDATE folders SET parent_id = ?1 WHERE profile_id = ?2 AND folder_id = ?3;", [.text(targetParent), .text(profileID), .text(folderID)])
            }
            try run(db, "UPDATE folders SET name = ?1, icon_emoji = ?2, match_prefix = ?3 WHERE profile_id = ?4 AND folder_id = ?5;",
                    [.text(cleaned), .text(iconEmoji?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty), .text(matchPrefix?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty), .text(profileID), .text(folderID)])
        }
    }

    /// Moves a folder under a new parent (or nil for root), strictly rejecting self-cycles and descendant cycles.
    public func moveFolder(profileID: String, folderID: String, newParentID: String?) throws {
        try inTransaction { db in
            guard try fetchFolder(db, profileID: profileID, folderID: folderID) != nil else { throw FolderStoreError.folderNotFound(folderID) }
            try validateMoveLocked(db, profileID: profileID, folderID: folderID, newParentID: newParentID)
            try run(db, "UPDATE folders SET parent_id = ?1 WHERE profile_id = ?2 AND folder_id = ?3;", [.text(newParentID), .text(profileID), .text(folderID)])
        }
    }

    private func validateMoveLocked(_ db: OpaquePointer, profileID: String, folderID: String, newParentID: String?) throws {
        guard let targetParent = newParentID else { return }
        if targetParent == folderID { throw FolderStoreError.cycleDetected }
        guard try fetchFolder(db, profileID: profileID, folderID: targetParent) != nil else { throw FolderStoreError.folderNotFound(targetParent) }
        var cursor: String? = targetParent
        var visited = Set<String>()
        while let current = cursor {
            if current == folderID || !visited.insert(current).inserted { throw FolderStoreError.cycleDetected }
            cursor = try fetchFolder(db, profileID: profileID, folderID: current)?.parentID
        }
    }

    /// Non-destructive delete: atomically promotes direct subfolders and conversations to the deleted folder's parent.
    public func deleteFolder(profileID: String, folderID: String) throws {
        try inTransaction { db in
            guard let target = try fetchFolder(db, profileID: profileID, folderID: folderID) else { throw FolderStoreError.folderNotFound(folderID) }
            try run(db, "UPDATE folders SET parent_id = ?1 WHERE profile_id = ?2 AND parent_id = ?3;", [.text(target.parentID), .text(profileID), .text(folderID)])
            try run(db, "UPDATE conversations SET folder_id = ?1 WHERE profile_id = ?2 AND folder_id = ?3;", [.text(target.parentID), .text(profileID), .text(folderID)])
            try run(db, "DELETE FROM folders WHERE profile_id = ?1 AND folder_id = ?2;", [.text(profileID), .text(folderID)])
        }
    }

    // MARK: - Conversations

    public func listConversations(profileID: String) throws -> [ConversationRecord] {
        try withLock {
            try query($0, "SELECT \(Self.convCols) FROM conversations WHERE profile_id = ?1 ORDER BY COALESCE(last_opened_at, last_seen_at, created_at) DESC, chat_id ASC;", [.text(profileID)], map: readConversation)
        }
    }

    public func fetchConversation(profileID: String, chatID: String) throws -> ConversationRecord? {
        try withLock {
            try query($0, "SELECT \(Self.convCols) FROM conversations WHERE profile_id = ?1 AND chat_id = ?2 LIMIT 1;", [.text(profileID), .text(chatID)], map: readConversation).first
        }
    }

    @discardableResult
    public func archiveConversation(profileID: String, chatID: String, robinID: String?, folderID: String?, displayTitle: String) throws -> ConversationRecord {
        guard ConversationIdentifier.isValidConversationID(chatID) else { throw FolderStoreError.invalidConversationID }
        let title = ConversationIdentifier.sanitizeTitle(displayTitle).nilIfEmpty ?? "Untitled Chat"
        let validRobin = robinID.flatMap { ConversationIdentifier.isValidConversationID($0) ? $0 : nil }
        let now = Self.nowEpoch()
        return try inTransaction { db in
            guard try !query(db, "SELECT 1 FROM profiles WHERE profile_id = ?1 LIMIT 1;", [.text(profileID)], map: { _ in 1 }).isEmpty else {
                throw FolderStoreError.profileNotFound(profileID)
            }
            if let folderID, try fetchFolder(db, profileID: profileID, folderID: folderID) == nil { throw FolderStoreError.folderNotFound(folderID) }
            try run(db, """
            INSERT INTO conversations (\(Self.convCols)) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?6, NULL, NULL)
            ON CONFLICT(profile_id, chat_id) DO UPDATE SET
                robin_id = COALESCE(excluded.robin_id, conversations.robin_id), folder_id = excluded.folder_id,
                display_title = excluded.display_title, last_seen_at = excluded.last_seen_at, unavailable_since = NULL;
            """, [.text(profileID), .text(chatID), .text(validRobin), .text(folderID), .text(title), .int64(now)])
            guard let row = try query(db, "SELECT \(Self.convCols) FROM conversations WHERE profile_id = ?1 AND chat_id = ?2 LIMIT 1;", [.text(profileID), .text(chatID)], map: readConversation).first else {
                throw FolderStoreError.sqlite(code: SQLITE_NOTFOUND, message: "Upserted conversation missing")
            }
            return row
        }
    }

    public func renameConversation(profileID: String, chatID: String, newTitle: String) throws {
        let cleaned = ConversationIdentifier.sanitizeTitle(newTitle)
        guard !cleaned.isEmpty else { throw FolderStoreError.emptyName }
        try inTransaction { try run($0, "UPDATE conversations SET display_title = ?1 WHERE profile_id = ?2 AND chat_id = ?3;", [.text(cleaned), .text(profileID), .text(chatID)]) }
    }

    public func moveConversation(profileID: String, chatID: String, folderID: String?) throws {
        try inTransaction { db in
            if let folderID, try fetchFolder(db, profileID: profileID, folderID: folderID) == nil { throw FolderStoreError.folderNotFound(folderID) }
            try run(db, "UPDATE conversations SET folder_id = ?1 WHERE profile_id = ?2 AND chat_id = ?3;", [.text(folderID), .text(profileID), .text(chatID)])
        }
    }

    public func markConversationOpened(profileID: String, chatID: String) throws {
        try inTransaction { try run($0, "UPDATE conversations SET last_opened_at = ?1, unavailable_since = NULL WHERE profile_id = ?2 AND chat_id = ?3;", [.int64(Self.nowEpoch()), .text(profileID), .text(chatID)]) }
    }

    public func markConversationUnavailable(profileID: String, chatID: String) throws {
        try inTransaction { try run($0, "UPDATE conversations SET unavailable_since = COALESCE(unavailable_since, ?1) WHERE profile_id = ?2 AND chat_id = ?3;", [.int64(Self.nowEpoch()), .text(profileID), .text(chatID)]) }
    }

    public func removeConversationBookmark(profileID: String, chatID: String) throws {
        try inTransaction { try run($0, "DELETE FROM conversations WHERE profile_id = ?1 AND chat_id = ?2;", [.text(profileID), .text(chatID)]) }
    }

    // MARK: - JSON Backup Export / Import

    public func exportBackupData() throws -> Data {
        let backup: WorkspaceBackup = try withLock { db in
            WorkspaceBackup(
                schemaVersion: Int(DatabaseSchema.currentVersion), exportedAt: Self.nowEpoch(),
                profiles: try query(db, "SELECT profile_id, display_name, created_at FROM profiles ORDER BY created_at ASC, profile_id ASC;", map: readProfile),
                folders: try query(db, "SELECT \(Self.folderCols) FROM folders ORDER BY profile_id, sort_order, folder_id;", map: readFolder),
                conversations: try query(db, "SELECT \(Self.convCols) FROM conversations ORDER BY profile_id, created_at DESC, chat_id;", map: readConversation)
            )
        }
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(backup)
    }

    public func importBackupData(_ data: Data, replaceExisting: Bool = false) throws {
        let backup: WorkspaceBackup
        do { backup = try JSONDecoder().decode(WorkspaceBackup.self, from: data) }
        catch { throw FolderStoreError.invalidBackup(error.localizedDescription) }
        guard !backup.profiles.isEmpty else { throw FolderStoreError.invalidBackup("Backup contains no profiles.") }
        var seenProfiles = Set<String>()
        for p in backup.profiles {
            guard !p.profileID.isEmpty, seenProfiles.insert(p.profileID).inserted else { throw FolderStoreError.invalidBackup("Duplicate or empty profile ID.") }
        }
        var seenFolders = Set<String>()
        for f in backup.folders {
            let key = "\(f.profileID)\u{0}\(f.folderID)"
            guard !f.folderID.isEmpty, seenFolders.insert(key).inserted else { throw FolderStoreError.invalidBackup("Duplicate or empty folder ID.") }
        }
        for c in backup.conversations where !ConversationIdentifier.isValidConversationID(c.chatID) {
            throw FolderStoreError.invalidBackup("Invalid conversation ID in backup.")
        }

        try inTransaction { db in
            var mergedProfiles = Set(backup.profiles.map(\.profileID))
            var mergedFolders: [String: [String: String?]] = [:]
            if !replaceExisting {
                for p in try query(db, "SELECT profile_id, display_name, created_at FROM profiles;", map: readProfile) { mergedProfiles.insert(p.profileID) }
                for f in try query(db, "SELECT \(Self.folderCols) FROM folders;", map: readFolder) { mergedFolders[f.profileID, default: [:]][f.folderID] = f.parentID }
            }
            for f in backup.folders {
                guard mergedProfiles.contains(f.profileID) else { throw FolderStoreError.invalidBackup("Folder references unknown profile \(f.profileID).") }
                mergedFolders[f.profileID, default: [:]][f.folderID] = f.parentID
            }
            for (pid, parentMap) in mergedFolders {
                for (fid, parentID) in parentMap {
                    if let parentID, parentMap[parentID] == nil { throw FolderStoreError.invalidBackup("Orphan parent folder \(parentID) in profile \(pid).") }
                    var cur = parentID; var seen: Set<String> = [fid]
                    while let next = cur {
                        if !seen.insert(next).inserted { throw FolderStoreError.cycleDetected }
                        cur = parentMap[next] ?? nil
                    }
                }
            }
            for c in backup.conversations {
                guard mergedProfiles.contains(c.profileID) else { throw FolderStoreError.invalidBackup("Conversation references unknown profile \(c.profileID).") }
                if let fid = c.folderID, mergedFolders[c.profileID]?[fid] == nil { throw FolderStoreError.invalidBackup("Conversation references unknown folder \(fid).") }
            }

            if replaceExisting { try DatabaseSchema.exec(db: db, sql: "DELETE FROM conversations; DELETE FROM folders; DELETE FROM profiles;") }
            for p in backup.profiles {
                try run(db, "INSERT OR REPLACE INTO profiles (profile_id, display_name, created_at) VALUES (?1, ?2, ?3);", [.text(p.profileID), .text(p.displayName.nilIfEmpty ?? "Profile"), .int64(p.createdAt)])
            }
            for f in backup.folders {
                try run(db, "INSERT OR REPLACE INTO folders (\(Self.folderCols)) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7);", [.text(f.profileID), .text(f.folderID), .text(f.parentID), .text(f.name.nilIfEmpty ?? "Folder"), .text(f.iconEmoji), .text(f.matchPrefix), .int32(Int32(f.sortOrder))])
            }
            for c in backup.conversations {
                let validRobin = c.robinID.flatMap { ConversationIdentifier.isValidConversationID($0) ? $0 : nil }
                try run(db, "INSERT OR REPLACE INTO conversations (\(Self.convCols)) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9);", [.text(c.profileID), .text(c.chatID), .text(validRobin), .text(c.folderID), .text(c.displayTitle.nilIfEmpty ?? "Untitled Chat"), .int64(c.createdAt), .int64(c.lastSeenAt), .int64(c.lastOpenedAt), .int64(c.unavailableSince)])
            }
        }
    }

    // MARK: - Private SQLite Helpers

    private func withLock<T>(_ body: (OpaquePointer) throws -> T) throws -> T {
        lock.lock(); defer { lock.unlock() }
        guard let db else { throw FolderStoreError.sqlite(code: SQLITE_MISUSE, message: "Database closed") }
        return try body(db)
    }

    private func inTransaction<T>(_ body: (OpaquePointer) throws -> T) throws -> T {
        try withLock { db in
            try DatabaseSchema.exec(db: db, sql: "BEGIN IMMEDIATE;")
            do { let res = try body(db); try DatabaseSchema.exec(db: db, sql: "COMMIT;"); return res }
            catch { _ = sqlite3_exec(db, "ROLLBACK;", nil, nil, nil); throw error }
        }
    }

    private func fetchFolder(_ db: OpaquePointer, profileID: String, folderID: String) throws -> FolderRecord? {
        try query(db, "SELECT \(Self.folderCols) FROM folders WHERE profile_id = ?1 AND folder_id = ?2 LIMIT 1;", [.text(profileID), .text(folderID)], map: readFolder).first
    }

    private func run(_ db: OpaquePointer, _ sql: String, _ params: [SQLParam] = []) throws {
        let stmt = try prepare(db, sql, params); defer { sqlite3_finalize(stmt) }
        let rc = sqlite3_step(stmt)
        if rc != SQLITE_DONE { throw FolderStoreError.sqlite(code: rc, message: String(cString: sqlite3_errmsg(db))) }
    }

    private func query<T>(_ db: OpaquePointer, _ sql: String, _ params: [SQLParam] = [], map: (OpaquePointer) -> T) throws -> [T] {
        let stmt = try prepare(db, sql, params); defer { sqlite3_finalize(stmt) }
        var out: [T] = []
        while true {
            let rc = sqlite3_step(stmt)
            if rc == SQLITE_ROW { out.append(map(stmt)) }
            else if rc == SQLITE_DONE { break }
            else { throw FolderStoreError.sqlite(code: rc, message: String(cString: sqlite3_errmsg(db))) }
        }
        return out
    }

    private func prepare(_ db: OpaquePointer, _ sql: String, _ params: [SQLParam]) throws -> OpaquePointer {
        var stmt: OpaquePointer?
        let rc = sqlite3_prepare_v2(db, sql, -1, &stmt, nil)
        guard rc == SQLITE_OK, let stmt else { throw FolderStoreError.sqlite(code: rc, message: String(cString: sqlite3_errmsg(db))) }
        for (i, p) in params.enumerated() {
            let idx = Int32(i + 1)
            switch p {
            case .text(let v): if let v { sqlite3_bind_text(stmt, idx, v, -1, Self.sqliteTransient) } else { sqlite3_bind_null(stmt, idx) }
            case .int64(let v): if let v { sqlite3_bind_int64(stmt, idx, v) } else { sqlite3_bind_null(stmt, idx) }
            case .int32(let v): sqlite3_bind_int(stmt, idx, v)
            }
        }
        return stmt
    }

    private func colText(_ s: OpaquePointer, _ i: Int32) -> String? { sqlite3_column_type(s, i) == SQLITE_NULL ? nil : sqlite3_column_text(s, i).map { String(cString: $0) } }
    private func colInt64(_ s: OpaquePointer, _ i: Int32) -> Int64? { sqlite3_column_type(s, i) == SQLITE_NULL ? nil : sqlite3_column_int64(s, i) }
    private func readProfile(_ s: OpaquePointer) -> ProfileRecord { ProfileRecord(profileID: colText(s, 0) ?? "", displayName: colText(s, 1) ?? "", createdAt: sqlite3_column_int64(s, 2)) }
    private func readFolder(_ s: OpaquePointer) -> FolderRecord { FolderRecord(profileID: colText(s, 0) ?? "", folderID: colText(s, 1) ?? "", parentID: colText(s, 2), name: colText(s, 3) ?? "", iconEmoji: colText(s, 4), matchPrefix: colText(s, 5), sortOrder: Int(sqlite3_column_int(s, 6))) }
    private func readConversation(_ s: OpaquePointer) -> ConversationRecord { ConversationRecord(profileID: colText(s, 0) ?? "", chatID: colText(s, 1) ?? "", robinID: colText(s, 2), folderID: colText(s, 3), displayTitle: colText(s, 4) ?? "", createdAt: sqlite3_column_int64(s, 5), lastSeenAt: sqlite3_column_int64(s, 6), lastOpenedAt: colInt64(s, 7), unavailableSince: colInt64(s, 8)) }
    private static func nowEpoch() -> Int64 { Int64(Date().timeIntervalSince1970) }
}

private extension String { var nilIfEmpty: String? { isEmpty ? nil : self } }
