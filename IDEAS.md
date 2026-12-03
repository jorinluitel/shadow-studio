# Shadow Studio — ideas

Ideas for the app. Each one is discussed before it's built. Built ideas keep the decisions taken and a list of possible next steps. Every built feature is described in the [guide](docs/GUIDE.md).

## Hands-free recording mode — built
*Parked 2026-12-02, built 2026-12-03.* Decisions taken for the open questions:
- A take ends after **1.2 s** of quiet (slider 0.6–3 s, in the hands-free bar and Settings).
- Speakers are fine: recording only starts after the cue ends (plus a short beat), and speech is judged against the room's own noise. Headphones still give cleaner takes.
- Pause/stop: **Space** pauses or continues, **Esc** stops, plus on-screen buttons. Moving to another phrase by hand pauses it.
- A take with no speech is thrown away; after 8 s of nothing, hands-free pauses itself.

## Pitch views and Fix loop — built
*Agreed and built 2026-12-03.*
- Six pitch views with a remembered switcher; Melody lane is the default.
- The fix loop's after-pass choice defaults to Practice only (nothing saved, no prompt).
- Possible later: ⌘-click a stretch of the **reference** waveform to loop it, not just words; a "hardest words" list across the project; fix loop inside hands-free.

## Take editor — built
*Agreed and built 2026-12-03.* Scope chosen: edit **my takes** (not the export or the reference); length correction = **Match Reference Length**, one click, pitch unchanged; plus trim / cut / delete / silence, undo / redo with the recording kept, zoom and play / loop the selection, fades and volume.
- Possible later: drag a selection's edge or type a length / percentage to stretch just that part; per-word alignment to the reference's word timings; editing the finished export on one long waveform.

## Song projects (singing) — built
*Agreed and built 2026-12-03.*
- Phrases cut at the vocal's breaths; pasted lyrics matched to them. While recording you hear the backing plus a quiet guide singer. Any octave counts. Export = your vocal alone + your vocal over the backing.
- Built-in vocal separation — built: New Song ▸ Full song splits it on the Mac with Demucs (MIT, CPU, a minute or two per song, about 530 MB once).
- Possible later: a latency calibration (a click you sing back) so timing and export placement are exact on every interface; Fix loop for singing (loop the off notes); hands-free singing through the whole song; slow-down practice for fast runs; harmony parts (score against a second line); vibrato and pitch-stability notes.

## My Voice (the reference in your own voice) — built
*Agreed and built 2026-12-03.*
- Seed-VC voice conversion, your voice learned from your best takes, converted when you first play a phrase (plus the next two ahead).
- Hands-free and Fix use it too (added the same day).
- Script projects too: the Mac's Read Aloud line re-voiced in your voice. Made easy to find (toolbar toggle, ⌥⌘M, a status bar, Help menu) and documented in `docs/GUIDE.md`.
- A recorded voice for every project (Settings ▸ My Voice ▸ Record Your Voice…), **Make All** to convert the whole project, and export in your cloned voice as one file (built the same day).
- Possible later: Apple's Personal Voice as a faster option for script lines; faster conversion (a Core ML / MLX port of the model, or a smaller model) since a base M1 needs about 4–5× the phrase length; export songs in your voice (sung lines over the backing track).

