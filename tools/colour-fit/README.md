# Spotify colour fit

The data and scripts behind `analyzeAlbum` in Sources/Ledge/AlbumColours.swift (fitted 2026-12-14 on 62 covers).

- `spot2.txt`, `auto_bg.txt`: Spotify lyrics-screen background colours measured from screenshots
  (the first 12 are inline in `base5.py`). `auto_tracks.txt`: which song each `auto` screenshot was.
- `matches*.txt`, `auto_match.txt`: each song's full-size cover in Spotify's cache
  (~/Library/Caches/com.spotify.client/Data), found by thumbnail matching. Cache files can be evicted.
- `base5.py` / `fit5.py`: load per-cover pixel dumps (pixels*.json, made by dumping 112x112 OKLab pixels;
  not kept here, about 30 MB) and fit the scoring; `fit5_params.json` and `palette_rgb.json` are the result.
- `apply_model.py`: wrote the fitted values into Sources/Ledge/AlbumColours.swift (it expects the older code; edit
  `colourFit`, `hueWeights` and `spotifyColours` by hand next time).

Collecting more: with Spotify's lyrics view open, skip tracks with AppleScript (`next track`), take a
`screencapture` 3.5 s after each change, sample the left margin (x 20-400, y 300-900 at 1920 wide),
and crop the player-bar cover (52x52 at x 18, y 1010) to find the full cover in the cache.

## Round 2 (2026-12-14): 126 covers
- 95-song playlist collected in one pass; `p2tool.swift` measures backgrounds, crops player-bar covers and
  matches them to the cache in one go (`p2_bg.txt`, `p2_match.txt`, `p2_tracks.txt`).
- Dropped: songs without lyrics (Spotify shows a big cover instead: 13 18 26 45 69 74 83 87), a gradient
  background (67), and two near-black covers that matched the same cache file (2, 3). Repeat albums count once.
  `p2_keep.txt` lists the 64 kept.
- `run7.py`: adds a second grey rule (total coloured share of the cover). 10-fold unseen: family 93/126,
  exact 50/126 (old rule: 88 / 42). Result: `fit7_params.json` (9th value = colour-share threshold),
  `palette7_rgb.json` (40 Spotify colours).

## Not in the repository
The per-song files (`*_tracks.txt`, `*_match.txt`, `matches*.txt`) name songs and local cache files, so
they're kept out of git (see `.gitignore`). The measured colours (`spot2.txt`, `*_bg.txt`) and the fitted
values are enough to see what the app uses.
