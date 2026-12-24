import Foundation
import SQLite3

public struct RobinIDResolver: Sendable {
    private let cacheRootURL: URL

    public init(cacheRootURL: URL? = nil) {
        if let cacheRootURL {
            self.cacheRootURL = cacheRootURL
        } else {
            let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Caches")
            self.cacheRootURL = caches.appendingPathComponent("com.google.GeminiMacOS/Gemini", isDirectory: true)
        }
    }

    /// Performs an on-demand read-only point lookup for ZROBINCONVERSATIONID by ZCHATUUID.
    /// Opens with ?immutable=1 so Gemini.app's live WAL is never locked or mutated.
    /// Never reads encrypted columns; silently returns nil on any error.
    public func lookupRobinID(forChatID chatID: String) -> String? {
        guard ConversationIdentifier.isValidConversationID(chatID) else { return nil }
        let stores = discoverStoreFiles()
        for storeURL in stores {
            if let robinID = querySingleStore(at: storeURL, chatID: chatID) {
                return robinID
            }
        }
        return nil
    }

    private func discoverStoreFiles() -> [URL] {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(
            at: cacheRootURL,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        var candidates: [(url: URL, modified: Date)] = []
        for dir in entries where dir.lastPathComponent.hasPrefix("user") {
            let storeURL = dir.appendingPathComponent("ChatInfo2.store")
            guard fm.isReadableFile(atPath: storeURL.path) else { continue }
            let attrs = try? fm.attributesOfItem(atPath: storeURL.path)
            let modified = (attrs?[.modificationDate] as? Date) ?? .distantPast
            candidates.append((storeURL, modified))
        }
        return candidates.sorted { $0.modified > $1.modified }.map(\.url)
    }

    private func querySingleStore(at storeURL: URL, chatID: String) -> String? {
        let uri = "\(storeURL.absoluteString)?immutable=1"
        var db: OpaquePointer?
        guard sqlite3_open_v2(uri, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil) == SQLITE_OK,
              let db else {
            if let db { sqlite3_close(db) }
            return nil
        }
        defer { sqlite3_close(db) }

        let sql = "SELECT ZROBINCONVERSATIONID FROM ZCHATINFOSTOREDMODEL WHERE ZCHATUUID = ?1 LIMIT 1"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            return nil
        }
        defer { sqlite3_finalize(stmt) }

        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        sqlite3_bind_text(stmt, 1, chatID, -1, transient)

        guard sqlite3_step(stmt) == SQLITE_ROW,
              let cStr = sqlite3_column_text(stmt, 0) else {
            return nil
        }
        let candidate = String(cString: cStr)
        return ConversationIdentifier.isValidConversationID(candidate) ? candidate : nil
    }
}
