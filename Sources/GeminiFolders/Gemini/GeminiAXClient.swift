import AppKit
import ApplicationServices
import Foundation

public enum GeminiWindowState: Equatable, Sendable {
    case notRunning
    case accessibilityRequired
    case auxiliaryWindowFocused(mainWindowFrame: CGRect?)
    case sidebarCollapsed(mainWindowFrame: CGRect)
    case noSelectedConversation(mainWindowFrame: CGRect, visibleCount: Int)
    case activeConversation(ConversationRef, mainWindowFrame: CGRect, visibleCount: Int)

    public var mainWindowFrame: CGRect? {
        switch self {
        case .notRunning, .accessibilityRequired: return nil
        case .auxiliaryWindowFocused(let frame): return frame
        case .sidebarCollapsed(let frame), .noSelectedConversation(let frame, _), .activeConversation(_, let frame, _): return frame
        }
    }

    public var activeConversation: ConversationRef? {
        if case .activeConversation(let ref, _, _) = self { return ref }
        return nil
    }
}

public enum AXPressDispatchResult: Equatable, Sendable {
    case notRunning
    case notVisible
    case dispatched(AXError)
}

@MainActor
public final class GeminiAXClient {
    public static let geminiBundleIdentifier = "com.google.GeminiMacOS"
    private static let sidebarToggleID = "sidebar_toggle"
    private static let overviewButtonID = "omnichatOverviewButton"

    public init() {}

    public func isAccessibilityTrusted() -> Bool { AXIsProcessTrusted() }

    public func requestAccessibilityPrompt() {
        _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt" as CFString: kCFBooleanTrue!] as CFDictionary)
    }

    public func openAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    public func runningGeminiApp() -> NSRunningApplication? {
        NSRunningApplication.runningApplications(withBundleIdentifier: Self.geminiBundleIdentifier).first
    }

    public func inspectState() -> GeminiWindowState {
        guard isAccessibilityTrusted() else { return .accessibilityRequired }
        guard let app = runningGeminiApp() else { return .notRunning }

        let axApp = AXUIElementCreateApplication(app.processIdentifier)
        let mainWin = locateMainChatWindow(in: axApp)
        let mainFrame = mainWin.flatMap { axFrame($0) }.map { Self.axRectToAppKitRect($0) }

        if let focused = axElementAttr(axApp, kAXFocusedWindowAttribute) {
            let focusedIsMain = mainWin.map { CFEqual(focused, $0) } ?? isMainChatWindow(focused)
            if !focusedIsMain { return .auxiliaryWindowFocused(mainWindowFrame: mainFrame) }
        }
        guard let mainWin else { return .auxiliaryWindowFocused(mainWindowFrame: nil) }
        let resolvedFrame = mainFrame ?? .zero
        guard let outline = findSidebarOutline(in: mainWin) else { return .sidebarCollapsed(mainWindowFrame: resolvedFrame) }

        let items = readSidebarButtons(in: outline)
        let selected = items.filter(\.selected)
        if selected.count == 1, let active = selected.first {
            let ref = ConversationRef(chatID: active.chatID, title: active.title.isEmpty ? "Untitled Chat" : active.title)
            return .activeConversation(ref, mainWindowFrame: resolvedFrame, visibleCount: items.count)
        }
        return .noSelectedConversation(mainWindowFrame: resolvedFrame, visibleCount: items.count)
    }

    public func currentMainWindowTitle() -> String? {
        guard isAccessibilityTrusted(), let app = runningGeminiApp(),
              let mainWin = locateMainChatWindow(in: AXUIElementCreateApplication(app.processIdentifier)) else { return nil }
        return axAttr(mainWin, kAXTitleAttribute) as? String
    }

    public func currentSelectedChatID() -> String? {
        guard isAccessibilityTrusted(), let app = runningGeminiApp(),
              let mainWin = locateMainChatWindow(in: AXUIElementCreateApplication(app.processIdentifier)),
              let outline = findSidebarOutline(in: mainWin) else { return nil }
        let selected = readSidebarButtons(in: outline).filter(\.selected)
        return selected.count == 1 ? selected[0].chatID : nil
    }

    public func activateMainWindow() {
        guard let app = runningGeminiApp() else { return }
        app.activate()
        if isAccessibilityTrusted(),
           let mainWin = locateMainChatWindow(in: AXUIElementCreateApplication(app.processIdentifier)) {
            _ = AXUIElementPerformAction(mainWin, kAXRaiseAction as CFString)
        }
    }

    public func pressVisibleConversation(chatID: String) -> AXPressDispatchResult {
        guard isAccessibilityTrusted(), let app = runningGeminiApp() else { return .notRunning }
        let axApp = AXUIElementCreateApplication(app.processIdentifier)
        guard let mainWin = locateMainChatWindow(in: axApp),
              let outline = findSidebarOutline(in: mainWin),
              let target = readSidebarButtons(in: outline).first(where: { $0.chatID == chatID }) else {
            return .notVisible
        }
        app.activate()
        _ = AXUIElementPerformAction(mainWin, kAXRaiseAction as CFString)
        return .dispatched(AXUIElementPerformAction(target.button, kAXPressAction as CFString))
    }

    @discardableResult
    public func expandSidebarIfCollapsed() -> Bool {
        guard isAccessibilityTrusted(), let app = runningGeminiApp(),
              let mainWin = locateMainChatWindow(in: AXUIElementCreateApplication(app.processIdentifier)) else { return false }
        if findSidebarOutline(in: mainWin) != nil { return true }
        guard let toggle = findElement(in: mainWin, identifier: Self.sidebarToggleID, maxDepth: 7) else { return false }
        return AXUIElementPerformAction(toggle, kAXPressAction as CFString) == .success || findSidebarOutline(in: mainWin) != nil
    }

    public static func axRectToAppKitRect(_ axRect: CGRect, primaryScreenHeight: CGFloat? = nil) -> CGRect {
        let h = primaryScreenHeight
            ?? (NSScreen.screens.first(where: { $0.frame.origin == .zero }) ?? NSScreen.screens.first)?.frame.height
            ?? 1080
        return CGRect(x: axRect.origin.x, y: h - axRect.origin.y - axRect.height, width: axRect.width, height: axRect.height)
    }

    // MARK: - Private AX Helpers

    private struct SidebarButtonEntry { let button: AXUIElement; let chatID: String; let title: String; let selected: Bool }

    private func locateMainChatWindow(in axApp: AXUIElement) -> AXUIElement? {
        if let mainWin = axElementAttr(axApp, kAXMainWindowAttribute), isMainChatWindow(mainWin) { return mainWin }
        if let windows = axAttr(axApp, kAXWindowsAttribute) as? [AXUIElement],
           let match = windows.first(where: { isMainChatWindow($0) }) { return match }
        return axElementAttr(axApp, kAXMainWindowAttribute)
    }

    private func isMainChatWindow(_ window: AXUIElement) -> Bool {
        guard (axAttr(window, kAXSubroleAttribute) as? String) == kAXStandardWindowSubrole else { return false }
        return findElement(in: window, identifier: Self.sidebarToggleID, maxDepth: 7) != nil
            || findElement(in: window, identifier: Self.overviewButtonID, maxDepth: 4) != nil
    }

    private func findSidebarOutline(in mainWin: AXUIElement) -> AXUIElement? {
        func walk(_ el: AXUIElement, depth: Int) -> AXUIElement? {
            if depth > 4 { return nil }
            if (axAttr(el, kAXRoleAttribute) as? String) == kAXSplitGroupRole {
                for pane in axChildren(el) where (axAttr(pane, kAXRoleAttribute) as? String) == kAXGroupRole {
                    for scroll in axChildren(pane) where (axAttr(scroll, kAXRoleAttribute) as? String) == kAXScrollAreaRole {
                        if let outline = axChildren(scroll).first(where: { (axAttr($0, kAXRoleAttribute) as? String) == kAXOutlineRole }) {
                            return outline
                        }
                    }
                }
                return nil
            }
            for child in axChildren(el) { if let found = walk(child, depth: depth + 1) { return found } }
            return nil
        }
        return walk(mainWin, depth: 0)
    }

    private func readSidebarButtons(in outline: AXUIElement) -> [SidebarButtonEntry] {
        var entries: [SidebarButtonEntry] = []
        for row in axChildren(outline) {
            for cell in axChildren(row) {
                for item in axChildren(cell) {
                    guard let ident = axAttr(item, kAXIdentifierAttribute) as? String,
                          let chatID = ConversationIdentifier.extractChatID(fromAXIdentifier: ident) else { continue }
                    entries.append(SidebarButtonEntry(
                        button: item, chatID: chatID, title: extractTitle(item),
                        selected: (axAttr(item, kAXSelectedAttribute) as? Bool) ?? false
                    ))
                }
            }
        }
        return entries
    }

    private func extractTitle(_ button: AXUIElement) -> String {
        for candidate in [
            axAttr(button, kAXDescriptionAttribute) as? String,
            (axAttr(button, "AXAttributedDescription") as? NSAttributedString)?.string,
            axAttr(button, kAXTitleAttribute) as? String,
        ] {
            let cleaned = ConversationIdentifier.sanitizeTitle(candidate)
            if !cleaned.isEmpty { return cleaned }
        }
        return ""
    }

    private func findElement(in root: AXUIElement, identifier: String, maxDepth: Int) -> AXUIElement? {
        func walk(_ el: AXUIElement, depth: Int) -> AXUIElement? {
            if depth > maxDepth { return nil }
            if (axAttr(el, kAXIdentifierAttribute) as? String) == identifier { return el }
            let role = axAttr(el, kAXRoleAttribute) as? String ?? ""
            if role == kAXOutlineRole || role == kAXTableRole || role == kAXTextAreaRole
                || role == kAXScrollAreaRole || role == "AXWebArea" || role == kAXStaticTextRole { return nil }
            for child in axChildren(el) { if let found = walk(child, depth: depth + 1) { return found } }
            return nil
        }
        return walk(root, depth: 0)
    }

    private func axAttr(_ el: AXUIElement, _ attr: String) -> AnyObject? {
        var val: CFTypeRef?
        return AXUIElementCopyAttributeValue(el, attr as CFString, &val) == .success ? val : nil
    }

    private func axElementAttr(_ el: AXUIElement, _ attr: String) -> AXUIElement? {
        guard let raw = axAttr(el, attr), CFGetTypeID(raw) == AXUIElementGetTypeID() else { return nil }
        return unsafeDowncast(raw, to: AXUIElement.self)
    }

    private func axChildren(_ el: AXUIElement) -> [AXUIElement] { (axAttr(el, kAXChildrenAttribute) as? [AXUIElement]) ?? [] }

    private func axFrame(_ el: AXUIElement) -> CGRect? {
        guard let p = axAttr(el, kAXPositionAttribute), let s = axAttr(el, kAXSizeAttribute),
              CFGetTypeID(p) == AXValueGetTypeID(), CFGetTypeID(s) == AXValueGetTypeID() else { return nil }
        var pt = CGPoint.zero; var sz = CGSize.zero
        guard AXValueGetValue(unsafeDowncast(p, to: AXValue.self), .cgPoint, &pt),
              AXValueGetValue(unsafeDowncast(s, to: AXValue.self), .cgSize, &sz) else { return nil }
        return CGRect(origin: pt, size: sz)
    }
}
