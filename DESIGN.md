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
| `hair` | 2 |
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
| `control` | 6 | A control the tool draws itself: the popover's stepper |

## Sizes

Fixed sizes in points (`Tokens.Size`):

| Token | Value | Use |
|---|---|---|
| `hud` | 230 × 56 | The HUD |
| `hudMaxWidth` | 440 | The widest a one-line HUD grows |
| `noticeMaxWidth` | 520 | The widest a notice gets; a notice with buttons is always this wide |
| `popoverWidth` | 320 | The menu bar popover |
| `popoverRow`, `popoverVisibleRows` | 36, 6 rows | One zoomed-app row in the popover, and how many show before the list scrolls |
| `rowIcon`, `frontmostIcon` | 20, 32 | The icon of a row in the popover and the Settings table, and of the popover's frontmost row |
| `setupWindow` | 520 × 340 | The setup window, not resizable |
| `stepDot` | 6 | Each of the HUD's five step dots |
| `stepDotCurrentScale` | 4/3 | The current step dot is drawn at 8 points: size as well as colour, for the Graphite accent |
| `hudIcon` | 32 | The app icon in the HUD |
| `stepperHeight` | 28 | The three-segment stepper |
| `stepperSegment` | 24 | The width of the stepper's minus and plus segments |
| `hudOffsetFromWindowTop` | 24 | The HUD sits this far below the zoomed window's top edge |
| `refusalNudge` | 4 | How far the still moves when a zoom is refused |
| `stepperValue` | 40 | The least width of the stepper's percentage, so the buttons do not move between 100% and 110% |
| `permissionIcon`, `permissionGlyph` | 28, 22 | A permission row's icon in the setup window, and the symbol inside it |
| `keycap` | 44 | One keycap of the demo instruction |
| `demoRow`, `demoRowGlyph` | 32, 16 | One row of the demo's sample list, and its symbol |
| `noticeIcon` | 18 | The symbol that leads a notice |
| `controlHeight` | 22 | The height of a regular system button, for the one button the tool draws itself |
| `settingsWidth`, `settingsHeight` | 520, 560 | The Settings window; the height is where it opens before it remembers its own |
| `settingsZoomColumn`, `settingsOwnerColumn`, `settingsRemoveColumn` | 44, 116, 80 | The columns of the Settings table |

The menu bar item with its warning badge has its own three values (`Tokens.StatusIcon`): a 22 × 18 canvas, the glyph at 16 × 13 inside it, and the badge at 10 × 9 in the glyph's lower right corner.

## Materials

- **HUD and notices** (`HUDBackground`): the system HUD material (`NSVisualEffectView.Material.hudWindow`, blending behind the window, always active), clipped to the 14-point continuous corner, with a hairline border in the system separator colour, 1 point wide.
- **Reduce Transparency:** the HUD uses an opaque window background (`windowBackgroundColor`) instead of the material.
- **Increase Contrast:** the border is 2 points wide. Every separator and border the tool draws takes its width from `DisplayOptions.separatorWidth`.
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

With Reduce Motion, fades only: no scaling. The setup window's crossfade to the demo moves nothing, so it runs with Reduce Motion too. `DisplayOptions` reads Reduce Transparency, Increase Contrast and Reduce Motion from the system once per draw; the gallery (`make screenshots`) overrides them, so every appearance can be drawn without changing a system setting.

## Symbols

SF Symbols, as the design specifies them: `checkmark.circle.fill`, `exclamationmark.triangle.fill`, `minus`, `plus`, `gearshape`, and the text-size family for the menu bar (`textformat.size`; `plus.magnifyingglass` where that family is unavailable). The menu bar glyph is a template image, not a bare magnifier, because Spotlight sits beside it. These names are not yet tokens in `DesignTokens.swift`.

## Components

- **A menu bar extra** with a window-style popover, 320 points wide: the frontmost app first, then the zoomed apps, then "Restore all windows", Settings and Quit.
- **A grouped form** for Settings.
- **A three-segment stepper**, 28 points high, for an app's zoom: minus, the percentage, plus.
- **The HUD**: app icon, app name, percentage and step dots; it ignores the pointer and never takes focus.
- **Notices** on the HUD background, at the top centre of the first real display. A notice with buttons has the way out first and the action last. The action ("Try again") is the one control the tool draws itself, filled with the accent colour (`NoticePrimaryButtonStyle`): a notice's panel never becomes key, and a system button shows its accent only in a key window.
- Lists and rows, not cards. Nothing of ours decorates the zoomed picture: no border, no badge.

## Appearance checks

Every surface is checked in Light, Dark, Increase Contrast and Reduce Transparency before release, with `make screenshots`.
