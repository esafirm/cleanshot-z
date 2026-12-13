# Studio Mode plan

Status: **all nine phases built** and covered by unit and render tests. Not yet checked on a live screen, see `BACKLOG.md`. Where the build differs from the plan, the section says so under "As built".

Studio Mode is the headline of CleanShot X 5.0 ("Introducing Studio Mode and a brand-new Video Editor"). It turns a plain screen recording into a polished video: Smart Zooms, a smooth cursor, motion blur, backgrounds, keystrokes and camera that can be changed after recording, cutting, and fast hardware export. This doc plans the Cleanshot Z version.

## Decisions

Agreed in the interview on 2026-12-11.

| Topic | Decision |
| --- | --- |
| Scope | All of it: Smart Zooms, smooth cursor, motion blur, backgrounds, advanced editing, cursor/keystroke/camera overlays after recording, hardware encoding, settings redesign. |
| Relation to recording | **Separate mode.** Record Video and Record GIF stay as they are. A third row, "Record in Studio Mode", records raw footage plus data, then shows Quick Access with Edit in Studio. |
| Smart Zooms | **Auto + editable.** Zooms are added on their own from clicks and typing. Each is a block on a zoom track that can be moved, resized, deleted or added by hand, with its own zoom level. |
| Keystrokes | **Shortcuts only.** Studio logs key presses with ⌘, ⌃ or ⌥, plus named keys (Return, Esc, Tab, arrows). Plain typed characters are never stored. |
| Projects | **Kept and re-editable.** A Studio recording is a project folder. Capture History reopens it in Studio. |
| After recording | **Quick Access first**, not the editor. Quick Access gets an Edit in Studio action. |
| GIF | **Studio exports GIF** as well as MP4. |
| Window recordings | **Supported in phase 1**, along with area and display recordings. |
| Project retention | **Separate limit**, "Keep Studio projects", independent of "Keep captures". |
| Settings redesign | **Studio page and Advanced page only.** Existing pages keep their look. |
| Delivery | This plan first, then phases below, one feature per commit. |

## What exists today

- `Recording.swift` records with `SCRecordingOutput`. `config.showsCursor` and `config.showMouseClicks` draw the cursor and clicks into the video. Pause ends a segment and `Recording.join` stitches segments without re-encoding.
- `Webcam.swift` shows the camera bubble as a window that is captured into display recordings on purpose.
- `Keystrokes.swift` shows a live keystroke overlay window, also captured into the video. It already parses key events into labels (`Keystroke`, `KeystrokeMode.shortcuts`) using a global `NSEvent` monitor, which needs Accessibility access.
- `VideoEditor.swift` trims start and end and exports through `Compressor.exportVideo` (H.264 via `AVAssetWriter`, no encoder spec, so hardware use is up to the system).
- `Annotate.swift` has `BackgroundStyle` (gradient, wallpaper, solid fills) for screenshots.
- Settings already follow the 5.0 sidebar look (`SettingsPage` in `SettingsView.swift`).

Everything drawn into the video today can't be changed later. That is the core gap.

## How it works

```
Record in Studio Mode
  ├─ screen.mp4      raw screen, no cursor, no clicks, 60 fps, system audio + mic
  ├─ camera.mov      camera on its own, bubble window left out of the capture
  └─ events.json     cursor samples, clicks, shortcut keys, typing activity, cursor images
                          │
                          ▼
                    project.json   the edits: cuts, zooms, cursor, background, overlays, export
                          │
                          ▼
            StudioTimeline (pure)  per output frame: source time, viewport, cursor position, overlays
                          │
                          ▼
       StudioCompositor (Core Image on Metal, AVVideoCompositing)
           ├─ preview: AVPlayerItem.videoComposition, so playback shows the edits live
           └─ export:  AVAssetReaderVideoCompositionOutput → AVAssetWriter, hardware H.264/HEVC
```

Preview and export share one compositor, so what plays in the editor is what gets exported.

## Recording

New `StudioRecording`, next to `Recording`. It reuses the segment and pause logic, so the shared parts of `Recording` move into a helper instead of being copied.

- **Screen.** Same `SCRecordingOutput` path with `showsCursor = false`, `showMouseClicks = false`, 60 fps (30 today). The 3840px cap stays.
- **Clock.** `SCRecordingOutput` doesn't expose frame times. Each segment also adds a `.screen` `SCStreamOutput` that only reads the first sample's presentation time (host clock). Events are stamped with the host clock, so event time in the joined file = previous segments' file durations + (event time − segment's first frame time). Events during a pause are dropped.
- **Cursor.** Sample `NSEvent.mouseLocation` at 120 Hz while recording, stored in points relative to the captured area (top-left origin) with the display scale. For window recordings, the window frame is sampled at the same rate so the cursor can be mapped into the window.
- **Cursor shape.** Read `NSCursor.currentSystem` on each sample. Store each new image once (PNG + hotspot, keyed by hash) and log changes. Falls back to the arrow if the system cursor can't be read.
- **Clicks.** Global monitor for left and right mouse down and up, with position and time.
- **Keys.** Same global key monitor as `KeystrokeOverlay` (Accessibility). Keys that pass `Keystroke(…, mode: .shortcuts)` are logged with their label. Other key presses log only a timestamp, no character, so Smart Zooms can find typing.
- **Camera.** The bubble keeps showing so the presenter sees themselves, but its window is left out of the `SCContentFilter`. An `AVCaptureMovieFileOutput` on the bubble's session writes `camera.mov`. It pauses and resumes with the screen. Its start offset against the screen is logged.
- **Keystroke overlay window.** Not shown in Studio. Keys are drawn at export.
- **Entry point.** A third row under the recording options, "Record in Studio Mode" (⌘↩), as in `docs/design-reference/img/screen-recording.png`. A shortcut for it goes in Shortcuts, plus `cleanshotz://record-studio`. When the Studio shortcut opens the selection, Return records in Studio and ⌘↩ records a plain video.
- **After recording.** Shows Quick Access like other recordings, with an **Edit in Studio** action. Copy, Save and drag render the video first with the project defaults (background, auto zooms, cursor), so a Studio recording can be shared without opening the editor.

## Project format

`~/Library/Application Support/Cleanshot Z/Studio/<uuid>.cszstudio/`, a folder:

| File | Content |
| --- | --- |
| `screen.mp4` | Joined raw screen with audio. |
| `camera.mov` | Camera, if it was on. |
| `events.json` | Versioned log: `cursor[]` (t, x, y), `cursorShapes[]` (t, id), `cursorImages{}`, `clicks[]`, `keys[]` (t, label), `typing[]` (t), `windowFrames[]`, `cameraOffset`, `width`, `height`, `scale`. Times are seconds in `screen.mp4`. |
| `cursors/` | Cursor images by hash. |
| `project.json` | Versioned `StudioProject`, saved shortly after each change. |
| `thumbnail.png` | For history. |

Exports go to the export folder like other recordings. `HistoryEntry.Kind` gets `.studio`, pointing at the project. Restore opens Studio. Deleting the entry deletes the project, not the exported files.

**Retention.** Projects have their own limit, separate from "Keep captures":

- **Settings → General → Keep Studio projects**, under Keep captures: 1 day, 1 week (default), 1 month or Forever. The row shows the space projects use, with a Clear… button.
- Age counts from the last edit, so a project still being worked on isn't removed.
- Pruning runs at launch and when the setting changes, like history today. It deletes the project folder and its history entry. Exported files stay where they were saved.
- "Keep captures" no longer touches `.studio` entries, and turning history Off doesn't remove projects. They still show in Capture History, filtered under Recordings.
- A project open in the editor is never pruned.

## Edit model

`StudioProject` is a `Codable` value type. Undo and redo keep snapshots of it, which is simple and fits the sizes involved.

```
clips:      [SourceRange]        kept parts of screen.mp4, in order (trim and cuts)
zooms:      [ZoomBlock]          start, end (source time), scale, follow cursor or stay still, auto or manual
cursor:     size, smoothing, hide when idle, click effect (style, color, size), visible
motionBlur: amount (0 = off)
background: fill (BackgroundStyle.Fill), padding, corner radius, shadow, aspect (auto, 16:9, 1:1, 9:16, 4:3, 5:4)
keystrokes: visible, position, size, dark or light
camera:     visible, shape, size, corner, mirrored
export:     format (MP4, GIF), codec (H.264, HEVC), resolution, fps, quality
```

New projects take their defaults from Studio settings.

`StudioTimeline` turns a project plus events into what each output frame needs. It's pure and unit tested:

- **Time map.** Output time ↔ source time across clips. Zooms live in source time, so a cut moves the blocks after it with no extra bookkeeping, and a block inside a cut part simply never shows.
- **Cursor path.** Resample at output fps, then smooth (below). Clicks pin the path so a click lands where it really happened.
- **Viewport.** Per frame crop rect of the screen (below).
- **Overlays.** Visible key labels with fade, click effects with their animation phase.

## Features

### Backgrounds

The screen sits on a canvas with padding, rounded corners and a shadow over a gradient, wallpaper or solid fill. Reuse `BackgroundStyle.Fill` and its colors. Draw the fill once per project change and cache it, since it doesn't change per frame. The aspect presets set the canvas size. The screen is fitted inside the padding. For 9:16 from a wide screen the screen is small until a zoom fills the frame, which is the point of zooms in vertical video.

### Smooth cursor

The cursor is drawn from the log, not the video, so its size, click effect and smoothness can change. Smoothing uses a critically damped spring on the resampled path, with stiffness from the Smoothing slider. Near clicks the spring is pulled back to the real position so clicks stay accurate. Hide when idle fades the cursor after 2s without movement. The cursor scales with the zoom so it stays the right size relative to the screen content.

### Smart Zooms

- **Auto.** Clicks within 2.5s and 300pt of each other form a cluster. A cluster gives a block from 0.5s before the first click to 1.5s after the last, at 2x. Typing bursts (5+ key presses within 2s) give a block centered on the cursor. Overlapping blocks merge, and blocks shorter than 1.5s grow to 1.5s. Generated once when the project is made and kept as editable blocks. Regenerate is a menu action that replaces only auto blocks.
- **Edit.** A zoom track under the video track. Drag to move, drag edges to resize, Delete to remove, double-click empty space to add at the playhead. The inspector sets scale (1.25x to 4x) and follow cursor or fixed point (drag the point on the preview).
- **Motion.** Ease in and out over 0.6s. While zoomed, the viewport follows the smoothed cursor with a dead zone (the middle 50% of the view), and its center moves along a spring so panning is smooth. The viewport is always clamped inside the screen.

As built: typing bursts are 5 or more presses with gaps of at most 1s, giving a block from 0.5s before to 1s after. Blocks within 0.3s of each other merge, and the shortest block is 1s. The ease happens inside the block, not before it. "Follow cursor" or "Stay still" replaces the dragged fixed point. The default level and whether Smart Zooms are added at all come from Settings → Studio.

### Motion blur

When the viewport or cursor moves between frames, render that layer at 4 to 8 sub-frame times across a shutter angle and average them. Frames with no movement cost nothing extra. The Amount slider sets the shutter angle. The cursor alone can use cheap smears (drawing it at sub-frame positions with lower alpha) if full accumulation is too slow.

As built: the whole composed frame (screen, backdrop and cursor) is averaged, since the zoom moves all of them together. The shutter is open for up to 1/30s at full amount, and the frame gets one moment per 4 canvas pixels of travel of the screen corners or the cursor, 2 to 12 moments. Overlays (keys, camera) are drawn after, so they stay sharp. Default amount is 50%, set in the Zoom tab.

### Advanced editing

The video track shows the filmstrip with clips. Split at playhead (S, or ⌘B), select a clip, Delete removes it. Trim handles on each end of each clip. Undo and redo with ⌘Z and ⇧⌘Z. Cuts are not applied to the files. They only change `clips`, so every edit can be undone or reopened later. Speed changes are out of scope.

### Overlays after recording

- **Cursor.** Size, visible, click effect (outline or filled, color, size, animation), as in CleanShot's click settings.
- **Keystrokes.** Labels from the log in a pill near the bottom, using `KeystrokeView`'s look. Position, size, dark or light.
- **Camera.** Drawn from `camera.mov` in sync. Shape (circle, rounded square, rectangle), size, corner or a dragged point, visible. Hiding the camera for parts of the video is not planned for v1.

As built: the camera sits in one of the four corners, with a Mirror toggle. Dragging it to a free point is left out. Its shape and size start out matching the bubble seen while recording.

### Export and hardware encoding

- `StudioExporter`: `AVMutableComposition` of the kept clips (screen, audio, camera tracks) → `AVAssetReaderVideoCompositionOutput` with the compositor → `AVAssetWriter`.
- Encoder spec `kVTVideoEncoderSpecification_RequireHardwareAcceleratedVideoEncoder`, falling back to software if the writer refuses it.
- H.264 or HEVC, resolution (original, 4K, 1080p, 720p), 30 or 60 fps, quality (high, medium, low as bitrate per pixel). GIF goes through the existing `GIF.swift` path from the rendered frames.
- `Compressor.exportVideo` gets the same hardware spec and an HEVC option, so the standard editor speeds up too.
- Progress shows in the editor and export can be cancelled.

As built: a Studio GIF renders a 720p, 30 fps MP4 to a temporary file first, then `GIFEncoder` turns it into a 15 fps GIF up to 1000 pixels wide. The standard video editor offers MP4, HEVC and GIF in one picker. A new recording always renders to MP4 for Quick Access, even when the project exports GIF by default.

### Settings redesign

Settings already match the 5.0 sidebar style. The remaining work:

- A **Studio** page with project defaults: background, padding, cursor size and smoothing, auto zoom on or off and default scale, motion blur, keystrokes, camera, export preset.
- Bring the page list closer to 5.0: **Advanced** page for rarely used options, About pinned at the bottom of the sidebar. Cloud stays out (see `BACKLOG.md`).

As built: Settings → Studio holds the defaults above plus "Keep Studio projects", moved from General. Advanced holds the compression default, video details, a link to the projects folder, and About at the bottom of the page rather than the sidebar.

## Editor window

`StudioEditorWindow`, separate from `VideoEditorWindow`, which stays for standard recordings.

- **Center.** Preview of the composed frame. Click to play or pause. Drag the camera or a fixed zoom point here.
- **Right.** Inspector with tabs: Background, Cursor, Zoom, Camera, Keystrokes. Selecting a zoom block shows its settings.
- **Bottom.** Transport (play, time, split), then tracks: video clips with filmstrip, zooms. Click markers on the video track help place zooms.
- **Toolbar.** Undo, redo, aspect preset, Export with a preset popover.

## Phases

Each phase builds and passes `swift test`. One commit per feature. Live checks are collected in `BACKLOG.md`.

1. **Studio capture.** Recording options row, `StudioRecording` for area, display and window recordings (raw screen, event log, camera file, clock sync), project folder, history `.studio` kind, the "Keep Studio projects" limit and its picker, Quick Access with Edit in Studio, and a bare Studio window that plays `screen.mp4`.
2. **Renderer, editor shell and export.** `StudioTimeline` time map, `StudioCompositor`, backgrounds, cursor from the log with size and click effects, trim, inspector, autosave, undo, `StudioExporter` with hardware H.264/HEVC. First version worth using.
   Built with an inspector for Background and Cursor, the aspect preset in the title bar, and trim on a filmstrip of the raw recording (source time, which phase 5 kept). A new recording renders with the defaults into the capture folder before Quick Access shows, so Play, Copy, Show in Finder and drag use the rendered video. An export from the editor takes the place of that card in Quick Access. Hide when idle moves to phase 3 with smoothing.
3. **Smooth cursor.**
4. **Smart Zooms.** Auto generation, zoom track, viewport.
5. **Advanced editing.** Split and delete clips, zooms follow cuts.
   Built on the source timeline: the tracks always show the whole recording, with cut parts dimmed, so nothing rescales while you drag. Each clip has its own trim handles.
6. **Keystroke and camera overlays.**
7. **Motion blur.**
8. **Hardware encoding in the standard editor**, and GIF export from Studio.
9. **Settings.** Studio defaults page, Advanced page.

## Tests

- Unit: time map across pause segments and cuts, auto zoom clustering, cursor smoothing (pinned at clicks, no overshoot past the screen), viewport clamping and easing, canvas layout per aspect preset, project and event log round trips and version handling.
- Render: build a short synthetic video in the test, render frames through the compositor without a window, and check pixels (background color in the padding, cursor at a known spot, zoomed content).
- Export: synthetic project through `StudioExporter`, check duration, size, fps and codec.
- Live checks go into `BACKLOG.md` under "Not verified on a live screen".

## Risks

- **Clock sync.** If the first frame time is off, the cursor lags the screen. The render test should include a click on a known frame.
- **`NSCursor.currentSystem`.** Not reliable for every app's custom cursors. Fallback is the arrow.
- **Performance.** 4K at 60 fps with motion blur through Core Image. Keep the compositor on Metal, cache the background, and only accumulate moving layers. Preview can drop to half resolution while playing.
- **Disk.** Raw 60 fps footage is large and projects are kept. The separate "Keep Studio projects" limit covers them, and Settings shows how much space they use.
- **Permissions.** Accessibility for keys, camera, microphone and screen recording as today. Studio works without Accessibility, just without keys and typing zooms.
