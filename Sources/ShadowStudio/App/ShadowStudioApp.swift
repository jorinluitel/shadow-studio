import StudioCore
import SwiftUI
#if os(macOS)
import AppKit
#endif

@main
struct ShadowStudioApp: App {
    @State private var model = StudioViewModel()
    #if os(macOS)
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    #endif

    var body: some Scene {
        // One studio window: one recorder, one project at a time.
        Window("Shadow Studio", id: "main") {
            ContentView(model: model)
                #if os(macOS)
                .frame(minWidth: 1060, idealWidth: 1280, minHeight: 640, idealHeight: 820)
                .onAppear { appDelegate.model = model }
                #endif
                .task { model.restoreLastProject() }
        }
        #if os(macOS)
        .windowToolbarStyle(.unified)
        #endif
        .commands {
            SidebarCommands()
            InspectorCommands()
            StudioCommands(model: model)
            CommandGroup(replacing: .help) {
                Link("Shadow Studio Guide", destination: URL(string: "https://github.com/jorinluitel/shadow-studio/blob/main/docs/GUIDE.md")!)
                Link("My Voice (Voice Cloning) Help", destination: URL(string: "https://github.com/jorinluitel/shadow-studio/blob/main/docs/GUIDE.md#my-voice-hear-it-in-your-own-voice")!)
                Divider()
                Link("What's New in Shadow Studio", destination: URL(string: "https://github.com/jorinluitel/shadow-studio/releases/latest")!)
            }
        }
        #if os(macOS)
        Settings {
            SettingsView(model: model)
        }
        #endif
    }
}

extension FocusedValues {
    /// Set while the studio window is in front; `true` when nothing (a sheet,
    /// dialog or alert) is open over it. The menu commands, and the single-key
    /// shortcuts in particular, only act then, so Space in a sheet or in
    /// Settings never starts a recording.
    @Entry var studioWindowReady: Bool?
}

/// The menu bar. Every shortcut lives here, so the menus show them.
struct StudioCommands: Commands {
    let model: StudioViewModel
    @FocusedValue(\.studioWindowReady) private var windowReady
    @Environment(\.openWindow) private var openWindow

    /// The studio window is in front, with nothing open over it.
    private var ready: Bool { windowReady == true && model.hasSession }
    /// Plain-key shortcuts (Space, R, arrows…) also wait while a line is being edited.
    private var keysReady: Bool { ready && !model.isEditingScript }

    private func inMainWindow(_ action: () -> Void) {
        openWindow(id: "main")
        action()
    }

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            // New and Open wait while a sheet or dialog is open (they'd stack another).
            Group {
            Button("New Script Project…") { inMainWindow { model.isShowingNewScript = true } }
                .keyboardShortcut("n", modifiers: [.command])
            Button("New Song Project…") { inMainWindow { model.isShowingNewSong = true } }
                .keyboardShortcut("n", modifiers: [.command, .option])
            Divider()
            Button("Open Project…") { inMainWindow { model.fileDialog = .openProject } }
                .keyboardShortcut("o", modifiers: [.command])
            Menu("Open Recent") {
                ForEach(model.recentProjects, id: \.self) { url in
                    Button(url.lastPathComponent) { inMainWindow { model.openProject(at: url) } }
                }
                Divider()
                Button("Clear Menu") { model.clearRecentProjects() }
            }
            .disabled(model.recentProjects.isEmpty)
            Divider()
            Button("Import Reference Audio…") { inMainWindow { model.fileDialog = .importReference } }
                .keyboardShortcut("i", modifiers: [.command, .shift])
            }
            .disabled(model.isModalOpen)
        }

        CommandGroup(replacing: .importExport) {
            Button(model.isSongProject ? "Export Song…" : "Export…") { model.isShowingExport = true }
                .keyboardShortcut("e", modifiers: [.command])
                .disabled(!ready || !model.canExport)
            Button("Show Project in Finder") { model.revealProjectFolder() }
                .keyboardShortcut("r", modifiers: [.command, .shift])
                .disabled(!model.hasSession)
        }

        CommandGroup(after: .saveItem) {
            Button("Close Project") { model.closeProject() }
                .keyboardShortcut("w", modifiers: [.command, .shift])
                .disabled(!ready)
        }

        CommandMenu("Transport") {
            Button(referenceTitle) { model.toggleReference() }
                .keyboardShortcut("r", modifiers: [])
                .disabled(!keysReady)
            Button(recordTitle) { model.toggleRecording() }
                .keyboardShortcut(.space, modifiers: [])
                .disabled(!keysReady)
            Button(model.transport.isPlayingTake ? "Stop My Take" : "Play My Take") { model.toggleSelectedTake() }
                .keyboardShortcut("p", modifiers: [])
                .disabled(!keysReady || (model.activeClip?.userTakes.isEmpty ?? true))
            Divider()
            Button("Previous Phrase") { model.previousPhrase() }
                .keyboardShortcut(.leftArrow, modifiers: [])
                .disabled(!keysReady || !model.canGoPrevious)
            Button("Next Phrase") { model.nextPhrase() }
                .keyboardShortcut(.rightArrow, modifiers: [])
                .disabled(!keysReady || !model.canGoNext)
            Button("Next Unrecorded Phrase") { model.jumpToNextUnrecorded() }
                .keyboardShortcut("j", modifiers: [.command])
                .disabled(!ready || model.completedCount == model.clips.count)
            Button("Next Phrase to Retry") { model.jumpToNextNeedingWork() }
                .keyboardShortcut(.rightArrow, modifiers: [.command, .option])
                .disabled(!ready || model.needsWorkCount == 0)
            Divider()
            if model.isHandsFree {
                Button("Stop Hands-Free") { model.stopHandsFree() }
                    .keyboardShortcut(.escape, modifiers: [])
                    .disabled(!ready)
            } else {
                Button("Start Hands-Free") { model.startHandsFree() }
                    .keyboardShortcut("h", modifiers: [.command, .shift])
                    .disabled(!ready || model.isSongProject)
            }
            if model.isFixing {
                Button("Stop Fix") { model.stopFix() }
                    .keyboardShortcut(.escape, modifiers: [])
                    .disabled(!ready)
            } else {
                Button("Fix Wrong Words") { model.startFix() }
                    .keyboardShortcut("f", modifiers: [])
                    .disabled(!keysReady || !(model.activeClip?.hasScript ?? false) || model.isSongProject)
                Button("Clear Words Chosen for Fix") { model.clearFixSelection() }
                    .disabled(!ready || model.fixSelection.isEmpty)
            }
            #if os(macOS)
            Divider()
            Toggle("Play Reference in My Voice", isOn: Binding(get: { model.useMyVoice }, set: { model.useMyVoice = $0 }))
                .keyboardShortcut("m", modifiers: [.command, .option])
                .disabled(!ready)
            if model.myVoiceBatch != nil {
                Button("Stop Making All in My Voice") { model.stopMakingAllInMyVoice() }
            } else {
                Button("Make All in My Voice") { model.makeAllInMyVoice() }
                    .disabled(!ready || !model.myVoiceInstalled)
            }
            #endif
        }

        CommandMenu("Script") {
            Menu("Delivery Style") {
                ForEach(DeliveryStyle.allCases) { style in
                    Button(style.label) { model.setStyle(style) }
                        .keyboardShortcut(KeyEquivalent(Character("\(style.shortcutNumber)")), modifiers: [])
                }
            }
            .disabled(!keysReady || model.isSongProject)
            Button("Edit Script…") { model.isShowingEditScript = true }
                .keyboardShortcut("e", modifiers: [.command, .shift])
                .disabled(!ready || !model.isScriptProject)
            Divider()
            if model.isGeneratingScripts {
                Button("Stop Generating Script") { model.stopGeneratingScripts() }
            } else {
                Button("Generate Karaoke Script") { model.generateScripts() }
                    .keyboardShortcut("k", modifiers: [.command, .shift])
                    .disabled(!ready || model.isScriptProject)
            }
        }

        CommandMenu("Song") {
            Button("Raise Key a Semitone") { model.setKeyShift((model.song?.keyShift ?? 0) + 1) }
                .keyboardShortcut(.upArrow, modifiers: [.command, .option])
                .disabled(!ready || !model.isSongProject || (model.song?.keyShift ?? 0) >= SongInfo.keyShiftRange.upperBound)
            Button("Lower Key a Semitone") { model.setKeyShift((model.song?.keyShift ?? 0) - 1) }
                .keyboardShortcut(.downArrow, modifiers: [.command, .option])
                .disabled(!ready || !model.isSongProject || (model.song?.keyShift ?? 0) <= SongInfo.keyShiftRange.lowerBound)
            Button("Original Key") { model.setKeyShift(0) }
                .disabled(!ready || !model.isSongProject || model.song?.keyShift == 0)
        }
    }

    private var referenceTitle: String {
        if model.transport == .playingReference || model.isPreparingSpeech { return "Stop Playing" }
        if model.useMyVoice { return "Play in My Voice" }
        return model.isScriptProject ? "Read Line Aloud" : model.isSongProject ? "Play Phrase" : "Play Reference"
    }

    private var recordTitle: String {
        if model.isHandsFree { return model.handsFree == .paused ? "Continue Hands-Free" : "Pause Hands-Free" }
        if model.isFixing { return model.fix == .paused ? "Continue Fix" : "Pause Fix" }
        return model.isRecording ? "Stop Recording" : "Record Take"
    }
}

#if os(macOS)
final class AppDelegate: NSObject, NSApplicationDelegate {
    weak var model: StudioViewModel?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // One studio window: no window tabs (View ▸ Show Tab Bar).
        NSWindow.allowsAutomaticWindowTabbing = false
        // Needed when launched as a bare binary (`swift run`) rather than a .app.
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    /// An audio file dropped on the Dock icon, or Open With ▸ Shadow Studio.
    func application(_ application: NSApplication, open urls: [URL]) {
        guard let url = urls.first, let model, !model.isModalOpen else { return }
        model.openDropped(url)
    }

    /// Quitting (or closing the window) during an export, a split or a
    /// download asks first instead of cutting it off.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let work = model?.unfinishedWork else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = "Quit Shadow Studio?"
        alert.informativeText = work
        alert.addButton(withTitle: "Keep Working")
        alert.addButton(withTitle: "Quit Anyway")
        alert.buttons[1].hasDestructiveAction = true
        return alert.runModal() == .alertSecondButtonReturn ? .terminateNow : .terminateCancel
    }
}
#endif
