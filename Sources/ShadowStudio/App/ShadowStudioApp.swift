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
        WindowGroup("Shadow Studio") {
            ContentView(model: model)
                #if os(macOS)
                .frame(minWidth: 1120, idealWidth: 1280, minHeight: 700, idealHeight: 820)
                #endif
                .task { model.restoreLastProject() }
        }
        #if os(macOS)
        .windowToolbarStyle(.unified)
        #endif
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("New Script Project…") { model.isShowingNewScript = true }
                    .keyboardShortcut("n", modifiers: [.command])
                Button("New Song Project…") { model.isShowingNewSong = true }
                    .keyboardShortcut("n", modifiers: [.command, .option])
                Button("Import Reference Audio…") { model.fileDialog = .importReference }
                    .keyboardShortcut("o", modifiers: [.command])
                Button("Open Project Folder…") { model.fileDialog = .openProject }
                    .keyboardShortcut("o", modifiers: [.command, .shift])
                Divider()
                Button(model.isSongProject ? "Export Song…" : "Export…") { model.isShowingExport = true }
                    .disabled(!model.hasSession || model.completedCount == 0 || model.isExporting)
                Divider()
                Button("Close Project") { model.closeProject() }
                    .keyboardShortcut("w", modifiers: [.command, .shift])
                    .disabled(!model.hasSession)
            }
            CommandMenu("Transport") {
                // Shortcuts live on the on-screen transport buttons; these
                // menu items are for discoverability.
                Button(model.isScriptProject ? "Read Line Aloud  (R)" : model.isSongProject ? "Play Phrase  (R)" : "Play Reference  (R)") { model.toggleReference() }.disabled(!model.hasSession)
                Button("Record / Stop Take  (Space)") { model.toggleRecording() }.disabled(!model.hasSession)
                Button("Play My Take  (P)") { model.toggleSelectedTake() }.disabled(!model.hasSession)
                #if os(macOS)
                Toggle("Play Reference in My Voice", isOn: $model.useMyVoice)
                    .keyboardShortcut("m", modifiers: [.command, .option])
                if model.myVoiceBatch != nil {
                    Button("Stop Making All in My Voice") { model.stopMakingAllInMyVoice() }
                } else {
                    Button("Make All in My Voice") { model.makeAllInMyVoice() }
                        .disabled(!model.hasSession || !model.myVoiceInstalled)
                }
                #endif
                Divider()
                Button("Next Phrase  (→)") { model.nextPhrase() }.disabled(!model.canGoNext)
                Button("Previous Phrase  (←)") { model.previousPhrase() }.disabled(!model.canGoPrevious)
                Button("Jump to Next Unrecorded") { model.jumpToNextUnrecorded() }
                    .keyboardShortcut("j", modifiers: [.command])
                    .disabled(!model.hasSession || model.completedCount == model.clips.count)
                Button("Next Phrase to Redo") { model.jumpToNextNeedingWork() }
                    .keyboardShortcut(.rightArrow, modifiers: [.option])
                    .disabled(model.needsWorkCount == 0)
                Divider()
                if model.isHandsFree {
                    Button(model.handsFree == .paused ? "Continue Hands-Free  (Space)" : "Pause Hands-Free  (Space)") { model.toggleHandsFreePause() }
                    Button("Stop Hands-Free  (Esc)") { model.stopHandsFree() }
                } else {
                    Button("Start Hands-Free") { model.startHandsFree() }
                        .keyboardShortcut("h", modifiers: [.command, .shift])
                        .disabled(!model.hasSession || model.isSongProject)
                }
                Divider()
                if model.isFixing {
                    Button(model.fix == .paused ? "Continue Fix  (Space)" : "Pause Fix  (Space)") { model.toggleFixPause() }
                    Button("Stop Fix  (Esc)") { model.stopFix() }
                } else {
                    Button("Fix Wrong Words  (F)") { model.startFix() }
                        .disabled(!(model.activeClip?.hasScript ?? false) || model.isSongProject)
                    Button("Clear Words Chosen for Fix") { model.clearFixSelection() }
                        .disabled(model.fixSelection.isEmpty)
                }
            }
            CommandGroup(replacing: .help) {
                Link("Shadow Studio Guide", destination: URL(string: "https://github.com/jorinluitel/shadow-studio/blob/main/docs/GUIDE.md")!)
                Link("My Voice (Voice Cloning) Help", destination: URL(string: "https://github.com/jorinluitel/shadow-studio/blob/main/docs/GUIDE.md#my-voice-hear-it-in-your-own-voice")!)
                Divider()
                Link("What's New in Shadow Studio", destination: URL(string: "https://github.com/jorinluitel/shadow-studio/releases/latest")!)
            }
            CommandMenu("Song") {
                Button("Raise Key a Semitone") { model.setKeyShift((model.song?.keyShift ?? 0) + 1) }
                    .keyboardShortcut(.upArrow, modifiers: [.command, .option])
                    .disabled(!model.isSongProject || (model.song?.keyShift ?? 0) >= SongInfo.keyShiftRange.upperBound)
                Button("Lower Key a Semitone") { model.setKeyShift((model.song?.keyShift ?? 0) - 1) }
                    .keyboardShortcut(.downArrow, modifiers: [.command, .option])
                    .disabled(!model.isSongProject || (model.song?.keyShift ?? 0) <= SongInfo.keyShiftRange.lowerBound)
                Button("Original Key") { model.setKeyShift(0) }
                    .disabled(!model.isSongProject || model.song?.keyShift == 0)
            }
            CommandMenu("Script") {
                Menu("Delivery Style") {
                    ForEach(DeliveryStyle.allCases) { style in
                        Button("\(style.label)  (\(style.shortcutNumber))") { model.setStyle(style) }
                    }
                }
                .disabled(!model.hasSession)
                Button("Edit Script…") { model.isShowingEditScript = true }
                    .keyboardShortcut("e", modifiers: [.command, .shift])
                    .disabled(!model.isScriptProject)
                Divider()
                if model.isGeneratingScripts {
                    Button("Stop Generating Script") { model.stopGeneratingScripts() }
                } else {
                    Button("Generate Karaoke Script") { model.generateScripts() }
                        .keyboardShortcut("k", modifiers: [.command, .shift])
                        .disabled(!model.hasSession || model.isScriptProject)
                }
            }
        }
        #if os(macOS)
        Settings {
            SettingsView(model: model)
        }
        #endif
    }
}

#if os(macOS)
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // Needed when launched as a bare binary (`swift run`) rather than a .app.
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}
#endif
