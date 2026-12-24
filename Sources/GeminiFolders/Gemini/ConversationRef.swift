import Foundation

public struct ConversationRef: Equatable, Hashable, Sendable {
    public let chatID: String
    public let robinID: String?
    public let title: String

    public init(chatID: String, robinID: String? = nil, title: String) {
        self.chatID = chatID
        self.robinID = robinID
        self.title = title
    }
}

public enum ConversationIdentifier {
    public static let sidebarIdentifierPrefix = "sidebar.conversation."
    public static let deepLinkScheme = "googlegemini"

    public static func isValidConversationID(_ value: String) -> Bool {
        guard value.hasPrefix("c_") else { return false }
        let hexPart = value.dropFirst(2)
        guard (8...64).contains(hexPart.count) else { return false }
        return hexPart.allSatisfy { ch in
            ch.isASCII && (ch.isNumber || ("a"..."f").contains(ch) || ("A"..."F").contains(ch))
        }
    }

    public static func extractChatID(fromAXIdentifier identifier: String) -> String? {
        guard identifier.hasPrefix(sidebarIdentifierPrefix) else { return nil }
        let candidate = String(identifier.dropFirst(sidebarIdentifierPrefix.count))
        return isValidConversationID(candidate) ? candidate : nil
    }

    public static func sanitizeTitle(_ raw: String?) -> String {
        guard let raw else { return "" }
        let collapsed = raw
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\t", with: " ")
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
        return collapsed.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static func deepLinkURL(for conversationID: String) -> URL? {
        guard isValidConversationID(conversationID) else { return nil }
        return URL(string: "\(deepLinkScheme)://conversation/\(conversationID)")
    }
}

public enum PrefixMatcher {
    private static let leadingWrappers = CharacterSet(charactersIn: "[]【】()#「」『』《》<>:：-—·• ")

    public static func parseTokens(_ raw: String?) -> [String] {
        guard let raw, !raw.isEmpty else { return [] }
        let separators = CharacterSet(charactersIn: ",，;；")
        var seen = Set<String>()
        var tokens: [String] = []
        for part in raw.components(separatedBy: separators) {
            let trimmed = part.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let key = trimmed.lowercased()
            if seen.insert(key).inserted {
                tokens.append(trimmed)
            }
        }
        return tokens
    }

    public static func matchFolder(forTitle title: String, in folders: [FolderRecord]) -> FolderRecord? {
        let normalizedTitle = ConversationIdentifier.sanitizeTitle(title).lowercased()
        guard !normalizedTitle.isEmpty else { return nil }
        let strippedTitle = normalizedTitle.trimmingCharacters(in: leadingWrappers)

        var bestPrefix: (folder: FolderRecord, length: Int)?
        var bestContains: (folder: FolderRecord, length: Int)?

        let ordered = folders.sorted {
            if $0.sortOrder != $1.sortOrder { return $0.sortOrder < $1.sortOrder }
            return $0.folderID < $1.folderID
        }

        for folder in ordered {
            for token in parseTokens(folder.matchPrefix) {
                let lowered = token.lowercased()
                let score = lowered.count
                if normalizedTitle.hasPrefix(lowered) || strippedTitle.hasPrefix(lowered) {
                    if bestPrefix == nil || score > bestPrefix!.length {
                        bestPrefix = (folder, score)
                    }
                } else if normalizedTitle.contains(lowered) {
                    if bestContains == nil || score > bestContains!.length {
                        bestContains = (folder, score)
                    }
                }
            }
        }
        return bestPrefix?.folder ?? bestContains?.folder
    }
}
