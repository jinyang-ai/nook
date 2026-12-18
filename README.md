# Trackpad Corners

A tiny macOS menu bar app that turns your trackpad's corners and edges into shortcuts.

- **Double-tap a corner** to run an action: mute, play/pause, lock screen, screenshot, Mission Control, any key combo, a shell command or a URL.
- **Slide one finger up or down the left edge** for brightness, **the right edge** for volume.
- A minimal indicator drops out of the notch while you slide, and the trackpad clicks softly (haptics) at every 10%.
- Ignores your wrist: touches right after typing and wrist-sized contacts are rejected.

<p align="center"><img src="docs/panel.png" width="360"> <img src="docs/hud.png" width="276"></p>

Click the menu bar icon for the panel: two dot-matrix dials for brightness and volume (drag up or down), a dotted map of your trackpad where every corner and edge label is a button, and settings.

## Install

Needs macOS 14+ and the Xcode command line tools (`xcode-select --install`).

```bash
git clone https://github.com/jinyang-ai/trackpad-corners.git
cd trackpad-corners
./make-cert.sh        # once: local signing cert so the permission survives rebuilds
./build.sh install    # builds, copies to ~/Applications and launches
```

Then allow **Trackpad Corners** in System Settings → Privacy & Security → **Accessibility** (needed for key actions and to keep the cursor still while you slide). Turn on **Open at login** in the panel.

Prefer a download? Grab the zip from [Releases](https://github.com/jinyang-ai/trackpad-corners/releases), move the app to Applications, then run `xattr -dr com.apple.quarantine /Applications/TrackpadCorners.app` once (the app isn't notarized).

## Configure

Most things are in the panel. Everything is in `~/.config/trackpad-corners/config.json` (panel → ⋯ → Edit config file, then Reload).

| Key | Default | |
|---|---|---|
| `corners` | TL `mute`, TR `playPause`, BL `lock`, BR `keys:cmd+shift+4` | `mute`, `playPause`, `next`, `previous`, `lock`, `missionControl`, `none`, `keys:<combo>`, `shell:<command>`, `open:<url or path>` |
| `leftEdge` / `rightEdge` | `brightness` / `volume` | `brightness`, `volume`, `none` |
| `sensitivity` | `1.2` | slide speed |
| `edgeWidth` | `0.12` | edge strip width, fraction of the pad |
| `cornerSize` | `0.14` | corner zone size |
| `doubleTapWindow` | `0.4` | seconds between the two taps |
| `typingGuard` | `0.8` | ignore new edge/corner touches this long after a key press |
| `maxContactLength` | `13.0` | ignore contacts longer than this (wrists); check `contact` lines in the log to tune |
| `haptics` | `true` | trackpad clicks while sliding |

## Notes

- Uses Apple's private `MultitouchSupport` and `DisplayServices` frameworks, so it can't ship on the App Store and could break in a future macOS.
- Plugging in or removing a Magic Trackpad restarts touch listening automatically.
- Debug: `build/TrackpadCorners.app/Contents/MacOS/TrackpadCorners --debug` (live touches), `--selftest`. Gesture log: `~/Library/Logs/TrackpadCorners.log`.
- Uninstall: quit from the panel, delete `~/Applications/TrackpadCorners.app` and `~/.config/trackpad-corners`.

## License

MIT
