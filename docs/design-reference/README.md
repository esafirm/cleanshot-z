# Design reference: CleanShot X 4.8.x

Cleanshot Z takes its look and interaction model from CleanShot X 4.8.x, the line that got the "sleek new interface for macOS Tahoe" in 4.8.5 (2 Dec 2025). Use this as the bar for layout, materials and behavior. Don't copy CleanShot's name, icon or artwork.

Screenshots live in `img/` (git-ignored, run `./fetch.sh` to download them). They come from cleanshot.com today, so a few show 5.x features (noted below). Ignore those parts.

## Shared visual language

- **Material.** Dark, translucent HUD panels (`.hudWindow` / `.ultraThinMaterial` look), a thin light hairline border, soft shadow. Same panel style for every on-screen control.
- **Shape.** Large continuous corner radius on panels (~20pt on a 60pt-tall bar). Inner controls are smaller rounded rects (~8pt). Pills for buttons in the overlay.
- **Grouping.** Related controls share one panel. Separate panels sit side by side with a small gap rather than one long bar. Thin vertical dividers split groups inside a panel.
- **Buttons.** Icon above label for mode buttons. Icon-only for toggles. Hover state is a lighter rounded rect behind the button, no border.
- **Type.** SF Pro, white on dark. Numbers (dimensions, timer) in a larger weight. Shortcut hints right-aligned in secondary color (`⌥↩`, `↩`).
- **Accent.** System blue for selection (history item ring, Restore button, filter chip). Red only for recording state.
- **Settings.** Standard macOS Tahoe inset-grouped form, light or dark per system.

## Components

### All-In-One capture bar — `img/all-in-one.png`
Our equivalent: `PickerView` (⌘⇧5).

- Floating bar centered on screen. Two panels side by side.
- Left panel: `Area · Fullscreen · Window · Scrolling · Timer | OCR | Recording`. Each is an SF Symbol over a label. Dividers before OCR and Recording.
- Right panel: width and height fields (`608 × 455`) in darker rounded wells, then a divider and a crop/aspect-ratio button with a chevron menu.
- Hovered item gets a light rounded-rect highlight.
- Remembers the last area. Keyboard shortcuts for every mode (4.8 added All-In-One mode shortcuts).

### Recording options — `img/screen-recording.png`
Shows up after picking the recording area. Stacked panels, all the same width:

1. Settings panel, a 2-row grid. Row 1: options icon, `1920 × 786` fields, resize icon, crop. Row 2: icon toggles for microphone, system audio, camera, show clicks, show keystrokes.
2. Action list: `Record GIF  ⌥↩` and `Record Video  ↩`, divided rows with icon, label and right-aligned shortcut.
3. *(5.0, skip)* "Record in Studio Mode".

### Recording controls and camera — `img/camera.png`
- Compact black pill at the bottom center of the recorded area: red stop icon + `1:24` timer in red, then pause, restart, delete. Dividers between segments.
- Webcam bubble: circle with white border and shadow, bottom right, draggable. Square or rectangle shapes, click for fullscreen.
- Not captured in the recording. Optional countdown before start. Menu bar shows elapsed time.

### Area selection — `img/crosshair.png`, `img/magnifier.png`
- Full-screen thin crosshair lines through the pointer, with `x` and `y` printed small next to it.
- Magnifier: rounded-square loupe offset down-right of the pointer, pixelated zoom with a center-pixel grid.
- Hold ⌘ for crosshair, Space to move the selection, arrow keys to nudge, Shift for aspect lock, Option to resize from center. Freeze Screen option.

### Quick Access Overlay — `img/quick_actions.png`, `img/drag_and_drop.png`
Our equivalent: `PreviewView`.

- Card in a screen corner (bottom left by default), showing the capture thumbnail with rounded corners.
- On hover: dim the image, show `Copy` and `Save` pills centered. Small round icon buttons in the corners: pin (top left), close (top right), annotate (bottom left), upload (bottom right).
- Drag the card to drop the file into any app.
- Right-click menu: Open Annotation Tool…, Pin to the Screen, Rotate Left | Upload, Quick Look | Show in Finder, Open With ›, Open in Mail… | Temporarily Hide, Close.
- Shortcuts while focused: ⌘C copy, ⌘S save, ⌘W close, ⌘E annotate. Hold ⌥ while copying to keep it open. Two-finger swipe to dismiss, slide down to hide temporarily. Several captures stack, newest marked.

### Annotation style — `img/markup.png`
Our equivalent: `AnnotateView` drawing.

- Bold, saturated strokes (pink-red here) with rounded caps. Arrows taper from a thin tail to a wide, sharp head.
- Text annotations are heavy sans-serif in the stroke color, no box behind them.
- A straight line through text works as a strike-through.

### Annotate color picker — `img/color-picker.png`
- Left column: 10 preset swatches (black, red, orange, yellow, green, teal, blue, purple, pink, white) next to a column of dashed empty slots for saved colors. Color wheel and back button at the bottom.
- Right: saturation/brightness square, hue slider, alpha slider over a checkerboard, current color circle, hex field with eyedropper, R G B Alpha fields, and a blue `+ Add to My Colors` button.

### Capture History — `img/history.png`
- Full-width dark band across the screen.
- Filter chips on top: `All · Screenshots · Videos · GIFs`. Selected chip is blue.
- Horizontal carousel of large rounded thumbnails. The selected one has a blue ring and a blue `↩ Restore` button under it.

### Settings — `img/settings1-3.png`
The site shows the 5.0 redesign, which is close to what we want on Tahoe anyway.

- Sidebar with colored rounded-square icons: General, Shortcuts, Quick Access, Wallpaper, Screenshots, Screen Recording, Annotate, Cloud, Advanced. About pinned at the bottom.
- General: grouped sections (App, Capture, Sounds, Export, After Capture). The After Capture section is a table with Screenshot and Recording checkbox columns.
- Shortcuts: search field top right, grouped lists with a `Record shortcut` well on the right of each row.

## Sources

- Changelog: https://cleanshot.com/changelog
- Features: https://cleanshot.com/features
- 4.8 launch post: https://x.com/CleanShot/status/1927383100247396569
- 4.8 update video: https://www.youtube.com/watch?v=o5ypDElAMto
