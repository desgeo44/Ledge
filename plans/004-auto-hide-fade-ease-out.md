# 004 — Fade the small bar's contents on ease-out when it auto-hides

- **Status**: WONTFIX (reverted 2026-12-13)

> **Outcome:** applied, then reverted after a frame-by-frame check of a screen recording on the MacBook display. With `.tactile(0.25)` the contents vanished within about 0.08 s of a 0.45 s shrink, so the bar emptied almost at once. On return they were fully visible while the bar was still narrow, sitting on its edges. Ease-in-out spreads the fade across the springs, so it stays. A comment at the line now says why.
- **Commit**: none (the project is not a git repository; written 2026-12-12 against `Ledge.swift` as of that date)
- **Severity**: LOW
- **Category**: Easing & duration
- **Estimated scope**: 1 file, 1 line

## Problem

When music has been paused for a while, the small bar hides itself, and its contents (cover thumbnail and equalizer bars) fade out. They fade back in when it returns. That fade uses **ease-in-out**, which is meant for things moving across the screen. Appearing and disappearing should use ease-out, so the change starts the moment it is triggered.

```swift
// Ledge.swift:2437-2439 — current
.padding(.horizontal, 8)
.opacity(model.hidden ? 0 : 1)
.animation(.easeInOut(duration: 0.25), value: model.hidden)
```

## Target

```swift
.animation(.tactile(0.25), value: model.hidden)
```

`.tactile(0.25)` is `.timingCurve(0.23, 1, 0.32, 1, duration: 0.25)`.

## Repo conventions to follow

- Token: `Animation.tactile(_:)` at `Ledge.swift:2582-2585`.
- Exemplar: `Ledge.swift:3823`, `withAnimation(.tactile(0.25)) { ... }`.

## Steps

1. Find `.animation(.easeInOut(duration: 0.25), value: model.hidden)` (around line 2439) and replace it with `.animation(.tactile(0.25), value: model.hidden)`.

## Boundaries

- Do NOT change the springs that shrink and grow the bar itself (`spring(response: 0.5, dampingFraction: 0.95)` around lines 1410 and 1572, and `spring(response: 0.45, dampingFraction: 0.9)` around 1452 and 1648). The owner approved that hide and reveal motion.
- Do NOT change the duration.
- If the line isn't found, STOP and report.

## Verification

- **Mechanical**: run `./build.sh`. Expect `Installed /Applications/Ledge.app` and no `error:` lines.
- **Feel check**: this one can't be judged from code, so it must be watched.
  - Pause music and wait for the auto-hide timer from the menu, then press play to bring the bar back. Do it three times on the MacBook display. Also do it on an external display if one is connected, where the bar slides into the top edge.
  - The contents leave a touch earlier within the shrink and arrive a touch earlier on return. They should still look settled inside the bar, never floating outside it.
  - If the contents now visibly vanish before the bar has started shrinking, revert this change. The old timing is then the better match for the springs, and this plan should be marked WONTFIX.
- **Done when**: the line uses `.tactile(0.25)`, the build succeeds, and the owner confirms the hide and return still look right.
