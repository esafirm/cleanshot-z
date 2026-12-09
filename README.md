# Cleanshot Z

<img src="assets/AppIcon.png" alt="Cleanshot Z app icon" width="112">

Cleanshot Z is a macOS menu bar app for screenshots and screen recordings. Capture an area, a window, or a display, then use the bottom-left Quick Preview to copy or save screenshots and play recordings.

## Build and run

Use macOS 15 or later and Xcode 16 or later. Build and launch the app from the repository root.

```sh
./build-app.sh
open ".build/Cleanshot Z.app"
```

Click the viewfinder in the menu bar to start. On first capture, enable Cleanshot Z under **System Settings → Privacy & Security → Screen & System Audio Recording**. Reopen the app if macOS asks.

## Shortcuts

| Action | Default |
| --- | --- |
| Capture full screen under the pointer | ⌘⇧3 |
| Capture area | ⌘⇧4 |
| Open capture picker | ⌘⇧5 |
| Open recording picker or stop recording | ⌘⇧2 |
| Copy screenshot from Quick Preview | ⌘C |
| Save screenshot from Quick Preview | ⌘S |
| Hide Quick Preview | ⌘W |

Open **Cleanshot Z → Settings** to change, clear, or reset shortcuts, set the capture folder, or enable system audio for recordings. If a shortcut conflicts with a macOS binding, turn off the matching entry under **System Settings → Keyboard → Keyboard Shortcuts → Screenshots**, then click **Retry Shortcuts** in Cleanshot Z.

## Capture and preview

- In the capture picker, press **S** for Screenshot or **R** for Recording, then **1** for Area, **2** for Window, or **3** for Display.
- Area and window screenshots use the macOS screen selector. Press Space to switch between area and window selection, Esc to cancel, or hold Control when you release the drag or click a window to copy it directly.
- Click Quick Preview to focus it or assign a global **Show Quick Preview** shortcut. Use the arrow keys to move between captures. Press Esc or click the close button to hide the panel. Drag a screenshot into another app to share a PNG, or hold Option while copying to keep the preview open.
- While recording, the menu bar shows elapsed time. Open it to stop, or press the recording shortcut again. Cleanshot Z saves recordings as H.264 MP4 files in the capture folder, which defaults to Desktop. Click a recording's thumbnail to play it in the built-in player.

## Development

The app uses SwiftUI and AppKit for its interface, ScreenCaptureKit for display capture and recording, and AVKit for playback. Run the tests with `swift test`.

The build script reuses the local signing identity when its keychain is present in `~/Library/Application Support/Cleanshot Z/Signing`. Builds on a Mac without that keychain are ad hoc signed, so macOS may ask for screen recording permission after an update.
