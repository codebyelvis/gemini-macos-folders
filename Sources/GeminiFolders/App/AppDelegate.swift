import AppKit
import ServiceManagement
import SwiftUI

@MainActor
public final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem?
    private var store: FolderStore!
    private let axClient = GeminiAXClient()
    private let robinResolver = RobinIDResolver()
    private lazy var opener = ConversationOpener(axClient: axClient)
    private var hotKeyController: HotKeyController!
    private var hudViewModel: HUDViewModel!
    private var hudPanel: HUDPanel?
    private var settingsWindow: NSWindow?
    private var settingsViewModel: SettingsViewModel?
    private var workspaceObserver: NSObjectProtocol?

    public func applicationDidFinishLaunching(_ notification: Notification) {
        do { store = try FolderStore() } catch {
            NSAlert(error: error).runModal()
            NSApp.terminate(nil)
            return
        }
        hudViewModel = HUDViewModel(
            store: store, axClient: axClient, robinResolver: robinResolver, opener: opener,
            onDismiss: { [weak self] returnFocus in self?.dismissHUD(returnFocusToGemini: returnFocus) },
            onOpenSettings: { [weak self] in self?.dismissHUD(returnFocusToGemini: false); self?.openSettings() }
        )
        hotKeyController = HotKeyController(shortcut: .loadSaved()) { [weak self] in self?.toggleHUD() }
        setupStatusItem()
        workspaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.syncHotKeyMountState() } }
        syncHotKeyMountState()
        if !axClient.isAccessibilityTrusted() {
            DispatchQueue.main.async { [weak self] in self?.openSettings() }
        }
    }

    public func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !axClient.isAccessibilityTrusted() { openSettings() } else { showHUD() }
        return true
    }

    public func applicationWillTerminate(_ notification: Notification) {
        hotKeyController?.teardown()
        if let workspaceObserver { NSWorkspace.shared.notificationCenter.removeObserver(workspaceObserver) }
    }

    private func setupStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = item.button {
            let image = NSImage(systemSymbolName: "folder.fill", accessibilityDescription: "GeminiFolders")
            image?.isTemplate = true
            button.image = image
            button.toolTip = "GeminiFolders — Native Folders for Gemini.app"
        }
        statusItem = item
        rebuildStatusMenu()
    }

    func rebuildStatusMenu() {
        let menu = NSMenu()
        let openItem = NSMenuItem(title: "Open Folders HUD (\(hotKeyController.shortcut.displayString))", action: #selector(menuToggleHUD), keyEquivalent: "")
        openItem.target = self
        menu.addItem(openItem)

        let profileItem = NSMenuItem(title: "Profile", action: nil, keyEquivalent: "")
        let sub = NSMenu()
        for profile in hudViewModel.profiles {
            let entry = NSMenuItem(title: profile.displayName, action: #selector(menuSelectProfile(_:)), keyEquivalent: "")
            entry.target = self
            entry.representedObject = profile.profileID
            entry.state = profile.profileID == hudViewModel.activeProfileID ? .on : .off
            sub.addItem(entry)
        }
        profileItem.submenu = sub
        menu.addItem(profileItem)
        menu.addItem(.separator())

        let launchItem = NSMenuItem(title: "Launch at Login", action: #selector(menuToggleLaunchAtLogin), keyEquivalent: "")
        launchItem.target = self
        launchItem.state = SMAppService.mainApp.status == .enabled ? .on : .off
        menu.addItem(launchItem)

        let settingsItem = NSMenuItem(title: "Settings...", action: #selector(menuOpenSettings), keyEquivalent: ",")
        settingsItem.target = self
        menu.addItem(settingsItem)
        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: "Quit GeminiFolders", action: #selector(menuQuit), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)
        statusItem?.menu = menu
    }

    private func syncHotKeyMountState() {
        let frontBundle = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        let selfBundle = Bundle.main.bundleIdentifier
        let isSelf = selfBundle != nil && frontBundle == selfBundle
        let active = frontBundle == GeminiAXClient.geminiBundleIdentifier || isSelf || (hudPanel?.isVisible == true)
        hotKeyController.setMounted(active)
    }

    public func toggleHUD() {
        if hudPanel?.isVisible == true { dismissHUD(returnFocusToGemini: true) } else { showHUD() }
    }

    public func showHUD() {
        let state = hudViewModel.refreshFromGemini()
        let panel = ensureHUDPanel()
        let frame = HUDPanel.computeFrame(
            mainWindowFrame: state.mainWindowFrame,
            panelSize: HUDPanel.defaultSize,
            screens: NSScreen.screens.map(\.visibleFrame),
            fallbackMouseLocation: NSEvent.mouseLocation
        )
        panel.setFrame(frame, display: true)
        panel.showAsKeyPanel()
        syncHotKeyMountState()
        rebuildStatusMenu()
    }

    public func dismissHUD(returnFocusToGemini: Bool) {
        hudPanel?.orderOut(nil)
        hudViewModel.cancelInlineEditor()
        if returnFocusToGemini { axClient.activateMainWindow() }
        syncHotKeyMountState()
    }

    private func ensureHUDPanel() -> HUDPanel {
        if let existing = hudPanel { return existing }
        let rootView = HUDView(viewModel: hudViewModel) { [weak self] in
            self?.hotKeyController.shortcut.displayString ?? HotKeyShortcut.defaultShortcut.displayString
        }
        let panel = HUDPanel(
            rootView: rootView,
            onResignKey: { [weak self] in self?.dismissHUD(returnFocusToGemini: false) },
            onKeyDown: { [weak self] event in self?.hudViewModel.handleKeyDown(event) ?? false }
        )
        hudPanel = panel
        return panel
    }

    public func openSettings() {
        if let existing = settingsWindow {
            settingsViewModel?.refresh()
            existing.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let svm = SettingsViewModel(viewModel: hudViewModel, axClient: axClient, hotKeyController: hotKeyController) { [weak self] in
            self?.rebuildStatusMenu()
        }
        settingsViewModel = svm
        let hosting = NSHostingController(rootView: SettingsView(viewModel: hudViewModel, settings: svm, onOpenHUD: { [weak self] in
            self?.settingsWindow?.orderOut(nil)
            self?.showHUD()
        }) { [weak self] in
            self?.rebuildStatusMenu()
        })
        let window = NSWindow(contentViewController: hosting)
        window.title = "GeminiFolders Settings"
        window.styleMask = [.titled, .closable, .miniaturizable]
        window.setContentSize(NSSize(width: 520, height: 470))
        window.center()
        window.isReleasedWhenClosed = false
        settingsWindow = window
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    @objc private func menuToggleHUD() { toggleHUD() }
    @objc private func menuOpenSettings() { openSettings() }
    @objc private func menuQuit() { NSApp.terminate(nil) }

    @objc private func menuSelectProfile(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        hudViewModel.selectProfile(id)
        rebuildStatusMenu()
    }

    @objc private func menuToggleLaunchAtLogin() {
        do {
            if SMAppService.mainApp.status == .enabled { try SMAppService.mainApp.unregister() }
            else { try SMAppService.mainApp.register() }
        } catch { NSAlert(error: error).runModal() }
        rebuildStatusMenu()
    }
}
