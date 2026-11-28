# Gate spike results

Measured on macOS 27.2.1, Apple silicon, 16-inch built-in display at "looks like 1728x1117", on 2026-11-28.

## G0 Reflow, motivating app (`spikes/g0-reflow.swift sh.brew.app`)

Window: 1728x1084 (maximized).

| Step | Size needed | Size accepted | Result |
|---|---|---|---|
| 110% | 1571x985 | 1571x985 | accepted |
| 125% | 1382x867 | 1382x867 | accepted; the three panes re-lay out (`g0-homebrew-size-for-125.png`) |
| 150% | 1152x723 | 1152x732 | clamped: the app's minimum height is 732 points, 9 more than needed |
| 175% | 987x619 | 987x732 | clamped by the same minimum height |

The window returned to 1728x1084 exactly. The largest fixed step that fits this window is 125%; the largest zoom that fits is 148% (1084 / 732).

## G1 Virtual display (`spikes/g1-virtual-display.m`)

A HiDPI virtual display of 1382x892 points (2764x1784 pixels) was created in about 225 ms, accepted a placement touching the main display only at its bottom-right corner, had its own 30-point menu bar, moved no other window, and was removed cleanly. 120 Hz modes are accepted.

## G2 Capture (`spikes/g2-capture.m`)

With wallpaper, desktop and menu bar windows excluded and a clear background colour, empty areas of the capture have alpha 0. Time from a window's content change to frame delivery: mean 16.9 ms, p95 25.2 ms at 60 Hz; mean 10.8 ms, p95 17.2 ms at 120 Hz (n=40 each). With the capture cropped to the usable area and only the spike's own window kept, an idle second delivered 2 frames and 115 idle notices. Cropping with other apps' full-display overlays kept has not been measured separately.

## G3 Bridge, lite (`spikes/g3-bridge.m` with `spikes/fixture.m`)

The fixture's window moved to a 125% virtual display with one 2 ms Accessibility call and returned to its exact frame. 30 of 30 clicks posted at the pointer's position on the virtual display reached the fixture; typed text arrived in its text field; the system cursor over the text field was the I-beam; the entry test returned "the picture owns the point". The picture on the real display trailed the window itself by a mean of 11.2 ms (median 11.0, p95 17.0, n=30), both ends observed through ScreenCaptureKit. `g3-presented-125.png` is a screenshot of the real display.
