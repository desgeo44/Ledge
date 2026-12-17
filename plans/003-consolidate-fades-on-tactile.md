# 003 — Move small fades onto the tactile curve

- **Status**: DONE (2026-12-12), with a follow-up fix on 2026-12-13

> **Follow-up:** the dock's inner edge line (`.animation(... value: model.expanded)` on the hairline overlay) also drove the outline's *shape*, not just its fade. On `.tactile(0.25)`, a recording showed the line shrinking well ahead of the dock as it closed. The bug was already there with the old `.easeOut(0.25)`, just less visible. The fix moves the fade into a `.mask(Color.black.opacity(...).animation(.tactile(0.25), ...))`, so the outline moves on the dock's spring. The same pattern is used for the top-edge fade.
- **Commit**: none (the project is not a git repository; written 2026-12-12 against `Ledge.swift` as of that date)
- **Severity**: LOW
- **Category**: Cohesion & tokens
- **Estimated scope**: 1 file, 7 one-line edits

## Problem

The app has one strong ease-out token, `Animation.tactile(_:)`, but:

- the volume reveal types the same curve out by hand; and
- several small fades use SwiftUI's weaker built-in `.easeOut`.

The result is a mix of near-identical curves that drift apart over time.

Current code, verbatim:

```swift
// Ledge.swift:1669 — play/pause optimistic state
withAnimation(.easeOut(duration: 0.2)) { track?.isPlaying = willPlay }  // optimistic

// Ledge.swift:1709 — volume shows in the progress row
withAnimation(.timingCurve(0.23, 1, 0.32, 1, duration: 0.15)) { showsVolume = true }

// Ledge.swift:1715 — volume hides again
withAnimation(.timingCurve(0.23, 1, 0.32, 1, duration: 0.2)) { self.showsVolume = false }

// Ledge.swift:1909 — bars dim when paused
.animation(.easeOut(duration: 0.3), value: isPlaying)

// Ledge.swift:2296 — progress row text brightens while scrubbing
.animation(.easeOut(duration: 0.15), value: active)

// Ledge.swift:2337-2340 — small bar's contents fade as the dock opens / closes
.animation(model.expanded
           ? .easeOut(duration: 0.1)
           : .easeOut(duration: 0.2).delay(0.12),
           value: model.expanded)

// Ledge.swift:2371 — the open dock's inner edge line
.animation(.easeOut(duration: 0.25), value: model.expanded)
```

## Target

Same durations and delays, with `.tactile` as the curve:

```swift
withAnimation(.tactile(0.2)) { track?.isPlaying = willPlay }  // optimistic           // 1669
withAnimation(.tactile(0.15)) { showsVolume = true }                                 // 1709
withAnimation(.tactile(0.2)) { self.showsVolume = false }                            // 1715
.animation(.tactile(0.3), value: isPlaying)                                          // 1909
.animation(.tactile(0.15), value: active)                                            // 2296
.animation(model.expanded
           ? .tactile(0.1)
           : .tactile(0.2).delay(0.12),
           value: model.expanded)                                                    // 2337-2340
.animation(.tactile(0.25), value: model.expanded)                                    // 2371
```

`.tactile(d)` is `.timingCurve(0.23, 1, 0.32, 1, duration: d)`.

## Repo conventions to follow

- Token: `Animation.tactile(_:)` at `Ledge.swift:2582-2585`.
- Exemplar: `withAnimation(.tactile(0.25)) { icon = ... }` at `Ledge.swift:3823`.

## Steps

1. Make the seven replacements above, one per location. Match each by its current text, not only by line number, because earlier edits may shift lines.

## Boundaries

- Do NOT change any duration or delay.
- Do NOT touch:
  - the album crossfades (`.easeInOut(duration: 0.25)` at lines ~1344, ~1752 and ~1765): an on-screen morph, so ease-in-out is right;
  - the colour wash (`.easeInOut(duration: 0.4)`, ~2332);
  - the hover fade (`.easeOut(duration: 0.15), value: hovered`, ~2555);
  - the opening content fade (`.easeOut(duration: 0.26).delay(...)`, ~2348);
  - the top-edge mask (~2391);
  - the auto-hide fade (~2439, covered by plan 004).
- If a quoted line isn't found, STOP and report.

## Verification

- **Mechanical**: run `./build.sh`. Expect `Installed /Applications/Ledge.app` and no `error:` lines. Run `grep -n "timingCurve(0.23, 1, 0.32, 1" Ledge.swift` and confirm it returns only the `tactile` definition line.
- **Feel check**, with music playing:
  - Change the volume with the dock open. The number appears snappily and leaves softly.
  - Pause: the bars dim smoothly.
  - Drag the progress bar: the time labels brighten without lag.
  - Open and close the dock several times. The small bar's contents fade away and return without any flicker, and the dock's inner edge line fades with it.
  - None of these should feel different in kind, only a touch crisper.
- **Done when**: the seven locations use `.tactile`, the grep check passes, and the build succeeds.
