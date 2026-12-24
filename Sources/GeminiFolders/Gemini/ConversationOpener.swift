import AppKit
import Foundation

public enum ConversationOpenOutcome: Equatable, Sendable {
    case openedViaAX
    case openedViaDeepLink(usedID: String)
    case failed(String)

    public var succeeded: Bool {
        switch self {
        case .openedViaAX, .openedViaDeepLink: return true
        case .failed: return false
        }
    }
}

@MainActor
public final class ConversationOpener {
    private let axClient: GeminiAXClient

    public init(axClient: GeminiAXClient) {
        self.axClient = axClient
    }

    /// Dual-channel opener verified against native Gemini.app:
    /// 1. Channel 1 (AXPress): in-place instant switch when the conversation is visible in the sidebar outline.
    ///    Note: SwiftUI-bridged outline buttons can return AXError.failure (-25200) even when the press succeeds,
    ///    so selection state is verified briefly before deciding whether to fall back.
    /// 2. Channel 2a (Deep Link via chat_id): googlegemini://conversation/<chat_id>, which handles off-screen
    ///    historical threads, collapsed sidebar, and dual-ID records in-place without opening extra windows.
    /// 3. Channel 2b (Deep Link fallback via robin_id): if robin_id differs from chat_id and 2a produced no
    ///    window title / selection change, retry with googlegemini://conversation/<robin_id>.
    public func open(chatID: String, robinID: String?) async -> ConversationOpenOutcome {
        guard ConversationIdentifier.isValidConversationID(chatID) else {
            return .failed("Invalid conversation identifier")
        }

        // Channel 1: AXPress on visible sidebar item
        switch axClient.pressVisibleConversation(chatID: chatID) {
        case .dispatched:
            try? await Task.sleep(for: .milliseconds(160))
            if axClient.currentSelectedChatID() == chatID {
                return .openedViaAX
            }
        case .notRunning, .notVisible:
            break
        }

        // Channel 2a: Deep Link using chatID (empirically highest hit rate)
        let beforeTitle = axClient.currentMainWindowTitle()
        let beforeSelected = axClient.currentSelectedChatID()

        guard let primaryURL = ConversationIdentifier.deepLinkURL(for: chatID) else {
            return .failed("Unable to build deep link URL")
        }

        let primaryOpened = NSWorkspace.shared.open(primaryURL)
        if primaryOpened {
            axClient.activateMainWindow()
            if let robinID, robinID != chatID, ConversationIdentifier.isValidConversationID(robinID) {
                try? await Task.sleep(for: .milliseconds(450))
                let afterTitle = axClient.currentMainWindowTitle()
                let afterSelected = axClient.currentSelectedChatID()
                let changed = (afterSelected == chatID) || (afterTitle != nil && afterTitle != beforeTitle) || (afterSelected != beforeSelected)
                if changed {
                    return .openedViaDeepLink(usedID: chatID)
                }
                // Channel 2b: Fallback to distinct robinID
                if let fallbackURL = ConversationIdentifier.deepLinkURL(for: robinID),
                   NSWorkspace.shared.open(fallbackURL) {
                    axClient.activateMainWindow()
                    return .openedViaDeepLink(usedID: robinID)
                }
            }
            return .openedViaDeepLink(usedID: chatID)
        }

        // Direct fallback if primaryURL could not be dispatched
        if let robinID, robinID != chatID,
           let fallbackURL = ConversationIdentifier.deepLinkURL(for: robinID),
           NSWorkspace.shared.open(fallbackURL) {
            axClient.activateMainWindow()
            return .openedViaDeepLink(usedID: robinID)
        }

        return .failed("Failed to open conversation in Gemini.app")
    }
}
