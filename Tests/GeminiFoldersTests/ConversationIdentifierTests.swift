import CoreGraphics
import Foundation
import Testing
@testable import GeminiFolders

@Suite("ConversationIdentifier & Geometry Tests")
struct ConversationIdentifierTests {
    @Test("Extracts valid chat IDs from AXIdentifier")
    func extractsValidAXIdentifier() {
        #expect(
            ConversationIdentifier.extractChatID(fromAXIdentifier: "sidebar.conversation.c_0000000000000001")
                == "c_0000000000000001"
        )
        #expect(
            ConversationIdentifier.extractChatID(fromAXIdentifier: "sidebar.conversation.c_abcdef0123456789")
                == "c_abcdef0123456789"
        )
    }

    @Test("Rejects malformed or injection AXIdentifiers")
    func rejectsMalformedAXIdentifiers() {
        #expect(ConversationIdentifier.extractChatID(fromAXIdentifier: "sidebar_toggle") == nil)
        #expect(ConversationIdentifier.extractChatID(fromAXIdentifier: "sidebar.conversation.") == nil)
        #expect(ConversationIdentifier.extractChatID(fromAXIdentifier: "sidebar.conversation.c_short") == nil)
        #expect(ConversationIdentifier.extractChatID(fromAXIdentifier: "sidebar.conversation.c_0000000000000001/evil") == nil)
        #expect(ConversationIdentifier.extractChatID(fromAXIdentifier: "sidebar.conversation.c_0000000000000001?x=1") == nil)
        #expect(ConversationIdentifier.extractChatID(fromAXIdentifier: "sidebar.conversation.not_hex_id_123456") == nil)
    }

    @Test("Builds safe deep link URLs only for valid IDs")
    func deepLinkValidation() {
        let valid = ConversationIdentifier.deepLinkURL(for: "c_0000000000000001")
        #expect(valid?.absoluteString == "googlegemini://conversation/c_0000000000000001")
        #expect(ConversationIdentifier.deepLinkURL(for: "../newchat") == nil)
        #expect(ConversationIdentifier.deepLinkURL(for: "c_0000000000000001#frag") == nil)
    }

    @Test("Sanitizes multiline and extra-whitespace titles")
    func titleSanitization() {
        #expect(ConversationIdentifier.sanitizeTitle("  Swift 6\n\tConcurrency   Notes \r\n ") == "Swift 6 Concurrency Notes")
        #expect(ConversationIdentifier.sanitizeTitle("   \n\t  ") == "")
        #expect(ConversationIdentifier.sanitizeTitle(nil) == "")
    }

    @Test("Converts AX top-left rects to AppKit bottom-left rects across multi-monitor setups")
    @MainActor
    func axToAppKitConversion() {
        let axRect = CGRect(x: -1873, y: -8, width: 1873, height: 1050)
        let appKit = GeminiAXClient.axRectToAppKitRect(axRect, primaryScreenHeight: 1080)
        #expect(appKit.origin.x == -1873)
        #expect(appKit.origin.y == 38)
        #expect(appKit.width == 1873)
        #expect(appKit.height == 1050)
    }

    @Test("Centers HUD on screen with maximum intersection and clamps to visible frame")
    @MainActor
    func multiScreenHUDPositioning() {
        let leftScreen = CGRect(x: -1920, y: 0, width: 1920, height: 1055)
        let mainScreen = CGRect(x: 0, y: 0, width: 1728, height: 1080)
        let windowOnLeft = CGRect(x: -1873, y: 20, width: 1873, height: 1020)

        let hud = HUDPanel.computeFrame(
            mainWindowFrame: windowOnLeft,
            panelSize: CGSize(width: 460, height: 520),
            screens: [leftScreen, mainScreen],
            fallbackMouseLocation: nil
        )
        #expect(hud.minX >= leftScreen.minX + 16)
        #expect(hud.maxX <= leftScreen.maxX - 16)
        #expect(hud.minY >= leftScreen.minY + 16)
        #expect(hud.maxY <= leftScreen.maxY - 16)
        #expect(hud.midX < 0)
    }
}
