# Troubleshooting

Every error message ends with its fix, and every code has an entry in [errors.md](errors.md). This page covers the questions that come before an error, or that an error alone does not answer.

## If a window goes missing

A zoomed window lives on an invisible display. There are three ways to put every window back:

1. Press **⌃ ⌥ ⌘ 0**. It is taken only while something is zoomed or waits to be restored.
2. Click the multi-scale item in the menu bar and choose **Restore all windows**.
3. Run `multi-scale restore`. This works even when the agent is not running: it starts the installed app in its restore-only mode, so the app's own Accessibility grant applies, not your terminal's. It is safe to repeat. Started this way it shows nothing on screen: it prints which windows are back and ends, with MS5001 and the windows that are still away when it could not bring every one back.

If a window is still missing, **look on your first desktop**. That happens when `multi-scale-keeper` itself was killed while a window was zoomed: the invisible display vanished, macOS put the window on the first desktop, and Accessibility can no longer reach it there. Bring that app forward, so that it is on the desktop you are looking at, and run `multi-scale restore` again, up to three times. `multi-scale status` shows how many windows are still away from their real frames ([MS5001](errors.md#ms5001)).

A crash or a kill of the agent alone does not strand windows: the keeper still holds the invisible displays and starts a restore. On a development build this put a zoomed window back in about 150 ms (measured 2026-11-29). The keeper also ends an agent that has stopped answering for 10 seconds, so a hang is restored like a crash.

## A permission is enabled but still refused (MS1003)

A source build is signed ad hoc, and macOS ties a permission grant to that exact build. After `git pull && make install`, the new build has no grant, even though System Settings may still show multi-scale as enabled. The tool cannot tell an old grant from no grant.

Reset the one service that is refused, then enable it again in System Settings:

```
tccutil reset Accessibility io.laststance.multi-scale
tccutil reset ScreenCapture io.laststance.multi-scale
```

Screen Recording takes effect only after multi-scale restarts. A stable signing identity, so that grants survive a rebuild, is [issue #3](https://github.com/laststance/multi-scale/issues/3).

The same code answers a zoom when Accessibility is enabled and the event tap is off all the same (`multi-scale doctor` says "Event tap: off, although Accessibility is granted", with this code): macOS does not hand the zoom keys and the pointer to multi-scale. Nothing is zoomed in that state, because a zoomed window could be seen and not clicked on. Quit multi-scale and open it again. If the event tap stays off, reset Accessibility as above.

## ⌘ + does nothing in this app

The app has its own ⌘ + (Terminal, Safari and Xcode do, for example). multi-scale then leaves ⌘ +, ⌘ − and ⌘ 0 to the app, so that you keep the app's own text zoom.

- Use **⌃ ⌘ +** and **⌃ ⌘ −** there. They work in every app.
- The menu bar popover's first row shows who owns ⌘ + in the app in front, and has a button to take ⌘ + for multi-scale or give it back.
- An app's menus are read in the background when it becomes active, which takes 75 to 558 ms (measured). Until that reading exists, and when a reading fails, the plain keys go to the app.
- `multi-scale zoom frontmost in` and `multi-scale zoom <app> 125` work from a terminal in every app.

## The app is at its largest zoom (MS2001)

An app decides how small its windows may get. When a window cannot shrink to a step, multi-scale gives the app the largest zoom at which every one of its windows still fits, for example 148%. MS2001 is raised only when the app is already at that largest zoom; nothing is left changed.

Nothing needs to be done: the app is at the largest zoom its windows allow on this display. A larger window does not change that, because the app's smallest window has to fit; a display with more room does ([MS2001](errors.md#ms2001)).

## Too many different zoom percentages (MS2006)

One invisible display is kept at each free corner of the screen, and one stays spare for moving an app between percentages. So a screen carries one fewer different percentage at once than it has free corners: two on a Mac with one hot corner. Any number of apps can share a percentage.

Reset another zoomed app, or use a percentage that is already in use ([MS2006](errors.md#ms2006)). A corner with a hot-corner action (System Settings > Desktop & Dock > Hot Corners) is not free; `multi-scale doctor` names the corner in use.

## The first zoom is slow

The first zoom of a session takes about 3 seconds, because the invisible displays for every free corner are created then, all together. A step to a percentage that no app is at yet takes about a second, because an invisible display is resized; a reset takes about 0.2 seconds. The displays are removed together about two minutes after the last zoom is reset, so a zoom after a long pause pays the 3 seconds again.

This is a deliberate trade: macOS moves displays and windows around whenever the set of displays changes, so the set is kept unchanged for as long as anything is zoomed. The reason is in [how-it-works.md](how-it-works.md#why-slots).

## A zoom gets no picture although Screen Recording is on (MS3002)

The message ends with what was missing. "the capture delivered no frame" says that no live frame reached the picture within a second, and no more than that. With Screen Recording switched off it is the expected message. With it switched on, one possible cause is the capture service of macOS (`replayd`): it can hold 256 open files, a program that stops its captures in an unlucky order leaves nine behind each time, and with none left no app on the Mac gets a frame.

Count before you do anything else: `lsof -p $(pgrep -x replayd) | grep -c PIPE`. On a Mac that captures nothing the answer is 0, and each running capture adds nine. An answer in the hundreds while nothing is captured is the service out of files: log out and log in again, which starts it anew. With a small number the service is not the cause; then run `multi-scale doctor`, and open an issue with its output and the last lines of the log if the zoom keeps failing. Why multi-scale itself leaves no pipe behind is in [how-it-works.md](how-it-works.md#the-capture-service).

## The record of moved windows could not be written (MS9001)

`multi-scale quit` and `multi-scale restore` answer with this when every window on record is back and the file that says so could not be written. The message names the file and what macOS said about the write ("No space left on device", "Permission denied"), and the log. Your windows are where they belong. What is left is a record that still lists them as moved: whatever reads it next puts them back once more, which moves a window you have moved since.

Make room on the disk, or make the state folder writable (`multi-scale doctor` shows where it is), then run `multi-scale restore`: it brings the record in order. After a quit from the menu bar, a notice says the same ("multi-scale could not save its record of moved windows."); close it before you run the command, because the notice holds the record for as long as it is up. On a full disk a quit usually needs none of this: a record that names no window any more is removed, which needs no room. While multi-scale keeps running, `multi-scale restore` answers with the same code and says that the record is written again every two seconds: make room, and it is in order by itself. For a state folder on a volume that was disconnected, connect the volume again. A multi-scale that started at the very moment its volume went away says that it could not read its record of moved windows, and zooms nothing: connect the volume, then quit multi-scale and open it again. After a quit from the menu bar no notice is shown in that state, and the next start puts the windows on record back once more.

## The capture indicator is on

While a window is zoomed, macOS shows its screen capture indicator in the menu bar. multi-scale shows the zoomed window by capturing its invisible display. Frames stay in memory on this Mac and are never saved. The indicator cannot be hidden, and it goes away when nothing is zoomed.

## Logs and doctor

`multi-scale doctor` checks every precondition and prints the fix for each failure: the macOS version, the agent, both permissions, the event tap, the private display classes, the keeper, the displays, the "Displays have separate Spaces" setting, the corner the invisible displays use, the state folder and the log. `multi-scale doctor --json` is the same report for a bug report. It holds no window title and shows your home folder as `~`.

```
multi-scale doctor
multi-scale status
```

The files:

| What | Where |
|---|---|
| Agent log | `~/Library/Logs/multi-scale/agent.log` |
| Keeper log | `~/Library/Logs/multi-scale/keeper.log` |
| Journal, settings, locks, sockets | `~/Library/Application Support/multi-scale/` (`journal.json`, `settings.json`, `agent.lock`, `keeper.lock`, `agent.sock`, `keeper.sock`) |

A log that reaches 5 MB is renamed to `agent.log.1` or `keeper.log.1`, replacing the one before it, and a new one is begun. So each log takes at most 10 MB.

Two more files can appear in the state folder:

- `journal.unreadable-<time>-<id>.json`: a record of moved windows that could not be read. The tool moved it aside and brought back every window it found on its displays.
- `settings.unreadable.json`: a settings file that could not be read, for example after an edit by hand. The tool started with the default settings and kept your file here instead of writing over it. Repair it and copy it back to `settings.json` while multi-scale is not running.

When the state folder's path is too long for a socket address (over 103 bytes), the sockets are at `/tmp/multi-scale-<your user number>/<8 hex digits>-agent.sock` and `-keeper.sock` instead. The digits stand for the state folder.

The agent also writes to the unified log:

```
log stream --predicate 'subsystem == "io.laststance.multi-scale"'
```

Logs hold bundle ids, sizes and error codes. They never hold a window title or anything about a key.

For a bug report, use the [bug report template](https://github.com/laststance/multi-scale/issues/new?template=bug_report.md). It asks for `multi-scale doctor --json`, your macOS version, what happened, and what was left changed.
