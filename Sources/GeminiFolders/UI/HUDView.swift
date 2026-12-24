import AppKit
import Carbon
import Observation
import SwiftUI

enum HUDFlatRow: Identifiable, Equatable {
    case folder(FolderRecord, depth: Int, count: Int)
    case conversation(ConversationRecord, depth: Int)
    var id: String {
        switch self {
        case .folder(let f, _, _): return "f:\(f.folderID)"
        case .conversation(let c, _): return "c:\(c.chatID)"
        }
    }
}

enum InlineEditorMode: Equatable {
    case newFolder(parentID: String?, autoFileCurrent: Bool)
    case editFolder(FolderRecord)
    case renameConversation(ConversationRecord)
}

@MainActor
@Observable
public final class HUDViewModel {
    private let store: FolderStore; private let axClient: GeminiAXClient
    private let robinResolver: RobinIDResolver; private let opener: ConversationOpener
    private let onDismiss: @MainActor (Bool) -> Void; private let onOpenSettings: @MainActor () -> Void

    var profiles: [ProfileRecord] = []; var activeProfileID = DatabaseSchema.defaultProfileID
    var folders: [FolderRecord] = []; var conversations: [ConversationRecord] = []
    var windowState: GeminiWindowState = .notRunning; var expandedFolderIDs: Set<String> = []
    var searchQuery = "" { didSet { highlightedIndex = searchQuery.isEmpty ? -1 : 0 } }
    var highlightedIndex = -1; var statusBanner: String?; var focusToken = 0
    var inlineEditor: InlineEditorMode?; var editorName = ""; var editorEmoji = "📁"; var editorPrefix = ""; var editorParentID: String?

    init(store: FolderStore, axClient: GeminiAXClient, robinResolver: RobinIDResolver, opener: ConversationOpener,
         onDismiss: @escaping @MainActor (Bool) -> Void, onOpenSettings: @escaping @MainActor () -> Void) {
        self.store = store; self.axClient = axClient; self.robinResolver = robinResolver; self.opener = opener
        self.onDismiss = onDismiss; self.onOpenSettings = onOpenSettings
        self.activeProfileID = UserDefaults.standard.string(forKey: "GeminiFolders.ActiveProfileID") ?? DatabaseSchema.defaultProfileID
        reloadStorage()
        expandedFolderIDs = Set(folders.filter { $0.parentID == nil }.map(\.folderID))
    }

    var activeProfile: ProfileRecord? { profiles.first { $0.profileID == activeProfileID } }
    var activeConversation: ConversationRef? { windowState.activeConversation }
    var activeExistingRecord: ConversationRecord? { activeConversation.flatMap { c in conversations.first { $0.chatID == c.chatID } } }
    var suggestedTargetFolder: FolderRecord? {
        guard let active = activeConversation else { return nil }
        if let matched = PrefixMatcher.matchFolder(forTitle: active.title, in: folders) { return matched }
        if let lastID = lastUsedFolderID, let last = folders.first(where: { $0.folderID == lastID }) { return last }
        return folders.first
    }
    var isSuggestedByPrefix: Bool {
        guard let active = activeConversation, let target = suggestedTargetFolder else { return false }
        return PrefixMatcher.matchFolder(forTitle: active.title, in: folders)?.folderID == target.folderID
    }

    var flatRows: [HUDFlatRow] {
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !q.isEmpty {
            return folders.filter { "\($0.name) \($0.matchPrefix ?? "")".lowercased().contains(q) }.map { .folder($0, depth: 0, count: recursiveCount(for: $0.folderID)) }
                + conversations.filter { $0.displayTitle.lowercased().contains(q) }.map { .conversation($0, depth: 0) }
        }
        let byParent = Dictionary(grouping: folders, by: \.parentID)
        let byFolder = Dictionary(grouping: conversations, by: \.folderID)
        var rows: [HUDFlatRow] = []
        var visited = Set<String>()
        func append(_ parentID: String?, _ depth: Int) {
            for f in byParent[parentID] ?? [] where visited.insert(f.folderID).inserted {
                rows.append(.folder(f, depth: depth, count: recursiveCount(for: f.folderID)))
                if expandedFolderIDs.contains(f.folderID) {
                    append(f.folderID, depth + 1)
                    rows.append(contentsOf: (byFolder[f.folderID] ?? []).map { .conversation($0, depth: depth + 1) })
                }
            }
        }
        append(nil, 0)
        return rows + (byFolder[nil] ?? []).map { .conversation($0, depth: 0) }
    }

    @discardableResult
    func refreshFromGemini() -> GeminiWindowState {
        statusBanner = nil; inlineEditor = nil; searchQuery = ""; highlightedIndex = -1; focusToken &+= 1
        reloadStorage()
        windowState = axClient.inspectState()
        return windowState
    }

    func reloadStorage() {
        do {
            profiles = try store.listProfiles()
            if !profiles.contains(where: { $0.profileID == activeProfileID }), let first = profiles.first { activeProfileID = first.profileID }
            folders = try store.listFolders(profileID: activeProfileID)
            conversations = try store.listConversations(profileID: activeProfileID)
        } catch { statusBanner = error.localizedDescription }
    }

    func selectProfile(_ id: String) {
        activeProfileID = id; UserDefaults.standard.set(id, forKey: "GeminiFolders.ActiveProfileID")
        reloadStorage(); expandedFolderIDs = Set(folders.filter { $0.parentID == nil }.map(\.folderID))
    }

    func quickFileCurrentConversation(into folder: FolderRecord? = nil) {
        guard let active = activeConversation else { return }
        guard let target = folder ?? suggestedTargetFolder else { beginNewFolder(parentID: nil, autoFileCurrent: true); return }
        let robinID = robinResolver.lookupRobinID(forChatID: active.chatID)
        do {
            try store.archiveConversation(profileID: activeProfileID, chatID: active.chatID, robinID: robinID, folderID: target.folderID, displayTitle: activeExistingRecord?.displayTitle ?? active.title)
            lastUsedFolderID = target.folderID; expandedFolderIDs.insert(target.folderID); reloadStorage(); onDismiss(true)
        } catch { statusBanner = error.localizedDescription }
    }

    func openConversation(_ record: ConversationRecord) {
        onDismiss(false)
        Task { @MainActor in
            let robin = record.robinID ?? robinResolver.lookupRobinID(forChatID: record.chatID)
            let outcome = await opener.open(chatID: record.chatID, robinID: robin)
            if outcome.succeeded { try? store.markConversationOpened(profileID: record.profileID, chatID: record.chatID) }
            else { try? store.markConversationUnavailable(profileID: record.profileID, chatID: record.chatID) }
            reloadStorage()
        }
    }

    func expandGeminiSidebar() {
        _ = axClient.expandSidebarIfCollapsed()
        Task { @MainActor in try? await Task.sleep(for: .milliseconds(250)); windowState = axClient.inspectState() }
    }

    func toggleExpand(_ id: String) { if !expandedFolderIDs.remove(id).isSome { expandedFolderIDs.insert(id) } }
    func beginNewFolder(parentID: String?, autoFileCurrent: Bool = false) { editorName = ""; editorEmoji = "📁"; editorPrefix = ""; editorParentID = parentID; inlineEditor = .newFolder(parentID: parentID, autoFileCurrent: autoFileCurrent) }
    func beginEditFolder(_ f: FolderRecord) { editorName = f.name; editorEmoji = f.iconEmoji ?? "📁"; editorPrefix = f.matchPrefix ?? ""; editorParentID = f.parentID; inlineEditor = .editFolder(f) }
    func beginRenameConversation(_ c: ConversationRecord) { editorName = c.displayTitle; inlineEditor = .renameConversation(c) }
    func cancelInlineEditor() { inlineEditor = nil }
    func openSettings() { onOpenSettings() }
    func backingStore() -> FolderStore { store }

    func commitInlineEditor() {
        guard let mode = inlineEditor else { return }
        mutate {
            switch mode {
            case .newFolder(_, let autoFile):
                let created = try store.createFolder(profileID: activeProfileID, name: editorName, parentID: editorParentID, iconEmoji: editorEmoji, matchPrefix: editorPrefix)
                expandedFolderIDs.insert(created.folderID)
                if let p = editorParentID { expandedFolderIDs.insert(p) }
                inlineEditor = nil; reloadStorage()
                if autoFile, activeConversation != nil { quickFileCurrentConversation(into: created) }
            case .editFolder(let f):
                try store.updateFolder(profileID: activeProfileID, folderID: f.folderID, name: editorName, iconEmoji: editorEmoji, matchPrefix: editorPrefix, newParentID: .some(editorParentID))
                inlineEditor = nil
            case .renameConversation(let c):
                try store.renameConversation(profileID: activeProfileID, chatID: c.chatID, newTitle: editorName)
                inlineEditor = nil
            }
        }
    }

    func moveFolder(_ id: String, to parentID: String?) { mutate { try store.moveFolder(profileID: activeProfileID, folderID: id, newParentID: parentID) } }
    func deleteFolder(_ id: String) { mutate { try store.deleteFolder(profileID: activeProfileID, folderID: id); expandedFolderIDs.remove(id) } }
    func moveConversation(_ chatID: String, to folderID: String?) { mutate { try store.moveConversation(profileID: activeProfileID, chatID: chatID, folderID: folderID) } }
    func removeConversationBookmark(_ chatID: String) { mutate { try store.removeConversationBookmark(profileID: activeProfileID, chatID: chatID) } }

    func handleKeyDown(_ event: NSEvent) -> Bool {
        let code = Int(event.keyCode); let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if inlineEditor != nil {
            if code == kVK_Escape { cancelInlineEditor(); return true }
            if code == kVK_Return || code == kVK_ANSI_KeypadEnter { commitInlineEditor(); return true }
            return false
        }
        if mods == .command, event.charactersIgnoringModifiers?.lowercased() == "n" { beginNewFolder(parentID: nil); return true }
        if mods == .command, event.charactersIgnoringModifiers?.lowercased() == "r" {
            let rows = flatRows
            if rows.indices.contains(highlightedIndex) {
                switch rows[highlightedIndex] {
                case .folder(let f, _, _): beginEditFolder(f); return true
                case .conversation(let c, _): beginRenameConversation(c); return true
                }
            } else if let existing = activeExistingRecord { beginRenameConversation(existing); return true }
            return false
        }
        let rows = flatRows
        switch code {
        case kVK_Escape: if !searchQuery.isEmpty { searchQuery = "" } else { onDismiss(true) }; return true
        case kVK_DownArrow: if !rows.isEmpty { highlightedIndex = min(highlightedIndex + 1, rows.count - 1) }; return true
        case kVK_UpArrow: highlightedIndex = max(highlightedIndex - 1, (searchQuery.isEmpty && activeConversation != nil) ? -1 : 0); return true
        case kVK_RightArrow where searchQuery.isEmpty && rows.indices.contains(highlightedIndex):
            if case .folder(let f, _, _) = rows[highlightedIndex] { expandedFolderIDs.insert(f.folderID); return true }; return false
        case kVK_LeftArrow where searchQuery.isEmpty && rows.indices.contains(highlightedIndex):
            if case .folder(let f, _, _) = rows[highlightedIndex], expandedFolderIDs.contains(f.folderID) { expandedFolderIDs.remove(f.folderID); return true }; return false
        case kVK_Return, kVK_ANSI_KeypadEnter:
            if highlightedIndex == -1, activeConversation != nil { quickFileCurrentConversation(); return true }
            guard rows.indices.contains(highlightedIndex) else { return false }
            switch rows[highlightedIndex] {
            case .folder(let f, _, _): if mods.contains(.option), activeConversation != nil { quickFileCurrentConversation(into: f) } else { toggleExpand(f.folderID) }
            case .conversation(let c, _): openConversation(c)
            }
            return true
        default: return false
        }
    }

    private func mutate(_ work: () throws -> Void) { do { try work(); statusBanner = nil; reloadStorage() } catch { statusBanner = error.localizedDescription } }
    private var lastUsedFolderID: String? {
        get { UserDefaults.standard.string(forKey: "GeminiFolders.LastFolder.\(activeProfileID)") }
        set { UserDefaults.standard.set(newValue, forKey: "GeminiFolders.LastFolder.\(activeProfileID)") }
    }
    func excludedParentIDs(for folderID: String?) -> Set<String> {
        guard let folderID else { return [] }
        var blocked: Set<String> = [folderID]
        var queue = [folderID]
        while let current = queue.popLast() {
            for child in folders where child.parentID == current && blocked.insert(child.folderID).inserted {
                queue.append(child.folderID)
            }
        }
        return blocked
    }

    private func recursiveCount(for folderID: String) -> Int {
        var visited = Set<String>()
        func walk(_ id: String) -> Int {
            guard visited.insert(id).inserted else { return 0 }
            return conversations.filter { $0.folderID == id }.count
                + folders.filter { $0.parentID == id }.reduce(0) { $0 + walk($1.folderID) }
        }
        return walk(folderID)
    }
}

private extension Optional { var isSome: Bool { self != nil } }

struct HUDView: View {
    @Bindable var viewModel: HUDViewModel
    let shortcutDisplay: () -> String
    @FocusState private var searchFocused: Bool
    private let emojiChoices = ["📁", "⚡", "🧠", "💻", "📝", "🔍", "🍵", "📚", "🚀", "🎯"]

    var body: some View {
        VStack(spacing: 0) {
            headerBar; Divider().opacity(0.35)
            if let err = viewModel.statusBanner {
                Text(err).font(.system(size: 11)).foregroundStyle(.red).padding(.horizontal, 14).padding(.vertical, 5)
            }
            if viewModel.inlineEditor != nil { inlineEditorPanel } else {
                contextHeroCard
                folderTreeList
            }
            Divider().opacity(0.35)
            HStack(spacing: 12) { Text("↵ File / Open"); Text("↑↓ Navigate"); Text("⌘N Folder"); Text("⌘R Rename"); Spacer(); Text("\(shortcutDisplay()) / Esc") }
                .font(.system(size: 10.5)).foregroundStyle(.secondary).padding(.horizontal, 14).padding(.vertical, 7)
        }
        .frame(width: HUDPanel.defaultSize.width, height: HUDPanel.defaultSize.height)
        .onAppear { searchFocused = true }
        .onChange(of: viewModel.focusToken) { _, _ in searchFocused = true }
    }

    private var headerBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("Search folders or chats...", text: $viewModel.searchQuery).textFieldStyle(.plain).font(.system(size: 14)).focused($searchFocused)
            if !viewModel.searchQuery.isEmpty { Button { viewModel.searchQuery = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }.buttonStyle(.plain) }
            Menu {
                ForEach(viewModel.profiles) { p in
                    Button { viewModel.selectProfile(p.profileID) } label: { HStack { Text(p.displayName); if p.profileID == viewModel.activeProfileID { Image(systemName: "checkmark") } } }
                }
            } label: {
                Text(viewModel.activeProfile?.displayName ?? "Default").font(.system(size: 11, weight: .medium)).padding(.horizontal, 7).padding(.vertical, 3).background(Color.primary.opacity(0.08), in: Capsule())
            }.menuStyle(.borderlessButton).fixedSize()
            Button { viewModel.beginNewFolder(parentID: nil) } label: { Image(systemName: "folder.badge.plus") }.buttonStyle(.plain).help("New Folder (⌘N)")
            Button { viewModel.openSettings() } label: { Image(systemName: "gearshape") }.buttonStyle(.plain).help("Settings")
        }.padding(.horizontal, 14).padding(.vertical, 11)
    }

    @ViewBuilder
    private var contextHeroCard: some View {
        switch viewModel.windowState {
        case .activeConversation(let ref, _, _):
            let focused = viewModel.highlightedIndex == -1 && viewModel.searchQuery.isEmpty
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(viewModel.activeExistingRecord == nil ? "CURRENT CHAT" : "FILED CHAT").font(.system(size: 9.5, weight: .semibold)).foregroundStyle(.secondary)
                    Text(ref.title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                }
                Spacer(minLength: 6)
                Button { viewModel.quickFileCurrentConversation() } label: {
                    HStack(spacing: 4) {
                        if let t = viewModel.suggestedTargetFolder {
                            Text(t.iconEmoji ?? "📁"); Text(t.name).lineLimit(1)
                            Text(viewModel.isSuggestedByPrefix ? "Auto ↵" : "↵").font(.system(size: 10.5, weight: .semibold)).opacity(0.85)
                        } else { Text("New Folder & File ↵") }
                    }.font(.system(size: 11.5, weight: .medium)).padding(.horizontal, 9).padding(.vertical, 5).background(Color.accentColor, in: RoundedRectangle(cornerRadius: 7)).foregroundStyle(.white)
                }.buttonStyle(.plain)
            }
            .padding(.horizontal, 12).padding(.vertical, 9)
            .background(RoundedRectangle(cornerRadius: 9).fill(focused ? Color.accentColor.opacity(0.14) : Color.primary.opacity(0.05)).overlay(RoundedRectangle(cornerRadius: 9).stroke(focused ? Color.accentColor.opacity(0.55) : Color.clear, lineWidth: 1)))
            .padding(.horizontal, 10).padding(.vertical, 8)
        case .accessibilityRequired: bannerCard("lock.shield", .orange, "Accessibility permission is needed to read Gemini's sidebar.", "Open Settings") { viewModel.openSettings() }
        case .auxiliaryWindowFocused: bannerCard("sparkles.rectangle.stack", .orange, "Mini Chat / auxiliary window focused — filing paused to avoid misfiling main chat. Saved chats remain openable below.", nil, nil)
        case .sidebarCollapsed: bannerCard("sidebar.left", .blue, "Gemini sidebar is collapsed. Expand it to file the current chat, or click any saved chat below.", "Expand") { viewModel.expandGeminiSidebar() }
        case .notRunning, .noSelectedConversation:
            HStack(spacing: 6) {
                Image(systemName: "info.circle").foregroundStyle(.secondary)
                Text(viewModel.windowState == .notRunning ? "Gemini.app is not running — clicking a saved chat launches it via Deep Link." : "No active sidebar chat selected — browse or search saved chats below.").font(.system(size: 11.5)).foregroundStyle(.secondary)
                Spacer()
            }.padding(.horizontal, 14).padding(.vertical, 8)
        }
    }

    private func bannerCard(_ icon: String, _ tint: Color, _ text: String, _ btn: String?, _ action: (() -> Void)?) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon).foregroundStyle(tint); Text(text).font(.system(size: 11.5)); Spacer(minLength: 4)
            if let btn, let action { Button(btn, action: action).font(.system(size: 11, weight: .semibold)).buttonStyle(.borderedProminent).controlSize(.small) }
        }.padding(.horizontal, 11).padding(.vertical, 8).background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 8)).padding(.horizontal, 10).padding(.vertical, 8)
    }

    private var folderTreeList: some View {
        let rows = viewModel.flatRows
        return ScrollViewReader { proxy in
            ScrollView {
                if rows.isEmpty {
                    VStack(spacing: 8) {
                        Image(systemName: "folder.badge.plus").font(.system(size: 28)).foregroundStyle(.tertiary)
                        Text(viewModel.searchQuery.isEmpty ? "No folders yet" : "No matching folders or chats").font(.system(size: 13, weight: .medium)).foregroundStyle(.secondary)
                        if viewModel.searchQuery.isEmpty { Button("Create First Folder (⌘N)") { viewModel.beginNewFolder(parentID: nil) }.buttonStyle(.borderedProminent).controlSize(.small) }
                    }.frame(maxWidth: .infinity).padding(.top, 64)
                } else {
                    LazyVStack(spacing: 2) {
                        ForEach(Array(rows.enumerated()), id: \.element.id) { idx, row in
                            switch row {
                            case .folder(let f, let depth, let count):
                                FolderRowView(folder: f, depth: depth, isExpanded: viewModel.expandedFolderIDs.contains(f.folderID), conversationCount: count, isHighlighted: viewModel.highlightedIndex == idx, isSuggestedTarget: viewModel.suggestedTargetFolder?.folderID == f.folderID, canFileCurrent: viewModel.activeConversation != nil, movableTargets: viewModel.folders.filter { !viewModel.excludedParentIDs(for: f.folderID).contains($0.folderID) }, onToggleExpand: { viewModel.toggleExpand(f.folderID) }, onFileCurrentHere: { viewModel.quickFileCurrentConversation(into: f) }, onNewSubfolder: { viewModel.beginNewFolder(parentID: f.folderID) }, onEdit: { viewModel.beginEditFolder(f) }, onMove: { viewModel.moveFolder(f.folderID, to: $0) }, onDelete: { viewModel.deleteFolder(f.folderID) }).id(row.id)
                            case .conversation(let c, let depth):
                                ConversationRowView(conversation: c, depth: depth, isHighlighted: viewModel.highlightedIndex == idx, isActiveInGemini: viewModel.activeConversation?.chatID == c.chatID, allFolders: viewModel.folders, onOpen: { viewModel.openConversation(c) }, onRename: { viewModel.beginRenameConversation(c) }, onMove: { viewModel.moveConversation(c.chatID, to: $0) }, onRemoveBookmark: { viewModel.removeConversationBookmark(c.chatID) }).id(row.id)
                            }
                        }
                    }.padding(.horizontal, 6).padding(.vertical, 4)
                }
            }.onChange(of: viewModel.highlightedIndex) { _, idx in if rows.indices.contains(idx) { proxy.scrollTo(rows[idx].id, anchor: .center) } }
        }
    }

    private var inlineEditorPanel: some View {
        VStack(alignment: .leading, spacing: 12) {
            switch viewModel.inlineEditor {
            case .newFolder(_, let autoFile): Text(autoFile ? "New Folder & File Current Chat" : "New Folder").font(.headline); folderEditorFields(editingFolderID: nil)
            case .editFolder(let f): Text("Edit Folder").font(.headline); folderEditorFields(editingFolderID: f.folderID)
            case .renameConversation:
                Text("Rename Local Display Title").font(.headline)
                TextField("Display title", text: $viewModel.editorName).textFieldStyle(.roundedBorder)
                Text("Only changes the label inside GeminiFolders; never alters Gemini.app.").font(.caption).foregroundStyle(.secondary)
            case nil: EmptyView()
            }
            Spacer()
            HStack {
                Spacer(); Button("Cancel (Esc)") { viewModel.cancelInlineEditor() }
                Button("Save (↵)") { viewModel.commitInlineEditor() }.buttonStyle(.borderedProminent).disabled(viewModel.editorName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }.padding(16)
    }

    @ViewBuilder
    private func folderEditorFields(editingFolderID: String?) -> some View {
        TextField("Folder name (e.g. Architecture, Tea Notes)", text: $viewModel.editorName).textFieldStyle(.roundedBorder)
        HStack(spacing: 6) {
            ForEach(emojiChoices, id: \.self) { emoji in
                Button(emoji) { viewModel.editorEmoji = emoji }.buttonStyle(.plain).padding(5)
                    .background(RoundedRectangle(cornerRadius: 6).fill(viewModel.editorEmoji == emoji ? Color.accentColor.opacity(0.25) : Color.primary.opacity(0.06)))
            }
        }
        TextField("Auto-match prefixes/keywords (comma-separated, e.g. Swift, OpenSpec)", text: $viewModel.editorPrefix).textFieldStyle(.roundedBorder)
        let blocked = viewModel.excludedParentIDs(for: editingFolderID)
        Picker("Parent Folder", selection: $viewModel.editorParentID) {
            Text("Top Level").tag(String?.none)
            ForEach(viewModel.folders.filter { !blocked.contains($0.folderID) }) { f in Text("\(f.iconEmoji ?? "📁") \(f.name)").tag(Optional(f.folderID)) }
        }
    }
}
