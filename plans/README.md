# Animation plans

> These plans are done. Their file and line references point to `Ledge.swift`, the single source file the app had before it was split into `Sources/Ledge/` (2026-12-17).

From an `improve-animations` audit of `Ledge.swift` on 2026-12-12. Each plan is self-contained and can be handed to any agent.

| # | Plan | Severity | Status |
|---|---|---|---|
| 001 | [Fade the dock's contents out on ease-out, not ease-in](001-dock-content-exit-ease-out.md) | HIGH | DONE |
| 002 | [Lighter press on the playback buttons, on the tactile curve](002-control-press-depth-and-curve.md) | MEDIUM | DONE |
| 003 | [Move small fades onto the tactile curve](003-consolidate-fades-on-tactile.md) | LOW | DONE |
| 004 | [Fade the small bar's contents on ease-out when it auto-hides](004-auto-hide-fade-ease-out.md) | LOW | WONTFIX (reverted) |

## Order

001 → 002 → 003 → 004.

All four edit `Ledge.swift` but different lines, so none depends on another. Run them one at a time, not in parallel, so line numbers don't drift under a running edit. Plan 004 was tried and reverted after a recording showed the fade no longer kept pace with the bar's springs.

## Left alone on purpose

Don't turn these into plans:

- **Tuned with the owner:**
  - the top-edge slide (`NotchModel.edgeCurve`) and its fade mask;
  - the notch hover zoom (1.04) and its spring;
  - the gesture pop (1.07, spring 0.3 / 0.62);
  - the dock-content fade-in delays.
- **Already within the rules:**
  - the dock open and close springs;
  - the About dropdown;
  - the segmented control and switch springs;
  - the album crossfades;
  - the color wash.
