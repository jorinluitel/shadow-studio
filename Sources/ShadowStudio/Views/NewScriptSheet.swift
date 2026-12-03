import StudioCore
import SwiftUI

/// Paste a script, optionally let the app suggest style tags, check the
/// summary, then create a project with one phrase per sentence.
/// With `isEditing`, the open project's script is edited instead, and the
/// summary says which phrases keep their takes.
struct NewScriptSheet: View {
    @Bindable var model: StudioViewModel
    var isEditing = false
    @State private var title = ""
    @State private var text = ""
    @State private var revision: ScriptRevision.Result?
    @State private var original = ""
    @State private var rules = StyleProfileService.AutoTagRules()
    @State private var suggestMessage: String?
    @State private var parsed = StyleProfileService.ParsedScript.empty
    @State private var parseTask: Task<Void, Never>?
    @State private var confirmDiscard = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(isEditing ? "Edit Script · \(model.session?.name ?? "")" : "New Script Project")
                .font(.title2.weight(.semibold))

            if !isEditing {
                HStack(spacing: 10) {
                    Text("Name")
                    TextField("Name", text: $title, prompt: Text("e.g. The Midnight Train"))
                        .textFieldStyle(.roundedBorder)
                        .labelsHidden()
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                Text(isEditing
                     ? "Edit freely. Sentences you don't change keep their takes; a reworded sentence keeps its takes and is checked again. A style picked with keys 1–5 stays unless you add a tag here (`[normal]` resets it)."
                     : "Paste your script. `# Heading` starts a chapter; `[slow]`, `[fast]`, `[whisper]`, `[dramatic]` or `[normal]` before a sentence sets how to read it.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                TextEditor(text: $text)
                    .font(.system(size: 14, design: .monospaced))
                    .scrollContentBackground(.hidden)
                    .padding(6)
                    .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.separator))
                    .frame(minHeight: 280)
            }

            GroupBox {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 16) {
                        Toggle("[whisper] for “whispered”, “softly”…", isOn: $rules.whisper)
                        Toggle("[dramatic] for “!”, “shouted”…", isOn: $rules.dramatic)
                    }
                    HStack(spacing: 16) {
                        Toggle("[fast] for “suddenly”, “rushed”…", isOn: $rules.fast)
                        Toggle("[slow] for “...”, “—”, “silence”…", isOn: $rules.slow)
                    }
                    HStack {
                        Button("Suggest Tags") { suggest() }
                            .disabled(text.isEmpty || !(rules.whisper || rules.dramatic || rules.fast || rules.slow))
                        if let suggestMessage {
                            Text(suggestMessage).font(.callout).foregroundStyle(.secondary)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .toggleStyle(.checkbox)
                .padding(4)
            } label: {
                Text("Auto-suggest tags (optional; added to the text so you can check them)")
            }

            summary
            if isEditing { changeSummary }

            HStack {
                Spacer()
                Button("Cancel", role: .cancel) {
                    if hasUnsavedText { confirmDiscard = true } else { close() }
                }
                .keyboardShortcut(.cancelAction)
                if isEditing {
                    Button("Apply Changes") { model.applyScriptEdit(text) }
                        .keyboardShortcut(.defaultAction)
                        .buttonStyle(.borderedProminent)
                        .disabled(parsed.sentences.isEmpty || text == original)
                } else {
                    Button("Create Project") { model.createScriptProject(title: title, script: text) }
                        .keyboardShortcut(.defaultAction)
                        .buttonStyle(.borderedProminent)
                        .disabled(parsed.sentences.isEmpty)
                }
            }
        }
        .padding(22)
        .frame(width: 720)
        .confirmationDialog(isEditing ? "Discard your changes to the script?" : "Discard this script?", isPresented: $confirmDiscard) {
            Button(isEditing ? "Discard Changes" : "Discard Script", role: .destructive) { close() }
        } message: {
            Text(isEditing ? "The script stays as it was." : "The text you pasted will be lost.")
        }
        .onAppear {
            if isEditing {
                original = model.currentScriptText()
                text = original
                reparse()
            }
        }
        .onChange(of: text) { reparse() }
        .onChange(of: model.scriptWPM) { reparse() }
    }

    private var hasUnsavedText: Bool {
        isEditing ? text != original : !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func close() {
        if isEditing { model.isShowingEditScript = false } else { model.isShowingNewScript = false }
    }

    private static func count(_ n: Int, _ noun: String) -> String { "\(n) \(noun)\(n == 1 ? "" : "s")" }

    private var summary: some View {
        VStack(alignment: .leading, spacing: 4) {
            if parsed.sentences.isEmpty {
                Text("No sentences yet.").foregroundStyle(.secondary)
            } else {
                let seconds = parsed.estimatedDuration(wpm: model.scriptWPM)
                let length = seconds < 60 ? "\(max(1, Int(seconds.rounded()))) s"
                    : String(format: seconds < 600 ? "%.1f min" : "%.0f min", seconds / 60)
                let chapterText = parsed.hasHeadings ? Self.count(parsed.chapterTitles.count, "chapter") + " · " : ""
                Text("\(chapterText)\(Self.count(parsed.sentences.count, "sentence")) · \(Self.count(parsed.wordCount, "word")) · about \(length) at \(Int(model.scriptWPM)) WPM")
                let tagged = Dictionary(grouping: parsed.sentences.filter { $0.style != .normal }, by: \.style)
                if !tagged.isEmpty {
                    Text(DeliveryStyle.allCases.compactMap { s in tagged[s].map { "\($0.count) \(s.tag)" } }.joined(separator: " · "))
                        .foregroundStyle(.secondary)
                }
            }
            if !parsed.unknownTags.isEmpty {
                Label("Not a style, left out of the text: \(parsed.unknownTags.map { "[\($0)]" }.joined(separator: ", "))", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
            }
        }
        .font(.callout)
    }

    @ViewBuilder
    private var changeSummary: some View {
        if let r = revision, text != original {
            VStack(alignment: .leading, spacing: 3) {
                Label(changeParts(r).joined(separator: " · "), systemImage: "arrow.triangle.2.circlepath")
                if !r.removed.isEmpty {
                    Label("\(r.removed.count) removed" + (r.removedTakeCount > 0 ? ": \(r.removedTakeCount) take\(r.removedTakeCount == 1 ? "" : "s") will move to the Trash" : ""),
                          systemImage: r.removedTakeCount > 0 ? "trash" : "minus.circle")
                        .foregroundStyle(r.removedTakeCount > 0 ? .orange : .secondary)
                }
                Text("The current script is kept as script.previous.md.")
                    .foregroundStyle(.secondary)
            }
            .font(.callout)
        }
    }

    private func changeParts(_ r: ScriptRevision.Result) -> [String] {
        var p = ["\(r.unchanged) unchanged"]
        if r.reworded > 0 { p.append("\(r.reworded) reworded (takes kept, checked again)") }
        if r.added > 0 { p.append("\(r.added) new") }
        if r.styleChanges > 0 { p.append("\(r.styleChanges) style change\(r.styleChanges == 1 ? "" : "s")") }
        return p
    }

    private func suggest() {
        let result = StyleProfileService.autoSuggestEmotionTags(for: text, rules: rules)
        text = result.text
        suggestMessage = result.added == 0 ? "No new tags to suggest." : "Added \(result.added) tag\(result.added == 1 ? "" : "s"). Check them before creating."
    }

    /// Parsing a long script takes a moment; wait for typing to pause.
    private func reparse() {
        parseTask?.cancel()
        let snapshot = text
        parseTask = Task {
            try? await Task.sleep(for: .milliseconds(snapshot.count > 20_000 ? 300 : 80))
            guard !Task.isCancelled else { return }
            let result = await Task.detached(priority: .userInitiated) { StyleProfileService.parse(snapshot) }.value
            guard !Task.isCancelled else { return }
            parsed = result
            if isEditing { revision = model.previewScriptEdit(result) }
        }
    }
}
