# 002 — Lighter press on the playback buttons, on the tactile curve

- **Status**: DONE (2026-12-12)
- **Commit**: none (the project is not a git repository; written 2026-12-12 against `Ledge.swift` as of that date)
- **Severity**: MEDIUM
- **Category**: Physicality & origin
- **Estimated scope**: 1 file, 2 small button styles

## Problem

The dock's previous / play-pause / next buttons squeeze to **86%** when pressed. Press feedback should be subtle: 95–98% for normal controls, and down to about 92% for small icon targets. At 86% the icon visibly collapses rather than "giving" under the finger. Both press styles also use SwiftUI's built-in `.easeOut`, which is weak next to the app's own strong ease-out.

```swift
// Ledge.swift:2090-2106 — current
struct PressableStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.86 : 1)
            .opacity(configuration.isPressed ? 0.7 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

struct ArtworkPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .opacity(configuration.isPressed ? 0.82 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}
```

`PressableStyle` is used by the playback controls (`Ledge.swift:2546`). `ArtworkPressStyle` is used by the album cover (`Ledge.swift:2466`).

## Target

```swift
struct PressableStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.92 : 1)
            .opacity(configuration.isPressed ? 0.7 : 1)
            .animation(.tactile(0.15), value: configuration.isPressed)
    }
}

struct ArtworkPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .opacity(configuration.isPressed ? 0.82 : 1)
            .animation(.tactile(0.15), value: configuration.isPressed)
    }
}
```

`.tactile(0.15)` is `.timingCurve(0.23, 1, 0.32, 1, duration: 0.15)`: a strong ease-out within the 100–160 ms press-feedback budget.

## Repo conventions to follow

- The curve token is `Animation.tactile(_:)` at `Ledge.swift:2582-2585`.
- Exemplar: the About window's dropdown trigger presses at 0.97 on `.tactile(0.15)` (`Ledge.swift:3880-3881`).

## Steps

1. In `PressableStyle`, change `0.86` to `0.92`, and `.easeOut(duration: 0.12)` to `.tactile(0.15)`.
2. In `ArtworkPressStyle`, change `.easeOut(duration: 0.12)` to `.tactile(0.15)`. Leave `0.96` and `0.82` as they are.

## Boundaries

- Do NOT change the opacity values (`0.7`, `0.82`).
- Do NOT add Reduce-motion gating: a press is feedback and should stay.
- Do NOT touch the other button styles or the hover effects.
- If the code doesn't match the excerpt, STOP and report.

## Verification

- **Mechanical**: run `./build.sh`. Expect `Installed /Applications/Ledge.app` and no `error:` lines.
- **Feel check**: open the dock, then press and hold each of previous, play/pause and next; press and hold the cover.
  - The icons dip noticeably but stay their own size and shape. They read as "pressed", not "shrunk away".
  - Releasing springs back promptly. A rapid double-click never restarts the press from full size mid-motion.
  - If 0.92 feels too shallow for the owner's taste, 0.90 is the floor. Don't go below it.
- **Done when**: both styles use `.tactile(0.15)`, `PressableStyle` presses to `0.92`, and the build succeeds.
