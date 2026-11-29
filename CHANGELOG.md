# Changelog

All notable changes to this project are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

The first version, 0.1.0, built from source. Tested on macOS 27 on Apple silicon with one display, and on macOS 26.5 in a virtual machine.

### Added

- A SwiftPM package with no third-party package: the pure core `MultiScaleCore`, the `multi-scale` executable (menu bar agent, command-line client and restore-only mode), the `multi-scale-keeper` executable, the `multi-scale-fixture` app for live tests, and the `multi-scale-gates` runner.
- The zoom engine, the only owner of zoom state: zoom steps 100, 110, 125, 150 and 175 percent, a fitted maximum for apps that cannot shrink to a step, a step applied to an app as one unit with rollback, adoption of windows an app opens later, and the reset on display changes, sleep, a locked screen and user switching.
- Virtual displays as slots: one per free corner of the screen, created together at the first zoom and removed together about two minutes after the last reset. A further zoom percentage than the slots allow is refused with MS2006. With several real displays, a level takes a slot only at a corner where it has room beside all of them.
- Recovery: a journal written before any window moves, one restore path for every kind of restore, the keeper that holds the virtual displays and outlives the agent, restore-only mode after a crash, a heartbeat watchdog, one lock for the agent and restore-only mode. The journal file holds no window title. A zoomed window's record follows the window when it is moved or resized, so that an app that quits while zoomed gets its windows' real sizes back at its next launch, also under another title. A relaunched window that does not take its real size back is not zoomed from the smaller one: the zoom stops with MS2007. The tool's displays are let go only once nothing sits on them, at a quit, at a start, in restore-only mode and before a new set of slots is made; a minimized window is found and moved, and a window on another desktop keeps them. `multi-scale quit` says so when it leaves them.
- The shortcut rule for ⌘ +/−/0, ⌃ ⌘ +/−/0 and ⌃ ⌥ ⌘ 0, matched by character for US and JIS layouts, with menu readings that can be unknown. A reading older than a minute is read again in the background when a plain zoom key is pressed. ⌘ 0 is judged by its own menu item, and a key the tool took stays the tool's until it is released: the repeats of a held ⌘ 0 do not reach the app after the reset.
- The live picture: a ScreenCaptureKit stream of each level drawn over the real display, with a still over each window while it moves, on the way in and on the way back. A capture is stopped only after its last list of windows was answered, or after two seconds without an answer: stopped earlier, it leaves files open in the capture service of macOS, and after 28 of those no app on the Mac can capture until the user logs out.
- The event tap on a thread of its own: the zoom keys, and the pointer bridge that moves the pointer onto a zoomed window's display so that clicks, hover and typing reach it. The tool draws the cursor over the picture.
- The pointer bridge's rules: entry and exit, a window server check before a click is sent anywhere, level to level, held buttons, and standing aside when another program moves the pointer.
- The interface: the HUD, the menu bar item and its popover, the setup window with its demo, Settings, notices, and a gallery command that renders every state of every surface to PNG files.
- The live gates `steps`, `keys`, `bridge`, `crash`, `hang` and `demo`, which drive the product with the fixture app; `hang` stops three zoomed apps for half a minute, and `demo` walks through the first-run demo, where the tool zooms a window of its own. `steps` also counts the pipes the capture service holds before and after.
- The command line: `status`, `zoom` (by name, bundle id, `pid:<number>` or `frontmost`), `restore`, `doctor`, `quit`, each with `--json`, stable exit codes, and the error contract with codes MS0001 to MS9001 documented in `docs/errors.md`. MS3002 says what a picture was missing: a frame, the window on its level's display, or the window in the frame. `doctor` shows a folder outside the home folder by its last part only.
- `make build | test | run | bundle | install | uninstall | gates | screenshots | lint | format | clean`. `make install` checks the tools, lets an older install put its windows back first, builds, bundles, signs ad hoc, installs to `~/Applications` and links `~/.local/bin/multi-scale`.
- The README, `docs/how-it-works.md`, `docs/troubleshooting.md`, `docs/gates.md`, `CONTRIBUTING.md`, `DESIGN.md`, `SECURITY.md`, templates for bug reports and feature requests, and CI that builds, tests and lints every pull request.
