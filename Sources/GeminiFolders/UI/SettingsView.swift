import AppKit
import Observation
import ServiceManagement
import SwiftUI
import UniformTypeIdentifiers

@MainActor
@Observable
final class SettingsViewModel {
    var isTrusted = false; var geminiRunning = false; var launchAtLogin = false
    var currentShortcut: HotKeyShortcut = .loadSaved(); var isRecordingShortcut = false
    var newProfileName = ""; var feedbackMessage: String?

    private let viewModel: HUDViewModel; private let axClient: GeminiAXClient
    private let hotKeyController: HotKeyController; private let onProfilesChanged: () -> Void
    private var shortcutMonitor: Any?

    init(viewModel: HUDViewModel, axClient: GeminiAXClient, hotKeyController: HotKeyController, onProfilesChanged: @escaping () -> Void) {
        self.viewModel = viewModel; self.axClient = axClient; self.hotKeyController = hotKeyController; self.onProfilesChanged = onProfilesChanged
        refresh()
    }

    func refresh() {
        isTrusted = axClient.isAccessibilityTrusted()
        geminiRunning = axClient.runningGeminiApp() != nil
        launchAtLogin = SMAppService.mainApp.status == .enabled
        currentShortcut = hotKeyController.shortcut
    }

    func requestAccessibility() { axClient.requestAccessibilityPrompt(); refresh() }
    func openAccessibilitySettings() { axClient.openAccessibilitySettings() }

    func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            launchAtLogin = SMAppService.mainApp.status == .enabled
            feedbackMessage = launchAtLogin ? "Launch at login enabled." : "Launch at login disabled."
        } catch { launchAtLogin = SMAppService.mainApp.status == .enabled; feedbackMessage = "Launch at login failed: \(error.localizedDescription)" }
    }

    func toggleRecording() {
        if isRecordingShortcut { stopRecording(); return }
        isRecordingShortcut = true
        hotKeyController.setPausedForRecording(true)
        shortcutMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            if event.keyCode == 53 { MainActor.assumeIsolated { self.stopRecording() }; return nil }
            if let captured = HotKeyShortcut.from(event: event) { MainActor.assumeIsolated { self.applyShortcut(captured); self.stopRecording() }; return nil }
            return event
        }
    }

    func stopRecording() {
        isRecordingShortcut = false
        hotKeyController.setPausedForRecording(false)
        if let m = shortcutMonitor { NSEvent.removeMonitor(m); shortcutMonitor = nil }
    }

    func applyShortcut(_ shortcut: HotKeyShortcut) {
        currentShortcut = shortcut; hotKeyController.updateShortcut(shortcut); onProfilesChanged()
        feedbackMessage = "Shortcut updated to \(shortcut.displayString)."
    }

    func addProfile() {
        do {
            let created = try viewModel.backingStore().createProfile(displayName: newProfileName)
            newProfileName = ""; viewModel.selectProfile(created.profileID); onProfilesChanged()
            feedbackMessage = "Created profile '\(created.displayName)'."
        } catch { feedbackMessage = error.localizedDescription }
    }

    func deleteProfile(_ id: String) {
        do { try viewModel.backingStore().deleteProfile(profileID: id); viewModel.reloadStorage(); onProfilesChanged(); feedbackMessage = "Profile removed." }
        catch { feedbackMessage = error.localizedDescription }
    }

    func exportBackup() {
        let panel = NSSavePanel(); panel.allowedContentTypes = [.json]; panel.nameFieldStringValue = "gemini-folders-backup.json"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try viewModel.backingStore().exportBackupData().write(to: url, options: .atomic); feedbackMessage = "Exported to \(url.lastPathComponent)." }
        catch { feedbackMessage = "Export failed: \(error.localizedDescription)" }
    }

    func importBackup() {
        let panel = NSOpenPanel(); panel.allowedContentTypes = [.json]; panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try viewModel.backingStore().importBackupData(try Data(contentsOf: url), replaceExisting: false); viewModel.reloadStorage(); onProfilesChanged(); feedbackMessage = "Imported \(url.lastPathComponent)." }
        catch { feedbackMessage = "Import failed: \(error.localizedDescription)" }
    }

    func revealDatabase() { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: viewModel.backingStore().databasePath)]) }
}

struct SettingsView: View {
    @Bindable var viewModel: HUDViewModel
    @Bindable var settings: SettingsViewModel
    let onOpenHUD: () -> Void
    let onProfilesChanged: () -> Void

    var body: some View {
        Form {
            Section("System & Accessibility") {
                HStack {
                    Label(settings.isTrusted ? "Accessibility Granted" : "Accessibility Required", systemImage: settings.isTrusted ? "checkmark.seal.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(settings.isTrusted ? .green : .orange)
                    Spacer()
                    if !settings.isTrusted {
                        Button("Request Prompt") { settings.requestAccessibility() }
                        Button("Open Settings") { settings.openAccessibilitySettings() }.buttonStyle(.borderedProminent)
                    } else {
                        Button("Open HUD") { onOpenHUD() }.buttonStyle(.borderedProminent)
                        Button("Refresh") { settings.refresh() }
                    }
                }
                HStack {
                    Label(settings.geminiRunning ? "Gemini.app Running" : "Gemini.app Not Detected", systemImage: settings.geminiRunning ? "circle.fill" : "circle")
                        .foregroundStyle(settings.geminiRunning ? .green : .secondary)
                    Spacer()
                    Toggle("Launch at Login", isOn: Binding(get: { settings.launchAtLogin }, set: { settings.setLaunchAtLogin($0) })).toggleStyle(.switch)
                }
            }
            Section("HUD Shortcut (Active when Gemini.app is Frontmost)") {
                HStack {
                    Text("Toggle Folders HUD"); Spacer()
                    Button(settings.isRecordingShortcut ? "Press Shortcut..." : settings.currentShortcut.displayString) { settings.toggleRecording() }.buttonStyle(.bordered)
                    Button("Reset ⌃⌥F") { settings.applyShortcut(.defaultShortcut) }.disabled(settings.currentShortcut == .defaultShortcut)
                }
                if settings.currentShortcut.isCocoaOptionFConflict {
                    Text("Warning: ⌥F conflicts with macOS standard moveWordForward: in Gemini's text input.").font(.caption).foregroundStyle(.orange)
                }
            }
            Section("Profiles (Account Isolation)") {
                ForEach(viewModel.profiles) { p in
                    HStack {
                        Text(p.displayName).fontWeight(p.profileID == viewModel.activeProfileID ? .semibold : .regular)
                        if p.profileID == viewModel.activeProfileID {
                            Text("Active").font(.caption2).padding(.horizontal, 6).padding(.vertical, 2).background(Color.accentColor.opacity(0.18), in: Capsule())
                        }
                        Spacer()
                        if p.profileID != viewModel.activeProfileID { Button("Switch") { viewModel.selectProfile(p.profileID); onProfilesChanged() } }
                        if viewModel.profiles.count > 1 { Button(role: .destructive) { settings.deleteProfile(p.profileID) } label: { Image(systemName: "trash") }.buttonStyle(.borderless) }
                    }
                }
                HStack {
                    TextField("New profile (e.g. Work, Personal)", text: $settings.newProfileName)
                    Button("Add") { settings.addProfile() }.disabled(settings.newProfileName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            Section("Local Backup & Privacy") {
                HStack {
                    Button("Export JSON Backup...") { settings.exportBackup() }
                    Button("Import JSON Backup...") { settings.importBackup() }
                    Spacer()
                    Button("Reveal SQLite") { settings.revealDatabase() }
                }
                Text("100% local · 0 KB network · Never reads chat messages, cookies, Keychain, or encrypted cache blobs.").font(.caption).foregroundStyle(.secondary)
            }
            if let msg = settings.feedbackMessage { Text(msg).font(.caption).foregroundStyle(.secondary) }
        }
        .formStyle(.grouped).frame(width: 520, height: 470)
        .onAppear { settings.refresh() }.onDisappear { settings.stopRecording() }
    }
}
