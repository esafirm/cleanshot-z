# Backlog

Work that was found but not done yet. Remove an item when it lands.

## Decided

- **Upload to Cloud is not planned for now.** There is no cloud backend, and we won't run our own. Quick Look takes the upload corner in Quick Preview, and the Upload row in Settings stays out.
- **Free upload hosts, if upload comes back.** Checked on 11 Dec 2026. Catbox (`catbox.moe`, no key, 200 MB, GIFs up to 20 MB, kept until 2 years without views) suits images and videos. Its terms ask for written approval for commercial use. Litterbox (same owner, 1 GB, up to 72 h) suits temporary links. freeimage.host takes images only, through a shared public key that could be revoked. 0x0.st (uploads off since April 2026), file.io (API retired), transfer.sh (down), Imgur (no new apps) and pixeldrain (key required) are out. These are small operators that change without notice, so ship a choice of host with a fallback.

## Open

- **Selection overlay panel.** `Selection.show` still sets up its full-screen panels by hand instead of `CapturePanel.overlay`. It is the one panel that keeps `hidesOnDeactivate` on, and changing that needs a live test of the capture flow.
- **Split AppController.** `AppController.swift` holds most of the app in one type of about 2,000 lines, over the SwiftLint size limits, which it turns off at the top of the file. Move areas like Quick Preview, recording, history and the demo states into extensions in their own files. Members shared between them need `private` loosened, so do it one area at a time and run `./lint.sh --analyze` after each.

## Not verified on a live screen

These only had off-screen renders or unit tests. Check them by hand:

- **Bundle ID rename.** macOS asks for screen recording, camera and microphone again, and settings from the Framemark build carry over.
- **Recording.** Pause and the joining of segments, camera bubble, scrolling capture, in-app OCR, hiding desktop icons.
- **Quick Preview.** Quick Look, Open With and Open in Mail, auto-close, the eyedropper.
- **Quick Preview drops and trash.** Dropping a card into Finder, Safari, Slack and another Electron app closes it, and a drop nothing takes leaves it. Option keeps it. Dropping from Annotate closes Annotate and the card. Auto-close waits while a card is dragged. Move to Trash on an auto-saved screenshot, a GIF and a recording, and Put Back in Finder restores the file. The Saved toast after Save in Quick Preview, Annotate and a pin, and the Copied toast from a pin.
- **Quick Preview stack gestures.** Tested only with scroll events handed straight to the panel, so a real trackpad swipe reaching the panel is unchecked. With a few captures stacked: slide down to fold into the tab and slide up or click to bring it back, swipe a card toward the screen edge to close it, then swipe again without moving the pointer to close the card that slid under it. Check that the 60pt fold and 80pt close distances feel right, and the slide, fold and close animations.
- **Pinned screenshots.** Drag, pinch to zoom, Command-scroll to zoom with a mouse, sliding to change the opacity, and the right-click menu.
- **History.** Restoring videos, including a recording saved to another drive, which is linked instead of copied. Also the after-capture actions.
- **Studio recording.** Cursor, clicks and keys line up with the video in `events.json`, also after a pause and a restart. The camera bubble stays out of `screen.mp4` and `camera.mov` starts at the logged offset. Window recordings follow the window when it moves. Restoring a Studio entry from History opens the Studio editor.
- **Studio editor and export.** A new Studio recording renders before Quick Access shows, with the cursor where it really was and a click ring on each click. The preview updates as settings change, playback stops at the trim end, and undo covers trim and settings. HEVC plays in QuickTime, and Cancel removes the partial file. Window recordings get the cursor in the right place.
- **Studio cursor and zooms.** Smoothing feels right at 0, 50% and 100%, and clicks still land on the real spot. Hide when idle fades after 2 seconds. Smart Zooms show up on clicks and typing, ease in smoothly and pan with the cursor without jitter. Dragging, resizing, adding and deleting zoom blocks in the editor, and Regenerate keeping hand-made zooms.
- **Studio cuts.** Split with S or ⌘B, Delete removes the selected clip or zoom, per-clip trim handles, Reset Cuts. Audio stays in sync across a cut in the preview and the export.
- **Studio overlays.** Shortcut pills show at the right moment and never show plain typing. The camera stays in sync with the screen after a pause and after cuts, and the mirror matches what the bubble showed.
- **Motion blur.** Measured off screen on 12 Dec 2026 on an Apple silicon Mac: during a zoom with blur on, a frame takes about 11 ms in the 1080p preview and 14.5 ms at 4K, against 2 to 4 ms without blur. Check that preview playback feels smooth, also on an older Mac, and that blur at 100% looks natural rather than ghosted.
- **GIF and HEVC.** A Studio GIF export plays and loops in Safari and Slack. HEVC from the standard video editor plays in QuickTime. The hardware encoder itself was confirmed off screen on 12 Dec 2026: 4K H.264 and HEVC encode with the software fallback turned off.
- **Studio settings.** Changing a default affects the next Studio recording only. Turning off Smart Zooms gives a recording with no zooms.
- **Size fields.** The capture bar and recording options show pixels, and typing a size gives the matching area on Retina and non-Retina screens.
- **Animations.** Open and close of Quick Preview, the capture bar, history, pins, toasts, countdown, recording controls and options, scrolling capture and the camera bubble.
- **Annotate.** Responsiveness and the background shadow on a 5K screenshot. Save keeps the window open and shows the Saved toast, a second save after more edits updates the same file, and closing puts the edited capture back in Quick Preview.
- **Keystrokes.** The overlay shows in the video, both modes, typing runs together, the Accessibility prompt on first use, and nothing shows in password fields.
- **Hide notifications.** A banner that arrives mid-recording is left out of the video. Check whether desktop widgets disappear from recordings too, since the same part of macOS may draw them.
- **Setup guide.** Opens on a new install (a user account that hasn't allowed screen recording yet), each Allow button, the status refresh after allowing, and Turn Off for the macOS shortcuts.
- **File names.** A custom pattern in Settings is used by screenshots saved from Quick Preview and Annotate, recordings and GIFs.
- **Releases and updates.** Install the DMG on another Mac with Open Anyway. Then publish a newer version and check that Sparkle finds it, installs it, and keeps the screen recording permission. This needs the repository, or a separate releases repository, to be public.
