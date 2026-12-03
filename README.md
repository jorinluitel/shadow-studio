# Shadow Studio

SwiftUI app for macOS 15+ (iOS 18 ready) for vocal shadowing. It slices a long reference recording into short phrases, lets you record each phrase line by line, and exports a stitched master WAV. Each phrase has a karaoke script (word timings), a reference-vs-you pitch view and a per-word pronunciation check. Script projects let you paste a script, narrate it sentence by sentence with style tags, and export chapter WAVs with markers. Song projects add singing practice over a backing track (from separate stems, or a full song split on the Mac with Demucs), and My Voice plays any reference in your own voice. Speech recognition is WhisperKit (`openai_whisper-base.en`, Core ML); the voice converter is Seed-VC and the song splitter is Demucs (both optional, run separately); everything else uses Apple frameworks only.

**[⬇ Download Shadow Studio](https://github.com/jorinluitel/shadow-studio/releases/latest)** for macOS 15+ on Apple silicon ([how to install](docs/GUIDE.md#download-and-install)).
What's new: the **[latest release notes](https://github.com/jorinluitel/shadow-studio/releases/latest)**. [All releases](https://github.com/jorinluitel/shadow-studio/releases).

**New here? Read the [Shadow Studio guide](docs/GUIDE.md)**: every feature, where to find it, and all the keyboard shortcuts.

![Shadow Studio: a phrase with its karaoke script highlighting as the reference plays](docs/screenshot.png)

## Screenshots

Click a picture to read about it in the guide.

<table>
<tr>
<td align="center" valign="top" width="33%"><a href="docs/GUIDE.md#quick-start"><img src="docs/guide/welcome.png" width="260" alt="Welcome screen"></a><br><sub>Welcome screen</sub></td>
<td align="center" valign="top" width="33%"><a href="docs/GUIDE.md#practising-a-phrase"><img src="docs/guide/practice.png" width="260" alt="Practising a phrase"></a><br><sub>Practising a phrase</sub></td>
<td align="center" valign="top" width="33%"><a href="docs/GUIDE.md#my-voice-hear-it-in-your-own-voice"><img src="docs/my-voice.png" width="260" alt="My Voice (voice cloning)"></a><br><sub>My Voice (voice cloning)</sub></td>
</tr>
<tr>
<td align="center" valign="top" width="33%"><a href="docs/GUIDE.md#script-projects"><img src="docs/guide/script.png" width="260" alt="Script projects"></a><br><sub>Script projects</sub></td>
<td align="center" valign="top" width="33%"><a href="docs/GUIDE.md#song-projects"><img src="docs/guide/song.png" width="260" alt="Song projects"></a><br><sub>Song projects</sub></td>
<td align="center" valign="top" width="33%"><a href="docs/GUIDE.md#song-projects"><img src="docs/guide/song-key-levels.png" width="260" alt="Song key and levels"></a><br><sub>Song key and levels</sub></td>
</tr>
<tr>
<td align="center" valign="top" width="33%"><a href="docs/GUIDE.md#hands-free"><img src="docs/guide/handsfree.png" width="260" alt="Hands-free"></a><br><sub>Hands-free</sub></td>
<td align="center" valign="top" width="33%"><a href="docs/GUIDE.md#fix-wrong-words"><img src="docs/guide/fix.png" width="260" alt="Fix wrong words"></a><br><sub>Fix wrong words</sub></td>
<td align="center" valign="top" width="33%"><a href="docs/GUIDE.md#exporting"><img src="docs/guide/export.png" width="260" alt="Exporting"></a><br><sub>Exporting</sub></td>
</tr>
<tr>
<td align="center" valign="top" width="33%"><a href="docs/GUIDE.md#pitch-views"><img src="docs/guide/pitch-views.png" width="260" alt="Six pitch views"></a><br><sub>Six pitch views</sub></td>
<td align="center" valign="top" width="33%"><a href="docs/GUIDE.md#settings"><img src="docs/guide/settings.png" width="260" alt="Settings"></a><br><sub>Settings</sub></td>
</tr>
</table>

**Offline:** the speech model (about 145 MB) downloads once to `~/Library/Application Support/Shadow Studio/Models`. After that, script generation and take checks run with no network (verified with network access blocked). "Read Aloud" uses the Mac's own voices (`AVSpeechSynthesizer`); for the best sound, install a Premium or Enhanced English voice in System Settings ▸ Accessibility ▸ Spoken Content.

## Script projects
- **New Script Project (⌘N):** paste text. `#` headings start chapters. `[normal] [fast] [slow] [whisper] [dramatic]` before a sentence (or alone on the line above) set how to read it; unknown tags are listed and left out. Sentences split at `. ! ?`; sentences over 28 words split at `, ; :`.
- **Suggest Tags (optional):** adds tags into the text for you to check, from explicit cues only (`!`, `...`, "whispered", "shouted", "suddenly"…). Each rule can be switched off.
- **Practice:** 3-line teleprompter (previous / current / next with its tag), karaoke sweep at your WPM (slider, default 145) × the style's pace (fast 1.25, slow 0.80, whisper 0.85, dramatic 0.95). R reads the line aloud. Keys 1–5 change the line's style.
- **Coaching:** each take's pace (words per minute, silence trimmed) and loudness are compared with your own usual delivery (median of your clear takes, after 3). A `[slow]` line read too fast or a `[whisper]` line read too loud gets a note. Starting tolerances: ±10% pace, whisper at least 4 dB quieter.
- **Export:** full master WAV, one chapter (`01_The_Midnight_Train.wav`), or all chapters + master. Each WAV gets `<name>_markers.jsx` (After Effects: File ▸ Scripts ▸ Run Script File with the comp open; select the audio layer to put markers on it) and `<name>_markers.csv`.

## Export, script editing, audio devices and Hands-free
- **Export… (⌘E):** a window with every export setting.
  - **Format:** WAV 24-bit, WAV 16-bit or AAC (.m4a). MP3 isn't offered because macOS has no built-in MP3 encoder.
  - **Clean-up:** trim the silence around each take (on by default). Even out take loudness: each style is levelled on its own, so whispers stay quieter and dramatic lines bigger. Final loudness: off, −14, −16, −19 or −23 LUFS, with peaks kept under −1 dBFS.
  - **Gaps:** between phrases, between chapters, and at the start and end.
- **Markers & subtitles, only when ticked:**
  - After Effects (`.jsx`), DaVinci Resolve (`_resolve_markers.edl`), subtitles (`.srt`) and `.csv`.
  - Resolve: choose the timeline frame rate and the start (01:00:00:00 by default), then import with Timeline ▸ Import ▸ Timeline Markers from EDL. Marker colours show the delivery style.
  - Subtitles: one per sentence, split when longer than two lines of 42 characters.
  - "Add Markers" in the Takes panel writes them for the last export afterwards.
- **Karaoke pace:** "Match my pace" (on by default) sets the WPM from your own clear takes after 3 of them. Moving the slider yourself switches it off.
- **Edit Script… (⇧⌘E, script projects):**
  - Before you apply, it shows what will change.
  - Unchanged sentences keep their takes. A reworded sentence keeps its takes, which are checked again against the new words.
  - A style tag in the script wins; otherwise a style picked with keys 1–5 stays.
  - Takes of removed sentences go to the Trash. The old script is kept as `script.previous.md`.
- **Microphone and speakers:** Shadow Studio ▸ Settings (⌘,), or the device menu next to the level meter.
  - A chosen mic records through a capture session; the system default uses the audio engine as before.
  - Read Aloud now plays through the app's own output, so it follows the chosen speakers.
  - If a mic opens but sends no sound for 3 s, the take is dropped with a message.
- **Hands-free (⇧⌘H):**
  - The loop: cue (reference, or the line read aloud if ticked), record, stop after 1.2 s of quiet, next phrase.
  - **Space** pauses or continues, **Esc** stops. Moving to a phrase by hand pauses it.
  - No speech for 8 s: the take is thrown away and hands-free pauses.
  - Optionally skips phrases that already have a take.

## Pitch views and Fix
- **Pitch views:** a menu on the pitch card switches between six views, and the choice is remembered.
  - **Melody lane** (default): the reference's syllables are bars, high or low in its own voice. Your voice is a green dot. A bar turns green when you hit it and orange when you're off.
  - **Word arrows:** ↗ ↘ → under each word: the reference on top, you underneath (green when they match).
  - **Difference line:** your pitch minus the reference's, moment by moment, around a ±2-semitone match band, with "in the band x% of the time".
  - **Shape:** both voices squeezed into their own range, so only rise and fall are compared.
  - **Live needle:** a tuner showing above or below the reference right now (after a take: the average and time in the band).
  - **Overlay:** the original chart.
- **How voices are compared:**
  - Always within each speaker's own range (semitones from their own middle), so a deep voice shadowing a high one isn't wrong.
  - Your take is lined up with the reference word by word, using where each word was heard. Takes checked by older versions of the app, before word timings were saved, get them filled in when shown.
  - The pitch tracker's octave slips are folded back.
  - Script projects compare with the Mac voice reading the line (worked out silently). There, word arrows show your own intonation only.
- **Fix (F):** loops the missed and close words of the selected take, or the words you ⌘-click.
  - Each round plays the stretch, starting one word before the first wrong word (script projects: the Mac voice reads it), then records you and stops when you go quiet.
  - Only those words are checked, for the words and for how the pitch moves. Fragments of up to 4 words are checked leniently ("close" passes).
  - It loops until they pass. Space pauses, Esc or F stops.
  - British spellings now match the recogniser's US spelling ("harbour" = "harbor"), in every take check.
- **When the words pass** (a menu on the Fix bar, also Settings ▸ Practice):
  - **Practice only** (default): nothing is saved.
  - **Record the whole phrase:** one hands-free take of the whole line.
  - **Patch into my take:** the passing attempt is joined into the selected take at the pauses, with matched loudness and blended joins. Several cut positions are tried and each is listened back to, so no word is clipped and no scrap of the old take is left. The result is saved as a new take; the original is unchanged, so play it and star it if it sounds right.
  - **Ask me each time.**

## Song projects (singing)
- **New Song Project** (⌥⌘N, or the welcome screen): either a full song, or a vocal stem (the singer alone) plus an optional backing track; pasted lyrics are optional. The stems are copied into `stems/`.
  - **Full song:** split on the Mac by [Demucs](https://github.com/adefossez/demucs) (MIT, `htdemucs`) into the vocal and the backing (everything else summed), run as a separate program (`scripts/stems/separate.py`) on the CPU (the Apple GPU can't run htdemucs: a convolution over 65,536 channels fails on MPS). About 49 s for a 3-minute song on an M1 when idle; a 2:30 MP3 took 66 s (converting, separating and cutting 22 phrases) with the app and My Voice also running. Checked on a real a cappella vocal mixed with its backing: vocal SDR 20.7 dB, backing 20.0 dB. `scripts/stems/setup.sh` installs it once (uv, Python 3.10, PyTorch 2.5.1, the 80 MB model; about 560 MB on disk, about 600 MB once Python has cached its compiled code on the first split) into `~/Library/Application Support/Shadow Studio/Song Splitter`, from the New Song window or Settings ▸ Song Splitter; **Remove…** deletes it.
  - Phrases are cut from the vocal at its breaths.
  - Lyrics are spread over the phrases at once; after the Mac has listened to each phrase they're matched again using the words it caught (labels like `[Chorus]` are skipped; phrases you've already sung keep their words). Double-click a phrase's lyrics to fix them.
- **Melody card:** the singer's notes as named bars on a piano roll (C4, E♭4…), your voice over them, notes turning green / orange / red. Any octave counts, so you can sing an octave below or above.
- **Tuner** while you sing or play a take back: the note you're on, the note to aim for, and how many cents flat or sharp.
- **Record (Space):** the backing starts 1.5 s before the phrase, with the original singer quietly as a guide; the take stops itself just after the phrase. Use headphones: the mic hears the speakers. On the Mac's own speakers the guide is muted while recording (**Mute the guide singer while recording on the Mac's speakers**, on by default, in the song controls and Settings ▸ Audio), so it isn't recorded into takes; the backing still plays.
- **Score:** pitch (full credit within 35 cents of the note, none beyond 100), plus timing (how early or late your phrase sat) and how much of the phrase you sang. Good at 75+, worth a listen at 50–75. The card says e.g. "pitch 92% · 15¢ flat · 80 ms late".
- **R** plays the phrase (singer + backing); **P** plays your take over the backing, in the key you sang it in.
- **Key:** −6 to +6 semitones (Song menu, ⌥⌘↑ / ⌥⌘↓, or the controls under the melody). The backing, the guide and the notes you're scored against all move together; the card shows the phrase's range before and after. Takes scored in another key say so.
- **Levels:** guide singer while recording, backing, and the singer on R.
- **Export Song:** your vocal alone on the song's timeline, and your vocal over the backing (transposed to your key), both 48 kHz 24-bit WAV, full song length.
- Hands-free and Fix stay speech features for now.

## Take editor
- **Edit Take** (the waveform button on a take, or right-click): the reference phrase above the take on one time scale; drag to select, click to set the play point, zoom 1–40×, play the selection or loop it.
- **Edits:** trim to selection, delete (5 ms equal-power cross-fade at the join), silence (5 ms ramps), fade in / out (equal-power), volume ±1/3/6 dB (capped below clipping).
- **Match Reference Length:** the voice (first to last sound, 40 dB below the loudest 10 ms) is stretched to the reference's voice length with `AVAudioUnitTimePitch` (rate only, overlap 32) rendered offline, so pitch is unchanged; the unit's output is trimmed to the exact frame count and both joins are cross-faded. Song takes also get a new song start so the voice starts where the singer's does. Checked in tests: a 220 Hz tone stretched 0.75× and 1.3× stays 220 Hz (±4 Hz), lengths are exact, the onset lands within 5 ms.
- **Undo / redo** keep whole versions (takes are seconds long). **Save** keeps the recording once in `takes/originals/` (with a JSON note of a song take's start), writes the take as 24-bit WAV atomically, clears its old scores and checks it again. **Revert to Recording** loads the kept recording as an undoable edit.
- Code: `EditableAudio`, `EditHistory`, `TakeOriginals` in `Sources/StudioCore/Services/TakeEditing.swift`; `TakeEditorModel`, `TakeEditorView`.

## My Voice (the reference in your own voice)
- **Original | My voice** on the Reference / Singer card. "My voice" plays the reference phrase re-voiced in your voice: same words, timing, rise and fall (speech) or melody and key (songs). Hearing the delivery without the difference in voice makes it easier to copy.
- **Your voice** comes from one of two places (Settings ▸ My Voice ▸ **Learn my voice from**):
  - **My recording (every project)**, the default: **Record Your Voice…** has you read a short passage (about 25 s) that scrolls like a teleprompter, with the words still to read bright, three scroll speeds, a level meter and a timer; it stops by itself at 40 s. After **Stop** you play it back and choose **Use This Recording** or **Record Again**; the voice in use doesn't change until you choose. Silence is trimmed and the first 12 s are kept in `~/Library/Application Support/Shadow Studio/My Voice Sample/`. Under 8 s of voice is turned down with a message. Until you record, each project's takes are used.
  - **My best takes in each project**: the best-scoring take of each phrase, silence trimmed, joined into a 12 s sample (`myvoice/my-voice-sample.wav`). It needs about 8 s of takes. The ⋯ menu's **Refresh My Voice From My Best Takes** rebuilds it as your takes improve. Better for songs, where the sung voice differs.
  - Phrases made from an older sample are removed when the sample changes.
- **Make All** (on the "My Voice is on" bar, or **Transport ▸ Make All in My Voice**) makes every phrase or script line in your voice in the background, with a done / total count, a time estimate and **Stop**. Script lines use the same render as R, so the same files are played later.
- **Export in your voice:** the export window's **Voice** choice, **My takes** or **My Voice (cloned)**. The cloned export makes any missing phrases or lines first (progress and Stop in the Takes panel), then stitches them with the usual clean-up, gaps and markers into one file ending `_myvoice`. No takes are needed, so a script project can go straight from script to audio in your voice. Song exports always use your takes.
- **When:** pressing R converts the phrase ("Making it in your voice…"), plays it, and makes the next two phrases quietly in the background. Converted phrases are saved in `myvoice/` (named for the sample and key) and play instantly after that. Song phrases follow your key change.
- **Speed:** on a base M1 about 4–5 s of converting per second of phrase (a 7 s phrase ≈ 30 s), plus about 15 s to load the model the first time each session. Faster on Pro / Max / newer chips.
- **Checked:** converted speech keeps every word (the app's speech check heard 100%) and the intonation (pitch contour correlation 0.98–0.99); converted singing keeps the key and 87% of the melody within half a semitone. Scoring is unchanged: takes are still scored against the original.
- **Setup:** Settings ▸ My Voice ▸ **Set Up** downloads the converter once (about 3.6 GB on disk) into `~/Library/Application Support/Shadow Studio/MyVoice`, with progress; **Remove…** deletes it. Runs offline afterwards.
- **The converter** is [Seed-VC](https://github.com/Plachtaa/seed-vc) (GPL-3.0), pinned to commit `51383ef`, run as a separate program (`scripts/myvoice/server.py`, GPL-3.0 because it uses Seed-VC; the rest of Shadow Studio is separate). It stays loaded while the app runs and takes one JSON request per phrase. `scripts/myvoice/setup.sh` installs it (uv, Python 3.10, PyTorch 2.5.1, the f0-conditioned 44.1 kHz model). On Apple GPUs the BigVGAN vocoder is run in 120-frame pieces (its upsampling fails past 65,536 samples on MPS).
- **Hands-free and Fix** use it too: with My voice on, each cue plays the phrase (or the Fix stretch) in your voice. A phrase that isn't made yet shows "Making phrase N in your voice… (about N s)" (estimated from this Mac's last conversion) and plays when ready; the next two are made while you record. Without enough takes for a sample, or if a conversion fails, the cue falls back to the original.
- **Script projects** use it too: R (and the Hands-free and Fix cues) plays the Mac's Read Aloud line re-voiced in your voice. The conversion keeps the reading's length, so the karaoke highlight still lines up. Lines are saved as `myvoice/line_<key>_<sample>.wav`, where the key comes from the text and the rendered length, so a new pace or voice makes a fresh one. The next two lines are made ahead.
- **Easy to find:** a **My Voice** toggle in the toolbar, **Transport ▸ Play Reference in My Voice (⌥⌘M)**, a "My Voice is on" bar above the level meter (with its status and a Set Up link), the R button labelled "My Voice" while on, and a note on the welcome screen. **Help ▸ My Voice (Voice Cloning) Help** opens the guide.

## Layout
- `Sources/StudioCore/Models`: `ProjectSession` (audio / script kind, chapters), `PhraseClip`, `SlicerSettings`, `SongInfo` (stems, lyrics, key, levels, `SingingEvaluation`), `Analysis` (`TimedWord`, `PitchPoint`, `WordMatchStatus`, `TakeEvaluation`, `DeliveryStyle`)
- `Sources/StudioCore/Services`: `AudioSlicerService`, `AudioEngineManager`, `AudioExportService`, `AudioSupport` (progress jobs, format helpers, waveform peaks), `SyntheticSpeech` (test audio), `PitchTrackerService` (YIN on vDSP, 75–500 Hz for speech, 65–1,050 Hz for singing, 30 ms / 10 ms), `TranscriptionService` (WhisperKit), `PronunciationEvaluator` (word alignment, matched/close/missed), `StyleProfileService` (script parsing, sentence splitting, tags, auto-suggest), `DeliveryCoach` (pace / loudness notes), `MarkerExportService` (.jsx / .edl / .srt / .csv), `LineSpeaker` (offline voice rendered to audio), `LoudnessMeter` (BS.1770 / R128), `ScriptRevision` (script edits keep takes), `SpeechEndDetector` (hands-free), `AudioDeviceService` + `CaptureRecorder` (macOS device choice), `PitchAnalysis` (melody notes, word directions, shape, difference, time alignment), `FixLoop` (stretches, lenient checks, word timings), `TakePatcher` (splicing an attempt into a take), `SingingScorer` (+ `MusicNote`: note names, cents, held notes), `LyricsAligner`, `SongMixer` (song export, offline transposing), `SongProjectBuilder`, `MyVoice` (voice sample from your takes, converted-phrase store), `MyVoiceHelper` + `MyVoiceInstaller` (macOS: runs and installs the converter)
- `Sources/ShadowStudio/ViewModels`: `StudioViewModel`
- `Sources/ShadowStudio/Views`: `ContentView`, `PhraseSidebar`, `PracticeDeckView`, `TakesInspector`, `WaveformViews`, `TeleprompterView`, `PitchContourView`, `NewScriptSheet` (new / edit), `NewSongSheet`, `SongViews` (melody card, tuner, key and levels), `MyVoiceViews` (Original / My voice switch, Settings section), `ExportSheet`, `SettingsView`
- `Sources/SlicerCheck`: command-line slicer check
- `scripts/myvoice`: `setup.sh` and `server.py` for the voice converter (bundled into the app by `build-app.sh`)
- `Tests/StudioCoreTests`: Swift Testing suite
- `Support/AppIcon.icns`: the app icon, made from `Support/Icon/shadow-studio.jpeg` by `scripts/make-icon.py` (re-run it after changing the image)
- `Support/Info.plist` (`NSMicrophoneUsageDescription`), `Support/ShadowStudio.entitlements` (`com.apple.security.device.audio-input`)

## Build and run
```bash
scripts/build-app.sh && open build/ShadowStudio.app   # signed .app with Hardened Runtime + mic entitlement
scripts/test.sh                                       # 130 tests
swift run SlicerCheck                                 # end-to-end slicer check
swift run SlicerCheck --transcribe <projectDir> 5     # script + pitch for 5 phrases (read-only)
swift run SlicerCheck --evaluate take.wav "script"    # score one recording against a script
swift run SlicerCheck --new-script <folder> "text"    # make a script project without the UI
swift run SlicerCheck --new-song <folder> vocal.wav [backing.wav] --lyrics "…"  # make a song project
```
With Xcode, open `Package.swift`, choose the **ShadowStudio** scheme and run. The command-line equivalents are `xcodebuild -scheme ShadowStudio -destination 'platform=macOS' build` and, for the shared core on iOS, `xcodebuild -scheme StudioCore -destination 'generic/platform=iOS' build`.
The linker embeds Info.plist in the binary, so the mic prompt appears when running from Xcode as well.

## Keys
Space = record/stop · R = play reference (script projects: read the line aloud) · ⌥⌘M = My Voice on/off · P = play my take · F = fix wrong words (⌘-click words to choose) · ← / → = previous/next phrase · 1–5 = delivery style · ⌘J = next unrecorded · ⌥⌘→ = next to retry · ⌘N = new script project · ⌥⌘N = new song project · ⌥⌘↑ / ⌥⌘↓ = song key · ⌘O = open project (File ▸ Open Recent too) · ⇧⌘I = import (or drop an audio file) · ⌘E = export… · ⌘Z / ⇧⌘Z = undo / redo · ⇧⌘E = edit script · ⇧⌘H = hands-free (Space pause / continue, Esc stop) · ⌘, = settings · ⇧⌘K = generate karaoke script · double-click the script to correct it

Projects are saved in `~/Documents/Shadow Studio/<name>/`, which holds `session.json` (scripts and take scores are saved there; pitch is recomputed on demand), `reference/` (audio projects), `script.md` (script projects), `stems/` (song projects), `takes/` (with `takes/originals/` for edited takes) and `exports/`.
