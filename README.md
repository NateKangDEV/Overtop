# Overtop

A menu bar app that keeps any window on top on macOS 13 or later.  It works like Topit: it shows a live mirror of the window you pin in a floating panel placed exactly over the original window.

## Build and install

Double-click **Install Overtop.command**.  The setup wizard checks for Apple's Command Line Tools, builds the app, installs it in /Applications, launches it and opens the Screen Recording settings.  The build log is saved to `~/Library/Logs/Overtop-install.log`.

If macOS says the file can't be opened because it's from an unidentified developer, right-click it and choose Open.  On recent macOS versions you may instead need System Settings > Privacy & Security > Open Anyway.  You can also run it from Terminal: `bash "Install Overtop.command"`.

To build without installing, run `./build.sh`.  The app is written to `build/Overtop.app`.

## Permissions

- **Screen & System Audio Recording (required):** the app uses this to mirror the window.  macOS asks on first launch.  Turn on Overtop in System Settings > Privacy & Security > Screen & System Audio Recording, then quit and relaunch Overtop.
- **Accessibility (optional):** when you click a mirror, this lets the app bring forward the exact window you pinned.  Without it, the app is brought forward and its front window may not be the one you pinned.  You can turn it on from the menu bar menu.

The build uses an ad-hoc signature, so macOS ties these permissions to that exact build.  If you rebuild, you may need to remove Overtop from both privacy lists and grant access again.

## Usage

- **Ctrl + Option + P** pins the front window, or unpins it if it is already pinned.
- **Menu bar > Pin Window** lists every open window so you can choose one.
- **Click a mirror** to switch to the real window, for example to type in it or scroll it.  When you switch to another app, the mirror comes back on top.
- **Right-click a mirror** to focus the original, set opacity (100 to 30%), turn on click-through, or unpin.
- **Click-through** lets the mouse pass through the mirror, which is useful when you just want to watch a video.  While it is on, you manage that pin from the menu bar.
- A pinned window stays visible when you change Spaces or open a full-screen app.
- Closing the original window or quitting its app unpins it automatically.

## How it works

macOS has no public API for changing the stacking order of another app's window.  Overtop does the following:

1. Captures the window with ScreenCaptureKit (`SCContentFilter(desktopIndependentWindow:)`) at native resolution and up to 60 fps.  Frames are only sent when the window's content changes.
2. Shows those frames in a borderless, non-activating `NSPanel` at the floating window level, placed over the original window.
3. Checks the window list 20 times a second.  The mirror is hidden while nothing covers the original, so your clicks go straight to the real window.  It is shown as soon as another window overlaps the original.

## Known limitations

- The mirror shows the window but does not accept input.  To type in the window or scroll it, click the mirror to bring the real window forward.
- DRM-protected video, such as some streaming services in Safari or the TV app, shows up black.  This is a ScreenCaptureKit restriction.
- Depending on your macOS version, macOS may ask from time to time to confirm the Screen Recording permission.

## Files

- `Sources/AppDelegate.swift` - app entry point, menu bar menu, hotkey setup, launch at login
- `Sources/PinManager.swift` - list of pinned windows and the shared update loop
- `Sources/PinnedWindow.swift` - capture stream, overlay panel, visibility logic, right-click menu
- `Sources/WindowSupport.swift` - window list, coordinate conversion, window raising, permissions
- `Sources/HotKey.swift` - global shortcut (Carbon `RegisterEventHotKey`)
- `Resources/` - Info.plist and app icon
