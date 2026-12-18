<img src="docs/icon.png" width="96" alt="Nook icon">

# Nook

A tiny macOS menu bar app that turns your trackpad's corners and edges into shortcuts.

- **Double-tap a corner** to run an action: mute, play/pause, lock screen, screenshot, Mission Control, any key combo, a shell command or a URL.
- **Slide one finger up or down the left edge** for brightness, **the right edge** for volume.
- A minimal indicator drops out of the notch while you slide, and the trackpad clicks softly (haptics) at every 10%.
- Ignores your wrist: touches right after typing and wrist-sized contacts are rejected.

<p align="center"><img src="docs/panel.png" width="360"> <img src="docs/hud.png" width="276"></p>

Click the menu bar icon for the panel: two dot-matrix dials for brightness and volume (drag up or down), a dotted map of your trackpad where every corner and edge label is a button, and settings.

## Install

Open Terminal (⌘ Space, type Terminal, Return) and paste:

```bash
curl -fsSL https://trynook.abhishekj.xyz/install.sh | bash
```

It downloads the latest release, puts Nook in Applications and opens it ([the script](docs/install.sh)). Then click **ALLOW** in Nook's panel and switch **Nook** on in System Settings → Privacy & Security → **Accessibility** (needed for key actions and to keep the cursor still while you slide). Needs macOS 14+.

Why Terminal? Nook is a small free project, so it isn't notarized: that needs Apple's $99 a year developer program. A copy downloaded in a browser is blocked by macOS until you run `xattr -dr com.apple.quarantine /Applications/Nook.app`; the command above skips that.

### Build it yourself

Needs the Xcode command line tools (`xcode-select --install`).

```bash
git clone https://github.com/jinyang-ai/nook.git
cd nook
./make-cert.sh        # once: local signing cert so the permission survives rebuilds
./build.sh install    # builds, copies to ~/Applications and launches
```

A copy you build yourself doesn't update itself; the panel shows a link when a new release is out.

## Configure

Most things are in the panel. Everything is in `~/.config/nook/config.json` (panel → EDIT CONFIG; quit and reopen Nook to apply).

| Key | Default | |
|---|---|---|
| `corners` | TL `playPause`, TR `mute`, BL `lock`, BR `keys:cmd+shift+4` | `mute`, `playPause`, `next`, `previous`, `lock`, `missionControl`, `none`, `keys:<combo>`, `shell:<command>`, `open:<url or path>` |
| `leftEdge` / `rightEdge` | `brightness` / `volume` | `brightness`, `volume`, `none` |
| `sensitivity` | `1.2` | slide speed |
| `edgeWidth` | `0.12` | edge strip width, fraction of the pad |
| `cornerSize` | `0.14` | corner zone size |
| `doubleTapWindow` | `0.4` | seconds between the two taps |
| `typingGuard` | `0.8` | ignore new edge/corner touches this long after a key press |
| `maxContactLength` | `13.0` | ignore contacts longer than this (wrists); check `contact` lines in the log to tune |
| `haptics` | `true` | trackpad clicks while sliding |
| `appearance` | `"system"` | panel look: `system`, `light` or `dark` |
| `checkForUpdates` | `true` | once a day, ask GitHub whether a newer release exists |
| `autoUpdate` | `true` | install a newer release by itself; `false` only shows a link in the panel |

## Notes

- Runs on Apple silicon and Intel Macs, macOS 14 or later.
- Uses Apple's private `MultitouchSupport` and `DisplayServices` frameworks, so it can't ship on the App Store and could break in a future macOS. Nook checks them at launch: if brightness control goes away it falls back to the brightness keys, haptics fall back to the system ones, and if trackpad access breaks the panel says so and links to updates.
- Recovers on its own after sleep, screen lock, user switching, and plugging in or removing a Magic Trackpad.
- Privacy: no accounts, and touches are never stored or sent. Nook checks GitHub for updates once a day and installs a newer release by itself (`autoUpdate: false` to only be told, `checkForUpdates: false` for no check).
- Tests: `build/Nook.app/Contents/MacOS/Nook --test` runs the gesture engine against synthetic touches.
- Debug: `--debug` (live touches), `--selftest`. Gesture log: `~/Library/Logs/Nook.log`.
- Uninstall: quit from the panel, delete `~/Applications/Nook.app` and `~/.config/nook`.

## License

MIT
