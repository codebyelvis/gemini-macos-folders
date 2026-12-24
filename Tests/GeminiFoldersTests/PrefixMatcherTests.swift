import Carbon
import Foundation
import Testing
@testable import GeminiFolders

@Suite("PrefixMatcher & HotKeyShortcut Tests")
struct PrefixMatcherTests {
    private func folder(_ id: String, name: String, prefix: String?, order: Int = 0) -> FolderRecord {
        FolderRecord(
            profileID: DatabaseSchema.defaultProfileID,
            folderID: id,
            parentID: nil,
            name: name,
            iconEmoji: nil,
            matchPrefix: prefix,
            sortOrder: order
        )
    }

    @Test("Parses ASCII and CJK comma/semicolon rules with deduplication")
    func parsesRules() {
        let tokens = PrefixMatcher.parseTokens("Swift, openspec，swift; 架构； ")
        #expect(tokens == ["Swift", "openspec", "架构"])
    }

    @Test("Matches prefixes case-insensitively including bracketed titles")
    func matchesPrefixAndBrackets() {
        let folders = [
            folder("f1", name: "Engineering", prefix: "Swift, OpenSpec", order: 0),
            folder("f2", name: "Tea Notes", prefix: "紫砂, 茶器", order: 1),
        ]
        #expect(PrefixMatcher.matchFolder(forTitle: "openspec: Track 3 review", in: folders)?.folderID == "f1")
        #expect(PrefixMatcher.matchFolder(forTitle: "【紫砂】朱泥壶冲泡记录", in: folders)?.folderID == "f2")
        #expect(PrefixMatcher.matchFolder(forTitle: "[SWIFT] Concurrency migration", in: folders)?.folderID == "f1")
    }

    @Test("Prefers prefix match over substring match and longest token over shorter")
    func precedenceRules() {
        let folders = [
            folder("short", name: "Short", prefix: "AI", order: 0),
            folder("long", name: "Long", prefix: "AI Agent", order: 1),
            folder("mid", name: "Mid", prefix: "Workflow", order: 2),
        ]
        #expect(PrefixMatcher.matchFolder(forTitle: "AI Agent Workflow Design", in: folders)?.folderID == "long")
        #expect(PrefixMatcher.matchFolder(forTitle: "My Workflow Notes", in: folders)?.folderID == "mid")
        #expect(PrefixMatcher.matchFolder(forTitle: "Unrelated Topic", in: folders) == nil)
    }

    @Test("Default shortcut is ⌃⌥F and flags bare ⌥F Cocoa conflict")
    func shortcutConflictDetection() {
        let def = HotKeyShortcut.defaultShortcut
        #expect(def.displayString == "⌃⌥F")
        #expect(!def.isCocoaOptionFConflict)

        let optionF = HotKeyShortcut(keyCode: UInt32(kVK_ANSI_F), carbonModifiers: UInt32(optionKey))
        #expect(optionF.displayString == "⌥F")
        #expect(optionF.isCocoaOptionFConflict)
    }

    @Test("HotKeyController restores mount state after recording pause")
    @MainActor
    func hotKeyRecordingPauseRestoresMount() {
        let controller = HotKeyController(shortcut: .defaultShortcut) {}
        defer { controller.teardown() }

        controller.setMounted(true)
        #expect(controller.isMounted)
        controller.setPausedForRecording(true)
        #expect(!controller.isMounted)
        controller.setPausedForRecording(false)
        #expect(controller.isMounted)
        controller.setMounted(false)
        #expect(!controller.isMounted)
    }
}
