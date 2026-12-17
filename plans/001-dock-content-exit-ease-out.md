# 001 — Fade the dock's contents out on ease-out, not ease-in

- **Status**: DONE (2026-12-12)
- **Commit**: none (the project is not a git repository; written 2026-12-12 against `Ledge.swift` as of that date)
- **Severity**: HIGH
- **Category**: Easing & duration
- **Estimated scope**: 1 file, 1 line

## Problem

When the open dock closes, its contents (cover, title, controls, progress) fade out on an **ease-in** curve. Ease-in starts slow, so the contents stay at nearly full opacity during the first part of the close, exactly while the dock's outline begins shrinking around them. The user sees the contents get cut by the shrinking shape instead of fading away. Ease-in is always wrong for UI: an exit should start fast.

```swift
// Ledge.swift:2342-2352 — current
expandedContent
    .frame(width: NotchModel.expandedBodyWidth, height: model.expandedHeight, alignment: .top)
    .opacity(model.expanded ? 1 : 0)
    .scaleEffect(model.expanded || reduceMotion ? 1 : 0.94, anchor: .top)
    .allowsHitTesting(model.expanded)
    .animation(model.expanded
               ? .easeOut(duration: 0.26).delay(model.openingFromEdge && !reduceMotion
                                                ? NotchModel.edgeContentFadeDelay
                                                : NotchModel.contentFadeDelay)
               : .easeIn(duration: 0.12),
               value: model.expanded)
```

## Target

Only the closing branch changes: the app's own strong ease-out curve, same 0.12 s duration.

```swift
               : .tactile(0.12),
```

`.tactile(d)` is `.timingCurve(0.23, 1, 0.32, 1, duration: d)`, the strong ease-out `cubic-bezier(0.23, 1, 0.32, 1)`.

## Repo conventions to follow

- The curve token is `Animation.tactile(_:)`, defined at `Ledge.swift:2582-2585`. Use it; do not type the cubic-bezier by hand.
- Exemplar that already does this correctly: the About window's dropdown closes on `.tactile(0.12)` at `Ledge.swift:3836`.

## Steps

1. In `Ledge.swift`, find the `expandedContent` block quoted above (around line 2342). Replace the line `: .easeIn(duration: 0.12),` with `: .tactile(0.12),`. Change nothing else in the block.

## Boundaries

- Do NOT touch the opening branch (`.easeOut(duration: 0.26).delay(...)`): its delay and curve were tuned by hand with the owner.
- Do NOT touch the `.mask` fade near line 2391 (`.easeIn(duration: 0.16).delay(0.26)`): that ease-in is deliberate. It is the slide into the top edge, documented to fade only at the very end.
- Do NOT change `contentFadeDelay`, `edgeContentFadeDelay`, or the scale `0.94`.
- If the code doesn't match the excerpt, STOP and report instead of improvising.

## Verification

- **Mechanical**: run `./build.sh` from the project root. Expect `Installed /Applications/Ledge.app` and no `error:` lines.
- **Feel check**: open the dock (hover or click the notch), then move away or click outside so it closes. Do it 10 times, including some quick open-close-open sequences.
  - The cover and controls fade out immediately as the close starts. None of them visibly get clipped by the shrinking black shape.
  - A quick reopen during the close picks up smoothly, with no flash to full opacity.
  - To see it slowly, temporarily change `0.12` to `0.6` and both dock springs at `Ledge.swift:3206-3207` to `response: 2.0`, build, watch, then revert both before finishing.
  - Turn on System Settings › Accessibility › Display › Reduce motion and close the dock: it still fades, with no movement.
- **Done when**: line ~2351 reads `: .tactile(0.12),`, the build succeeds, and the close shows no clipped contents.
