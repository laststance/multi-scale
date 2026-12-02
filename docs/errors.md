# Errors

Every failure of multi-scale has a stable code. The same failure is shown in the HUD, printed on stderr and returned in `--json`, and always carries four things: what failed with the real values, the code, what was left changed, and the fix. The command line adds a `context` line with the build and the macOS version when the failure does not already carry one. A mistake in the command line itself (MS2000) is refused before anything starts, so it has no "left changed" line, and it is printed as text also with `--json`.

```
multi-scale: zoom Homebrew (sh.brew.app) to 150% refused: the app will not shrink below 1152x732, and 150% needs 1152x723 (MS2001)
  left changed: nothing; the window is back at 1728x1084
  context: multi-scale 0.1.0, macOS 27.2.1, display 1728x1117
  fix: run `multi-scale zoom sh.brew.app 125`, the largest step at which the window fits
  docs: https://github.com/laststance/multi-scale/blob/main/docs/errors.md#ms2001
```

Exit codes of the command line: `0` done, `1` unexpected failure, `2` usage, `3` a precondition is not met, `4` the agent is not running, `5` the target app refused.

The codes are defined once, in `Sources/MultiScaleCore/Errors/MSError.swift`. A unit test fails when a code has no entry here.

## MS0001

**Build tool missing or too old.** `make install` found no Swift toolchain, or one older than Swift 6.0.

- Fix, when none was found: run `xcode-select --install`, wait until the Command Line Tools are installed, then rerun `make install`.
- Fix, when it is too old: update the Command Line Tools in Software Update, or install Xcode 16 or later and run `sudo xcode-select -s /Applications/Xcode.app`, then rerun `make install`.
- Left changed: nothing.
- Exit code: 3.

## MS1001

**Accessibility not granted.** multi-scale moves windows and passes your pointer to them through Accessibility.

- Fix: run `open "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"`, enable multi-scale, then try again.
- Left changed: nothing.
- Exit code: 3.

## MS1002

**Screen Recording not granted.** multi-scale shows a zoomed window by capturing an invisible display. Frames stay in memory and are never saved.

- Fix: run `open "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"`, enable multi-scale, then restart it. macOS applies this permission only after a restart of the app.
- Left changed: nothing.
- Exit code: 3.

## MS1003

**Enabled in System Settings but still refused.** A build from source is signed ad hoc, and macOS ties a permission to the exact build. After `git pull && make install` the old switch still looks enabled, but it belongs to the previous build. multi-scale cannot tell an old grant from no grant, so it shows this path whenever a permission is refused.

A zoom is also refused with this code when Accessibility is enabled and macOS still does not hand the zoom keys and the pointer to multi-scale: `multi-scale doctor` then shows the event tap as off. A window that was zoomed in that state could be seen and not clicked on, and no key would bring it back, so nothing is zoomed. `multi-scale restore` and a reset work without the event tap.

- Fix: reset the one service that was refused, then enable it again:
  `tccutil reset Accessibility io.laststance.multi-scale` or `tccutil reset ScreenCapture io.laststance.multi-scale`.
  With the event tap off: run `multi-scale quit`, then `open -a multi-scale`, first; reset Accessibility when `multi-scale doctor` still shows it as off. The popover offers the same restart with one button.
- Left changed: nothing.
- Exit code: 3.

## MS2000

**Not a command line multi-scale understands.** An unknown command or option, a missing argument, or an argument too many. Nothing was started.

- Fix: the message names it; `multi-scale --help` lists the commands and `multi-scale <command> --help` explains one.
- Left changed: nothing.
- Exit code: 2.

## MS2001

**The app will not shrink enough for this step.** Zoom works by giving the app less room. An app with a minimum window size stops shrinking at some point. multi-scale then applies the largest zoom at which every window of the app still fits the screen, and shows that true percentage, for example 148%. This error is raised only when the app is already at that largest zoom, or when no zoom of at least 110% fits.

- Fix: nothing when the app is already at its largest zoom. An app that is not zoomed is told the largest step that fits; when none does, its window is too large to be zoomed on this display. A larger window does not help: the app's smallest window has to fit, whatever size it has on screen.
- Left changed: nothing; the window is back at its size.
- Exit code: 5.

## MS2002

**The window is in native full screen.** A full screen window has a desktop of its own and cannot be moved.

- Fix: leave full screen, then zoom.
- Left changed: nothing.
- Exit code: 5.

## MS2003

**No running app matches the name.** `multi-scale zoom <app>` takes `frontmost`, a bundle id, an app name, or `pid:<number>` for one running copy. A name may be shortened to a unique beginning.

- Fix: the message names the closest running app; or use `frontmost`.
- Left changed: nothing.
- Exit code: 2.

## MS2004

**Not a zoom step.** The steps are 100, 110, 125, 150 and 175 percent.

- Fix: use one of the steps, or `in`, `out` or `reset`.
- Left changed: nothing.
- Exit code: 2.

## MS2005

**The app did not answer within the time limit.** Every question to an app has a limit of one second, so that a hung app can never stall your pointer or keyboard.

- Fix: wait until the app responds, then zoom again.
- Left changed: nothing; every window is where it was.
- Exit code: 5.

## MS2006

**Too many different zoom percentages at once.** Each zoom percentage in use needs its own invisible display, and each of those hangs from one corner of your screen. Corners with a hot-corner action are not used, and one corner is kept free for the moment an app moves from one percentage to another. So a screen carries two or three different percentages at once.

- Fix: reset another zoomed app, or use a percentage that is already in use; the message names one.
- Left changed: nothing.
- Exit code: 3.

## MS2007

**A window did not take its real size back.** An app that quits while it is zoomed saves its windows at their zoomed, smaller sizes. When it runs again, multi-scale gives each such window its real size back before it zooms the app. This window refused that size, or took only a part of it. Zoomed from the smaller size, the window would keep it for good, so the zoom stops instead.

- Fix: zoom again in a moment; if the window keeps its small size, resize it by hand, then zoom. A window you resized yourself is taken as it is.
- Left changed: nothing was zoomed; windows that took their real size back keep it.
- Exit code: 5.

## MS3001

**A virtual display could not be created on this macOS.** multi-scale uses a private part of macOS to create its invisible displays. It is tested on macOS 27 on Apple silicon; an update can change it.

- Fix: run `multi-scale doctor --json` and open an issue with its output at https://github.com/laststance/multi-scale/issues/new.
- Left changed: nothing; no window was moved.
- Exit code: 3.

## MS3002

**The capture stream failed.** The picture of a zoomed window could not be shown. The message says what was missing: the capture delivered no frame, a window did not arrive on its level's display, or the frames show nothing where a window is.

"The capture delivered no frame" usually means that Screen Recording was switched off or that macOS asked for it again. When it is on and no zoom gets a picture any more, the capture service of macOS (`replayd`) may have no open file left: it can hold 256, and a program that stops its captures in an unlucky order leaves nine behind each time. Then no app on the Mac gets a frame until you log out. [troubleshooting.md](troubleshooting.md#a-zoom-gets-no-picture-although-screen-recording-is-on-ms3002) says how to count them first. multi-scale stops its captures in an order that leaves none behind ([how-it-works.md](how-it-works.md#the-capture-service)); another program still can.

- Fix: check Screen Recording in System Settings, then zoom again; if it is on and the zoom keeps failing, see "A zoom gets no picture" in [troubleshooting.md](troubleshooting.md#a-zoom-gets-no-picture-although-screen-recording-is-on-ms3002).
- Left changed: nothing; the windows were restored.
- Exit code: 3.

## MS3003

**The displays or the session are changing.** A display was just connected, removed or rearranged, or the login session is being switched. While that goes on, every window is put back and no new zoom starts, because the sizes a zoom would be built from are changing.

- Fix: wait a moment until the displays have settled, then zoom again. Apps with a remembered zoom are zoomed again by themselves.
- Left changed: nothing.
- Exit code: 3.

## MS4001

**The agent is not running.** The command needs the menu bar agent. `multi-scale restore` is the exception: it works without it.

- Fix: run `open -a multi-scale`, then try again. A build in a checkout is not an installed app; there the message says `make run` instead, in another terminal.
- Left changed: nothing.
- Exit code: 4.

## MS4002

**A previous-version agent cannot be reached.** The inner lock proves that an agent from before the control-socket move is still running, but its old socket path is the unverifiable shared `/tmp` fallback. multi-scale does not connect there, because another installation can collide at that name.

- Fix: quit the previous multi-scale agent from its menu bar item, then run `multi-scale status` again.
- Left changed: nothing; the previous-version agent keeps running.
- Exit code: 4.

## MS5001

**Restore finished for some windows only.** A window could not be put back. The usual reason is that it sits on another desktop, where multi-scale cannot reach it: this happens to windows that were zoomed when both the tool and its keeper process were killed. Such a window is on your first desktop. The message can also speak of a window that is still on one of multi-scale's own displays without being on record (the record was lost, or the window belongs to another app), or say that nobody could tell what is on those displays. The displays are then kept, so that a later restore still finds the window. It is also the answer of a restore that finds the record of moved windows unreadable and still in its place ("0 windows" would not be "every window is back"), of one asked of a multi-scale that could not read that record when it started, because the state folder went away with its volume at that moment (connect the disk, then quit multi-scale and open it again: until then nothing is zoomed, and nothing is written over the record), and of one after which the keeper did not confirm that its empty displays are gone. `multi-scale quit` answers the same way when it leaves the displays for that reason: the app has quit, and the window is still to be brought back.

- Fix: run `multi-scale status` to see how many windows are left, bring that app forward (click its Dock icon), and run `multi-scale restore` again, up to three times. "Try again" in the notice does the same.
- Left changed: the windows named in the message are not restored yet.
- Exit code: 1.

## MS9001

**Unexpected failure.** Something failed that has no code of its own.

`multi-scale quit` and `multi-scale restore` answer with it when every window on record is back and the record of that could not be written: the disk is full, or the state folder cannot be written to. The message names the file, what macOS said about the write, and the log. The record on disk then still lists the windows as moved, so they are put back once more, by multi-scale's helper right away or by multi-scale at its next start. After a quit while the state folder is gone with its volume it is the next start, because the lock that the helper's restore-only run takes lies in that folder. The message's fix is the one for that case: make room, or make the folder writable (`multi-scale doctor` shows where it is), or connect its disk again, then run `multi-scale restore`. A record that names no window any more needs no room: its file is removed instead, and the quit ends as usual. While the agent keeps running, a `multi-scale restore` answers with this code too, and the notice about the record does, in the agent's words: what macOS said about the write, or that the folder is not there, and that the record is written again every two seconds, so nothing is left to do once the cause is gone; until then, quit multi-scale with its own Quit command only. A restore that changed nothing does not answer with this code when the file already holds what is known, because there is nothing to write. A state folder on a volume that went away holds no file that could be looked at. The write stays owed until the volume is back, unless what was written there last says the same already. Only a surviving previous-version agent can take a short socket path with the volume: `multi-scale quit` then answers MS4001 and leaves that agent running. In the current version the agent's socket is in the user's temporary folder for every state path length, so `multi-scale quit` still reaches the agent and answers with its actual restore result. A restore-only run without the agent still waits for the disk, because its lock lies in the missing state folder. Connect the disk again first, or quit multi-scale from the menu bar when its own answer says to.

A zoom is refused with this code while a damaged record of moved windows could not be moved aside, and by a multi-scale that could not read its record when it started (see MS5001). No window was moved then, and the message names the way out.

- Fix: run `multi-scale restore`, which is always safe, and attach the log named in the message to an issue.
- Left changed: windows were restored where possible.
- Exit code: 1.
