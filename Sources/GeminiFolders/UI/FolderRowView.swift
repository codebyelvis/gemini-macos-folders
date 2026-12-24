import SwiftUI

struct FolderRowView: View {
    let folder: FolderRecord
    let depth: Int
    let isExpanded: Bool
    let conversationCount: Int
    let isHighlighted: Bool
    let isSuggestedTarget: Bool
    let canFileCurrent: Bool
    let movableTargets: [FolderRecord]
    let onToggleExpand: () -> Void
    let onFileCurrentHere: () -> Void
    let onNewSubfolder: () -> Void
    let onEdit: () -> Void
    let onMove: (String?) -> Void
    let onDelete: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            Button(action: onToggleExpand) {
                Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                    .font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary).frame(width: 14, height: 14)
            }.buttonStyle(.plain)
            Text(folder.iconEmoji ?? "📁").font(.system(size: 13))
            Text(folder.name).font(.system(size: 13, weight: .medium)).lineLimit(1)
            if let prefix = folder.matchPrefix, !prefix.isEmpty {
                Text(prefix).font(.system(size: 10, design: .monospaced)).foregroundStyle(.secondary).lineLimit(1)
                    .padding(.horizontal, 5).padding(.vertical, 1).background(Color.primary.opacity(0.08), in: Capsule())
            }
            Spacer(minLength: 4)
            if isSuggestedTarget && canFileCurrent {
                Button("File ↵", action: onFileCurrentHere)
                    .font(.system(size: 10, weight: .semibold)).buttonStyle(.plain)
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(Color.accentColor.opacity(0.22), in: Capsule()).foregroundStyle(Color.accentColor)
            }
            Text("\(conversationCount)").font(.system(size: 11, design: .rounded)).foregroundStyle(.secondary).monospacedDigit()
        }
        .padding(.leading, CGFloat(depth) * 16 + 8).padding(.trailing, 10).padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 7).fill(isHighlighted ? Color.accentColor.opacity(0.22) : Color.clear))
        .contentShape(Rectangle())
        .onTapGesture { onToggleExpand() }
        .contextMenu {
            if canFileCurrent { Button("File Current Chat Here", action: onFileCurrentHere); Divider() }
            Button("New Subfolder...", action: onNewSubfolder)
            Button("Edit Folder & Prefix Rules...", action: onEdit)
            Menu("Move Folder To") {
                Button("Top Level") { onMove(nil) }.disabled(folder.parentID == nil)
                Divider()
                ForEach(movableTargets) { target in
                    Button("\(target.iconEmoji ?? "📁") \(target.name)") { onMove(target.folderID) }.disabled(folder.parentID == target.folderID)
                }
            }
            Divider()
            Button("Delete Folder (Keep Chats)", role: .destructive, action: onDelete)
        }
    }
}

struct ConversationRowView: View {
    let conversation: ConversationRecord
    let depth: Int
    let isHighlighted: Bool
    let isActiveInGemini: Bool
    let allFolders: [FolderRecord]
    let onOpen: () -> Void
    let onRename: () -> Void
    let onMove: (String?) -> Void
    let onRemoveBookmark: () -> Void

    var body: some View {
        HStack(spacing: 7) {
            Circle().fill(isActiveInGemini ? Color.accentColor : Color.secondary.opacity(0.35)).frame(width: 6, height: 6)
            Text(conversation.displayTitle)
                .font(.system(size: 12.5, weight: isActiveInGemini ? .semibold : .regular))
                .foregroundStyle(conversation.unavailableSince == nil ? .primary : .secondary).lineLimit(1)
            Spacer(minLength: 4)
            if conversation.unavailableSince != nil {
                Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 10)).foregroundStyle(.orange)
                    .help("Last open attempt could not locate this thread in Gemini.app")
            } else if isActiveInGemini {
                Text("Active").font(.system(size: 10, weight: .medium)).foregroundStyle(Color.accentColor)
            }
        }
        .padding(.leading, CGFloat(depth) * 16 + 24).padding(.trailing, 10).padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: 7).fill(isHighlighted ? Color.accentColor.opacity(0.22) : Color.clear))
        .contentShape(Rectangle())
        .onTapGesture { onOpen() }
        .contextMenu {
            Button("Open in Gemini", action: onOpen)
            Button("Rename Local Title...", action: onRename)
            Menu("Move to Folder") {
                Button("Unfiled") { onMove(nil) }.disabled(conversation.folderID == nil)
                Divider()
                ForEach(allFolders) { folder in
                    Button("\(folder.iconEmoji ?? "📁") \(folder.name)") { onMove(folder.folderID) }.disabled(conversation.folderID == folder.folderID)
                }
            }
            Divider()
            Button("Remove Bookmark (Keeps Gemini Chat)", role: .destructive, action: onRemoveBookmark)
        }
    }
}
