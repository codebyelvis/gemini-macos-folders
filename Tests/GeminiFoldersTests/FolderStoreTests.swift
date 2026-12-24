import Foundation
import SQLite3
import Testing
@testable import GeminiFolders

@Suite("FolderStore & RobinIDResolver Tests")
struct FolderStoreTests {
    private func makeMemoryStore() throws -> FolderStore {
        try FolderStore(path: ":memory:")
    }

    @Test("Initializes default profile and isolates multiple profiles")
    func profileIsolation() throws {
        let store = try makeMemoryStore()
        let initial = try store.listProfiles()
        #expect(initial.count == 1)
        #expect(initial[0].profileID == DatabaseSchema.defaultProfileID)

        #expect(throws: FolderStoreError.cannotDeleteLastProfile) {
            try store.deleteProfile(profileID: DatabaseSchema.defaultProfileID)
        }

        let work = try store.createProfile(displayName: "Work")
        let workFolder = try store.createFolder(profileID: work.profileID, name: "Architecture", iconEmoji: "⚡")
        let defaultFolder = try store.createFolder(profileID: DatabaseSchema.defaultProfileID, name: "Personal Notes")

        try store.archiveConversation(
            profileID: work.profileID,
            chatID: "c_0000000000000001",
            robinID: "c_0000000000000002",
            folderID: workFolder.folderID,
            displayTitle: "Work Thread"
        )
        try store.archiveConversation(
            profileID: DatabaseSchema.defaultProfileID,
            chatID: "c_0000000000000001",
            robinID: nil,
            folderID: defaultFolder.folderID,
            displayTitle: "Personal Thread"
        )

        #expect(try store.listFolders(profileID: work.profileID).map(\.name) == ["Architecture"])
        #expect(try store.listFolders(profileID: DatabaseSchema.defaultProfileID).map(\.name) == ["Personal Notes"])
        #expect(try store.fetchConversation(profileID: work.profileID, chatID: "c_0000000000000001")?.displayTitle == "Work Thread")
        #expect(try store.fetchConversation(profileID: DatabaseSchema.defaultProfileID, chatID: "c_0000000000000001")?.displayTitle == "Personal Thread")
    }

    @Test("Blocks self-parent and descendant ancestor cycles atomically")
    func cyclePrevention() throws {
        let store = try makeMemoryStore()
        let pid = DatabaseSchema.defaultProfileID

        let root = try store.createFolder(profileID: pid, name: "Root")
        let child = try store.createFolder(profileID: pid, name: "Child", parentID: root.folderID)
        let grandchild = try store.createFolder(profileID: pid, name: "Grandchild", parentID: child.folderID)

        #expect(throws: FolderStoreError.cycleDetected) {
            try store.moveFolder(profileID: pid, folderID: root.folderID, newParentID: root.folderID)
        }
        #expect(throws: FolderStoreError.cycleDetected) {
            try store.moveFolder(profileID: pid, folderID: root.folderID, newParentID: child.folderID)
        }
        #expect(throws: FolderStoreError.cycleDetected) {
            try store.moveFolder(profileID: pid, folderID: root.folderID, newParentID: grandchild.folderID)
        }

        // Valid move still succeeds
        try store.moveFolder(profileID: pid, folderID: grandchild.folderID, newParentID: nil)
        let moved = try store.listFolders(profileID: pid).first { $0.folderID == grandchild.folderID }
        #expect(moved?.parentID == nil)
    }

    @Test("Non-destructive folder deletion promotes children and conversations without data loss")
    func nonDestructiveDelete() throws {
        let store = try makeMemoryStore()
        let pid = DatabaseSchema.defaultProfileID

        let top = try store.createFolder(profileID: pid, name: "Top")
        let mid = try store.createFolder(profileID: pid, name: "Mid", parentID: top.folderID)
        let leaf = try store.createFolder(profileID: pid, name: "Leaf", parentID: mid.folderID)

        try store.archiveConversation(
            profileID: pid,
            chatID: "c_0000000000000010",
            robinID: "c_0000000000000011",
            folderID: mid.folderID,
            displayTitle: "Mid Chat"
        )

        // Delete middle folder -> leaf & chat promote to top
        try store.deleteFolder(profileID: pid, folderID: mid.folderID)
        let foldersAfterMid = try store.listFolders(profileID: pid)
        #expect(foldersAfterMid.first(where: { $0.folderID == leaf.folderID })?.parentID == top.folderID)
        #expect(try store.fetchConversation(profileID: pid, chatID: "c_0000000000000010")?.folderID == top.folderID)

        // Delete top folder -> leaf becomes top-level, chat becomes unfiled (nil), never deleted!
        try store.deleteFolder(profileID: pid, folderID: top.folderID)
        let foldersAfterTop = try store.listFolders(profileID: pid)
        #expect(foldersAfterTop.first(where: { $0.folderID == leaf.folderID })?.parentID == nil)
        let survivingChat = try store.fetchConversation(profileID: pid, chatID: "c_0000000000000010")
        #expect(survivingChat != nil)
        #expect(survivingChat?.folderID == nil)
        #expect(survivingChat?.robinID == "c_0000000000000011")
    }

    @Test("Upsert preserves existing robinID and createdAt, unavailable state toggles cleanly")
    func upsertAndUnavailableLifecycle() throws {
        let store = try makeMemoryStore()
        let pid = DatabaseSchema.defaultProfileID
        let f1 = try store.createFolder(profileID: pid, name: "F1")
        let f2 = try store.createFolder(profileID: pid, name: "F2")

        let first = try store.archiveConversation(
            profileID: pid,
            chatID: "c_00000000000000aa",
            robinID: "c_00000000000000bb",
            folderID: f1.folderID,
            displayTitle: "Original Title"
        )
        try store.markConversationUnavailable(profileID: pid, chatID: "c_00000000000000aa")
        #expect(try store.fetchConversation(profileID: pid, chatID: "c_00000000000000aa")?.unavailableSince != nil)

        // Re-archive into F2 without robinID -> preserves robinID, clears unavailableSince
        let updated = try store.archiveConversation(
            profileID: pid,
            chatID: "c_00000000000000aa",
            robinID: nil,
            folderID: f2.folderID,
            displayTitle: "Updated Title"
        )
        #expect(updated.createdAt == first.createdAt)
        #expect(updated.robinID == "c_00000000000000bb")
        #expect(updated.folderID == f2.folderID)
        #expect(updated.unavailableSince == nil)

        try store.markConversationOpened(profileID: pid, chatID: "c_00000000000000aa")
        #expect(try store.fetchConversation(profileID: pid, chatID: "c_00000000000000aa")?.lastOpenedAt != nil)
    }

    @Test("JSON backup export/import round-trips and rejects cyclic backups")
    func jsonBackupRoundTrip() throws {
        let source = try makeMemoryStore()
        let pid = DatabaseSchema.defaultProfileID
        let f = try source.createFolder(profileID: pid, name: "Research", iconEmoji: "🔍", matchPrefix: "Paper, Bench")
        try source.archiveConversation(
            profileID: pid,
            chatID: "c_ffffffffffffffff",
            robinID: "c_eeeeeeeeeeeeeeee",
            folderID: f.folderID,
            displayTitle: "Paper Notes"
        )

        let jsonData = try source.exportBackupData()
        let restored = try makeMemoryStore()
        try restored.importBackupData(jsonData, replaceExisting: true)

        let folders = try restored.listFolders(profileID: pid)
        let convs = try restored.listConversations(profileID: pid)
        #expect(folders.count == 1)
        #expect(folders[0].matchPrefix == "Paper, Bench")
        #expect(convs.count == 1)
        #expect(convs[0].robinID == "c_eeeeeeeeeeeeeeee")

        // Reject cyclic backup
        let cyclic = WorkspaceBackup(
            schemaVersion: 1,
            exportedAt: 1,
            profiles: [ProfileRecord(profileID: pid, displayName: "Default", createdAt: 1)],
            folders: [
                FolderRecord(profileID: pid, folderID: "f1", parentID: "f2", name: "A", iconEmoji: nil, matchPrefix: nil, sortOrder: 0),
                FolderRecord(profileID: pid, folderID: "f2", parentID: "f1", name: "B", iconEmoji: nil, matchPrefix: nil, sortOrder: 1),
            ],
            conversations: []
        )
        let cyclicData = try JSONEncoder().encode(cyclic)
        #expect(throws: FolderStoreError.cycleDetected) {
            try restored.importBackupData(cyclicData, replaceExisting: true)
        }
    }

    @Test("Merge import rejects duplicate folderIDs, cross-DB cycles, and orphan references atomically")
    func mergeImportValidationAndAtomicUpdate() throws {
        let store = try makeMemoryStore()
        let pid = DatabaseSchema.defaultProfileID
        let f1 = try store.createFolder(profileID: pid, name: "Parent")
        let f2 = try store.createFolder(profileID: pid, name: "Child", parentID: f1.folderID)

        // Atomic updateFolder+move rejects descendant cycle without half-committing name
        #expect(throws: FolderStoreError.cycleDetected) {
            try store.updateFolder(profileID: pid, folderID: f1.folderID, name: "Renamed", iconEmoji: nil, matchPrefix: nil, newParentID: .some(f2.folderID))
        }
        #expect(try store.listFolders(profileID: pid).first(where: { $0.folderID == f1.folderID })?.name == "Parent")

        // Duplicate folderID in backup throws invalidBackup (must not crash)
        let dupBackup = WorkspaceBackup(
            schemaVersion: 1, exportedAt: 1,
            profiles: [ProfileRecord(profileID: pid, displayName: "Default", createdAt: 1)],
            folders: [
                FolderRecord(profileID: pid, folderID: "dup", parentID: nil, name: "A", iconEmoji: nil, matchPrefix: nil, sortOrder: 0),
                FolderRecord(profileID: pid, folderID: "dup", parentID: nil, name: "B", iconEmoji: nil, matchPrefix: nil, sortOrder: 1),
            ],
            conversations: []
        )
        #expect(throws: FolderStoreError.self) {
            try store.importBackupData(try JSONEncoder().encode(dupBackup), replaceExisting: false)
        }

        // Cross-DB merge cycle (existing f2.parent = f1; backup sets f1.parent = f2)
        let crossCycle = WorkspaceBackup(
            schemaVersion: 1, exportedAt: 1,
            profiles: [ProfileRecord(profileID: pid, displayName: "Default", createdAt: 1)],
            folders: [
                FolderRecord(profileID: pid, folderID: f1.folderID, parentID: f2.folderID, name: "Parent", iconEmoji: nil, matchPrefix: nil, sortOrder: 0),
            ],
            conversations: []
        )
        #expect(throws: FolderStoreError.cycleDetected) {
            try store.importBackupData(try JSONEncoder().encode(crossCycle), replaceExisting: false)
        }

        // Orphan parent folder rejected
        let orphanBackup = WorkspaceBackup(
            schemaVersion: 1, exportedAt: 1,
            profiles: [ProfileRecord(profileID: pid, displayName: "Default", createdAt: 1)],
            folders: [
                FolderRecord(profileID: pid, folderID: "lonely", parentID: "missing-parent", name: "Lonely", iconEmoji: nil, matchPrefix: nil, sortOrder: 0),
            ],
            conversations: []
        )
        #expect(throws: FolderStoreError.self) {
            try store.importBackupData(try JSONEncoder().encode(orphanBackup), replaceExisting: false)
        }
    }

    @Test("RobinIDResolver reads synthetic ChatInfo2.store read-only with immutable=1")
    func robinIDResolverSyntheticStore() throws {
        let tmpRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("GeminiFoldersTest-\(UUID().uuidString)", isDirectory: true)
        let userDir = tmpRoot.appendingPathComponent("user1", isDirectory: true)
        try FileManager.default.createDirectory(at: userDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpRoot) }

        let storeFile = userDir.appendingPathComponent("ChatInfo2.store")
        var db: OpaquePointer?
        #expect(sqlite3_open(storeFile.path, &db) == SQLITE_OK)
        let ddl = """
        CREATE TABLE ZCHATINFOSTOREDMODEL (
            Z_PK INTEGER PRIMARY KEY,
            ZCHATUUID TEXT,
            ZROBINCONVERSATIONID TEXT
        );
        INSERT INTO ZCHATINFOSTOREDMODEL VALUES (1, 'c_0000000000000001', 'c_0000000000000099');
        INSERT INTO ZCHATINFOSTOREDMODEL VALUES (2, 'c_0000000000000002', NULL);
        """
        #expect(sqlite3_exec(db, ddl, nil, nil, nil) == SQLITE_OK)
        sqlite3_close(db)

        let resolver = RobinIDResolver(cacheRootURL: tmpRoot)
        #expect(resolver.lookupRobinID(forChatID: "c_0000000000000001") == "c_0000000000000099")
        #expect(resolver.lookupRobinID(forChatID: "c_0000000000000002") == nil)
        #expect(resolver.lookupRobinID(forChatID: "c_0000000000000003") == nil)
        #expect(resolver.lookupRobinID(forChatID: "invalid") == nil)
    }
}
