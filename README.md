<p align="center"><img src="docs/icon.png" width="160" alt="Ledge icon"></p>

<h1 align="center">Ledge</h1>

<p align="center">Your music, hanging from the notch.</p>

---

The notch sits at the top of the screen doing nothing. Ledge hangs a small player from it: the song that's playing, its cover and a quiet equalizer beside the notch, and a full dock with controls when you reach for it.

<p align="center">
  <img src="docs/dock-light.png" width="380" alt="The Ledge dock open under the notch, in light mode">
  <img src="docs/dock-dark.png" width="380" alt="The Ledge dock open under the notch, in dark mode">
</p>

- **The small bar** shows the cover on the left of the notch and equalizer bars on the right while music plays.
- **The dock** opens when you hover over the notch or click it (you choose which in the menu). It shows the cover, title, artist, a progress bar you can drag, and previous, play/pause and next.
- **Album colors:** the dock takes its colours from the cover, matched to the colours Spotify's own lyrics screen uses.
- **Live equalizer:** the bars follow the music itself (macOS 14.2 or later, with audio access). Without it they move to a gentle pattern.
- **Gestures**, wherever the pointer is: tap with three fingers to play or pause. To skip, rest two fingers on the trackpad and tap a third to their right for the next song, or to their left for the previous one.
- **On the dock:** swipe left or right with two fingers to skip, and scroll up or down to change Spotify's volume.
- **How gestures work** in the menu opens a short guide with a drawing of each gesture. It also opens once by itself the first time gestures are on.
- **Skip without clicking** stops the tapping finger of a skip from also clicking whatever is under the pointer (needs Accessibility access).
- **Auto-hide while paused:** after 1 or 5 minutes, or never.
- **Displays without a notch:** the bar sits at the top centre and tucks into the edge when it isn't needed.
- **Show on:** with more than one display connected, choose whether the notch sits on the MacBook's screen or on the external display. With mirroring there's one screen, so the choice doesn't show.
- Works with VoiceOver. See [Accessibility](#accessibility).
- Starts at login, if you turn that on in the menu.
- A light and a dark app icon. Choose one in About Ledge, or let it follow your Mac's appearance.
- Tactile sounds and trackpad haptics. The sounds respect your "Play user interface sound effects" setting, and the animations respect Reduce Motion.

<p align="center">
  <img src="docs/menu-light.png" width="300" alt="The Ledge menu in light mode">
  <img src="docs/menu-dark.png" width="300" alt="The Ledge menu in dark mode">
</p>

<p align="center">
  <img src="docs/guide-light.png" width="380" alt="The gesture guide in light mode, with a drawing of each gesture">
  <img src="docs/guide-dark.png" width="380" alt="The gesture guide in dark mode, with a drawing of each gesture">
</p>

## Accessibility

**VoiceOver**
- The closed bar reads as one button: "Ledge, Marea (we’ve lost dancing), Fred again.., playing". Press it (VO-Space) to open the player.
- The player stays open while you move through it, until you press Escape or use the Close player action.
- In the player: Open Spotify, the song, Playback position as a slider (VO-arrows skip 10 seconds), and Previous track, Play or Pause, Next track.
- In the menu, the song row has Play or Pause, Next track and Previous track as actions (VO-Command-Space), so you can control playback from the menu bar.
- Each setting says its value: "Album colors, On", "Open dock, Hover". Open dock, Auto-hide and Show on are adjustable: VO-arrows pick the next choice.

**Motion and sound**
- The animations respect Reduce Motion: the dock opens and closes quickly without springing, the bar fades rather than sliding into the edge, and buttons dim instead of squeezing when pressed.
- The sounds respect "Play user interface sound effects" in Sound settings.

## Permissions

macOS asks for each of these the first time it's needed:

| Permission | What for | Where to change it |
|---|---|---|
| **Automation → Spotify** | Reading the current song and controlling playback | System Settings → Privacy & Security → Automation |
| **Audio recording** | The live equalizer listens to Spotify's audio only. Nothing is recorded or stored. | System Settings → Privacy & Security → Screen & System Audio Recording |
| **Accessibility** | Only for Skip without clicking | System Settings → Privacy & Security → Accessibility |

If you click "Don't Allow" for Spotify, macOS won't ask again. Ledge then says "No access to Spotify"; click it to open the right setting.

## Install

**Download:** get `Ledge.dmg` from the [latest release](https://github.com/desgeo44/Ledge/releases/latest), open it and drag Ledge onto Applications. It runs on Apple silicon and Intel Macs with macOS 13 or later; the live equalizer needs macOS 14.2 or later.

Ledge isn't notarized by Apple, so the first time you open it macOS says it can't check it:
1. Click **Done**.
2. Open **System Settings → Privacy & Security**, scroll down to Security and click **Open Anyway** next to Ledge.
3. Confirm with your password or Touch ID.

You only do this once.

**Build from source:** you need macOS 13 or later and the Xcode Command Line Tools (`xcode-select --install`).

```bash
git clone https://github.com/desgeo44/Ledge.git
cd Ledge
./build.sh
```

`./build.sh --dmg` makes the release disk image instead, `.build/Ledge.dmg`, built for Apple silicon and Intel, without installing anything.

`build.sh` does the following:
- compiles the app
- installs it to `/Applications/Ledge.app`, replacing any copy already there
- opens it

**Signing:** the first build creates a self-signed certificate on your Mac, in `.signing/`, which is not checked in. Every build is signed with the same identity, so macOS keeps treating it as the same app and doesn't ask for its permissions again after each rebuild.

## Folders

- `Sources/Ledge/`: the app, one file per part:
  - `main.swift` starts it; `AppDelegate.swift` builds the menu.
  - `NotchController.swift` places the notch window and handles the pointer, clicks and gestures; `NotchModel.swift` holds the state; `NotchView.swift` draws the dock.
  - `Spotify.swift` talks to Spotify; `LiveAudio.swift` runs the live equalizer; `AlbumColours.swift` takes the colours from the cover.
  - `TactileMenu.swift`, `About.swift` and `MenuBarIcon.swift`: the menu, the About window and the menu bar icon.
  - `TrackpadGestures.swift`, `Feel.swift` (haptics, Reduce Motion) and `Config.swift` (tunable values).
- `Icon/`: draws the app icons (`make-icon.swift`) and the finished `.icns` files.
- `tools/colour-fit/`: how the album colours were fitted to Spotify's lyrics screen.
- `plans/`: animation audit notes.

## Credits

The gesture drawings in the How gestures work guide are drawn with a Swift port of the projection kernel from [isometric-technical-drawing](https://github.com/Smintfy/skills/tree/main/skills/isometric-technical-drawing), an agent skill by [Smintfy](https://github.com/Smintfy), and follow its drawing and shading rules. The port is in `Sources/Ledge/Isometric.swift`.

## Not affiliated with Spotify

Ledge is an independent app. It isn't made or endorsed by Spotify. Spotify is a trademark of Spotify AB.

## License

MIT. See [LICENSE](LICENSE).
