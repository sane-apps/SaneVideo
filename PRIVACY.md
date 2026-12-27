# Privacy Policy

**Last updated: December 27, 2026**

SaneVideo is designed with privacy as a core principle. This document explains how the app handles your data.

## Our Philosophy

**Your projects stay local by default.** Recording, editing, and local export happen on your Mac unless you explicitly choose an external workflow.

## Data Collection

### What We DON'T Collect
- No crash reports sent externally
- No personal information
- No video content is uploaded by default

### What Stays Local
- **Video files** - Processed entirely on your device
- **Clicks, pointer and shortcut keys** - When you record your screen, SaneVideo also saves where you click, where the pointer moves and, if macOS allows it, the shortcut and navigation keys you press, such as Command-C, Return and the arrow keys. It does not save the letters you type. Version 1.1.2 and earlier could also save capital letters and symbols typed with Shift or Option. To remove them, delete the files ending in .keys.json next to older recordings. Auto-Zoom follows your clicks, and your video can show the clicks and shortcuts. All this sits in small files next to the recording in Movies/SaneVideo/Recordings and never leaves your Mac unless you share them. Delete them with the recording.
- **Preferences** - Stored in macOS defaults system
- **Working files** - Logs, thumbnails and voice-enhanced audio stay in the app's own folder on your Mac. The uninstall steps below remove them.

### Limited Network Uses
- **Updates** - Sparkle checks whether a newer app build exists
- **Licensing** - A license from an older paid version may be checked when you activate it
- **Usage counts** - Version 1.1.2 and later of the direct download and App Store editions send no usage counts or analytics. Earlier versions, including version 1.1.0 on the Mac App Store, send a few anonymous counts, such as finishing the welcome screens. The Setapp edition tells Setapp when you start or stop a recording, export or share. Setapp links this to your Setapp account and device, and may also receive technical details such as the app and macOS version. It never receives your video, audio or file names.
- **Speech model download** - The first time you make captions or run Clean Up, SaneVideo downloads the Parakeet speech model (about 600 MB) from Hugging Face once. Your audio never leaves your Mac; the model runs locally. If you choose Apple's engine (Settings > Privacy & AI), macOS may download Apple's speech model once.

## Permissions Used

### File System Access
- **App container** - Preferences and the speech model live in `~/Library/Containers/com.sanevideo.app`
- **User-selected files** - Only files you explicitly open
- **Movies** - To save projects, recordings, exports, Shorts and export templates (Movies/SaneVideo)

### Camera/Microphone/Screen Recording
- The camera turns on for your preview when the recorder opens, once you have allowed it, unless you turned it off last time. Nothing is saved until you press Record. The microphone and screen are used only when you record or choose what to share.
- Screen recordings include the sound your Mac plays, such as music, calls and alerts.
- No data transmitted
- Screen Recording is controlled by macOS System Settings and may require restarting SaneVideo after approval

## Third-Party Services

SaneVideo never sends your recordings, audio, or projects to any service. Sharing a file happens only when you use the macOS share sheet yourself.

## Auto-Updates

When enabled, SaneVideo checks for updates via Sparkle framework:
- Connects to `sanevideo.com/appcast.xml`
- Only checks for version information
- No personal data transmitted

## Your Rights

You have full control:
- See everything SaneVideo stores: the app container above and `~/Movies/SaneVideo`
- Turn off optional features
- Remove all of it with the steps below

## Complete Uninstall

To remove all SaneVideo data:
```bash
# Move application to Trash
trash /Applications/SaneVideo.app

# Remove preferences
defaults delete com.sanevideo.app

# Move app data and the speech model (about 600 MB) to Trash
trash ~/Library/Containers/com.sanevideo.app

# Your recordings, projects and exports (only if you no longer want them)
trash ~/Movies/SaneVideo
```

## Contact

Questions about privacy? Email [hi@saneapps.com](mailto:hi@saneapps.com). Do not put private video names, paths, or customer data in a public issue.

## Changes

Any changes to this policy will be documented in the CHANGELOG and noted in release notes.
