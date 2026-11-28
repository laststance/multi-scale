# Gates

A gate is a question the build must answer before it is trusted, with a pass condition fixed in advance. A failed gate changes the plan; it is not worked around silently. The gates and what happens when one fails are defined in [designs/per-app-zoom.md](designs/per-app-zoom.md) ("Gates before the build is trusted").

Test machine for every result below: macOS 27.2.1, Apple silicon, 16-inch built-in display at "looks like 1728x1117", one display, "Displays have separate Spaces" on. Live gates touch only the fixture app (`multi-scale-fixture`), except G0, which was run against the motivating app before any window was moved by the product. The development builds run under the terminal's own permission grants.

"not run yet" means no result has been recorded. "OPEN" means the gate cannot be closed without the owner.

## Summary

| Gate | Question | Pass condition | Command | Result | Date |
|---|---|---|---|---|---|
| G0 Reflow | Does the motivating app re-lay out when its window shrinks to 1/1.25 of its frame? | The window accepts the size, and a text block wraps earlier | `spikes/g0-reflow.swift sh.brew.app` | **Pass.** 110% and 125% accepted and re-laid out; 150% and 175% clamped by a 732-point minimum height, so a maximized window tops out at 148%. The window returned to 1728x1084 exactly. | 2026-11-28 |
| G1 Virtual display | Can a HiDPI virtual display be created, placed and destroyed cleanly on macOS 27? | Created with the requested HiDPI mode and the expected usable area; the pointer stays out during normal movement; destroyed with no leftover display | `spikes/g1-virtual-display.m` | **Pass.** 1382x892 points (2764x1784 pixels) created in about 225 ms, placed touching the main display only at a corner, its own 30-point menu bar, no other window moved, removed cleanly. The fence that keeps the pointer out is part of the event tap and is not run yet. | 2026-11-28 |
| G2 Capture | Does display capture with wallpaper excluded give a transparent background, and how late are frames? | Transparent background; added latency measured and recorded | `spikes/g2-capture.m` | **Pass.** Alpha 0 in empty areas. Content change to frame: mean 16.9 ms, p95 25.2 ms at 60 Hz; mean 10.8 ms, p95 17.2 ms at 120 Hz (n=40 each). | 2026-11-28 |
| G3 Interaction | Do clicks, typing and menus reach the right target? | The interaction script ten times with zero wrong-target actions and no lost focus, through the running tool, with two fixture processes logging every event | `make gates` | First bridge run (lite, below): 30 of 30 posted clicks reached the fixture. The full gate through the product: not run yet. | 2026-11-28 (lite) |
| G4 Feel | Is it pleasant to use? | The owner prefers the zoomed app after ten minutes; added click-to-highlight delay at the 95th percentile at or under 50 ms (a proposed threshold) | by hand, with the owner | **OPEN**: needs the owner. | not run yet |
| G5 Unclean exit, development build | Do windows come back when the tool is killed? | `kill -9` while a window is zoomed; every window back at its journaled frame within two seconds | `kill -9` of the agent while a fixture window is zoomed; the restore is timed from the log | **Pass.** The zoomed window was back at its exact frame about 150 ms after the kill. | 2026-11-29 |
| G5 Unclean exit, installed bundle | The same, for `~/Applications/multi-scale.app` under its own grants, with restore-only started through Launch Services | As above | `make install`, grant both permissions, then as above | **OPEN**: waits for the owner's permission grant ([issue #11](https://github.com/laststance/multi-scale/issues/11)). | not run yet |

## G3, first bridge run (lite)

`spikes/g3-bridge.m` with `spikes/fixture.m`, 2026-11-28. This run posted events itself; it did not go through the product's event tap, so it does not close G3.

- The fixture's window moved to a 125% virtual display with one 2 ms Accessibility call and returned to its exact frame.
- 30 of 30 clicks posted at the pointer's position on the virtual display reached the fixture.
- Typed text arrived in its text field. The system cursor over the text field was the I-beam.
- The entry test returned "the picture owns the point".
- The picture on the real display trailed the window itself by a mean of 11.2 ms (median 11.0, p95 17.0, n=30), both ends observed through ScreenCaptureKit.

The full G3 adds: two windows of one app, a context menu, a real window overlapping the zoomed one, a click-through window from another process above the picture, two overlapping zoom levels in both orders, and a desktop switch. Not run yet.

## Display loss probe

`spikes/g5-display-loss.sh`, 2026-11-28. Not a pass-or-fail gate: a measurement that decided where the virtual displays live. The process that owned a 125% virtual display was ended with `kill -9` while the fixture's window was on it.

| Observed | Before | On the virtual display | After the kill |
|---|---|---|---|
| Window frame | (220,225 900x632) | (1904,1301 720x505) | (220,225 720x505) |
| On screen, per the window server | yes | yes | no |
| Windows the app reports through Accessibility | 1 | 1 | 0 |
| Desktop holding the window | 5, the current one | the virtual display's | 4, the first of 17 |
| Pointer | on the real display | (1984,1409), on the virtual display | (1727,1116), the real display's bottom-right corner |

A private call to move the window to the current desktop had no effect. So a window on a display that vanishes leaves the current desktop and Accessibility's reach, and the pointer lands on the corner where the two displays touched. This is why a separate process, `multi-scale-keeper`, holds the virtual displays ([how-it-works.md](how-it-works.md#why-a-keeper)).

## Restore after `kill -9` of the agent

2026-11-29, development build under the terminal's grants. With the keeper holding the virtual displays, `kill -9` of the agent started restore-only mode, which put the zoomed window back at its exact frame in about 150 ms. This is the G5 result for the development build above. The same run for an installed bundle under its own grants is [issue #11](https://github.com/laststance/multi-scale/issues/11).

## Other measurements

| What | Command | Result | Date |
|---|---|---|---|
| Zoom keys in app menus | `spikes/ax-menu-keys.swift` | Terminal: 325 items, 558 ms, owns ⌘ +, ⌘ − and ⌘ 0. Finder: 287 items, 75 ms, uses ⌃ ⌘ 0 and ⌃ ⌥ ⌘ 0. The motivating app: 158 items, 92 ms, no zoom keys. | 2026-11-28 |
| First zoom of a session | development build, timed during the build | About 3 seconds, because the display slots are created then; later steps well under a second | 2026-11-29 |
| Time to first zoom from a fresh clone (target 2 to 5 minutes) | stopwatch, from the README's quick start | not run yet | not run yet |
| Pointer warp per event at 120 Hz | not decided | not run yet | not run yet |
| CPU and frames while a zoomed window is still (under 2% of one core over 10 s; no complete frame in 5 s) | `make gates` | not run yet | not run yet |
| The zoom transition, recorded at 120 fps | `make gates` | not run yet | not run yet |
