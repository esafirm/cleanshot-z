# Cleanshot Z

Cleanshot Z is a native macOS menu bar app for screenshots and screen recordings. It requires macOS 15 or later. The app uses SwiftUI, AppKit, and ScreenCaptureKit.

## Run

Open `.build/Cleanshot Z.app` or build it locally with Xcode 16 or later.

```sh
./build-app.sh
open ".build/Cleanshot Z.app"
```

Click the viewfinder icon in the menu bar. The first capture prompts for Screen & System Audio Recording access. Enable Cleanshot Z and reopen it if macOS asks.

The build script reuses the app's local signing identity when its keychain is present in `~/Library/Application Support/Cleanshot Z/Signing`. Builds on a Mac without that keychain are ad hoc signed and may need a fresh screen recording grant after each update.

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

Open **Cleanshot Z → Settings** to change, clear, or reset these shortcuts and choose the output folder. If macOS owns a shortcut, turn off its matching entry under **System Settings → Keyboard → Keyboard Shortcuts → Screenshots**, then click **Retry Shortcuts** in Cleanshot Z.

- In the capture picker, press **S** for Screenshot or **R** for Recording, then **1** for Area, **2** for Window, or **3** for Display.
- Area and window screenshots use the macOS screen selector. Press Space to switch between area and window selection, Esc to cancel, or hold Control when you release the drag or click a window to copy it directly.
- Click Quick Preview to focus it or assign a global **Show Quick Preview** shortcut. Use the arrow keys to move between captures. Press Esc or click the close button to hide the panel. Drag a screenshot into another app to share a PNG, or hold Option while copying to keep the preview open.
- While recording, the menu bar shows elapsed time. Open it to stop, or press the recording shortcut again. Cleanshot Z saves the H.264 MP4 to the capture folder. Click the thumbnail in Quick Preview to play it. The default folder is Desktop.

Run the checks with `swift test`.
