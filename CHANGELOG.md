# Changelog

All notable changes to SaneVideo are documented here.

---

## [1.1.5] - 2026-12-30

Fixes for deleting, sound, captions and exports.

- Delete from Disk keeps your file if the track is locked, Clean Up is running or another clip in your projects uses it.
- Enhance Audio, Voice Isolation and the transcript’s grammar fix no longer undo changes you make while they work. If you open another project before one finishes, run it again.
- You can undo while Clean Up is running, and it no longer puts back a cut you undid.
- After you delete a line of the transcript, the captions after it stay in time with the voice.
- Captions in the editor, and clicking a line in the transcript, now follow trims and cuts.
- Clips on audio tracks leave out what Clean Up cut when you export.
- Auto-Zoom and auto-framing follow trims and cuts. Smart Crop now looks at all the clips on your main video track. Before, it looked only at the first.
- Export as GIF, under More Options in the Export window, now uses the first 10 seconds of your edited video. Before, it used the first clip’s original file.
- If SaneVideo can no longer write a recording to disk, it stops and tells you.
- If your Mac sleeps during a take, the controls show that it is paused, and one press resumes it.
- The Record button works again after a permission is refused.
- Updates now use Sparkle 2.10.1.

---

## [1.1.4] - 2026-12-22

Direct-download customers also get all the changes in 1.1.3 listed below.

- SaneVideo checks free space on the drive where you save recordings.
- A failed video export leaves existing files alone.
- If SaneVideo can’t move a damaged project aside, it keeps the project and its backup.
- The export preset you pick stays selected. Before, the window could say Manual settings.

---

## [1.1.3] - 2026-12-19

Safer recordings, working captions and green screens in exports, and a tidier look.

- Clean Up now hears your Mac’s sound as well as your microphone and says “No speech found” instead of cutting a silent take.
- If a save fails, SaneVideo shows an alert and keeps any partial recording.
- Recordings are safer on long takes. SaneVideo waits as long as it takes to save one and never deletes a take that did not finish cleanly.
- If your Mac crashes or loses power during a take with sound, what you recorded up to the last ten seconds or so is kept, and opens as a project the next time you start SaneVideo.
- A take that ends by itself, because the disk is full or the camera stops, now becomes a project like any other. So does one you end by quitting.
- SaneVideo queues sound while it draws frames and fills gaps with silence so later sound stays in time with the picture.
- Error messages no longer show a Retry button that did nothing, and a full disk is named as the cause with ways to free space.
- The microphone turns off as soon as a take ends.
- Quitting during an export asks first, and never leaves half a file. A teleprompter script you were typing is kept.
- Videos with no sound export again. Before, the export stopped with an error.
- Caption styles with a box behind the text, such as Modern, Instagram, Snapchat and YouTube, now show the box in the editor and in the exported video.
- Captions and text boxes land in the export where the editor shows them, at the same size. If you placed text by eye in an older project to make up for the difference, it may need moving.
- Word-by-word captions stay in time with the voice in trimmed, cut and sped-up clips.
- Chroma now removes the background. Before, it changed nothing. It starts with green, for a green screen.
- The bar of recording controls is smaller and evenly spaced, and text and buttons fit at every window size.
- Settings > Export now sets what the Export window starts with. Automatic, the starting choice, suits your recording.
- Screen recordings no longer save the capital letters you type in other apps. They keep only shortcuts and navigation keys, to show them in your video.
- Removed choices that did nothing: Blur Sensitive Text, Find Gestures and the three AI Enhancement switches.
- The privacy policy and help texts now say exactly what SaneVideo saves and downloads.
- SaneVideo is always dark. The Theme setting is gone, because the light theme was hard to read.
- The camera always turns off when you leave it or quit. Quitting works while a sheet is open, and the welcome window stays open until you finish it.

---

## [1.1.2] - 2026-12-17

- This update no longer sends anonymous usage counts.

---

## [1.1.1] - 2026-10-18

Fixes for Clean Up, Shorts, GIFs and captions.

- Shorts now leave out what Clean Up cut and what you trimmed off the clip.
- GIF export uses your edited video, so Clean Up cuts stay out of the GIF.
- Fixing a caption's text no longer loses your change when Clean Up cuts a word from that line.
- The editor preview shows captions where the export puts them, near the bottom and at the right size, instead of over the play button. Long lines wrap instead of running off the edges.

---

## [1.1.0] - 2026-10-17

A cleaner, faster SaneVideo. Needs macOS 26.

- Magic Fix is now Clean Up: one click cuts silences and filler words (only true fillers like "um" and "uh"; real words stay). The new Parakeet speech engine (downloaded once, runs on your Mac) finds the "um"s and "uh"s Apple's engine drops; Apple's engine is still an option in Settings.
- New look: one accent color, flat panels, Projects / Clips / Transcript tabs, Record | Edit switch, Export menu.
- Recording: switch Camera and Screen mid-take; the camera returns in under a second; Option-Command-R and Option-Command-P work from any app while the recorder is open (and SaneVideo no longer takes Shift-Command-S, -P and -H from other apps).
- Timeline: clicking a clip selects it, Command-B splits at the playhead (also after Clean Up), arrow keys step one frame, Delete is undoable and never trashes a file other clips use, the playhead stays put after edits, later clips close up after Clean Up, and the timeline fits short clips.
- Exports match your recording, land in Movies/SaneVideo/Exports, and come with a matching .srt caption file (selected-clip exports too, and each one now starts at the clip's first frame). Shorts are named after the project. GIF export no longer needs ffmpeg.
- The LICENSE file now says PolyForm Shield 1.0.0, matching the README; it said MIT by mistake.
- Captions that cross a split or trim edge now keep their visible part. Caption edits can be undone.
- Removed: Demo Studio, Commentary Reel, the WhisperKit engine, the Spanish-only Translate button, Shorts switches that did nothing, YouTube upload stub, API keys, iCloud sync.

---

## [1.0.5] - 2026-09-09

SaneVideo is free under PolyForm Shield. Setup stays. Every feature stays unlocked. Buy is Donate. Keep license unlocks after Sparkle updates. Make Create Shorts and other editor sheets opaque and easier to read.

---

## [1.0.4] - 2026-08-14

Fix window close so SaneVideo quits and stays closed. Welcome is sized to its content. Recording with the camera off no longer hangs on Camera Loading.

---

## [1.0.3] - 2026-07-10

Clearer first-run recording permissions, an explicit recorder path from the empty editor, and simpler Export and Focus & Framing labels.

## [1.0.2] - 2026-07-04

Important update to onboarding, licensing, and reliability. Recommended for all users.

---

## [1.0.1] - 2026-05-25

Fixes camera preview startup reliability after permission prompts and improves timeline trim accuracy.

---

## [1.0] - 2026-05-17

Initial SaneVideo release with local recording, editing, export, caption, and demo-pack workflows.

---

## Version Numbering

SaneVideo follows [Semantic Versioning](https://semver.org/):
- MAJOR: Breaking changes
- MINOR: New features (backward compatible)
- PATCH: Bug fixes (backward compatible)
