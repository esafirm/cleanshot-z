# Backlog

Work that was found but not done yet. Remove an item when it lands.

## Needs a decision

- **Old Framemark name.** The bundle ID is still `com.framemark.capture` (`Info.plist`) and the hotkey signature is `FrmK` (`Shortcuts.swift`). Renaming the bundle ID resets the screen recording, camera and microphone permissions for everyone who already granted them.
- **Upload to Cloud.** CleanShot's upload action and the upload corner button are left out because there is no cloud backend. Quick Look takes that corner for now.
- **History storage.** History keeps a full copy of every video. That is a cheap clone on the same APFS volume but uses real space when the export folder is on another drive. Consider thumbnails plus a link for videos, or a size cap.

## Refactors

- **Panel setup.** `AppController.makePanel` is re-implemented in `ScrollingCapture.start`, `HistoryOverlay`, `Selection.show`, `CameraBubble` and `PinWindow`. Move it to one shared factory.
- **Save and copy logic.** "File URL plus image data" pasteboard writing is repeated in `runAfterCapture` and `usePreview`. "Write to the export folder if not saved yet" appears in `runAfterCapture`, `showCurrentInFinder` and the pin's save. `AnnotateWindow.finish` has its own clipboard copy.
- **Permission and error alerts.** `cameraAllowed` and `microphoneAllowed` build the same "Open System Settings" alert. Error alerts are built separately in `showError`, `AnnotateWindow.fail` and the video editor.
- **Edge dragging.** `SelectionView.Edges` (Selection.swift) and `AnnotationCanvas.CropEdges` (Annotate.swift) do the same edge hit-testing and resizing.
- **Option lists.** The self-timer delays `[3, 5, 10]` appear five times and the aspect list twice. `selectionAspect` and `settingsPage` are plain strings while `SettingsPage` is private to Views.swift.
- **Shared constants.**
  - HUD fills (0.08 and 0.12 white), divider opacities (0.1 to 0.13), hover opacities (0.07 to 0.09) and corner radii (20 to 28) vary between panels.
  - SwiftUI animation timings are hard-coded per view. Window fades already go through `Motion`.
  - The 0.35 half-resolution bitrate factor is in both Compression.swift and VideoEditor.swift.
  - `recordRed` and the annotation palette red differ slightly.
- **Size wells.** `SizeWell` (66×36) in the picker and the well in `RecordingOptionsView` (64×34) are styled the same with different sizes. Also, the wells show points while the selection badge shows pixels.
- **Access control.** `DragHandleView`, `HistoryView.bandHeight` and `AnnotationDocument.pixelated`/`blurred` are wider than needed. `PreviewItem` lives in AppController.swift but `CaptureHistory` uses it too.

## UI polish

- The countdown, recording controls, recording options, scrolling controls and camera bubble still appear without a fade.
- Quick Preview resizing uses the system `setFrame(animate:)` duration instead of `Motion`.
- The live background and spotlight preview in Annotate redraws the full image, which may be slow on very large screenshots.

## Not verified on a live screen

These only had off-screen renders or unit tests. Check them by hand:

- Recording pause and the joining of segments, camera bubble, scrolling capture, in-app OCR, hiding desktop icons.
- Quick Look, Open With and Open in Mail, auto-close, the eyedropper.
- Pinned screenshot drag, zoom and right-click menu.
- Restoring videos from history, after-capture actions.
- The new open and close animations for Quick Preview, the capture bar, history, pins and toasts.
