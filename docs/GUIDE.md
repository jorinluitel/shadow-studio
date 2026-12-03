# Shadow Studio guide

Shadow Studio helps you practise speaking or singing by **shadowing**: listen to a short phrase, say it back the same way, then compare. This guide lists everything the app can do and where to find it.

**Contents**
- [Download and install](#download-and-install)
- [Quick start](#quick-start)
- [My Voice: hear it in your own voice](#my-voice-hear-it-in-your-own-voice)
- [Three kinds of project](#three-kinds-of-project)
- [Practising a phrase](#practising-a-phrase)
- [Script projects](#script-projects)
- [Song projects](#song-projects)
- [Checking your takes](#checking-your-takes)
- [Pitch views](#pitch-views)
- [Hands-free](#hands-free)
- [Fix wrong words](#fix-wrong-words)
- [Takes and the phrase list](#takes-and-the-phrase-list)
- [Exporting](#exporting)
- [Settings](#settings)
- [Keyboard shortcuts](#keyboard-shortcuts)
- [Where files are kept](#where-files-are-kept)

---

## Download and install

**[Download the latest Shadow Studio](https://github.com/jorinluitel/shadow-studio/releases/latest)**: get the `.zip` file under **Assets**.

Latest release: **[v0.2.0](https://github.com/jorinluitel/shadow-studio/releases/tag/v0.2.0)** — record your voice once, make every line in your voice, and export the project in your voice ([My Voice](#my-voice-hear-it-in-your-own-voice)). [All releases](https://github.com/jorinluitel/shadow-studio/releases).

You need macOS 15 or later on an Apple silicon Mac (M1 or newer).

1. Double-click the zip, then move **ShadowStudio** to your Applications folder.
2. The app isn't notarized by Apple, so the first time macOS says it can't check it. Open it once, click **Done**, then go to **System Settings ▸ Privacy & Security**, scroll down and click **Open Anyway** next to Shadow Studio.
   Or, in Terminal:
   ```bash
   xattr -dr com.apple.quarantine /Applications/ShadowStudio.app
   ```
3. Allow microphone access when asked.

The first time you check a take, the speech model (about 145 MB) downloads once. After that the app works offline.

---

## Quick start

![The welcome screen: import a recording, start a script or song project, or open one](guide/welcome.png)

1. Open Shadow Studio. On the welcome screen, choose one of these:
   - **Import Reference Audio…**: a recording to copy.
   - **New Script Project…**: text you want to read.
   - **New Song Project…**: a song to sing.
2. Pick a phrase in the list on the left.
3. Press **R** to hear it, then **Space** to record yourself. Press **Space** again to stop (in songs, the take stops by itself).
4. Look at the word check and the pitch card, and record again until it's right.
5. Press **→** for the next phrase. When you're done, press **⌘E** to export.

The menus **Transport**, **Song** and **Script** list every action, so you can always find a command there. **Help ▸ Shadow Studio Guide** opens this page.

---

## My Voice: hear it in your own voice

My Voice uses **voice cloning** to play the reference in *your* voice. It keeps the same words, timing and rise and fall (or, in a song, the same melody). Copying the delivery is easier when the voice already sounds like you.

![My Voice on: the toolbar button (top right), the Original | My voice switch on the Reference card, the "My Voice is on" bar above the meter, and the R button labelled My Voice](my-voice.png)

**Where to find it**

You can turn it on or off in any of these places; they all do the same thing.

| Where | What |
|---|---|
| Toolbar, top right | **My Voice** button |
| Menu bar | **Transport ▸ Play Reference in My Voice** |
| Keyboard | **⌥⌘M** |
| Reference / Singer card (recording and song projects) | **Original \| My voice** switch |

While it's on:
- a **"My Voice is on"** bar shows above the level meter, with what it's doing;
- the **R** button reads **My Voice**.

**Setting it up (once)**

1. Open **Shadow Studio ▸ Settings ▸ My Voice** and click **Set Up**. The bar also has a **Set up in Settings…** link.
2. Setup downloads the voice converter (about 3.6 GB) and shows its progress.
3. After that it works offline. **Remove…** in the same place deletes it.

**Record your voice (once, for every project)**

The quickest start: read a short passage once, and every project can use it.

1. Open **Settings ▸ My Voice** and click **Record Your Voice…** (the bar also offers it while your voice isn't known yet).
2. Click **Start Recording** and read the passage out loud in your normal voice. It takes about 20 seconds.
3. Click **Stop and Use It**. **Play It Back** lets you hear what it kept. **Record Again…** replaces it.

<img src="guide/my-voice-record.png" width="520" alt="The Record Your Voice window: a short passage to read, a level meter and timer, and Start Recording">

<img src="guide/my-voice-settings.png" width="520" alt="Settings ▸ My Voice: Your voice (Recorded · 12 s, Play, Record Again), Learn my voice from, and the voice converter">

**Where your voice comes from**

**Learn my voice from** in Settings picks one:

| Choice | What it uses |
|---|---|
| **My recording (every project)** | the passage you read. Until you record it, each project's takes are used. |
| **My best takes in each project** | the best-scoring take of each phrase, joined into a 12-second sample. It needs about **8 seconds** of takes; the bar says how many more. Good for songs, where your singing voice differs from your speaking voice. |

With takes as the source, use **⋯ ▸ Refresh My Voice From My Best Takes** on the Reference card as your takes get better.

**Make every line in your voice at once**

Click **Make All** on the "My Voice is on" bar, or **Transport ▸ Make All in My Voice**. It makes every phrase (or script line) in your voice in the background, so each one plays at once later. The bar shows how many are done and about how long is left; **Stop** ends it, and what's made so far is kept.

To get the whole project as **one audio file in your voice**, see [Exporting](#exporting).

**What it does in each kind of project**

| Project | What R plays with My Voice on |
|---|---|
| Recording | The reference phrase, re-voiced in your voice |
| Song | The singer's phrase, sung in your voice, in the key you chose |
| Script | The Mac's Read Aloud line, re-voiced in your voice (the karaoke highlight still follows along) |

It works in **Hands-free** and **Fix** too: each cue plays in your voice.

**How long it takes**

- The first time you press R on a phrase, it shows "Making it in your voice…". It also makes the next two phrases in the background.
- On a base M1 Mac, converting takes about 4–5 seconds per second of audio, plus about 15 seconds to load the first time in a session. Newer and Pro chips are faster.
- Each finished phrase is saved, so after that it plays at once.

If there aren't enough takes yet, or a conversion fails, the app plays the original voice instead.

> **Note:** My Voice only changes what you *hear*. Your takes are still scored against the original.

---

## Three kinds of project

| Project | Start from | Good for |
|---|---|---|
| **Recording** | an audio file (WAV, MP3, M4A, AAC) | copying a real speaker |
| **Script** | pasted text | narration, voice-over, reading practice |
| **Song** | a vocal-only track (plus an optional backing track and lyrics) | singing |

**Recording projects**

- The recording is cut into short phrases at the pauses.
- On the welcome screen you can set the phrase length, the minimum pause and the silence threshold before importing.
- Lower the threshold if quiet words get cut off. Raise it if phrases run together.

**Opening and closing:** use **File ▸ Open Project Folder… (⇧⌘O)** for a saved project, and **File ▸ Close Project (⇧⌘W)** to close one.

---

## Practising a phrase

The middle of the window shows the current phrase:

![A phrase being practised: the script card, the pitch card in Melody lane view, the takes on the right and the transport buttons at the bottom](guide/practice.png)

- **Script card:** the words, highlighted karaoke-style as the reference plays.
  - Words are coloured after a take: green for clear, orange for close, red for missed.
  - Double-click the words to correct them.
- **Pitch card:** your voice compared with the reference. See [Pitch views](#pitch-views).
- **Waveforms:** the reference (or "in my voice") and your selected take.
- **Reference speed:** 0.75×, 0.9× or 1.0×, for recording projects.
- **Level meter:** shows your microphone. Click the mic name next to it to change the microphone or speakers.
- **Transport buttons:** Previous, R, Record, My Take, Fix, Next. Each has its key shown under it.

---

## Script projects

**New Script Project… (⌘N)**: paste your text.

![A script project: chapters in the list, the current line highlighted karaoke-style as it's read aloud, with its [slow] style](guide/script.png)

**Writing the script**

- A line starting with `#` begins a new chapter.
- Sentences are split at `. ! ?`. Very long sentences (over 28 words) are also split at `, ; :`.
- **Delivery styles:** put `[normal]`, `[fast]`, `[slow]`, `[whisper]` or `[dramatic]` before a sentence, or alone on the line above it.
- **Suggest Tags** can add styles for you from clear clues, such as `!`, `...`, "whispered" or "suddenly". You check them before using them.

**While practising**

- A three-line **teleprompter** shows the previous, current and next line.
- **R** reads the line aloud with the Mac's voice, or in your own voice with [My Voice](#my-voice-hear-it-in-your-own-voice).
- **1–5** change the line's style: Normal, Fast, Slow, Whisper, Dramatic.
- The karaoke **pace** slider sets words per minute. **Match my pace** (on by default) sets it from your own clear takes once you have three.

**Coaching**

- Each take's pace and loudness are compared with your usual delivery.
- A `[slow]` line read too fast, or a `[whisper]` line read too loud, gets a note.

**Edit Script… (⇧⌘E)** changes the text.

- It shows what will change before you apply it.
- Unchanged and reworded sentences keep their takes.
- Takes of removed sentences go to the Trash, and the old script is kept as `script.previous.md`.

**A better Read Aloud voice:** install a Premium or Enhanced English voice in System Settings ▸ Accessibility ▸ Spoken Content, then restart the app.

---

## Song projects

**New Song Project… (⌥⌘N)** needs a vocal-only track (the singer alone). A backing track and pasted lyrics are optional.

![A song project: the lyrics and the melody card, with the singer's notes turning green where the take hit them](guide/song.png)

- **Phrases** are cut at the singer's breaths. The lyrics are matched to the phrases. Double-click a phrase's lyrics to fix them.
- **Melody card:** the singer's notes as named bars (C4, E♭4…), with your voice drawn over them. Any octave counts.
- **Tuner:** the note you're on, the note to aim for, and how many cents flat or sharp.
- **Record (Space):**
  - The backing starts 1.5 seconds early, with the singer quietly as a guide.
  - The take stops by itself.
  - Use headphones; the app warns you if sound is coming from the speakers.
- **Score:**
  - It covers pitch, timing and how much of the phrase you sang, for example "pitch 92% · 15¢ flat · 80 ms late".
  - 75 or more is good. 50–75 is worth a listen.
- **R** plays the phrase (singer and backing). **P** plays your take over the backing.
- **Key:** move it −6 to +6 semitones from the **Song** menu or with **⌥⌘↑ / ⌥⌘↓**. The backing, the guide and the notes you're scored against all move together.
- **Levels:** the guide singer while recording, the backing, and the singer on R.

![Under the melody: the singer and your take, the headphone reminder, the key buttons and the three level sliders](guide/song-key-levels.png)

- **Export Song:** two files:
  - your vocal alone, on the song's timeline;
  - your vocal over the backing, in your key.

Hands-free and Fix are for speech, so they're off in song projects.

---

## Checking your takes

Every take is checked automatically, on your Mac, with no internet needed after the first download.

- **Words:** each word is marked clear, close or missed, and the take gets a percentage. British and US spellings count as the same ("harbour" = "harbor").
- **Generate Karaoke Script (⇧⌘K)** works out the words and their timings for a recording project.
- **Pitch:** how your rise and fall compares with the reference. Voices are compared within each person's own range, so a deep voice copying a high one isn't marked wrong.

---

## Pitch views

Use the menu on the pitch card to choose a view. The app remembers your choice.

![All six pitch views on the same take: Melody lane, Word arrows, Difference line, Shape, Live needle and Overlay](guide/pitch-views.png)

| View | Shows |
|---|---|
| **Melody lane** (default) | the reference's syllables as bars, with your voice as a green dot; each bar turns green when you hit it and orange when you're off |
| **Word arrows** | ↗ ↘ → under each word: the reference on top, you below |
| **Difference line** | your pitch minus the reference's, with "in the band x% of the time" |
| **Shape** | both voices scaled to their own range, so only the rise and fall are compared |
| **Live needle** | a tuner: above or below the reference right now |
| **Overlay** | both pitch lines on one chart |

---

## Hands-free

**Transport ▸ Start Hands-Free (⇧⌘H)** practises without touching the keyboard. Each phrase goes:

![Hands-free playing the cue for phrase 2, with the karaoke highlight moving; recording starts when the cue ends](guide/handsfree.png)

1. **Cue:** the reference plays, or, in script projects, the line is read aloud (an option in Settings). With My Voice on, the cue is in your voice.
2. **Record:** recording starts by itself.
3. **Stop:** it stops after a short silence (1.2 seconds by default).
4. **Next:** it moves on to the next phrase.

To control it:
- **Space** pauses or continues. **Esc** stops.
- Moving to a phrase by hand pauses it.
- If you say nothing for 8 seconds, the take is dropped and hands-free pauses.

---

## Fix wrong words

**F** loops just the words you got wrong in the selected take. You can also ⌘-click words to choose them yourself.

1. It plays that part, starting one word before the problem.
2. It records you, then checks only those words, for the words and for how the pitch moves.
3. It repeats until they pass.

**Space** pauses. **Esc** or **F** stops.

![Fix on a phrase whose words were all missed: the words being fixed are outlined and the Fix bar says what it's doing](guide/fix.png)

When the words pass, the app does what you chose in **Settings ▸ Fix loop**:
- **Practice only:** nothing is saved.
- **Record the whole phrase:** one more take of the full line.
- **Patch into my take:** the good attempt is joined into your take with smooth joins and matched loudness. It's saved as a new take, and your original is kept.
- **Ask me each time.**

---

## Takes and the phrase list

**Phrase list (left)**

- **All** or **To redo**. "To redo" lists phrases whose chosen take scored under 85%.
- **Next unrecorded (⌘J)** and **Next to redo (⌥→)** jump to the next phrase that needs work.
- Script projects group phrases by chapter, with progress for each chapter.

**Takes panel (right, toolbar ▸ Takes)**

- Lists every take of the phrase. Click one to play it.
- **★** marks the take used in the export.
- The trash button moves a take to the Trash.
- Also has **Export…**, **Show in Finder** and **Open Project Folder**.

---

## Exporting

**File ▸ Export… (⌘E)** opens the export window (song projects: **Export Song…**, see [Song projects](#song-projects)).

<img src="guide/export.png" width="620" alt="The export window: format, clean-up, gaps, and markers and subtitles">

- **What:** the full master, one chapter, or all chapters plus the master (script projects).
- **Voice:** **My takes** (your recordings) or **My Voice (cloned)**: each phrase or script line in your cloned voice, from [My Voice](#my-voice-hear-it-in-your-own-voice). Any not made yet are made first; the progress and a **Stop** button show in the Takes panel. You don't need any takes for this; a script project can go straight from script to a file in your voice. The file name ends in `_myvoice`. (Song exports always use your takes.)

  <img src="guide/export-voice.png" width="620" alt="The Voice choice in the export window: My takes or My Voice (cloned)">
- **Format:** WAV 24-bit, WAV 16-bit, or AAC (.m4a).
- **Clean-up:**
  - Trim the silence around each take.
  - Even out the loudness. Each style is levelled on its own, so whispers stay quiet.
  - Set the final loudness: −14, −16, −19 or −23 LUFS, or off.
- **Gaps:** between phrases, between chapters, and at the start and end.
- **Markers and subtitles** (only when ticked):
  - **After Effects** (`.jsx`): File ▸ Scripts ▸ Run Script File, with the comp open.
  - **DaVinci Resolve** (`.edl`): Timeline ▸ Import ▸ Timeline Markers from EDL. You choose the frame rate and start time.
  - **Subtitles** (`.srt`) and a `.csv` list.
  - **Add Markers** in the Takes panel writes them later for the last export.

---

## Settings

Open **Shadow Studio ▸ Settings (⌘,)**.

<img src="guide/settings.png" width="420" alt="Settings: Audio, Hands-free, Fix loop, My Voice and Read Aloud voice">

| Section | What it sets |
|---|---|
| **Audio** | microphone and speakers/headphones; "System default" follows macOS |
| **Hands-free** | skip phrases that already have a take; read script lines aloud first; how long a silence ends a take |
| **Fix loop** | what happens when the words pass |
| **My Voice** | record your voice; learn it from your recording or from each project's takes; set up or remove the voice converter |
| **Read Aloud voice** | the Mac voice used for script projects |

---

## Keyboard shortcuts

| Key | Action |
|---|---|
| **Space** | record / stop (pause or continue in Hands-free and Fix) |
| **R** | play the reference (script: read the line; with My Voice on: in your voice) |
| **P** | play my take |
| **F** | fix wrong words (⌘-click words to choose them) |
| **← / →** | previous / next phrase |
| **1–5** | delivery style (script projects) |
| **⌥⌘M** | My Voice on / off |
| **⌘J** | next unrecorded phrase |
| **⌥→** | next phrase to redo |
| **⇧⌘H** | start Hands-free (**Esc** stops) |
| **⌘N** | new script project |
| **⌥⌘N** | new song project |
| **⌘O** | import reference audio |
| **⇧⌘O** | open a project |
| **⇧⌘W** | close the project |
| **⌘E** | export |
| **⇧⌘E** | edit script |
| **⇧⌘K** | generate karaoke script |
| **⌥⌘↑ / ⌥⌘↓** | song key up / down |
| **⌘,** | settings |

---

## Where files are kept

Each project is a folder in **Documents ▸ Shadow Studio**:

| Inside | Holds |
|---|---|
| `session.json` | the phrases, words and scores |
| `reference/` | the reference phrases (recording projects) |
| `script.md` | the script (script projects) |
| `stems/` | the vocal and backing tracks (song projects) |
| `takes/` | your recordings |
| `myvoice/` | your voice sample and the phrases made in your voice |
| `exports/` | exported audio, markers and subtitles |

The speech model (about 145 MB), the My Voice converter (about 3.6 GB) and the voice recording from Settings (`My Voice Sample/`) are kept in `~/Library/Application Support/Shadow Studio/`.
