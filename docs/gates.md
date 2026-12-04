# Gates

A gate is a question the build must answer before it is trusted, with a pass condition fixed in advance. A failed gate changes the plan; it is not worked around silently. The gates and what happens when one fails are defined in [designs/per-app-zoom.md](designs/per-app-zoom.md) ("Gates before the build is trusted").

Two test machines. The first, for every result below unless it says otherwise: macOS 27.2.1, Apple silicon, 16-inch built-in display at "looks like 1728x1117", one display, "Displays have separate Spaces" on. The second, named "the virtual machine": macOS 26.5.2 in a Lume virtual machine on the same Mac, one display at 1920x1080 at 1x, the Dock visible, nothing else running, built there from source with the Command Line Tools (Swift 6.3.3). Live gates touch only the fixture app (`multi-scale-fixture`), except G0, which was run against the motivating app before any window was moved by the product. The development builds run under the terminal's own permission grants.

"not run yet" means no result has been recorded. "OPEN" means the gate cannot be closed without the owner.

## 2026-12-04 — assistive visual windows

Measured in the Cua VM `local:codebook-qa` with VoiceOver enabled through Command-Fn-F5. VoiceOver draws two relevant windows: a display-sized transparent window owned by `com.apple.VoiceOver` at layer 2997 and its caption panel at layer 3000. The display-sized window was previously caught by the rule that hides foreign display-sized overlays, so the VoiceOver cursor could not appear in a zoomed window's picture. The caption panel was small enough to pass that rule already. `SCShareableContent` reports the owning bundle identifier as `com.apple.VoiceOver`. Full Keyboard Access uses `com.apple.KeyboardAccessAgent`. Hover Text is owned by `com.apple.accessibility.AXVisualSupportAgent` (`hoverTextWindow`, layer 3002); the earlier assumed `com.apple.AccessibilityVisualsAgent` remains allowed as a related system visual process. Interactive verification inside a zoomed fixture is complete: VoiceOver's focus ring and caption, the Full Keyboard Access ring, and the magnified Hover Text panel were visible in the zoomed picture. Hover Text verification used a bundled fixture whose test window overrides `constrainFrameRect(_:to:)`; ordinary bundled apps currently expose the separate window-move defect tracked in issue #65.

## 2026-12-05 — capture startup overlapped with the stills

The level's capture now starts before the stills are taken, so ScreenCaptureKit's startup overlaps the screenshots instead of starting after them (`fix/issue19-overlap`). Run in the Cua VM `local:codebook-qa`. `multi-scale-gates steps` passed three times in a row. Step times were 589/432/496/401 ms, 458/358/499/355 ms, and 423/307/475/434 ms for 110/125/150/175%. Reset returned `(220,260 900x600)` exactly and no capture-service pipe was left open. The ordering is pinned by the unit test "A level's capture starts before the stills so its startup overlaps them". The first machine still has to repeat these measurements.

## 2026-12-04 — zoom-step performance in the virtual machine

Run in the Cua VM `local:codebook-qa` on `perf/speculative-slots`, after startup slot preparation. `multi-scale-gates steps` passed three times in a row. Step times were 457/385/484/353 ms, 500/365/531/313 ms, and 460/363/473/291 ms for 110/125/150/175%. A follow-up run that also stepped down measured 191 ms to 150%, 474 ms to 125% and 391 ms to 110%. Reset returned `(220,260 900x600)` exactly and no capture-service pipe was left open. The first machine still has to repeat these measurements.

## 2026-12-02 — arrangements of issue #12 (separate Spaces off, second display)

Run in the lume VM `multi-scale-qa` on `0a4a999`.

**"Displays have separate Spaces" turned off** (`spans-displays=1`, after a
reboot): **all 6 gates passed** with the same quality as the default
arrangement — exact frames at every step, keys end to end, `kill -9` recovery
at 120 ms with the notice small and on the real display, hang resilience, demo.

**A second real display**: a CGVirtualDisplay with vendor/product numbers
other than the tool's own, which the product treats as a real display
(1280x800 placed right of the main 1920x1080). A fixture window on each
display zoomed onto a level anchored at *its own* display's corner (the
second display's level at x=1920, beside it). **Unplug while zoomed** (the
display process killed): within one second both windows were back at real
frames (the first at its exact journaled frame, the second where macOS put
it on the surviving display), the configuration settled in 500 ms, and each
window was zoomed again on the real display it was then on — the design's
rule exactly. The second display's level display was torn down; idle slots
macOS had displaced were put back or accepted.

Honest limit: the second display is virtual at the hardware layer, so
electrical unplug timing and hardware HiDPI scaling chains are not exercised;
everything the arrangement logic decides is.

## 2026-12-02 — validation on `c7e33f1` (the keys judged by the app they go to)

Run in the lume VM `multi-scale-qa` (macOS 26.5.2, Swift 6.3.3), on the exact
HEAD with the identity-pinned shortcut judgment. **All 6 gates passed** — the
keys among them, which the first run of this change failed (the fixture stayed
at 100%: an unbundled app was missing from the shortcut facts, fixed in
`c7e33f1`). The keys gate then passed end to end: Command-plus 110%, five quick
presses 175%, Command-minus 150%, Control-Command-plus 175%, Command-0 back at
the exact frame, the panic chord putting the zoomed window back exactly, no
modifier left held. The demo zoomed the tool's own demo window to 110% and 125%
through the pinned path, and the crash gate's restore was exact at 120 ms with
the notice small and on the real display.

## 2026-12-02 — validation on `de71921` (PR #48, issue eradication)

Run in the lume VM `multi-scale-qa` (macOS 26.5.2, Swift 6.3.3), on the exact
HEAD of the issue-eradication branch. **All 6 gates passed**: first zoom 2.1 s
then 0.7–1.0 s a step, five quick presses to 175%, 30 of 30 clicks through the
bridge across 5 crossings, the window back at its exact frame 125 ms after
`kill -9`, `status` answering in 4.4 s while three zoomed apps were stopped for
30 seconds, and the first-run demo with the HUD over the picture on the real
display. This run covers the branch's bridge change (#35: the list is adopted
with the picture frame) and the reset ordering change (#28) — the exact frames
came back in every gate that measures them.

## 2026-12-02 — final validation on `880c3f1` (merge candidate, PR #45)

Run in the lume VM `multi-scale-qa` (macOS 26.5.2, Swift 6.3.3), on the exact
merge HEAD. **All 6 gates passed** — including `kill -9` recovery, hang
resilience (status answers in ~4.4 s while three zoomed apps are unresponsive),
and the first-run demo. Earlier confirmations of the same gates passed on the
preceding validation HEADs `575b27b` and `f595abc` during the same hardening
series.

## Summary

| Gate | Question | Pass condition | Command | Result | Date |
|---|---|---|---|---|---|
| G0 Reflow | Does the motivating app re-lay out when its window shrinks to 1/1.25 of its frame? | The window accepts the size, and a text block wraps earlier | `spikes/g0-reflow.swift sh.brew.app` | **Pass.** 110% and 125% accepted and re-laid out; 150% and 175% clamped by a 732-point minimum height, so a maximized window tops out at 148%. The window returned to 1728x1084 exactly. | 2026-11-28 |
| G1 Virtual display | Can a HiDPI virtual display be created, placed and destroyed cleanly on macOS 27? | Created with the requested HiDPI mode and the expected usable area; the pointer stays out during normal movement; destroyed with no leftover display | `spikes/g1-virtual-display.m` | **Pass.** 1382x892 points (2764x1784 pixels) created in about 225 ms, placed touching the main display only at a corner, its own 30-point menu bar, no other window moved, removed cleanly. The fence that keeps the pointer out is part of the event tap and is not run yet. | 2026-11-28 |
| G2 Capture | Does display capture with wallpaper excluded give a transparent background, and how late are frames? | Transparent background; added latency measured and recorded | `spikes/g2-capture.m` | **Pass.** Alpha 0 in empty areas. Content change to frame: mean 16.9 ms, p95 25.2 ms at 60 Hz; mean 10.8 ms, p95 17.2 ms at 120 Hz (n=40 each). | 2026-11-28 |
| G3 Interaction | Do clicks, typing and menus reach the right target? | The interaction script ten times with zero wrong-target actions and no lost focus, through the running tool, with two fixture processes logging every event | `multi-scale-gates bridge` | **Pass, with a reduced script.** Through the running tool, with posted input: 30 clicks on the pictures of two fixture processes at 125% and 150%, each sent with the pointer on the level of the fixture it aimed at, and each fixture counted every click aimed at it, across 5 crossings between the levels (until the full review of the branch the gate made three and reported five; it makes five since, with the same result); typed text arrived; moving off a picture returned the pointer to the real display; both windows went back to their exact frames. On 2026-11-30, in the virtual machine with the code of `main` after pull request #39, the script ran ten times in a row and passed every time: 300 clicks, each fixture counting every one aimed at it, across 50 crossings. The gate counts the clicks per fixture; it does not record where each single click landed. Not in the script yet: a context menu, a real window overlapping a zoomed one, a desktop switch. See "G3 through the product" below. | 2026-11-30 |
| G4 Feel | Is it pleasant to use? | The owner prefers the zoomed app after ten minutes; added click-to-highlight delay at the 95th percentile at or under 50 ms (a proposed threshold) | by hand, with the owner | **OPEN**: needs the owner. | not run yet |
| G5 Unclean exit, development build | Do windows come back when the tool is killed? | `kill -9` while a window is zoomed; every window back at its journaled frame within two seconds | `multi-scale-gates crash` | **Pass.** The zoomed window was back at its exact frame 130 to 230 ms after the kill (five runs). Restore-only ended by itself and no virtual display was left. | 2026-11-29 |
| Zoom steps | Does a window leave for its level's display, does its picture stay on screen, and is a reset exact? | 110, 125, 150 and 175 percent in turn: the window is on a virtual display with the size of that step, and the screen shows it at its place, live (the fixture changes its colour after each step, and the screen has to show the new one); out gives 150; reset returns the exact frame | `multi-scale-gates steps` | **Pass.** At every step the window was on its level's display with the step's size (818x546, 720x480, 600x400, 514x360; the fixture does not get lower than 360 points) and its live picture on screen; reset returned (220,260 900x600) exactly. The gate also counts the pipes of `replayd` before and after its changes of level: none was left open (see "The pipes of the capture service"). | 2026-11-29 |
| Zoom keys | Do the keys work through the event tap? | In an app without its own zoom keys: Command-plus gives 110%; five quick presses end at 175%; Command-minus and Control-Command-plus step; Command-0 resets to the exact frame; Control-Option-Command-0 puts a zoomed window back; no modifier key is left held | `multi-scale-gates keys` | **Pass.** | 2026-11-29 |
| First-run demo | Does the tool survive zooming its own window, and do its own windows open where they can be seen? | The setup window at 110% and 125% with the HUD over its picture on the real display; "Done" puts it back and then closes it; with a zoomed app in front, the popover and Settings open on the real display; quit with Settings open ends the agent with status 0 | `multi-scale-gates demo` | **Pass** in the virtual machine. Not run on the first machine. With the fix removed it fails at the first step. | 2026-11-29 |
| Apps that stop answering | Does the tool stay usable while zoomed apps hang, and do their windows come back afterwards? | Three zoomed fixture processes stopped for 30 seconds: the agent still runs, `multi-scale status` answers within 8 seconds, and after they run again a reset returns each exact frame | `multi-scale-gates hang` | **Pass.** `status` answered in 4.4 s; without the limit of one periodic check in waiting it took 16.7 s and the gate failed. | 2026-11-29 |
| G5 Unclean exit, installed bundle | The same, for `~/Applications/multi-scale.app` under its own grants, with restore-only started through Launch Services | As above | By hand, because `multi-scale-gates crash` starts the build beside itself and never the installed app: `make install`; open the app and grant both permissions; zoom an app with ⌘ +; `kill -9 $(pgrep -x multi-scale)` (the keeper has another name and lives on). Pass: the window is back at its frame within two seconds, the notice about the unexpected quit shows, `~/Library/Logs/multi-scale/keeper.log` says that restore-only was started, and, once that notice has gone (it leaves by itself after four seconds; while it is up, restore-only mode still holds the lock, and the command would say that the restore did not answer), `multi-scale restore` answers "nothing to restore" with exit code 0. (`multi-scale status` is no check here: the agent is gone after the kill, and without it `status` ends with exit code 4, whatever it says about the windows) | **Pass** in the virtual machine at `887370e`. The grants were seeded into the TCC database of the virtual machine directly (its System Integrity Protection is off, so the database can be written; the rows name the bundle's own identifier and the build's own code directory hash, and the agent then reported both permissions granted under its own identity — what the owner's clicks would have produced). macOS 26 also asked once for its new screen-access consent, which was given. The window was back at its exact frame; the notice about the unexpected quit was read in the window server's own list at x:700 y:54 w:520 h:44 — small and on the real display — and a capture of the screen shows it rendered and readable; `multi-scale restore` answered "nothing to restore" with exit code 0. The first try at this verification found that the notice never reached the screen at all: measured right when it was made, it grew to 776 points on a later layout pass and past the screen's edge. Fixed in `887370e`; the `crash` gate now reads the notice window's frame and wants it small and within the real display. | 2026-12-02 |

## The live gates in the virtual machine

2026-11-29, `multi-scale-gates` with no arguments, development build. Four gates ran three times in a row and passed each time; after the design review's changes all five ran twice in a row and passed each time; after the code review's changes all six did. After the ship review's changes all six passed again, twice: the window was back 167 ms and 160 ms after the kill, and `status` answered 4.4 s into the hang both times. After the changes made on the pull request all six passed once more, in the machine freshly started: the window was back 119 ms after the kill, and `status` answered 4.5 s into the hang. After the repairs that answered the pull request's reviews they passed again, twice, with 120 and 128 ms and 4.5 s. After the third round of those reviews: 122 ms and 4.5 s, and 140 ms and 4.5 s with its last two repairs. After the fourth: 139 ms and 4.5 s, and 122 ms and 4.6 s with its last two repairs (`7713136`). After the full review of the branch (`c4ac517`): 117 ms and 4.5 s. After the repairs that followed it (`d8ed37b`, `b485528`): 120 and 121 ms, 4.5 and 4.4 s. On the journal hardening branch (`a5aa3e1`), built there from source: all six passed once more — the window was back 168 ms after the kill, and `status` answered 4.7 s into the hang. After the eradication work of issue #30, at `887370e`: all six passed — the window was back 150 ms after the kill, the notice of the unexpected quit was small and on the real display (now part of the gate), and `status` answered 4.5 s into the hang.

| Gate | Result in the virtual machine |
|---|---|
| `steps` | Pass. First zoom 1.7 to 3.0 s, a step to a percentage not in use 0.6 to 1.8 s, over every run of the day. The slow runs came with a busy machine, not with slower code: the build from before the design review's last changes was as slow in the same minutes, and the last build of the day measured 3.0 s and up to 1.7 s right after a series of other flows, then 2.1 s and 0.7 to 1.1 s a few minutes later, the same as the build before it in the same minutes. One first zoom took 5.9 s: the first of all after the virtual machine had been started and a build made (see "The findings that were left open, seen live"). Reset returned (220,260 900x600) exactly. |
| `keys` | Pass. Command-plus 110%; five quick presses 175%; Command-minus and Control-Command-plus; Command-0 back to the exact frame. |
| `bridge` | Pass. 30 of 30 clicks on the pictures of two fixture processes at 125% and 150%, 5 crossings between the levels; typed text arrived; the pointer returned to the real display. |
| `crash` | Pass. Window back at its exact frame 120 to 145 ms after `kill -9` of the agent in the first three runs (100 to 925 ms over every run in the virtual machine; the 925 ms was a single run, and every other one was under 440 ms); restore-only ended by itself; none of the tool's displays left. The gate counts the tool's own displays, so a Mac with two real displays passes too. |
| `demo` | Pass. The tool zoomed its own setup window to 110% and 125%, with the HUD on the real display over the picture; "Done" put the window back and then closed it, with nothing zoomed and no window away; with a zoomed app in front, the popover and Settings opened on the real display; quit with Settings open ended the agent with status 0 and the fixture's window at its exact frame. |

What the virtual machine adds to the first machine's results:

- **A second macOS version.** The private virtual display API, the capture and the event tap work on macOS 26.5 as they do on 27.2.
- **A machine nobody else uses.** On the first machine other automation moved the pointer and put windows in front of the fixture; here every failure was the product's or the gate's own.
- **A visible Dock and a 1x display.** With the Dock visible, the real display's usable area differed for a moment while the display slots were created, and the engine put every window back and zoomed again. A change of the real displays now counts only when it lasts 0.3 seconds.
- **The zoom transition on a recording**, below.

- **The gates three times in a row.** The first such run failed in its last gate, and every gate after it: the gates shared one state folder, the previous gate's keeper ended a few seconds later and removed the socket file at a path that by then belonged to the next gate's keeper, so restore-only could not reach the keeper and the displays were held for ever. The keeper now removes only its own socket file, a restore it started itself lets the displays go when it ends with every window back, and each gate has a state folder of its own.

What it found in the gates themselves: typed characters must be sent as the keys that produce them (an event that only carries the character was not typed in the virtual machine), and a posted click does not bring another app forward, here or on the first machine, so the gate types into the fixture that is already in front.

## The real panels in the virtual machine

2026-11-29, during the design review of the built interface. The gallery draws every state of every surface, but in windows that never become key and that no app is zoomed behind. So the HUD, the popover, the first-run demo and Settings were also opened in the running tool, with screenshots (`screencapture -x`) and with the windows' frames read through Accessibility.

What it showed that the pictures could not:

- **The first Command-plus of the first-run demo ended the agent** (`EXC_BREAKPOINT`, "Must only be used from the main thread", in `-[NSWMWindowCoordinator clearDisplayAffinityForWindow:]`). The demo zooms the tool's own window, and an Accessibility request to the own process is served by AppKit on the calling thread, which was the engine's queue. Seen again when `quit` moved a Settings window of the tool off a level's display. Fixed: such requests run on the main thread.
- **The demo's second step was refused** with "110% is already the largest zoom its windows allow", and **its HUD could not be seen**: the tool's picture, as large as the screen, and its HUD counted as windows of the app being zoomed. Fixed: of the tool's own windows only those with a title bar count.
- **"Done" left the tool zoomed** at 110% with one window "waiting to be restored": the window closed while its reset was on its way. Fixed: the reset finishes first.
- **Settings opened at (-1028,1157)**, on one of the tool's own displays, when a zoomed app was in front: a window is centred on the main screen, and that is the zoomed app's display. Fixed: the tool's windows go to a real screen.
- **The popover opened at the zoomed size, through the picture**, when its item was pressed through Accessibility, as the keyboard and VoiceOver do: while a zoomed app is in front, the active menu bar is the one of the tool's display. A click on the item of the real display's menu bar was not affected. Fixed: the popover opens under the same item on the real display.
- **The menu bar on the real display is dimmed while a zoomed app is in front.** Its menus and items work with one click: a click on the app's menu title opened the menu on the real display at its normal size, and a click on the tool's item opened the popover there. Not fixed ([issue #14](https://github.com/laststance/multi-scale/issues/14)); `SLSSetActiveMenuBarDisplayIdentifier` with the real display's identifier returned 0 and changed nothing.

With real key presses in the setup window: Command-plus gave 110%, a second one 125%, Command-minus 110%, and "Done" left nothing zoomed, no window away, and the agent running. The gate `demo` repeats this without posted input.

Checked in Light appearance with Keyboard Navigation on. Dark, Increase Contrast, Reduce Transparency, a pass with the keyboard alone and VoiceOver are [issue #20](https://github.com/laststance/multi-scale/issues/20).

## Apps that stop answering

2026-11-29, during the code review, development build in the virtual machine. Three fixture processes were zoomed to 125% and then stopped (`kill -STOP`), first by hand for 75 and 120 seconds, then as the gate `hang` for 30.

| | Before the fix | After |
|---|---|---|
| `multi-scale status`, asked 60 s into the hang | answered after 32.1 s | answered after 3.8 s |
| The same, 30 s into the hang (the gate) | 16.7 s, with the fix taken out again: the gate fails | 4.4 s: the gate passes |
| The agent after 75 s and after 120 s | running | running |
| After the apps ran again | three resets at once, no window away | the same |

What it showed: the periodic check asks every zoomed app, and an app that does not answer costs one second. With three such apps a check took longer than the two seconds to the next one, and the checks queued up without end. Everything else waited behind them, about half as long as the hang had lasted: here a question from the command line, in real use a zoom key for a healthy app. Now one check waits at most.

What it did not show: the code review expected the keeper to end the agent in this case, because a busy engine cannot answer the heartbeat's question. It did not, before or after. The heartbeat stops only when one piece of the engine's work takes longer than about 15 seconds, and here each took three. The engine now also counts every request that comes back as a sign of life, which covers that case; it was not reproduced.

## A still window

2026-11-29, during the ship review, development build in the virtual machine. The design asks that a zoomed window that is still costs almost nothing: no frame with a new picture in 5 seconds, and under 2% of one core over 10 seconds. The agent ran with `MULTI_SCALE_TRACE_FRAMES=1`, which logs every five seconds how many frames a level's capture delivered and what the newest one reported as changed. CPU is the agent's own CPU time over 10 seconds.

| Zoomed window | Frames with a new picture | CPU of the agent |
|---|---|---|
| The fixture, text field in focus, before the changes below | 60 a second | 3.0% of one core |
| Calculator, nothing moving | 0 to 2 in 5 seconds (two runs: none at all after the first 5 seconds in one; up to 2 in 5 seconds in the other) | 1.2% and 1.8% |
| The fixture, text field in focus | 60 a second, each reporting exactly the window's rectangle as changed | 2.9% |

What it showed:

- **A window with a blinking insertion point is not still.** The fixture's text field keeps the capture at 60 frames a second, and every frame names the window's rectangle as changed. The fixture has no timer and no animation of its own; the insertion point of a focused text field is the one thing in it that moves. The tool mirrors it, as it must. With Calculator, which has no insertion point, the capture is quiet.
- **The capture got a new filter every two seconds, changed or not.** Now it gets one only when the list of windows it leaves out has changed.
- **A frame that says nothing changed is left alone.** A frame whose list of changed rectangles is empty is the picture already on screen.

What is still open, in [issue #22](https://github.com/laststance/multi-scale/issues/22): with Calculator the capture still delivered up to two frames in five seconds that reported the whole picture as changed, and the cause was not found; and none of this was measured on the first machine, whose numbers the design's limits were written for.

## A damaged record of moved windows

2026-11-29, during the code review, development build in the virtual machine. A fixture window at (220,260 900x600) was zoomed to 125%, so it stood on one of the tool's displays at (-1360,1294 720x480). Then `journal.json` was overwritten with text that is no journal, and the agent was killed with `kill -9`.

| Step | Result |
|---|---|
| 4 s after the kill | The window was back at (220,260 900x600); one display online; the damaged file kept as `journal.unreadable-<time>-<id>.json`; restore-only's result MS5001, "the record of moved windows could not be read; it was kept at ...", and its notice on screen |
| `multi-scale restore` while that notice was still up, with the record damaged once more | MS5001, "left changed: unknown; the record cannot be read and the restore did not run", fix "another multi-scale process may be at work: close its notice or wait a moment". Exit code 1. Before the fix: "nothing to restore", exit code 0 |
| `multi-scale status` with a damaged record and no agent | MS5001, fix "run `multi-scale restore`". Exit code 1; the file is left where it is |
| `multi-scale restore` with a damaged record and no agent | The file is moved aside; MS5001 names where it was kept. Exit code 1 |
| `multi-scale status` afterwards | "the agent is not running", 0 windows away. Exit code 4 |

The tool itself brought the window back onto the real display at its zoomed size, 720x480: without the record it does not know the real size. A moment later, when the tool's displays were removed, the window stood at its exact real frame. The fixture never sets its frame after its start, so that was macOS, which puts a window back where it stood when the set of displays is again one it has seen. The tool does not rely on it: its message says that a window may still have its zoomed size.

## The ship review's fixes, seen live

2026-11-29, virtual machine, development builds. Each flow ran first with the build from before the fixes (commit `c2bbac8`) and then with the fixes, with the same script (`vm-pass2.sh` and `vm-keeper-probe.sh`, kept with the other scripts of the day outside the repository).

| Flow | Before | After |
|---|---|---|
| TextEdit zoomed to 125%, every window closed (the app stays zoomed, its level goes), then Command-N | The new window was on the level's display, the level was back with one window, and the tool had no window on the real display: the document could be seen nowhere | The same, and the level's picture is on the real display (an ordinary window of the tool, 1920x972 at 0,30) |
| The fixture zoomed to 125%, `multi-scale quit`, then the tool started again with no command given | Five seconds later the fixture stood at its real frame, and `status` listed no zoomed app | Five seconds later the fixture was on its level's display at 720x480, and `status` listed it at 125% |
| `multi-scale quit` with the fixture at 125% | (not compared) | "restored 1 of 1 windows", exit 0; two seconds later the window at (220,260 900x600), the agent gone, none of the tool's displays left; the keeper's log has one clean end, no unclean one and no refused request; the keeper ended by itself |
| With the fixture zoomed, a second process says hello to the keeper as "the agent" under its own process number, names a script of its own as the program to start after a crash, and hangs up (`vm-keeper-probe.sh`) | The keeper ran the script, as its own child | The script did not run. The keeper started the tool beside it in restore-only mode, which found the agent alive and ended; the agent and its zoomed window were untouched |
| `make install`, `make install` again over the installed app, `make uninstall` | (not compared) | Each ended with exit 0. After each install `~/Applications` held `multi-scale.app` and nothing else; after the uninstall it was empty, and no process was left |

The six gates passed with the same build; see "The live gates in the virtual machine" above.

## The pipes of the capture service

2026-11-29, virtual machine. After six and a half hours of runs, `bridge` and `demo` failed in every run, with the build under test and with the build that had passed them earlier the same day: the second level of a run got no picture (MS3002). The system log named the cause in `replayd`, the capture service of macOS: `SCRemoteQueue_CreateSenderQueue: Unable to create FigRemoteQueueSender err=24`, too many open files. `lsof` showed 243 pipes open there, of the 256 files `replayd` may hold.

What leaves them open was counted in the machine freshly started, with `lsof -p` on `replayd` after each use. `spikes/replayd-pipes.swift` is the part that needs nothing of the tool; the scripts that drive the tool (`vm-fdleak.sh`, `vm-fdleak2.sh`, `vm-soak.sh`) are kept with the other scripts of the day, outside the repository.

| Use | Pipes left open in `replayd` |
|---|---|
| ScreenCaptureKit alone: two streams started and stopped in four orders, four rounds each | 0 |
| ScreenCaptureKit alone: a new filter (`updateContentFilter`), and the stop without waiting for the filter's answer, five rounds | 45, nine each round, still open after the process had ended |
| ScreenCaptureKit alone: a new filter, and the stop after its answer, five rounds | 0 |
| ScreenCaptureKit alone: a process that ends while its stream runs, or with a filter unanswered, five processes each | 0 |
| The tool: 125% and reset, ten times; quit while zoomed, five times; `kill -9` of the agent while zoomed, five times | 0 |
| The tool: two apps at 125% and 150%, each reset, four rounds | 0 |
| The tool before the fix: one app through 110%, 125%, 150% and reset | 54 after 10 changes of level; 36 after 20 in another run, with shorter pauses |
| The tool with the fix: the same, 30 changes of level | 0 |

One order of calls leaves a stream's nine pipes open for good, and a change of level made that order in 4 of 20 to 6 of 10 cases: the level that is left gets its new list of windows, and is stopped a moment later. With the stop held back until the list is answered, none stays open. The six gates passed with that build in the machine freshly started, and `steps` now fails when the number of pipes differs before and after its changes of level.

## The reviews' repairs, seen live

2026-11-29, virtual machine, development build of the commit that holds the repairs (`6bdba53`), with `vm-review-checks.sh` and `vm-lost-record.sh` (kept with the other scripts of the day, outside the repository). The six gates passed with the same build.

| Flow | Seen |
|---|---|
| The fixture at 125%, then the agent and the keeper both ended with `kill -9`, then `multi-scale restore` | "restored 1 of 1 windows", exit 0, the window at (220,260 900x600); no result file left in the state folder (each command has its own, and removes it) |
| The fixture at 125%, the agent ended with `kill -9` and the journal file removed while the keeper is held still, then the keeper goes on | Restore-only: "restored 0 of 0 windows", then "brought 1 windows without a record back from the tool's displays; 0 are still there". The window came onto the real display at (176,214) with its zoomed size, 720x480; the keeper removed every display. 0.2 s later macOS itself put the window at the frame it had before those displays existed, (220,260 900x600) |
| The fixture at 125%, its window resized from outside five times | The new size was in the journal 0.7 s later every time. The periodic check alone comes every two seconds |
| `multi-scale doctor` with the state folder under `/tmp` | "State folder: ms-review-home (in a folder outside the home folder)", and the same for the log; "Window numbers: the private function is present" |
| Two `multi-scale quit` at the same moment, the fixture at 125% | One: "restored 1 of 1 windows", exit 0. The other: "the multi-scale agent is already quitting, and putting its windows back (MS4001)", exit 4. The window at its exact frame |
| One app through 110%, 125%, 150% and reset, 30 changes of level | No pipe left open in `replayd`, and no zoom failed |

The second row shows something about macOS 26.5 that the tool does not rely on: when the displays went, the window returned to its old frame by itself.

After the third and the fourth round of the reviews the same six flows ran again, with the builds of `7a5ae36`, `345438b` and `7713136` and with the same results, and the six gates passed with each. Four flows are new (`vm-minimized-probe.sh`, `vm-quit-stray.sh`). Each ran with the build before the repair as well; the last column is the build of `345438b`:

| Flow | The build before | The build with the repair |
|---|---|---|
| A minimized window of the fixture on one of the tool's displays, the agent ended with `kill -9` and the journal file removed; then restore-only | "restored 0 of 0 windows", and every display removed with the window on one: its frame stayed (-1360,1294) for as long as it was in the Dock | "brought 1 windows without a record back from the tool's displays; 0 are still there". The window, still minimized, at (176,214) on the real display |
| A window of a second fixture process on the level's display, that process stopped, then `multi-scale quit` | "restored 1 of 1 windows", and every display removed with the other window on one | "a window is still on one of multi-scale's displays, and could not be moved (MS5001)", exit code 1. The fixture's own window is back at its exact frame, and the four displays stay. The log: "1 windows are still on the tool's displays; the displays are kept for the keeper's restore". Restore-only, started by the keeper, reports the same. (The third round's build kept the displays as well, and still answered "restored 1 of 1 windows" with exit code 0) |
| `multi-scale restore` while that restore's notice is up | "nothing to restore", exit code 0 | "the restore ended without saying what it did (MS5001)", exit code 1, with the fix "close its notice or wait a moment, then run `multi-scale restore` again" |
| The notice closed and the second process running again; `multi-scale restore` | Nothing was left to do | "nothing to restore", exit code 0. The log: "brought 1 windows without a record back from the tool's displays; 0 are still there". One display online |

How a minimized window looks to macOS 26.5 was measured before the repair was written (`winprobe.swift`, kept with the scripts): the window server lists it with the frame it had and shows nothing of it; AppKit's list of the windows on all desktops leaves it out; Accessibility lists it, and moved it to (300,300) while it was minimized. The same listing held 19 windows of the fixture process, 18 of them not on screen, among them four strips at the top of each display: "every window the window server knows" cannot be the rule for what keeps a display.

Not seen live: a window on another desktop (the virtual machine has one desktop), a level of a larger display beside two others (it has one display), and the keeper's second try when `open` fails (the installed bundle, issue #11).

After the full review of the branch (88 findings, 55 repairs, see the build record) the six gates and all ten flows above ran once more with the build of `c4ac517`, with the same results. One thing was new, and it was found by looking at the screen and not by a check:

| What | The build before | The build with the repair (`cb78d4f`) |
|---|---|---|
| The notice of a restore that leaves a window away (restore-only mode, after the quit with a window of another process on a display) | The notice's window was 520 by 2188 points (`winprobe`), with its content in the middle: below the screen's edge. A capture of the screen showed no notice. The process waited for a button nobody could see, holding the lock | 520 by 88 points; the capture shows the notice with its text and its Dismiss button. The log says "a notice is on screen after 29 ms, 520x88" |

Every notice that stays until it is dismissed was measured that way, also the agent's "Try again" notice. The gallery had drawn these notices correctly all along, because it gave them their width in another way than the screen did; both take the view from one place now (`NoticeView.sized`). No gate looks at a notice: `vm-notice-probe.sh` does, by hand.

One more flow came with the repairs that followed (`vm-leftover-displays.sh`): an agent that starts while a keeper still holds displays of an earlier run, with a window of another process on one of them that does not answer.

| Step | Seen, with the build of `d45764d` |
|---|---|
| The agent starts; `multi-scale zoom` | Refused with MS3001: "a virtual display could not be created (displays of an earlier run are still there, with a window on one of them or without an answer about them)", nothing moved, and the fix names `multi-scale restore` |
| `multi-scale restore`, the agent running, the other process still stopped | "a window is still on one of multi-scale's displays, and could not be moved (MS5001)", exit code 1 |
| The other process runs again; `multi-scale restore` | "nothing to restore", exit code 0; the window at its place; one display online |
| `multi-scale zoom` | 125% |

After the second review of the whole branch with the CodeRabbit CLI (94 findings, 57 repairs, see the build record) the six gates and every flow above ran again with the build of `177e095`, with the same results: the window was back 120 ms after the kill, and `status` answered 4.5 s into the hang. The notice of a restore that failed was looked at on a capture of the screen once more: 520 by 88 points, with its new second line, "Close this notice, then run `multi-scale restore` in a terminal to see the fix."

Three gates ask for more than they did, because what they said was also true when the product had failed:

| Gate | What it checks now, in addition | What passed before although it proved nothing |
|---|---|---|
| `steps` | The window has the size of each step on its level's display, and the screen shows the fixture's change of colour, which the gate asks for after the step (SIGUSR2) | "The picture is on screen" was a red point on the screen. A still that was left from the step before is red too |
| `crash` | Restore-only's restore is in the log before its end is waited for | "No restore-only process runs" also holds before that process has started |
| `keys` | The fixture is in front before each of the five quick presses, not only before the first | A press goes to whichever app is in front |

One more flow came from a reviewer's comment on that build (`vm-stray-on-slot.sh`): a window of another process on a display of the agent that runs, idle after a reset, while that process does not answer. A zoom that needs a new set of slots is refused for as long as such a window is there, and the HUD of the refusal names "Restore all windows".

| Step | The build of `177e095` | The build with the repair |
|---|---|---|
| The zoomed app is reset while the other process is stopped | 100%, the fixture's window at its exact frame; four displays online, the other window on one | The same |
| `multi-scale restore`, the other process still stopped | "nothing to restore", exit code 0 | "a window is still on one of multi-scale's displays, and could not be moved (MS5001)", exit code 1 |
| The other process runs again; `multi-scale restore` | "nothing to restore", exit code 0; the window still on the tool's display, at (-1320,1334) | "nothing to restore", exit code 0; the window on the real display, at (216,254) |

After the third and last pass of the CLI (77 findings, 37 repairs) the six gates and every flow of this section ran once more with the build that holds them, with the same results. One answer reads differently since the commit after it: a restore that brings a window without a record back from one of the tool's displays counts that window. Where the tables above quote "nothing to restore" for such a restore (the last step of the quit with another process's window, of the displays an earlier run left, and of the window on an idle slot), the answer is now "restored 1 of 1 windows", with exit code 0 as before. Two more things about the gates changed in that pass: the `crash` gate follows the displays its own agent made by their numbers, where it counted all of the tool's displays before; and a click of the `bridge` gate is sent at the very place that was checked, one place for the press and the release. The `steps` gate asks for the window on the tool's display that has the step's width; "not on the main display" would also be true on a second real one, and "on one of the tool's" of an idle slot. And the `keys` gate presses Control-Option-Command-0 with a zoomed app: for the length of one commit that key, and "Restore all windows" in the popover, only tried again what an earlier restore had left away and did not touch what was zoomed. No gate and no unit test saw it, because none pressed the key; a reviewer did.

That new press brought out a defect of the gates themselves, older than this pull request's reviews: they left modifier keys held down. A key event that is posted with its modifiers as flags only, without events for the modifier keys, makes macOS keep those modifiers as held for every click and key that follows, in any process, until somebody touches a real modifier key (`CGEventSource.flagsState` and `keyState` said so in the virtual machine: Command, Control and Option down after the `keys` gate).

| | Before | Now |
|---|---|---|
| After the `keys` gate | It ended on Command-0, so Command stayed held. The `bridge` gate after it clicked with Command held: a Command-click, which does not bring the clicked app forward. A comment in the gate took that for a property of posted clicks | No modifier is held; the gate checks it |
| After the new last press, Control-Option-Command-0 | All three stayed held. The clicks of the `bridge` gate were Option-clicks, which hide the app that was in front: the second fixture's window left the screen, its level had no window, and the gate failed, twelve times out of twelve and with the build before as well | The `bridge` gate passes, with plain clicks: a click on a picture brings the app of its window forward, as a click on the window does |

The gates now press and release modifier keys as a keyboard does, and let go of whatever is held when they start and when they end. On a Mac the gates ran on before this repair, Command stayed held until a modifier key was pressed.

## The findings that were left open, seen live

2026-11-29, virtual machine. The last review before the first pull request was read only, and seven of its findings that a reviewer had marked as blocking stayed open in [issue #26](https://github.com/laststance/multi-scale/issues/26). Six of them are repaired in the pull request after it. Three could be staged, with `vm-blockers.sh` (kept with the other scripts of the day, outside the repository), once with the build of the first pull request's last commit (`396555c`) and once with the build that holds the repairs (`6530c6b`, and again `396dd40`, `127209f`, `ae15dfe` and `eec5288` after the design review, the DX review, the code review and the ship review of this branch; the answers quoted are those of the last build).

| Flow | The build of `396555c` | The build with the repairs |
|---|---|---|
| The state folder takes no new file, then `multi-scale quit` with a window at 125% | "restored 1 of 1 windows", exit code 0, after 0.25 s. The journal file still said that the window was zoomed, and nothing was said about it | "the record of moved windows (/tmp/ms-blk-w/journal.json) could not be written before multi-scale quit: Permission denied (MS9001)", with the log's path, exit code 1, after 1.1 s: five tries. The window was back. The agent told the keeper that it quit with only its record owed, and the keeper started restore-only mode with that word ("agent … quit with its record of moved windows unwritten; starting restore-only" in its log). That run tried the record once more and showed a notice about the record: "multi-scale could not save its record of moved windows.", with what to do about it below, 520 by 100 points |
| `multi-scale restore` while the folder still takes no file | not run | "the record of moved windows (/tmp/ms-blk-w/journal.json) could not be written after the restore: Permission denied (MS9001)", exit code 1. The run cannot leave its result in the state folder either, and leaves it in the user's temporary folder. Before that was added, during the DX review, the command read the old record and said "restore finished for 0 of 1 windows; not back yet" (MS5001) |
| The folder takes files again; `multi-scale restore` | "restored 1 of 1 windows": the window that was back for a long time already | the same, and the journal file names no window afterwards |
| The same quit, and the folder takes files again right after it | (the quit had left the record as it was) | Restore-only mode, told of the quit, wrote the record and ended without a notice: there was nothing to tell |
| Two copies of the fixture app. Copy A at 125% quits; copy B, which kept running, is zoomed to 110% | The journal held copy B's window only: copy A's record was gone | The journal held copy A's record and copy B's window |
| Copy A is opened again with the size it saved, 720 by 480 | It was zoomed from that size (654 by 436 on its level), and a reset left it at 720 by 480 | It got 900 by 600 back at (220,260), was zoomed from there (818 by 546), and a reset put it back at 900 by 600 |
| A window that will not be smaller than 800 by 620, asked for 175% three times, with a reset in between | 154% each time: 1.8 s, then 0.36 s and 0.36 s | 154% each time: 2.0 s, then 0.43 s and 0.38 s. The second and third time the window is first asked for less than 620 points, and stops there again |

The flow with the two copies also found a defect in one of this branch's own repairs. The code review had noticed that an app which starts its successor before it is gone would no longer get its sizes back, and its first repair (`b4dd183`) took every process that was launched in the last ten seconds before the end for that successor. The two copies of this flow are started in the same second, a few seconds before copy A quits: with that build copy B dropped copy A's record again when it was zoomed, and copy A came back at 720 by 480 and was zoomed from there, as with the build of `396555c`. Since `ae15dfe` such a process gets the sizes and drops nothing, and since `eec5288` a record is only lent to it: its window gets the size once, and the record is neither spent nor made that window's. The two rows above are the last build's answers.

That successor was staged as well: fixture A at 125%, a second process of the fixture started with the size A would have saved, 720 by 480, and A ended 0.3 s later, and 2.5 s later in a second run. With every build, the one of `396555c` too, the new window was taken in and zoomed at once from the size it came with (576 by 384 on its level), before A had ended and left its record, and a reset left it at 720 by 480. That is older than this branch, and is [issue #32](https://github.com/laststance/multi-scale/issues/32). Where the builds differ is the next zoom after that reset. With the build of `396555c` and with `ae15dfe` the window got 900 by 600 back first and was zoomed from there (818 by 546 at 110%), one second after the reset and 35 seconds after it alike, and the record was spent. With the build before the code review (`127209f`) it was zoomed from 720 by 480 once more (654 by 436) and kept that size: the record was still on file, and no longer the successor's to use. With `eec5288` (0.3 s between the two processes, the next zoom one second after the reset) the window got 900 by 600 back in the same way, and the record was still on file afterwards: it is lent to a process that may as well be a second copy, not spent.

The other three have no flow of their own here. A zoom with the event tap off is refused in a unit test, and so is the taking in of a window that a zoomed app opens in that state; the tap cannot be switched off from a script, and `doctor` showed it as on. An entry whose window was not listed a moment ago, or whose state a later version of the tool wrote, is counted as away and restored in unit tests. Which windows a picture leaves out now comes from the capture, and the `bridge` gate is the check that nothing was lost by it: 30 of 30 clicks reached the two zoomed windows in both of its runs.

Two of the notes of that review are repaired as well. The control server's listener is closed by its own thread: the quits of this section and of the gates ended as before. A frame that is not a finite number is kept out by unit tests alone; no app was seen to report one.

None of this changes a view. `multi-scale gallery` drew every state of every surface with both builds: the 200 pictures of the build of `396555c` came out the same, byte for byte, and the same build drawn twice differs in none. Twelve pictures are new, three states in four appearances each. A zoom that is refused with the event tap off has a HUD line of its own, "Zoom can't start right now. Restart multi-scale from the menu bar.", and the popover has that state, with a "Restart" button. Before, the HUD showed the line for a missing permission, which sends the user to the menu bar, where nothing was shown to fix in that state. The third is the notice about a record that could not be saved.

The six gates passed twice in a row with the first build that holds the repairs and again with the last one (`ae15dfe`), and every flow of "The reviews' repairs, seen live" gave the same answers as before. With `ae15dfe` the window was back 144 ms and 124 ms after the kill, `status` answered 4.5 s and 4.6 s into the hang, the first zoom took 1.9 s and 1.8 s, and the steps after it 0.7 to 1.1 s. With `eec5288`, which holds the ship review's repairs, the six gates passed twice in a row again: 144 ms and 127 ms, 4.5 s and 4.6 s, 2.0 s and 1.7 s, and 0.7 to 1.1 s. With the first build, right after the virtual machine was started and the build was made, the first zoom of the first run took 5.9 s.

### What the ship review found, seen live

The review before this branch's pull request read the repairs above and found defects in them. Those that can be staged were, with the build before its repairs (`ae15dfe`) and the build after them (`eec5288`), by `vm-midstep-crash.sh`, `vm-ship-fixes.sh` and `vm-quit-unreadable.sh` (kept with the other scripts of the day).

| Flow | The build of `ae15dfe` | The build of `eec5288` |
|---|---|---|
| The agent is killed in the middle of a zoom step, 0.15 s and 0.3 s after the command: the window is on record and has not moved yet, and the keeper holds a display of an earlier zoom | Restore-only mode found the window in its place, wrote the record and ended without a notice, both times ("every window was in its place and the record is written; nothing to tell"): a crash nobody was told of | "restored 1 of 1 windows" and the notice of a crash, both times |
| The same kill 0.6 s after the command, when the window had moved twice | The window went back, and the notice was shown | The same |
| A window that does not come back (its app is stopped), a state folder that takes no file, then `multi-scale restore` | "the record of moved windows (/tmp/ms-ship-d/journal.json) could not be written after the restore: Permission denied (MS9001)", with "the windows on record are back", while the window was still on its level's display | "restore finished for 0 of 1 windows; not back yet: 1 of multi-scale-fixture (MS5001)", exit code 1. Once the app answered and the folder took files: "restored 1 of 1 windows", and the journal named no window |
| `multi-scale restore`, asked of the running agent, while the state folder takes no file | "restored 1 of 1 windows", exit code 0, while the file still listed the window | The same line, then "the record of moved windows could not be written (MS9001)", exit code 1. Three seconds after the folder took files again the file named no window, and a second restore said "nothing to restore" |
| `multi-scale quit` beside a record that cannot be read, in a state folder that takes no change | "the record of moved windows (…) could not be written before multi-scale quit: a record that cannot be read is in its place, and is not written over (MS9001)", with "the windows on record are back" | "the record of moved windows at … could not be read (MS5001)", with "left changed: unknown; the record cannot be read" |
| `restore-only` started with `TMPDIR` set to another folder, while the state folder takes no file | Its result was in the folder macOS keeps for this user, not in that `TMPDIR` | The same. On macOS 26.5 and 27.2 Foundation's temporary folder does not follow `TMPDIR`; the folder is now asked of the system itself, so that this no longer depends on it |

The restore-only run after a quit is now told of the quit by the keeper, which the agent tells before it ends. Before, the run concluded a quit from the windows being in their places, and the first row shows what that hid.

Not staged: a list of left-out windows that changes while a picture stands still, and a window that closes right after it answered a size probe. Unit tests cover the second; the first is in the app's adapter, and the `bridge` gate (30 of 30 clicks, twice) shows that the change lost nothing.

The second round of that review found one more thing, in the place a restore's result is read from when the state folder takes no file. Where the system names no temporary folder of the user's own (a process in a sandbox), Foundation names the folder `TMPDIR` says, and that can be one that every user writes to: a result read from there could be anybody's. Since `bfc4ef3` the second place is taken only when it is the user's alone, and without one there is none. Unit tests hold that rule; a sandbox was not staged. The flows of this section and of the one above gave the same answers with that build, and `multi-scale gallery` drew the same 212 pictures, byte for byte.

Five of the six gates passed with `bfc4ef3`: the window was back 121 ms after the kill, `status` answered 4.5 s into the hang, and the first zoom took 1.8 s. The `bridge` gate did not run to its end. While that build was tested, macOS put up its reminder about screen recording for the shell that starts the build ("bash" is requesting to bypass the system private window picker and directly access your screen and audio), and the dialog lies where the gate clicks on the picture of the second fixture's button. The bridge does not enter a level at a place where a real window lies over its picture: that is its rule, and the gate stops there. With the dialog up, the build before it (`eec5288`), which had passed that gate twice an hour earlier, stops at the same place: three runs out of three for each of the two builds. The dialog is left for the owner of the test machine to answer, and the gate is to be run again after that. Nothing between the two builds touches the bridge.

### What the reviews of the pull request found, seen live

The pull request of this branch was read by two more reviewers, CodeRabbit and Devin. Four of their findings are repaired in it. The two that can be staged were, with the build before those repairs (`bfc4ef3`) and the build after them (`f244b1d`), by `vm-bots.sh` (kept with the other scripts of the day).

| Flow | The build of `bfc4ef3` | The build of `f244b1d` |
|---|---|---|
| The fixture quits while it is zoomed to 125%, so its record is on file. From then on the state folder takes no file, and `multi-scale restore` is asked of the running agent | "the record of moved windows could not be written (MS9001)", with "the record on disk is older, and is written again every two seconds", exit code 1. The file was the same before and after, so there was nothing to write | "nothing to restore", exit code 0. The file is unchanged |
| Run 1 of the fixture at 125% (900 by 600, which is 720 by 480 on its level) starts its successor and ends 0.3 s later. Run 2 is lent that size at its next zoom, is reset, made 1080 by 720 by hand, zoomed to 150% (720 by 480 on its level once more) and quits. The file then holds two records of a 720 by 480 window called "fixture A": one with the real size 900 by 600, one with 1080 by 720. Run 3 is opened twelve seconds later with a 720 by 480 window | The window got 900 by 600, the size it had a run earlier, and was zoomed from there (600 by 400 on its level). A reset left it at 900 by 600 | The window got 1080 by 720, the size it had when the app quit last, and was zoomed from there (720 by 480). A reset left it at 1080 by 720, and half a minute later the file named no record |

The other two have no flow of their own. A remembered zoom that is refused at a launch while the event tap is off is tried again until the tap is on, for the half minute that the launch is watched, and is given up after that. Two unit tests hold that, and the tap cannot be switched off from a script. A restore that the keeper starts after a quit, and that fails for another reason than the record, no longer says that multi-scale ended unexpectedly. The first line of that notice is chosen in the core, where a unit test holds it, and `multi-scale gallery` draws the notice (`notice-restore-failed`). The 212 pictures of the build of `bfc4ef3` came out the same with `f244b1d`, byte for byte, and four are new, that notice in its four appearances.

One finding of these reviews is left as it is. On a volume that takes no new file at all, a restore-only run can leave its result neither in the state folder nor in the user's temporary folder, which is on the same volume on most Macs. `multi-scale restore` then reads the old record and names windows as still away that are back. The second place helps when the state folder takes no file, not when the whole volume does. It is one of the notes of [issue #36](https://github.com/laststance/multi-scale/issues/36).

Five of the six gates passed with `f244b1d`: the window was back 124 ms after the kill, `status` answered 4.5 s into the hang, the first zoom took 1.8 s, and the steps after it 0.7 to 1.0 s. The `bridge` gate stopped where it had stopped with `bfc4ef3`: the dialog of macOS is still up, and nothing in these repairs touches the bridge. The flows of the two tables above (`vm-blockers.sh`, `vm-ship-fixes.sh`) gave the same answers with `f244b1d`. Among them is the restore that is asked of the running agent while a window is away and the folder takes no file: "restored 1 of 1 windows", then MS9001 with exit code 1. That record is owed, and it is still told.

On 2026-11-30 the virtual machine was started again from its stopped state, and all six gates passed in one run (`multi-scale-gates steps keys bridge crash hang demo`, development build) with the code of `main` after the pull request was merged (`d190f60`; its 79 product files are the same, byte for byte, as those of the build of `f244b1d`). The dialog of macOS did not come back. `bridge` passed as it had before the dialog: 30 clicks, each fixture counting every one aimed at it, across 5 crossings between the levels; typed text arrived, moving off the picture returned the pointer to the real display, and both windows went back to their exact frames. Run on its own ten times in a row after that (`multi-scale-gates bridge`, ten runs), it passed every time: each fixture counted every click aimed at it, 300 in all, across 50 crossings, and no process of the tool was left afterwards. The window was back 125 ms after the kill, `status` answered 4.5 s into the hang, the first zoom took 1.8 s and the steps after it 0.7 to 1.1 s, and the capture service held no pipe of the tool's before or after.

### What was left after the pull request, seen live

Two notes of the last review of that pull request are repaired by the one after it (issues #36 and #37). What can be staged of them was, with the code of `main` before it and with the builds of the repair, by `vm-gone-volume.sh`, `vm-quit-gone-volume.sh`, `vm-quit-gone-helper.sh`, `vm-damaged-gone.sh`, `vm-start-silent-app.sh`, `vm-gone-during-zoom.sh`, `vm-silent-app-size.sh` and `vm-silent-copy.sh` (development builds, 2026-11-30, kept with the other scripts of the day). The flow of a start that cannot read its record, at the end of the table, came on 2026-12-01 (`vm-unread-start.sh`, with `74176d9` in place of `cb90f20`). The code of `main` is `702ab3e`, whose product files are those of the merge `af24120`. The first flow was run with `d190f60` as well, and gave the same. The build of the repair is `cb90f20`. The flows that were there before it gave the same with it as with `5ee33ac`, `a6c8d9b` and `a375990`. They were run again on 2026-12-01 with `95d873b`, `237bcff` and `74176d9`, later heads of the repair, and gave the same, with the last one three to five seconds after the fixture ran again. In the run with `237bcff` the flow of the silent fixture found no saved size on file after the fixture had ended, right after the virtual machine had booted, and found it in the seven runs after that one.

In all flows but the last four the state folder sits on a disk image of its own. Under a long name its sockets go under `/tmp`, so the command line still reaches the agent while the volume is away. Under a short one they lie in the folder, as they do for most folders, and the quit is asked for with `SIGTERM`, which does what "Quit" in the menu does.

| Flow | The code of `702ab3e` | The build of `cb90f20` |
|---|---|---|
| A long name. The fixture is zoomed to 125%, the volume with the state folder is detached, `multi-scale restore` is asked of the running agent, and the volume is attached again | "restored 1 of 1 windows", exit code 0. The window was back at 900 by 600, and six seconds after the volume was back the file on it still named the window as away. A later start would have moved it once more | "restored 1 of 1 windows", then "the record of moved windows could not be written (MS9001)", with "the record on disk is older, and is written again every two seconds", exit code 1. The window was back at 900 by 600, and six seconds after the volume was back the file named no window |
| The same, with `multi-scale quit` in place of the restore | "restored 1 of 1 windows", exit code 0, and nothing about the record. The window was back, and the file still named it | "restored 1 of 1 windows", then "the record of moved windows (…) could not be written before multi-scale quit: its folder is not there (MS9001)", with "the record on disk still lists them as moved, so multi-scale puts them back once more when it starts" and the fix "connect the disk that holds the state folder again", exit code 1. The window was back, and sixteen seconds after the volume was back the file still named it, as the answer says |
| A short name, and what that quit leaves. Eight seconds after it, with the volume still away; then the volume is attached, and either `multi-scale restore` is asked or the agent is started again | No keeper and no display of the tool's. `multi-scale restore` answered "restored 1 of 1 windows", and the file named no window. The agent that was started again applied the remembered 125% | The same, and with `multi-scale restore` also under the long name |
| A long name. The record on the volume is damaged, and its folder takes no change, so the record is left in its place. The volume is detached, `multi-scale restore` is asked of the running agent, and the volume is attached again with a folder that takes changes | "nothing to restore", exit code 0. Six seconds after the volume was back the damaged record was still in its place | "the record of moved windows at … could not be read (MS5001)", exit code 1. Six seconds after the volume was back the damaged record had been moved aside with what it says, and an empty record stood in its place |
| A long name. Nothing is zoomed, the volume is detached, and `multi-scale restore` and `multi-scale quit` are asked of the running agent | "nothing to restore", exit code 0, both times | The same |
| A long name. The fixture is to be zoomed to 125%, and the volume is detached 0.1 to 1.3 seconds after the request, in the middle of the zoom. `multi-scale restore` is asked of the running agent, and the volume is attached again | The zoom failed. "nothing to restore", exit code 0. Six seconds after the volume was back the file on it still named the window as zoomed (five delays) | The zoom failed. "the record of moved windows could not be written (MS9001)", exit code 1. Six seconds after the volume was back the file named no window (five delays) |
| The fixture is zoomed to 125% and ends. The agent quits, the remembered percentage is set to 100, and the fixture starts again with the size it saved (720 by 480) and is stopped (`SIGSTOP`). The agent starts, and six seconds later the fixture runs again | Eight seconds after the fixture ran again its window was 720 by 480 | The same: an app that still owes the sizes on record is not tried again, as on `main` |
| The same, with a second copy of the fixture that was never zoomed, runs when the agent starts, and answers | Eight seconds after the fixture ran again its window was 720 by 480; the second copy kept its own size | The same: the second copy, which answers, spent the record of the first when the agent started, as on `main` |
| The fixture is zoomed to 125%, which is remembered, and the agent quits. The fixture is stopped (`SIGSTOP`), the agent starts, and five or six seconds later the fixture runs again | Half a minute after the fixture ran again, nothing was zoomed | Nothing was zoomed while the fixture did not answer, and it was zoomed three seconds after it ran again |
| A long name. The fixture is zoomed to 125%, and the keeper and the agent are killed. The fixture ends and starts again with the size it saved (720 by 480). A new agent starts, and its state folder is renamed right after it took its lock, by a library that is put into the process for that (`goes.c`). `multi-scale zoom` and `multi-scale restore` are asked of it, the folder gets its name back, and they are asked again, with a reset and a quit. Then the agent starts once more | Every zoom went through, from the size the fixture had, "restored 1 of 1 windows" and "nothing to restore" were the answers, exit code 0, and the record was emptied. After the next start the window was 720 by 480, and it stayed so after a reset: its real size was lost | A notice at the start ("multi-scale could not read its record of moved windows.", with the disk to connect and the restart), and the same in the HUD at a press of Command-plus. Each zoom was refused with MS9001 and each restore and the quit answered MS5001, with that fix, exit code 1, also once the folder was back; the record was as it was, byte for byte. The next start gave the window its 900 by 600 |

The third flow and the two after it are there because of defects in this repair's first builds, which the first round of its review did not see or put down to older code. A quit that knew of its owed record left the displays to the keeper, whose restore-only run tries a record again. That run takes a lock in the state folder and could not start without it, and once the volume was back nobody reached the keeper, whose socket lay in the folder as well. With the build before `72588bd` (`d7b2db6`) the keeper and its three displays stayed after the quit, through a `multi-scale restore` and through a new start. That start got a second keeper, and its remembered zoom did not come back. Now the displays go with a quit whose folder is gone and whose windows are all back, and the agent alone answers for the record. With the build after that one (`72588bd`) the write that the repair keeps owed went over the damaged record within six seconds of the volume's return, and what it said was lost. And a restore or a quit with nothing moved answered MS9001 with exit code 1, for a record that names no window. Since `5ee33ac` a damaged record in a folder that is gone does not pass for a repaired one, and what the tool read or wrote there last is its word on the file. The sixth flow and the seventh are there because of the final review of this repair. With `5ee33ac` the volume that goes away in the middle of a zoom gave what `702ab3e` gives in the table, in nine runs of nine, because the writes a step makes ahead of a move did not keep what they wrote. The size of an app that is silent when the tool starts and whose zoom was reset is the other. `702ab3e` asks such an app twice when it starts and gives the size back when the second question is answered. With `5ee33ac` the app was asked once, and the window kept its smaller size. Unit tests hold both, and the reset of one copy of an app that another copy's zoom undid. Since `a6c8d9b` every write keeps its word on the file, and an app that does not answer is asked again at the checks.

The last review of `a6c8d9b` found that a remembered zoom was not tried again any more after a retry whose live picture did not come in time. Random sequences of events, run on this engine and on the one of `main`, and four readings by a second model then found that every design of a retry for apps that quit while zoomed, whose sizes are on record, did worse than `main` somewhere. As the owner decided, the build of `a375990` tries again only the zoom of an app whose windows owe nothing, at the percentage that was refused; an app whose windows owe something is handled as on `main`, which the flows of the silent fixture and of the second copy show. Those apps are left to an issue of their own (#43). Five more readings of the narrowed retry found sequences in which it still did worse than `main`, from a process number that another app got to a launch whose wait and the retry both tried the zoom; `a375990` repairs them, each with a test. The final review of `45fd17f` found four more. A record kept for a window that refused its size at a launch could be offered later to another window; following the same decision, `cb90f20` spends such records as `main` does and leaves them to #43. A window that closed while a try moved it was left away with a notice, and when its app quit in that moment its real size was lost; now it is dropped as any closed window is, and the quit keeps its real size on record for the app's next launch. A quit beside a record that could not be read let the displays go when the folder was gone; now it keeps them. And an owed zoom did not end when the clock was set back after a launch's last try. Each has a test. The final review of `9af1667` found one more, the same case in a try that fails: a window that had taken its move and closed while the step failed (a size refused, or a move whose answer never came) was dropped without its real size, and when its app quit in that moment it opened again with the size it took. `3bc014c` keeps such a window on record as a try that succeeds does, with a test. Of 30,000 sequences compared with `main`, 15 end with the real size of a window that `main` lost. Two end with a smaller window: in both, the retry had zoomed an app that `main` left at 100%, and that app quit while zoomed while the state folder was gone with its volume, which loses the real size on `main` too. Where the two end otherwise, the retry had zoomed an app that `main` left at 100%. The random sequences are not part of the repository.

A remembered zoom that is refused at the tool's start while the event tap is off has no flow, because the tap cannot be switched off from a script. Unit tests hold it, and a capture that fails at the start and at the checks after it, a process that ends meanwhile, a window that owes the frame a restore could not give back, and windows that close, or whose app quits, while a try moves them.

The flows beside the changed quit gave the same answers as before with `72588bd`, `5ee33ac`, `a6c8d9b`, `a375990`, `cb90f20`, `95d873b`, `237bcff` and `74176d9`: `vm-blockers.sh`, `vm-ship-fixes.sh`, `vm-quit-stray.sh` and `vm-quit-unreadable.sh`. Two of them showed nothing at first, because their zoom did not come: the restore that is asked of the running agent while the folder takes no file, in the run with `cb90f20` (this account did not say so until the logs were compared line by line), and `vm-quit-stray.sh` in the run with `237bcff`, whose log names the cause (MS3002, the capture did not start in time, while other work kept the machine at a load of 25). The first gave the same as before with `95d873b` and `237bcff`, the second when it was run again. A quit in a folder that is there and takes no file still leaves its record to the keeper's restore, which shows the notice about it.

The six gates passed with the build of `cc7c354` and again with `72588bd` (`multi-scale-gates steps keys bridge crash hang demo`, development builds). The first zoom took 1.9 s both times and the steps after it 0.7 to 1.2 s and 0.7 to 1.1 s. Each fixture counted every click aimed at it, the window was back 146 ms and 144 ms after the kill, and `status` answered 4.4 s and 4.5 s into the hang.

The six gates passed with the build of `5ee33ac` too, on the evening of that day, when the machine that hosts the virtual machine was quiet (`multi-scale-gates steps keys bridge crash hang demo`, development build). The first zoom took 1.9 s and the steps after it 0.7 to 1.1 s. Each fixture counted every click aimed at it, 30 of 30 across 5 crossings, the window was back 146 ms after the kill, and `status` answered 4.5 s into the hang. Earlier that day the same build was run while other work kept the machine's 16 cores at a load of 45 to 50. Four of the six gates passed: `hang` ended with MS3002 and `bridge` with a pointer that had not entered the level it was aimed at, and the first zoom took 8.1 s. A run at a load of 35 passed all six, with a first zoom of 5.1 s and the window back 244 ms after the kill.

The six gates passed with the build of `a6c8d9b` as well (the first zoom took 1.9 s and the steps after it 0.7 to 1.1 s, each fixture counted every click aimed at it, the window was back 139 ms after the kill, and `status` answered 4.4 s into the hang, with the machine that hosts the virtual machine at a load of 7). The six gates passed with the build of `cb90f20` too (the first zoom took 4.2 s and the steps after it 1.1 to 2.9 s, each fixture counted every click aimed at it, 30 of 30 across 5 crossings, the window was back 194 ms after the kill, and `status` answered 4.3 s into the hang, with the virtual machine at a load of 3.8). They were not run again for `3bc014c`: it changes only the failed step of a retry, which no gate and no flow reaches. Its test, 100,000 random sequences of events for each of thirteen invariants, run twice, and the 30,000 sequences compared with `main`, which end as with `cb90f20`, hold it. Nor for `213c96c`, for the same reason: what it keeps is read only by the failed step of a retry. The coverage audit of the next ship run found that this step kept a window as closed, with the frame of the first pass, when that pass had moved the window and put it back and the window closed before the second pass moved it. `213c96c` keeps where each window is at every move of a step, the shift onto the usable area and the move back as well, with a test for each. The same two sweeps pass on it, and the 30,000 sequences end with the same sizes, records and checks as with `3bc014c`; two put a level on another virtual display, because no display is held any more for a window that was put back. Nor for `f774cfa`, for the same reason. The final review of `596fb3d` found that a window that refused its move, and so stayed where it was, was kept as one that closed when it closed while the step failed: its app's quit then left a record of the window's own frame, and the next launch moved another window of that size to it. `f774cfa` keeps nothing for a window that never left its place or was put back, with a test. The same two sweeps pass on it, and the 30,000 sequences end as with `213c96c`. Nor for `cc4f423` and `8ef3a85`. The final review of `ebe132a` found two more: a move back that got no answer kept the frame of the move before it, so a window that then closed left a record that resized another window of that size at the next launch; and the engine's word on its record file came from the start's read with the folder gone, and was not renewed by a read that the folder held through, so a quit could say its record was written while the file still named a window, and an owed write could be let go while the folder was gone. `cc4f423` keeps nothing for a window whose last move got no answer, and `8ef3a85` takes the word only from writes and from reads that the folder held through, each with tests. `8ef3a85` changes what the engine believes of its file only after a start with the folder gone, or after such a read that differs from what the engine knows, and the flows of r48 make neither. Two random-sequence checks written for these two classes (a record names the size its window closed with; an owed write is let go only when the file says what the engine knows) fail on `ebe132a` and pass on the fix, 100,000 sequences each, twice. The two sweeps pass on it too, and the 30,000 sequences end as with `213c96c`. The six gates passed again with `95d873b` (the first zoom took 2.2 s and the steps after it 0.7 to 1.1 s, 30 of 30 clicks across 5 crossings, the window was back 123 ms after the kill, and `status` answered 4.4 s into the hang, with the virtual machine at a load of 2.9) with `237bcff` (2.3 s, 0.9 to 1.2 s, 30 of 30 across 5 crossings, 190 ms, 4.3 s, a load of 3.5) and with `74176d9` (2.4 s, 1.1 to 1.3 s, 30 of 30 across 5 crossings, 194 ms, 4.1 s, a load of 4.6).

Between `8ef3a85` and these lie the repairs of the final review of `cebeeb9` and of the two audits of the next ship run. The review found four more. A window found gone at its placement, after it had answered a probe, kept the probe's frame. The commit of windows that all closed kept one that had moved nowhere, as one that sits on another app's level. The owed write after a start that had read nothing, because its folder was gone, went over the record that came back with the volume. And a read that could not read the file left an older word, which let an owed write go. `8b6631b` and `3af1ebd` repair them, each with tests; for the third, the agent read the record late, once its folder was back, and took it over.

That late read is gone again. The first audit found that a zoom that is under way when the folder comes back still wrote over the record, and a sweep of the same class found five more ways to lose a real size there; `d20aa08` read the record only at the beginning of what the agent was asked for. The second audit found ten things wrong with that, seven of them worse than on `main`: a window that had closed counted as away, and its record moved another window; a record that was repaired and taken over in the middle of a remembered zoom lost a size, or put back a window its user had resized; so did a pause or a resume after the late read; a display made after it stayed; restore-only mode left windows on the displays; and a start whose read had found the record put nothing back. A record that is taken over in the middle of a run is a second recovery path, with corners of its own. `822816d` has one path: a start that could not read its record zooms nothing, writes nothing and says so, and the next start reads it. A start that did find a record counts, whatever its folder did around that read. It also keeps the retry away from a window that a repaired record names, where the try took the size the window had for the real one.

The review of `767ff93` and the audits after it found the last corners of that path: a write that reached the disk but was reported as failed, a state folder that an atomic write recreated, a reset that answered as done while the record was unread, repaired records that a running copy could spend, windows coming back from a vanished level with their shrunken size, and a failed next step that dropped such a window's earlier record. `2b8a9e7` through `08666ce` repair them, each with a test. At `08666ce` 550 unit tests pass with no known issue and lint is clean; 20,000 fuzz3 sequences have no record or journal failure; and 200,000 late-read sequences in each of the plain, fault and restart modes lose no real size on this engine, while the same seeds lose 146,667 to 149,573 on `main`. The thirteen property sweeps pass 100,000 sequences twice, with the one case of #43 still marked as known; the 30,000-sequence comparison runs, but its golden output predates these intentional repairs and is no longer byte-for-byte comparable.

The unit tests hold it, the flow at the end of the table shows it, and a random check was written for it: at the end of any sequence every window has to be able to get its real size back, with a second start where the tool asks for one. Of 600,000 sequences, with faults of the disk, the event tap, the apps and the picture in two thirds of them and with restarts of the tool in one third, `main` (`cabfe2b`) lost 216,184 windows whose record was out of reach at the start and 36,130 whose start found the record, in a quarter of those sequences with the folder coming or going during its read; `822816d` lost none of either kind. A record that is damaged, stays in its place and is repaired while the agent runs is still taken over as on `main`, which loses real sizes at the next zoom by hand: 192,476 windows on `main`, and 148,544 with `822816d`, in an issue of its own. Of these, 133 were lost with `822816d` only; the four that were traced are the check's own doing, whose one-shot events fell on another moment in the two runs. The check leaves out what loses a size by design, on `main` too: a window that is not seen by the end of the half minute after its app's launch, a zoom by hand of an app that shows no window, and a tool that ends beside a write it owes. The two sweeps pass on `822816d`, and the 30,000 sequences end in every line as with `95d873b`. A check of the record file that was blind to one of the review's four findings sees it now (75 of 20,000 sequences on `cebeeb9`, none on `822816d`).

`bridge` was run alone, with the builds of `72588bd` and `5ee33ac` in turn. At a load of 45 to 60, 18 of 21 runs passed with the first build and 14 of 23 with the second. The three failures of the first and three of the second were MS3002, and six of the second were a pointer that had not entered the level. That failure does not come from the change. The sources of `72588bd`, built again in a directory of their own, failed once in the same way and with the same log. In that log the bridge moves the pointer from one level to the other. Five milliseconds later an event arrives that was posted before that move, with a place on the level that was just left. `BridgeLogic.moved` keeps such an event of the real display apart, but takes one of another level for one huge movement, and the pointer goes to a corner of the real display. A probe of the logic alone gives the same answer, and the code is the same on `main`. Of the later runs one failed, the one just described. Both builds passed 6 of 6 with the bridge's trace on and 8 of 8 while six loops kept the virtual machine's cores busy. Of builds made afresh, the sources of `72588bd` passed 9 of 10 and those of `5ee33ac` 10 of 10.

## The zoom transition on a recording

2026-11-29, in the virtual machine: `screencapture -v` of the fixture's area at 60 frames a second while the fixture went 110% to 125%, 125% to 175%, a refused step at 175%, 175% to 150%, and 150% to 100%. The frames were cut out with `ffmpeg` and looked at one by one around each step.

- **Zoom in (110% to 125%):** the still stays in place while the display slot is resized (about 0.9 s), then its content grows from the window's top-left corner, clipped to the window, for about five frames at 30 frames a second, and the live picture with the re-wrapped text replaces it in one frame. No blank frame and no frame with the window somewhere else.
- **Zoom out (175% to 150%):** the new picture replaces the old one within a frame or two.
- **Reset (150% to 100%):** the still shrinks toward the top-left corner and fades over the real window, which is already in place, for about seven frames at 60 frames a second.
- **Refusal at the largest step:** the HUD's line appears. The 4-point nudge of the picture is too small to see at the size the frames were looked at.

Recorded again after the code review changed how a picture keeps its frames (the frame on screen and the newest one are now kept out of the capture's pool): the same five steps, looked at 10 frames a second over the whole recording and 30 frames a second around the step to 175% and the reset. As above: no blank frame, no torn frame, and the still stood until the live picture replaced it.

The recording found three defects, all fixed before the result above: on the way back the live picture showed the window larger than its still for one frame; the still's stand-in shadow showed as a dark area while the still shrank; and the still flew toward a place the window list still reported from the window's way back. The design asks for a recording at 120 frames a second next to a still window of another app; this one is 60 frames a second with no other window, so that acceptance stays open.

2026-12-04, physical host Mac, macOS 27.1, built-in 120 Hz display, development build of `22cad43`: the 60 fps limitation was retired with a ScreenCaptureKit/AVAssetWriter probe. Two controlled fixture windows were used, a target and a still window of another fixture process. The target went 100% to 125% and then reset to 100% during one 5.0 s recording. The container's nominal rate was 120 frames a second. During the changing part of the zoom-in the probe wrote 106 frames over 1.029 s; its common sample interval was 8.333/8.334 ms. The frames were looked at one by one around both steps.

- **Zoom in:** the window's still stayed in place while the HUD appeared, the content scaled inside the same window rectangle, and the live picture replaced it without a blank frame. No frame showed the window somewhere else. The other fixture's window did not change.
- **Reset:** the picture settled back onto the real window without a blank frame or a frame with the window somewhere else. The other fixture's window did not change.

The recording and representative frames are attached to issue #17. This satisfies the zoom-transition part of the 120 fps acceptance for zoom in and reset; it did not include a refusal or five rapid presses.

## G3, first bridge run (lite)

`spikes/g3-bridge.m` with `spikes/fixture.m`, 2026-11-28. This run posted events itself; it did not go through the product's event tap, so it does not close G3.

- The fixture's window moved to a 125% virtual display with one 2 ms Accessibility call and returned to its exact frame.
- 30 of 30 clicks posted at the pointer's position on the virtual display reached the fixture.
- Typed text arrived in its text field. The system cursor over the text field was the I-beam.
- The entry test returned "the picture owns the point".
- The picture on the real display trailed the window itself by a mean of 11.2 ms (median 11.0, p95 17.0, n=30), both ends observed through ScreenCaptureKit.

The full G3 adds: two windows of one app, a context menu, a real window overlapping the zoomed one, a click-through window from another process above the picture, two overlapping zoom levels in both orders, and a desktop switch.

## G3 through the product

`multi-scale-gates bridge`, 2026-11-29, development build. Two fixture processes, A at 125% and B at 150%, on two display slots. The gate posts pointer and key events as hardware would send them: movement is relative, and a click is sent wherever the system's pointer is at that moment.

- 30 clicks on the pictures of the two "Count" buttons, in three rounds with 5 crossings from one level to the other: each was sent with the pointer on the level of the fixture it aimed at, and each fixture counted every click aimed at it.
- After a click on the picture of A's text field, typed text arrived in the field.
- Moving off a picture returned the pointer to the real display.
- Both windows went back to their exact frames.

What the gate found before it passed, each fixed in the build: the bridge's own jump came back as a reported movement and threw the pointer out; asking for the windows above the overlay took 24 to 37 ms per question; a level in front that showed only another tool's panel hid the zoomed window behind it; and another program's click was swallowed while a display was changing size. The design's "Build Record" lists them.

Three things limit what this result says:

- The test machine was in use by other automation during the runs. Click-through windows of other tools were above the pictures the whole time, which the entry test has to see through, and it did. But another program also moved the pointer and clicked, and a window of another app was at times in front of the fixtures. The gate failed several times for those reasons before the runs recorded here.
- A posted click does not always bring an app forward as a real click does. The gate therefore brings the fixture forward itself before it types. Whether a real click on a picture brings the app forward is part of G4.
- The script is shorter than the one the pass condition names.

## Pointer handoff on a 120 fps recording

2026-12-04, same physical machine, build and fixture arrangement as above: the target fixture was zoomed to 125%, and the pointer was moved slowly across its left and right edges while the same ScreenCaptureKit probe recorded.

The first run used absolute synthetic `CGEvent`s at y=500. That run was invalid evidence: y=500 is the fixture window's bottom edge, so the operating system's resize cursor was mistaken for pieces of more than one cursor, and absolute events after a warp do not model the relative movement hardware sends. It produced issue #67, which was closed after the control below.

The control used relative movement events with `mouseEventDeltaX` and `mouseEventDeltaY`, as hardware and `multi-scale-gates bridge` send them, at y=350 through the window's interior. The probe wrote 353 frames over 5.1 s; 304 of 352 frame intervals were 8.333/8.334 ms. The bridge trace agreed with the visual edges: entry at real x=142 warped to virtual `(1841,-613)`, and exit warped back to real `(560,350)`. The frames around both crossings were looked at one by one: every inspected frame had exactly one visible cursor. There was no frame with two cursors and no frame with none.

The control recording is attached to issue #17. The transient exit/re-entry visible in the trace at x=560/564 came from movement events already under way at the edge; it did not produce a second cursor.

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

## The fence around the tool's idle displays, seen live

2026-12-02, in the virtual machine (issue #22, item 1). A fixture window was zoomed to 125% and reset; the empty slots hung from the real display's corners for their spare minutes. `probe-fence` then posted the pointer in eight steps from inside the real display toward the middle of the idle slot at (-1745, 1080). The steps that landed inside the slot never came to rest there — the read-back positions froze at the crossing and never entered the slot:

```
step4 posted -186,965  read -186,965
step5 posted -358,1106 read -186,965   (posted inside the slot)
step8 posted -873,1531 read -186,965   (deep inside — no movement)
```

The fence kept the pointer out of the tool's idle display, as `BridgeLogicTests` cover it. Script: `verify-22-fence.sh` in the virtual machine, probe helper `~/bin/probe-fence`.

## One piece of engine work over 15 seconds, with the agent alive through it

2026-12-02, in the virtual machine (issue #22, item 3). Fourteen windows of one
fixture process were zoomed to 110%, the process was stopped dead with SIGSTOP,
and `multi-scale restore` was asked for: one piece of engine work in which every
accessibility question to the app times out a second at a time, minutes in all.
**The agent was alive through the whole 75-second watch, and `multi-scale status`
answered while the work was still going on** — every timed-out request that comes
back counts as a sign of life (`EngineProgress`), as designed. After SIGCONT the
restore finished and nothing stayed zoomed. Script: `verify-22-restore15.sh` in
the virtual machine. Note: a first run of the same scene ended with the agent
quitting by itself about five seconds in, once and not again in the repetitions
that followed; watched for, not reproduced — see the issue for the follow-up.

## A zoom while the real display's resolution changes is refused (MS3003)

2026-12-02, in the virtual machine (issue #22, item 2). With the fixture zoomed
and settled, a control `zoom in` answered at once; then the main display's mode
was switched from 1920x1080 to 1600x900 with `CGDisplaySetDisplayMode`, and the
zooms asked in the same breath were refused: **MS3003 at every try inside the
settling window**, exit code 3, after the one try that landed before the flip
took effect had still succeeded — the exact boundary of the pause. After the
displays settled the zooms went through again. Script: `verify-22-ms3003.sh`
in the virtual machine, mode switch by `~/bin/display-mode`. The same refusal
covers a pause for the session (`paused` is one property over both, and
`EngineZoomTests` pin both reasons); a wake of the machine itself was not tried
in the machine, for the risk sleeping poses to the virtual machine's console.

## After the bridge's press-judgment fixes

2026-12-02, second run on `main` with the pointer bridge's press-judgment fixes (every press judged, however the buttons stand), the two-panel takeover HUD and the cursor schedule in: **all 6 gates passed** in the virtual machine. `kill -9` of the agent at 125%: window back at its exact frame after 143 ms. No regression in the bridge gate's crossings after the changes of how presses are judged.

## The eradication branch's final state

2026-12-02, development build of `main` at 200352a (after the issue-eradication merges, including the two-panel takeover HUD), all six gates in one run in the virtual machine (macOS 26.5.2): **all 6 gates passed.** The bridge gate: 30 of 30 clicks reached the two zoomed windows across 5 crossings between levels. `kill -9` of the agent at 125%: the window was back at its exact frame after 174 ms, restore-only ended by itself, no virtual display left. Three zoomed apps stopped for 30 seconds: the agent kept running and `status` answered in 4.5 s.

Note for whoever runs the gates after verification experiments: a leftover `multi-scale-keeper` from earlier scenes holds virtual displays, and a fresh run then fails its first zoom with "macOS refused to create any virtual display". `pkill -9 -f multi-scale` incl. the keeper, wait a few seconds, and the run passes.

## After the cursor work and the core extractions

2026-12-02, development build of `main` with the drawn cursor's pointer-size scaling and the two core extractions (`RegistrationPlan`, `DemoOutcome`) in, all six gates in one run in the virtual machine: **all 6 gates passed.** The bridge gate: 30 of 30 clicks reached the two zoomed windows across 5 crossings. `kill -9` of the agent at 125%: window back at its exact frame after 122 ms. Three zoomed apps stopped for 30 seconds: the agent kept running and `status` answered in 3.6 s. A run of the tree one commit earlier (without the demo-outcome extraction) passed all six the same day, as did the cursor-work tree before it.

## After the size-hint repair, at the eradication's final head

2026-12-03, development build of `main` at 29de374 (the size hint judged by the fit rule of the level that was asked for), all six gates in one run in the virtual machine: **all 6 gates passed.** `kill -9` of the agent at 125%: window back at its exact frame after 171 ms, restore-only ended by itself, no virtual display left. The hang gate passed with three zoomed apps stopped, and the demo gate with the tool's own windows.

## After the exact put-back of a fitted percentage

2026-12-03, development build of `main` at bfd8dc2 ("give it back" puts a fitted percentage back exactly), all six gates in one run in the virtual machine: **all 6 gates passed.** Three zoomed apps stopped for 30 seconds: the agent kept running and `status` answered in 4.5 s; once they ran again all three windows went back to their exact frames. The demo gate passed with the tool's own windows.

## Other measurements

| What | Command | Result | Date |
|---|---|---|---|
| Zoom keys in app menus | `spikes/ax-menu-keys.swift` | Terminal: 325 items, 558 ms, owns ⌘ +, ⌘ − and ⌘ 0. Finder: 287 items, 75 ms, uses ⌃ ⌘ 0 and ⌃ ⌥ ⌘ 0. The motivating app: 158 items, 92 ms, no zoom keys. | 2026-11-28 |
| First zoom of a session | `multi-scale-gates steps` | 2.9 to 3.5 seconds, because the display slots are created then | 2026-11-29 |
| A step to a percentage not in use | `multi-scale-gates steps` | 0.8 to 1.3 seconds: about 0.5 s to resize the slot, about 0.2 s to start its capture, 0.03 to 0.17 s for the stills. The design's budget was 0.6 s. | 2026-11-29 |
| Reset of one app | the agent's log | about 0.2 seconds | 2026-11-29 |
| The entry test's question on the event tap's thread | the agent's log with `MULTI_SCALE_TRACE_BRIDGE=1` | 24 to 37 ms when the windows above the overlay were listed (about 270 windows open); under 20 ms, the log's threshold, with two hit tests | 2026-11-29 |
| Time to first zoom from a fresh clone (target 2 to 5 minutes) | the README's quick start in the virtual machine, which had never seen the project and has the Command Line Tools only | `make install` 40 to 44 s (the release build is 40 to 43 s of it), the setup window on screen right after; a second `make install` 1 s. The two grants, the restart and the first Command-plus need a hand and were not timed: about two more minutes by the steps. The clone itself was not timed, because the branch was not on GitHub yet. | 2026-11-29 |
| `make test` with the Command Line Tools only | `make test` in the virtual machine | 143 tests pass in 15 s with the build; a bare `swift test` ends in "no such module 'Testing'" there | 2026-11-29 |
| Pointer warp per event at 120 Hz | not decided | not run yet | not run yet |
| CPU and frames while a zoomed window is still (under 2% of one core over 10 s; no complete frame in 5 s) | the agent's log with `MULTI_SCALE_TRACE_FRAMES=1`, and the agent's CPU time over 10 s, in the virtual machine | With a window in which nothing moves (Calculator): 1.2% and 1.8% of one core in two runs; 0 to 2 frames with a new picture in 5 s. With a blinking insertion point: 60 frames a second and 2.9%. See "A still window". Not measured on the first machine. | 2026-11-29 (virtual machine) |
| The zoom transition, recorded at 120 fps | a screen recording next to a still window | Ran on the physical 120 Hz host for zoom in and reset; see "The zoom transition on a recording". Refusal and rapid presses remain unrecorded. | 2026-12-04 |

## c646aad — all six passed (macOS VM, Apple silicon)

- steps: 110% in 2169 ms, 125% in 2631 ms, 150% in 1115 ms, 175% in 1440 ms; reset exact; no capture pipe left open
- keys: every key path, no modifier left held
- bridge: 30 of 30 clicks across 5 crossings; typing arrived; pointer returned
- crash: `kill -9` of the agent at 125%: window back at its exact frame after 143 ms; restore-only ended by itself; **restore-only killed after it put the window back: the keeper started it again, and the displays went with the second try** (new second half)
- hang: three zoomed apps stopped for 30 seconds, `status` answered in 4.4 s; all three windows back at their exact frames
- demo: own window zoomed, HUD over the picture, popover and Settings on the real display, quit with Settings open exact

## ca8fbe6 — all six passed (macOS VM, Apple silicon)

- steps: 110% in 1847 ms, 125% in 1055 ms, 150% in 723 ms, 175% in 699 ms; reset exact; no capture pipe left open
- keys: every key path, no modifier left held
- bridge: 30 of 30 clicks across 5 crossings; typing arrived; pointer returned
- crash: `kill -9` of the agent at 125%: window back at its exact frame after 125 ms; restore-only ended by itself; restore-only killed after it put the window back: the keeper started it again, and the displays went with the second try
- hang: three zoomed apps stopped for 30 seconds, `status` answered in 4.5 s; all three windows back at their exact frames
- demo: own window zoomed, HUD over the picture, popover and Settings on the real display, quit with Settings open exact

## 07425c6 — all six passed (macOS VM, Apple silicon)

- steps: 110% in 1847 ms, 125% in 1034 ms, 150% in 691 ms; reset exact; no capture pipe left open
- keys: every key path, no modifier left held
- bridge: 30 of 30 clicks across 5 crossings; typing arrived; pointer returned
- crash: `kill -9` of the agent at 125%: window back at its exact frame after 145 ms; restore-only ended by itself; no virtual display left; restore-only killed after it put the window back: the keeper started it again, and the displays went with the second try
- hang: three zoomed apps stopped for 30 seconds, `status` answered in 4.5 s; all three windows back at their exact frames
- demo: own window zoomed, HUD over the picture, popover and Settings on the real display, quit with Settings open exact

This run is the first with the gate harness trying a zoom again while the displays settle, as MS3003 itself asks; a run of the tree one commit earlier failed the steps gate once on that transient in the machine just woken, and passed in full with the same product code a moment later.
