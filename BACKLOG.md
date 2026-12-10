# Backlog

Work that was found but not done yet. Remove an item when it lands.

## Decided

- **Upload to Cloud is not planned for now.** There is no cloud backend. Quick Look takes the upload corner in Quick Preview, and the Upload row in Settings stays out.

## Open

- **Selection overlay panel.** `Selection.show` still sets up its full-screen panels by hand instead of `CapturePanel.overlay`. It is the one panel that keeps `hidesOnDeactivate` on, and changing that needs a live test of the capture flow.

## Not verified on a live screen

These only had off-screen renders or unit tests. Check them by hand:

- **Bundle ID rename.** macOS asks for screen recording, camera and microphone again, and settings from the Framemark build carry over.
- **Recording.** Pause and the joining of segments, camera bubble, scrolling capture, in-app OCR, hiding desktop icons.
- **Quick Preview.** Quick Look, Open With and Open in Mail, auto-close, the eyedropper.
- **Pinned screenshots.** Drag, zoom and the right-click menu.
- **History.** Restoring videos, including a recording saved to another drive, which is linked instead of copied. Also the after-capture actions.
- **Size fields.** The capture bar and recording options show pixels, and typing a size gives the matching area on Retina and non-Retina screens.
- **Animations.** Open and close of Quick Preview, the capture bar, history, pins, toasts, countdown, recording controls and options, scrolling capture and the camera bubble.
- **Annotate.** Responsiveness and the background shadow on a 5K screenshot.
