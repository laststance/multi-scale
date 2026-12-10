# multi-scale

Press ⌘ + in a native Mac app and everything in its window gets larger and re-lays out in place, while every other app stays as it was.

![TextEdit goes from 100% to 125%, 150% and 175% and back: its window keeps its place, and its text is larger and wraps again at every step](docs/assets/zoom-textedit.gif)

TextEdit above goes from 100% to 125%, 150% and 175% and back. Its window keeps its place on screen; its content is larger and wraps again at every step. The clip was recorded in a macOS 26 virtual machine, after the agent's startup display preparation. The menu bar item shows what ⌘ + does in the app in front, and every zoomed app:

<img src="docs/assets/popover.png" alt="The menu bar popover: the app in front with a stepper, the zoomed apps, Restore all windows, Settings and Quit" width="368">

multi-scale is a menu bar tool for macOS. It gives each native Mac app its own zoom, the way ⌘ +/− works in a browser or an Electron app. The zoom is remembered per app.

## Quick start

```
brew install --cask laststance/tap/multi-scale
open /Applications/multi-scale.app
```

The cask installs the Developer ID signed, notarized release and links the `multi-scale` command. Grant Accessibility and Screen Recording when the app asks.

To build the repository yourself instead, you need Swift 6.0 or later: the Command Line Tools (`xcode-select --install`) are enough, and Xcode 16 or later works as well.

```
git clone https://github.com/laststance/multi-scale && cd multi-scale
make signing-identity
make install
```

Expected output of the source install:

```
==> Stable signing identity ready: multi-scale local development
==> Checking tools: Command Line Tools, Swift 6.3 ... ok
==> Building multi-scale (release) ... done in 43s
==> Installed ~/Applications/multi-scale.app
==> Command-line tool: ~/.local/bin/multi-scale
==> Opening multi-scale. Grant the two permissions in the window that appears.
```

Your tools and the build time will differ; the script prints the real values (these are from a Mac with the Command Line Tools only, where the whole command took 44 seconds). If an older install exists, `make install` first prints `==> Putting windows back through the installed build ... ok`.

If a tool is missing or too old, `make install` stops in its first second and says how to fix it. The last line is `make`'s own:

```
make install: Swift 6.0 or later is required, found 5.10 (MS0001)
  fix: update the Command Line Tools in Software Update, or install Xcode 16 or later and run `sudo xcode-select -s /Applications/Xcode.app`, then rerun `make install`
make: *** [install] Error 3
```

## What you grant and why

multi-scale needs two permissions. It asks for nothing else.

- **Accessibility.** It moves the zoomed app's windows and passes your pointer to them.
- **Screen Recording.** It shows the zoomed window. Frames stay in memory on this Mac and are never saved. macOS applies this permission only after the app restarts.

While a window is zoomed, macOS shows its capture indicator in the menu bar. That is expected, and it cannot be hidden.

While a zoomed app is in front, the menu bar of the display you work on is drawn dimmed. macOS marks the display that holds the key window as the active one, and a zoomed app's key window is on one of the tool's own displays; the dimming is macOS's, and nothing is disabled by it — one click still opens every menu. There is no public way to tell macOS otherwise, and the private setter (`SLSSetActiveMenuBarDisplayIdentifier`) accepts the call from an ordinary process but changes nothing.

- **No telemetry.** Nothing is sent anywhere.
- It never looks at keys pressed without Command. Such an event leaves the tool before it is decoded, and nothing about any key is stored.
- It never writes window titles to its logs. Logs hold bundle ids, sizes and error codes.
- To find a window again after a crash, the journal (`~/Library/Application Support/multi-scale/journal.json`) holds each zoomed window's number and real frame. It holds no window title: titles are kept in memory only. The file has mode 0600 in a folder with mode 0700, and an entry is removed when its window is restored.
- `multi-scale status`, `multi-scale doctor` and error messages show your home folder as `~`, so their output can be pasted into a public issue.

`make signing-identity` creates a self-signed code-signing identity once in your login keychain, and later builds are signed with it. macOS then treats every rebuild as the same app, so the grants survive upgrades. It is a local development identity only: it is not a Developer ID, and it does not make the app pass Gatekeeper on another Mac. Without it a source build is signed ad hoc, and after an upgrade you grant both permissions again.

## How it works

1. For a zoom of z, multi-scale creates an invisible HiDPI display whose usable area is your screen's divided by z.
2. The zoomed app's windows move there, each at its frame divided by z, so the app lays out in fewer points.
3. A live picture of that display, scaled up by z, covers the window's original place, so the window keeps its size and position on screen.
4. When your pointer enters the picture, the real pointer moves to the matching point on the invisible display, so clicks, scrolling, menus and typing reach the app natively.
5. A separate small process, `multi-scale-keeper`, holds the invisible displays, and a journal written before any window moves records where every window belongs, so windows come back even after a crash.

More in [docs/how-it-works.md](docs/how-it-works.md).

## Keys

| Key | What it does |
|---|---|
| ⌘ + / ⌘ − | Zoom the app in front in or out, in apps whose menus have no item for these keys |
| ⌘ 0 | Reset the app in front to 100%, when multi-scale takes ⌘ + there, the app has no ⌘ 0 item, and the app is zoomed |
| ⌃ ⌘ + / ⌃ ⌘ − | Zoom in or out in every app, including apps that keep ⌘ + for themselves |
| ⌃ ⌘ 0 | Reset the app in front, only while it is zoomed |
| ⌃ ⌥ ⌘ 0 | Restore all windows, only while something is zoomed or waits to be restored |

The steps are 100, 110, 125, 150 and 175 percent. An app that cannot shrink to a step gets the largest zoom its windows allow, for example 148%.

Apps such as Terminal, Safari and Xcode have their own ⌘ + and keep it. Use ⌃ ⌘ + there. The two reset keys are taken only while something is zoomed, because Finder uses both for its own menu items. An app's menus are read in the background when it becomes active, which takes 75 to 558 ms (measured); until that reading exists, the plain keys go to the app.

## Command line

The app's own executable takes commands, so you can script it. `make install` links it to `~/.local/bin/multi-scale`. It never prompts, and it needs no permission of its own: it asks the running agent.

```
$ multi-scale --help
multi-scale 0.2.0: per-app zoom for native Mac apps

  multi-scale                               start the menu bar agent (what opening the app does)
  multi-scale status [--json]               is the agent running, permissions, zoomed apps and steps
  multi-scale zoom <app> <in|out|reset|PERCENT> [--json]  change one app's zoom
  multi-scale restore [--json]              put every window back from the journal; works without the agent
  multi-scale doctor [--json]               permissions, private API, displays, versions, and the fix for each failure
  multi-scale quit                          restore windows and stop the agent
  multi-scale --help | <command> --help | --version

Never prompts. Text is for people; --json is for scripts and has the same fields.
Exit codes: 0 done, 1 unexpected failure, 2 usage, 3 a precondition is not met,
            4 the agent is not running, 5 the target app refused.
Keys: ⌘ + and ⌘ − zoom the app in front; ⌃ ⌘ + works in every app;
      ⌃ ⌥ ⌘ 0 puts every window back.
Documents: https://github.com/laststance/multi-scale
```

```
$ multi-scale zoom --help
multi-scale zoom <app> <in|out|reset|PERCENT> [--json]

  change one app's zoom
  <app> is "frontmost", a bundle id, an app name, or pid:<number> for one running copy.
  PERCENT is one of 100, 110, 125, 150, 175. A percentage is safe to repeat; `in` and `out` are not.
  Every reply states the resulting percentage.
```

Every failure carries what failed with the real values, a stable code, what was left changed, and the fix on the last line. Each code is explained in [docs/errors.md](docs/errors.md).

## Automation

Launchers and automations can use the `multi-scale:` URL scheme. The target is `frontmost` when `app` is absent; otherwise it is an app name, bundle id, or `pid:<number>`.

```
open 'multi-scale://zoom?app=Notes&percent=150'
open 'multi-scale://zoom-in?app=frontmost'
open 'multi-scale://zoom-out?app=com.example.Notes'
open 'multi-scale://reset?app=pid:123'
```

The Shortcuts app exposes the same actions as **Set App Zoom**, **Zoom App In**, **Zoom App Out**, and **Reset App Zoom**. A Raycast extension with the same four commands lives in [`integrations/raycast-multi-scale`](integrations/raycast-multi-scale); run `pnpm install && pnpm run dev` there to load it into Raycast.

## Limits of the first version

- **A screen holds a limited number of different zoom percentages at once.** One invisible display is kept at each free corner of the screen (a corner with a hot-corner action is not free), and one corner stays spare for moving an app between percentages. So a screen carries one fewer different percentage than it has free corners: two on a Mac with one hot corner. Any number of apps can share a percentage. A further percentage is refused with [MS2006](docs/errors.md#ms2006).
- **A zoom step usually takes about 0.3 to 0.6 seconds** in the macOS 26 virtual machine once the agent has prepared its invisible displays at startup. A key pressed while that startup preparation is still running can wait for it. A reset takes about 0.2 seconds. The displays are removed together about two minutes after the last zoom is reset.
- Zoomed windows at one percentage move through the stacking order together, so another window cannot sit between two of them. One overlay per window is [issue #7](https://github.com/laststance/multi-scale/issues/7).
- A zoomed window shows on every desktop ([issue #7](https://github.com/laststance/multi-scale/issues/7)).
- Zoomed windows are not listed one by one in Mission Control.
- The pointer moves faster inside a zoomed window, by the zoom's factor. Keeping its speed needs the pointer warped while it moves, which froze it on real hardware; the setting is kept but not applied until that is repaired ([issue #79](https://github.com/laststance/multi-scale/issues/79)).
- Zoom turns off for a window that enters native full screen, and stays off for it until you change its app's zoom again.
- An app that starts its new process before the old one has ended (a relaunch that overlaps) can come back with its window one zoom step smaller. Reset it and zoom again: it gets its size back then, when the old process ended within ten seconds of the new one's start. After a longer overlap the new process counts as a second copy of the app, and the window keeps the size it came with ([issue #32](https://github.com/laststance/multi-scale/issues/32)).
- Dragging between a zoomed window and another app's window is not supported.
- A zoomed window cannot be dragged to another display. Reset it, move it, and zoom again.
- The menu bar stays at 1x, and so do the menus that open from it. While a zoomed app is in front, the menu bar looks dimmed, as it does on a display that is not the active one; it works as usual with one click ([issue #14](https://github.com/laststance/multi-scale/issues/14)).
- Verified with a second display and with "Displays have separate Spaces" off: a window zooms on the display it is on, and an unplugged display resets every level and zooms the windows again where they land. The second display of the verification is virtual at the hardware layer (see docs/gates.md).
- The drawn cursor is not verified against the system's pointer size and colour settings ([issue #10](https://github.com/laststance/multi-scale/issues/10)).
- Zoomed text is slightly soft, like the display's own "Larger Text" modes.
- English and Japanese. The interface follows the macOS preferred language.
- The keeper runs as a child process, not under launchd. Launchd supervision is a separate architecture decision: restarting the keeper cannot bring back displays that already vanished with it.

## If a window goes missing

A zoomed window lives on an invisible display. There are three ways to put every window back:

1. Press **⌃ ⌥ ⌘ 0**.
2. Click the multi-scale item in the menu bar and choose **Restore all windows**.
3. Run `multi-scale restore`. This works even when the agent is not running: it starts the installed app in a restore-only mode, under the app's own Accessibility grant.

If a window is still missing, **look on your first desktop**. This happens only when `multi-scale-keeper` itself was killed: macOS then puts the window on the first desktop, where Accessibility can no longer reach it. Bring that app forward and run `multi-scale restore` again, up to three times ([MS5001](docs/errors.md#ms5001)).

When the agent itself crashes or is killed, the keeper still holds the invisible displays and starts a restore. On a development build, a zoomed window was back at its exact frame about 150 ms after `kill -9` of the agent (measured 2026-11-29).

More in [docs/troubleshooting.md](docs/troubleshooting.md).

## Upgrade

```
git pull && make install
```

`make install` first asks the installed build to put every window back and stop, and checks with `multi-scale status --json` that no window is left away from its real frame. If one is, it stops and tells you what to do, because the installed build is the one that holds a working permission grant.

When the build is signed with the stable local identity, macOS treats the upgrade as the same app and the grants survive. If you skipped `make signing-identity`, the build is signed ad hoc and macOS treats it as a new app: grant Accessibility and Screen Recording again. If a permission already looks enabled in System Settings but is still refused, reset that one service and enable it again ([MS1003](docs/errors.md#ms1003)):

```
tccutil reset Accessibility io.laststance.multi-scale
tccutil reset ScreenCapture io.laststance.multi-scale
```

Changes are listed in [CHANGELOG.md](CHANGELOG.md).

## Uninstall

```
make uninstall
```

It asks the installed build to put every window back and stop, then removes `~/Applications/multi-scale.app` and the `~/.local/bin/multi-scale` link. It never deletes your settings silently; it prints the commands instead:

```
rm -rf ~/Library/Application\ Support/multi-scale ~/Library/Logs/multi-scale
tccutil reset Accessibility io.laststance.multi-scale
tccutil reset ScreenCapture io.laststance.multi-scale
```

## Status of the project

- Version 0.2.0, distributed as a Developer ID signed, notarized Homebrew cask. A source-build formula remains available as `brew install --formula laststance/tap/multi-scale`; local builds can keep a stable signing identity through `make signing-identity`, so grants survive rebuilds.
- Tested on macOS 27 on Apple silicon with one display, and on macOS 26.5 in a virtual machine, where the live gates pass as well. The build accepts macOS 14 and later; other versions are untested.
- It uses Apple private API (`CGVirtualDisplay`) for the invisible displays. A macOS update can break it. When that happens, `multi-scale doctor` and the first zoom report [MS3001](docs/errors.md#ms3001), and no window is moved.
- Measured results of each gate are in [docs/gates.md](docs/gates.md).

## Community

Questions and ideas go to [GitHub Discussions](https://github.com/laststance/multi-scale/discussions), with Q&A and Show and tell sections. Bugs and concrete work stay in Issues. The documentation stays as searchable Markdown in `docs/`; a separate documentation site is not planned until a user asks for search that GitHub's repository search cannot answer or the structure outgrows the README and `docs/` index.

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md). `make` lists the targets. The interface's design tokens are in [DESIGN.md](DESIGN.md). Report a security problem privately, as [SECURITY.md](SECURITY.md) says.

## License

License: [MIT](LICENSE).
