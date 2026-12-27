# Cleanshot Z

<img src="assets/AppIcon.png" alt="Cleanshot Z app icon" width="112">

Cleanshot Z is a macOS menu bar app for screenshots and screen recordings. Capture an area, a window, or a display, then copy, save, annotate, pin or restore it from Quick Preview and Capture History. Its interface follows CleanShot X.

## Install

The download page is [cleanshotz.menolakngantor.fyi](https://cleanshotz.menolakngantor.fyi/).

With Homebrew:

```sh
brew install --cask esafirm/tap/cleanshot-z
```

Newer Homebrew asks you to trust the tap first. Run `brew trust --cask esafirm/tap/cleanshot-z` and install again.

Or download the DMG from the latest release on GitHub and drag Cleanshot Z to Applications.

The app isn't notarized, so the first time you open it, go to **System Settings → Privacy & Security** and click **Open Anyway**. After that it updates itself. Choose **Check for Updates…** from the menu bar to check now. See [docs/releasing.md](docs/releasing.md) for how releases are made.

## Build and run

Use macOS 15 or later and Xcode 16 or later. Build and launch the app from the repository root.

```sh
./build-app.sh
open ".build/Cleanshot Z.app"
```

To install your build on this Mac, run `./install.sh`. It builds the app, quits the installed copy, replaces `/Applications/Cleanshot Z.app` and opens it. Your permissions carry over when the build is signed with the local certificate in [docs/releasing.md](docs/releasing.md). Set `CLEANSHOTZ_INSTALL_DIR` to install somewhere else.

### Scripts and code style

| Script | What it does |
|---|---|
| `./build-app.sh` | Builds and signs `.build/Cleanshot Z.app`. |
| `./install.sh` | Builds the app and installs it in `/Applications`, replacing the installed copy. |
| `./format.sh` | Formats the code with SwiftFormat and applies SwiftLint's fixes. Run it before committing. |
| `./lint.sh` | Checks formatting and lint rules without changing files, and fails on any finding. CI runs it on every push. `./lint.sh --analyze` also finds unused code and imports from a full build, which takes a few minutes. |
| `./release.sh` | Builds and publishes a release. See [docs/releasing.md](docs/releasing.md). |

Install the tools with `brew install swiftformat swiftlint`. The style lives in `.swiftformat`, `.swiftlint.yml` and `.editorconfig`: 4 spaces, LF line endings and 160 columns. SwiftFormat owns the layout and SwiftLint checks best practices. A rule that doesn't fit one spot is turned off on that line with a comment saying why.

Click the Z in the menu bar to start. On a new install, a setup guide walks through the permissions the app uses and the macOS screenshot shortcuts that share its keys. Open it again from **Settings → Advanced → Show Setup Guide**. The app starts at login by default. Turn this off under **Settings → General → Start at login**. On first capture, enable Cleanshot Z under **System Settings → Privacy & Security → Screen & System Audio Recording**. Reopen the app if macOS asks.

## Shortcuts

| Action | Default |
| --- | --- |
| Capture full screen under the pointer | ⌘⇧3 |
| Capture area | ⌘⇧4 |
| Open the All-In-One capture bar | ⌘⇧5 |
| Record screen, or stop recording | ⌘⇧2 |
| Copy screenshot from Quick Preview | ⌘C |
| Save screenshot from Quick Preview | ⌘S |
| Annotate or edit from Quick Preview | ⌘E |
| Hide Quick Preview | ⌘W |

Capture Window, Capture Previous Area, Scrolling Capture, Capture Text, Show Quick Preview and Capture History have no default and can be set in **Settings → Shortcuts**. If a shortcut conflicts with a macOS binding, turn off the matching entry under **System Settings → Keyboard → Keyboard Shortcuts → Screenshots**, then click **Retry Shortcuts** in Cleanshot Z.

## Capture

- The All-In-One bar has Area (A), Fullscreen (F), Window (W), Scrolling (S), Timer (T), OCR (O) and Recording (R). The size wells and aspect menu on the right set a ratio or fixed size for the next selection, and hold **Capture Previous Area**.
- Area selection shows the size of the selection, and a magnifier when **Settings → Screenshots → Show magnifier** is on. Arrow keys move the pointer by one point, or ten with Shift. Hold Shift to lock the shape, Option to draw from the center, and Space to move the selection. Press Space before dragging to pick a window instead. Hold Control when you release to copy the capture directly.
- **Settings → Screenshots** turns on the self-timer, freezes the screen while you select, or hides desktop icons while capturing.
- Capture Text (OCR) copies the text in the selected area. Scrolling Capture stitches an area into one tall image while you scroll. Click Done to finish.

## Recording

- Pick an area, or click without dragging for the whole screen, then adjust it and choose **Record Video** (Return) or **Record GIF** (Option-Return). The options panel toggles the microphone, system audio, camera, click highlights and the cursor, and sets a countdown.
- While an area or a window records, the rest of the screen is dimmed and the recorded part is outlined. The guide follows a recorded window as it moves and stays out of the video. The recording controls pause, resume, restart and delete a recording. Stop from the controls, the menu bar or the recording shortcut. Recordings are saved as H.264 MP4 or GIF files in the export folder, which defaults to Desktop.
- The camera bubble can be dragged anywhere. Right-click it to change its shape or size.
- **Record in Studio Mode** (Command-Return in the recording options, or its own shortcut) records the raw screen at 60 fps without the cursor, the camera to a separate file, and the cursor, clicks and shortcut keys as data. Plain typing is stored as times only, never as characters. Each Studio recording is kept as a project that History reopens. Projects follow their own limit in **Settings → Studio → Keep Studio projects**, one week by default. When it stops, the recording is rendered with Smart Zooms, a background and a smooth cursor, then shown in Quick Access. **Edit in Studio** opens the editor: change the backdrop, padding, corners, shadow and shape of the video, the cursor size, smoothing and click effect, hide the cursor when idle, move, resize, add or remove zooms, split and cut clips, set motion blur, and show the camera and shortcut keys the way you like. Edits save on their own and undo with Command-Z. **Export** writes an H.264 or HEVC MP4 on the hardware encoder, or a looping GIF. New projects start with the defaults in **Settings → Studio**. See [docs/studio-mode.md](docs/studio-mode.md).
- **Show keystrokes** (in the recording options or **Settings → Screen Recording**) shows the keys you press at the bottom of the recording, either every key or only shortcuts with ⌘, ⌃ or ⌥. It needs Accessibility access. **Hide notifications** leaves notification banners out of recordings. It's on by default and doesn't turn on Do Not Disturb. Neither applies when you record a single window.

## Quick Preview, Annotate and history

- New captures appear in the Quick Access overlay. Captures stack in the corner as same-size cards, newest at the bottom, and ↑ ↓ move between them. Fold the stack into a tab on the bottom screen edge with the chevron at the top of a hovered card, **Fold to Screen Edge** in the right-click menu, ↓ on the newest card, or by sliding it down with two fingers or the scroll wheel. Click the tab, slide up on it or press ↑ to bring the stack back. Swipe a card toward the screen edge to close it. Hover a card for Copy and Save, close (top left), pin (top right), annotate (bottom left) and Quick Look (bottom right). A capture already saved to a file shows Show in Finder in place of Save, and a trash button next to pin. Copy, Save and Move to Trash close the card, and Show in Finder keeps it. Right-click for Pin to the Screen, Rotate Left, Show in Finder, Open With, Open in Mail and Move to Trash. Drag a capture into another app to share it. The card closes once the app takes it, unless you hold Option. Dragging from Annotate closes Annotate the same way.
- New files are named from the pattern in **Settings → General → File name**, by default `{type} {date} at {time}`, such as `Screenshot 2026-12-11 at 14.05.09.png`. The other tokens are {year}, {month}, {day}, {hour}, {minute} and {second}. A taken name gets a number.
- **Settings → General → After Capture** chooses what happens after each screenshot or recording: show the overlay, copy, save, annotate, pin or open the video editor. **Settings → Quick Access** sets the overlay's side and an auto-close delay.
- Pinned screenshots float above other windows. Pinning from Quick Preview keeps the capture there too. Drag to move, pinch to zoom (Command-scroll with a mouse), slide up or down to change the opacity, double-click to annotate and right-click for more.
- Annotate has arrows, shapes, lines, a pen, text, counters, a highlighter, pixelate, blur, spotlight and crop, a color picker with saved colors, and a background tool with gradient, wallpaper or solid backdrops. **Save** (⌘S) keeps the window open, so you can go on editing. Saving again updates the same file, unless that file was changed or moved in the meantime. **Copy** closes the window. The video editor trims recordings, exports MP4 or GIF and compresses them.
- Capture History keeps a copy of every capture. Recordings saved on another drive are linked instead of copied, so restoring one needs the original file. Open it from the menu bar (⌘Z while the menu is open), filter by type (Tab cycles the filters), and press Return to restore a capture to Quick Preview or Delete to remove it. Captures are kept for 30 days by default. Change that or turn history off in **Settings → General**.

## Links and startup

Open a `cleanshotz://` link to run a capture from Raycast, Alfred, Shortcuts or a script. The link starts Cleanshot Z if it isn't running. For example, `open cleanshotz://capture-area`.

| Link | Action |
| --- | --- |
| `cleanshotz://capture-area` | Capture area |
| `cleanshotz://capture-fullscreen` | Capture full screen |
| `cleanshotz://capture-window` | Capture window |
| `cleanshotz://capture-previous-area` | Capture previous area |
| `cleanshotz://all-in-one` | Open the All-In-One capture bar |
| `cleanshotz://record-screen` | Record screen, or stop recording |
| `cleanshotz://record-studio` | Record in Studio Mode, or stop recording |
| `cleanshotz://scrolling-capture` | Scrolling Capture |
| `cleanshotz://capture-text` | Capture Text (OCR) |
| `cleanshotz://show-quick-preview` | Show Quick Preview |
| `cleanshotz://open-history` | Capture History |

Cleanshot Z starts at login by default. If it crashes or is force quit, it opens again, unless that happens in its first 10 seconds. Quitting from the menu bar keeps it closed.

## Development

The app uses SwiftUI and AppKit for its interface, ScreenCaptureKit for display capture and recording, AVKit for playback and editing, and Vision for text recognition. Run the tests with `swift test`. CI runs them on every push to `main` and every pull request. Updates use [Sparkle](https://sparkle-project.org).

The build script reuses the local signing identity when its keychain is present in `~/Library/Application Support/Cleanshot Z/Signing`. Builds on a Mac without that keychain are ad hoc signed, so macOS may ask for screen recording permission after an update. The bundle ID changed from `com.framemark.capture` to `com.nolambda.cleanshotz`, so builds from before that change need the screen recording, camera and microphone permissions granted again. Settings carry over.
