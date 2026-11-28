# Design

multi-scale is a system utility, and it must read as part of macOS. Three rules hold for every surface:

- **The window is the interface.** The best result is that the user sees their app, larger, and nothing of ours.
- **Native first.** System fonts, materials, colours and controls. There is no custom palette.
- **Never leave the user wondering** where a window went or what a key did.

**Source of truth:** [`Sources/MultiScaleApp/UI/DesignTokens.swift`](Sources/MultiScaleApp/UI/DesignTokens.swift) (the `Tokens` enum, `DisplayOptions` and `HUDBackground`). This document mirrors its values. When the two disagree, the code is right and this document is out of date.

The surfaces themselves (the zoom transition, the HUD, the menu bar popover, the setup window and demo, Settings, the cursor and notices) are specified in the design's "Interface Design" section, [docs/designs/per-app-zoom.md](docs/designs/per-app-zoom.md). Several of them are still being built.

## Type

The system font (SF Pro), at these sizes in points (`Tokens.TypeSize`):

| Token | Size | Use |
|---|---|---|
| `hudPercent` | 28 | The HUD's percentage: semibold, rounded, monospaced digits |
| `body` | 13 | Body text, the HUD's app name (regular, secondary colour) |
| `secondary` | 11 | Secondary lines, notes, the HUD's one-line variants |
| `setupHeading` | 22 | The setup window's heading, bold |
| `demoInstruction` | 34 | The demo's "Press ⌘ +", bold |

## Spacing

Steps in points (`Tokens.Space`):

| Token | Points |
|---|---|
| `xxs` | 4 |
| `xs` | 8 |
| `s` | 12 |
| `m` | 16 |
| `l` | 20 |
| `xl` | 24 |

## Corners

Radii in points (`Tokens.Radius`). Windows and the popover use the system's own.

| Token | Points | Use |
|---|---|---|
| `hud` | 14 | The HUD and notices, continuous corners |
| `row` | 8 | Rows |
| `keycap` | 6 | Keycaps in the demo |

## Sizes

Fixed sizes in points (`Tokens.Size`):

| Token | Value | Use |
|---|---|---|
| `hud` | 230 × 56 | The HUD |
| `popoverWidth` | 320 | The menu bar popover |
| `setupWindow` | 520 × 340 | The setup window, not resizable |
| `stepDot` | 6 | Each of the HUD's five step dots |
| `hudIcon` | 32 | The app icon in the HUD |
| `stepperHeight` | 28 | The three-segment stepper |
| `hudOffsetFromWindowTop` | 24 | The HUD sits this far below the zoomed window's top edge |
| `refusalNudge` | 4 | How far the still moves when a zoom is refused |

## Materials

- **HUD and notices** (`HUDBackground`): the system HUD material (`NSVisualEffectView.Material.hudWindow`, blending behind the window, always active), clipped to the 14-point continuous corner, with a hairline border in the system separator colour, 1 point wide.
- **Reduce Transparency:** the HUD uses an opaque window background (`windowBackgroundColor`) instead of the material.
- **Increase Contrast:** the border is 2 points wide.
- The popover and windows use system materials.

## Colour

Semantic system colours only, so Light and Dark both follow the system:

- Primary and secondary label for text.
- The separator colour for hairlines.
- The user's accent colour for the current step dot and for toggles.
- System green for "Granted", system orange for warnings.
- Window background under Reduce Transparency.

## Motion

Durations in seconds (`Tokens.Motion`):

| Token | Seconds | What |
|---|---|---|
| `zoom` | 0.150 | The zoom transition: the still scales to its new size, ease-out |
| `zoomReduced` | 0.120 | The crossfade that replaces the zoom under Reduce Motion |
| `hudIn` | 0.120 | The HUD fades in |
| `hudOut` | 0.200 | The HUD fades out |
| `hudHold` | 1.2 | How long the HUD stays after the last key press |
| `hudHoldWithAction` | 4.0 | How long the first-takeover HUD stays, because it has a button |
| `setupToDemo` | 0.250 | The setup window crossfades to the demo |
| `refusalNudge` | 0.180 | The nudge of a refused zoom |
| `noticeHold` | 4.0 | How long the notice after an unclean exit stays |

With Reduce Motion, fades only: no scaling. `DisplayOptions` reads Reduce Transparency, Increase Contrast and Reduce Motion from the system once per draw; the gallery (`make screenshots`) overrides them, so every appearance can be drawn without changing a system setting.

## Symbols

SF Symbols, as the design specifies them: `checkmark.circle.fill`, `exclamationmark.triangle.fill`, `minus`, `plus`, `gearshape`, and the text-size family for the menu bar (`textformat.size`; `plus.magnifyingglass` where that family is unavailable). The menu bar glyph is a template image, not a bare magnifier, because Spotlight sits beside it. These names are not yet tokens in `DesignTokens.swift`.

## Components

- **A menu bar extra** with a window-style popover, 320 points wide: the frontmost app first, then the zoomed apps, then "Restore all windows", Settings and Quit.
- **A grouped form** for Settings.
- **A three-segment stepper**, 28 points high, for an app's zoom: minus, the percentage, plus.
- **The HUD**: app icon, app name, percentage and step dots; it ignores the pointer and never takes focus.
- **Notices** on the HUD background, at the top centre of the main display.
- Lists and rows, not cards. Nothing of ours decorates the zoomed picture: no border, no badge.

## Appearance checks

Every surface is checked in Light, Dark, Increase Contrast and Reduce Transparency before release, with `make screenshots`.
