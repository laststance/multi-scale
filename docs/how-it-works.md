# How multi-scale works

This document explains the model, the parts, and the reasons behind the two least obvious choices: a separate keeper process, and display slots. The full design, with every decision and its evidence, is in [designs/per-app-zoom.md](designs/per-app-zoom.md).

Every part described here is in the code. What was measured, and what was not, is listed at the end and in [gates.md](gates.md). Where the build had to depart from the design, the design's "Build Record" says so.

## The model

On macOS the scale belongs to the display, not to the app. multi-scale uses that: for a zoom factor z it gives the app a display that is coarser by z.

- The tool creates an invisible HiDPI virtual display whose usable area is the real display's usable area divided by z, rounded to whole points. "Usable area" is the screen minus its menu bar and Dock.
- The zoomed app's windows move there, each at its frame divided by z. The app now has fewer points to lay out in, so its content is larger and re-wraps.
- The tool shows that display's picture, without wallpaper, in an overlay on the real display, scaled up by z. The window keeps its frame on screen.
- One mapping connects the two displays: a point on the virtual display times z is the point on the real display, each measured from its display's usable area. Because sizes are whole points, the factor is measured per axis (real usable size over virtual usable size), not assumed to be exactly z.
- Menus, sheets, popovers, tooltips and input-method windows of the zoomed app open on the same virtual display, so they appear in the same picture at the same scale.

A **level** is one real display at one applied percentage. Apps at the same percentage share a level. The percentage is a zoom step (100, 110, 125, 150, 175), or the fitted maximum of an app that cannot shrink to a step: a window shrinks as far as its app allows, and if it cannot shrink all the way, its picture grows instead while it still fits the screen. The motivating app has a minimum height of 732 points, so its maximized window gets 148% instead of 150%.

A zoom step is applied to an app as one unit. Every window is placed first, and the app's remembered step changes only when all of them accepted. If any window refuses, every window returns to where it was before the step.

## The parts

The code is a functional core with a thin shell.

| Part | Where | What it does |
|---|---|---|
| `MultiScaleCore` | `Sources/MultiScaleCore` | Pure Swift with no AppKit, Accessibility or ScreenCaptureKit. `ZoomEngine` is the only owner of zoom state. It holds the geometry and the fit rule (`LevelGeometry`, `FitPlanner`), the journal and the one restore path (`Journal`, `RestorePlanner`), the key rule (`ShortcutPolicy`), the pointer bridge decisions (`BridgeLogic`), the error codes (`MSError.swift`), every string (`Strings.swift`), the command line and the two wire protocols. Everything here runs in `swift test`. |
| The agent | `Sources/MultiScaleApp` | One executable, `multi-scale`, with three modes: the menu bar agent, the command-line client, and restore-only mode. It holds the system adapters (displays, Accessibility windows, apps, permissions), the runtime (the engine queue, the control socket, the log) and the interface. |
| The keeper | `Sources/Keeper` | A second, small executable, `multi-scale-keeper`. It creates and holds every virtual display, watches the agent's heartbeat, and starts restore-only mode when the agent ends without restoring. It needs no permission. |
| Private API | `Sources/CPrivateAPI` | The declarations of `CGVirtualDisplay` and `_AXUIElementGetWindow`, in one C target that only the agent and the keeper import. |
| Fixture app | `Sources/FixtureApp` | `multi-scale-fixture`, a window that logs every event it receives. Live tests touch only this app. |
| Gates | `Sources/Gates` | `multi-scale-gates`, the live gates. They drive the product through its own command line. |

### Component map

```
              multi-scale: one executable with three modes       multi-scale-keeper
 shell or agent ──argv──▶ cli client | agent | restore-only      (a second, tiny executable)

 AGENT MODE
 ┌────────────── MultiScaleCore (pure Swift, no AppKit, unit tested) ─────────────────┐
 │  ZoomEngine: the only owner of zoom state                                           │
 │    ├─ LevelGeometry, FitPlanner      sizes, mapping, the fit rule                   │
 │    ├─ Journal, RestorePlanner        write-ahead record, the one restore path       │
 │    └─ publishes ZoomSnapshot ─────────────────────────────┐                         │
 │  ShortcutPolicy   BridgeLogic   PendingLooks              │  ErrorCatalog  Strings  │
 │  ControlProtocol and CLI (argv to command, text and JSON) │  KeeperProtocol         │
 └────────┬────────────────────────────┬────────────────────┼─────────────────────────┘
     ports (protocols)                 │ decisions          │ read-only snapshot
 ┌────────▼─────────────┐   ┌──────────▼──────────────┐   ┌─▼─────────────────────────┐
 │ engine queue, serial │   │ tap thread              │   │ main thread               │
 │  WindowAdapter (AX,  │   │  EventTapAdapter        │   │  overlays, cursor layer   │
 │   1 s per call)      │   │   keys to ShortcutPolicy│   │  HUD, popover, setup,     │
 │  MenuScanner         │   │   pointer to BridgeLogic│   │  settings, notices        │
 │  KeeperClient        │   │  no Accessibility call  │   │  capture frames to the    │
 └────────┬─────────────┘   └───────────┬─────────────┘   │   overlay's layer         │
          │ create, place, remove       │ armed, heartbeat,└───────────────────────────┘
          │ a display                   │ disarmed, clean
 ┌────────▼─────────────────────────────▼───┐        ┌────────────┐  control socket,
 │ multi-scale-keeper                       │        │ cli client │─ same user only ─▶ agent
 │  holds every virtual display; outlives   │        └────────────┘
 │  the agent; ends a silent agent          │── the agent ended uncleanly ──▶ restore-only
 └──────────────────────────────────────────┘
```

The map is the one the engineering review accepted. In the code, the error catalog is the `MSCode` enum in `MSError.swift`, the tap thread is `EventTap.swift`, the menu scanner is `MenuScanner.swift`, and the main-thread surfaces are wired together in `Interface.swift`.

Three lanes never wait for each other in the wrong direction: the engine queue may ask the main thread for something, the main thread never waits for the engine, and the event tap's thread waits for neither. Every Accessibility call runs on the engine queue with a limit of one second; an app that does not answer is reported as MS2005 and nothing is left moved.

## One zoom step

```
key, popover or CLI ─▶ ZoomEngine.apply(app, step)                     engine queue
  1 resolve the app and the next step      ── none, not a step ─▶ MS2003, MS2004
  2 preconditions                          ── permission, full screen ─▶ MS1001, MS1002, MS2002
  3 list the app's windows                 ── no answer in 1 s ─▶ MS2005, nothing moved
  4 plan with FitPlanner (pure)               target percent and virtual frames, per window
  5 journal, flushed: the real frame of each new window, and every window's placement
    before this step                       ── write fails ─▶ MS9001, nothing moved
  6 cover each window with a still and wait until it is on screen
                                           ── no still within 1 s ─▶ MS3002, nothing moved
    from here until 11, mouse-downs inside the covered windows are swallowed
  7 make sure the level's display exists   ── the keeper cannot create it ─▶ MS3001; when
                                              windows were already placed in this step: ROLLBACK
  8 place every window and read it back    ── no answer in 1 s ─▶ ROLLBACK, MS2005
  9 is every window's actual frame inside the usable area?
       no ─▶ is the fitted percent above the percent before this step?
               yes ─▶ back to 7 once, at the fitted percent
               no  ─▶ ROLLBACK, MS2001
 10 commit: state, journal, snapshot; the bridge now uses the new geometry
 11 reveal: when the first live frame at the new size is on screen, the still scales and is
    replaced, and clicks are let through again; only then is an emptied old level removed
                                           ── no live frame within 1 s ─▶ restore the app, MS3002

 ROLLBACK: every window returns to its placement before this step and is read back.
   all match   ─▶ uncover; the error says nothing was left changed
   some do not ─▶ those entries stay in the journal as unresolved; MS5001 names them
```

Since the review, step 7 takes an idle display slot and resizes it, instead of creating a display (see "Why slots" below). Before step 5, a percentage that would need more levels than the screen has room for is refused with MS2006, so nothing moves.

### The capture service

Each level's picture is a ScreenCaptureKit stream, served by `replayd`. A stream costs `replayd` nine pipes, which it closes when the stream stops. One order of calls leaves them open for good: a stop that is sent while a new list of windows (`updateContentFilter`) is still unanswered. Measured with ScreenCaptureKit alone, without the tool, on macOS 26.5.2: five of five such stops left nine pipes each, also after the process had ended; with the stop sent after the answer, none did. `replayd` may hold 256 files, so after 28 such stops no capture on the Mac delivers a frame, for any app, until the user logs out. A change of level is that order: the level that was left gets its new list of windows, and is stopped a moment later.

So the stop of a level's capture waits for the answer to a list that is under way. It waits two seconds. A capture that has not answered by then is stopped without the answer, and that stop can leave its pipes open: a capture that runs for ever would be worse. The log says when it happened. The `steps` gate counts the pipes of `replayd` before and after its changes of level, and fails when one is left open.

## The pointer bridge

The window server routes clicks, hover, scrolling and focus by where the real pointer is. So instead of posting events to the app, the tool moves the real pointer onto the virtual display whenever the picture owns the point under it.

```
              ┌── a real window is on top at the cursor, or nothing the picture shows is under
              │   the pointer, or the pointer presses an edge or enters the menu bar strip
              ▼                                                                           │
        ┌───────────┐  the picture owns the point and no button is held ┌────────────────┐│
        │  OUTSIDE  │ ────────────────────────────────────────────────▶ │ INSIDE level L ├┘
        │ pointer on│   warp to the mapped point; on a mouse-down the   │ pointer on L's │──┐ another level owns
        │ the real  │   event's location is rewritten first             │ display; the   │  │ the cursor's place:
        │ display   │ ◀──────────────────────────────────────────────── │ tool draws the │◀─┘ move straight to it
        └───────────┘   warp back; a pending click is rewritten         │ cursor         │
              ▲                                                         └────────────────┘
              └── the pointer is found on a virtual display outside a session (the fence)

 Every mouse-down inside: the owner is worked out again across all levels, front to back, and
   the window server is asked which window would receive the click.
     a zoomed window is there but something the picture hides would get the click ─▶ swallowed
     a covered window (a transition is running) ─▶ the click is swallowed
 A held button: no transition in any direction. A level whose removal is due waits for the
   release, at most 5 s; then the tool posts the release itself and leaves.
```

- **The entry test.** The picture owns a point when three things hold. The mapped frame of one of its content windows contains the point (menus, popovers, sheets and tooltips count). No real window that would take a click there is above the overlay. And the window server would give a click at the matching point of the level's display to a window the picture shows. The first is checked without asking anyone. The other two are hit tests, asked at most once per 8 ms of movement and on every mouse-down. When several levels show something at the point, they are asked front to back.
- **Why the third condition.** Other tools keep see-through windows on every display: dictation panels, overlays of automation tools, menu bar extras. A frame says nothing about who takes a click; the hit test does.
- **Speed.** Inside the bridge, pointer movement is divided by z, so the cursor's speed on screen does not change. The bridge works from where the pointer is, not from the movement an event reports: after the bridge has moved the pointer, macOS adds that jump to the next reported movement. The tool draws the current system cursor in a small window of its own, at its normal size.
- **The fence.** Whenever the pointer is on a virtual display outside a bridge session, it is moved back to the real display.
- **Other programs.** A movement or a click that arrives on the real display while a session is open was made by another program. The session ends where the pointer is; the pointer is not pulled back, and the click is judged like any other.
- The decisions are pure functions in `BridgeLogic.swift` and are unit tested. `EventTap.swift` carries them out on a thread of its own. `MULTI_SCALE_TRACE_BRIDGE=1` writes each decision to the log.

## Recovery

### The journal and the one restore path

Before any window moves, the tool writes a journal entry for it: the process ID, the window number, the real frame, the real display and the frame relative to that display, and the window's placement before the step in progress. The window's title is kept in memory only and never written to the file: every process of the user can read a file, also one that macOS does not let read window titles. The journal is `journal.json` in the state folder, mode 0600 in a folder with mode 0700. An entry is removed when its window is restored.

Every restore reads the journal: an ordinary reset, quitting, a termination signal, the panic key ⌃ ⌥ ⌘ 0, `multi-scale restore`, and restore-only mode after a crash. So the path used after a crash is the path used every day. A window is found by its window number, and only in a process that still has the journaled bundle id. A window whose number cannot be read, or whose Accessibility element went stale, cannot be moved: as long as the window server still has it, it stays in the journal as owed and is reported, never dropped. The windows of an app that quit while zoomed and was launched again have new numbers. They are found by the shrunken size the app saved. Where several records have one size, the title tells them apart; a record whose title no window carries (a browser's window is called after its page) takes a window of its size all the same, and after the tool was started again no record has a title. An entry follows its window while it is zoomed: the app tells the tool when a window was moved or resized, and the engine looks a quarter of a second later; a new title is seen at the periodic check, two seconds later at most. One look runs at a time: a change that comes while the engine is at a look gets one more look afterwards, so a drag that outruns the engine never queues more than one in front of a reset or a quit. So the record an app leaves when it quits has the size the app saves, when the last move or resize came at least that quarter of a second before the quit (longer while the engine is busy). A resize inside that time is not on record: the window then matches no record at the next launch, is zoomed from its shrunken size, and the record is dropped after the half-minute watch. A zoom the user asks for gives windows that still have a shrunken size their real size first, like the remembered zoom at a launch does. A window that refuses that size, or takes only a part of it, keeps its record, and the app is not zoomed from that size: the zoom stops with MS2007 until the window takes its size, or the user resizes it by hand. From then on the record names that very window of this run and the frame it was left with. The next look tries that window again and no other, whatever else has that title or size by then, and leaves it alone once somebody has given it another size. A window that was allowed its place at the first try gets the place with the size at the next, as long as it is still where it was left: a window somebody moved since stays there. A journal that was found damaged and that somebody repaired is read again before anything is written, and taken over. A journal file that cannot be read, or that is empty, is damage: the tool then brings back every window it finds on its own displays, and lets a display go only when nothing is left on it. The displays themselves are the lasting sign that a window may be away: a keeper holds them until somebody removes them. So the agent at its start and at its quit, and restore-only mode, look at the displays a keeper still holds before they let them go, whatever the record says, and `multi-scale restore` runs whenever a keeper is there. A window counts there when it is somebody's: it is shown on a desktop, the one in front or another, or its app lists it, which is how a minimized window is found and moved (the window server shows nothing of it). The many windows that apps hold and never show do not count. A window on another desktop cannot be moved from here and keeps the displays, and so does a list of windows that cannot be read, or a keeper that does not answer: the restore is then reported as incomplete, never as done. A quit that leaves the displays does not tell the keeper goodbye, so that its restore-only mode looks once more, and the answer to `multi-scale quit` says that a window is still there (MS5001), not that every window is back. A keeper that runs and that the agent has no connection to is asked over a new one: a lost connection is not an empty keeper. And empty displays are gone only once the keeper has said so: until then it is not told goodbye either. A restore reads a journal that was repaired before it chooses the windows to bring back. A window that a reset or a restore could not put back is put back before its app is zoomed again, and while it cannot be, the zoom is refused: zoomed from the frame it has, that frame would go on record as the real one. A journal in a folder that may not be entered is damage like one that cannot be read; only a file that is not there means that nothing is away. The damaged file is moved aside. When that fails, nothing is written over it and no zoom starts until it is out of the way: it is the only record of the windows that were away. When its real display is gone, it goes to the same relative place on a display that remains. When that display is still there but was moved in the arrangement or runs in another mode (it keeps its UUID through both), the frame is moved by as much as the display was, and pulled onto it.

An app is zoomed as long as one of its windows is. A window that could not be put back is owed, not zoomed: after a reset or a restore that leaves one behind, the app is at 100% again, the windows that came back stay where they are, and only the one that is stuck waits for the next try. A journal that cannot be written after a restore is written again at every periodic check, and the user is told once while that keeps failing; a `multi-scale restore` that is asked for meanwhile answers with the same failure. "Away" is every entry that is not the record of an app that ended: also a window that was not listed a moment ago, and an entry in a state that a later version of the tool wrote, which is restored from its recovery fields.

The zoom is remembered across restarts of the tool as well as of the apps. When the agent starts, and every window an earlier run left away is back, apps that are running get their remembered zoom again. An app that is launched is watched for half a minute: each of its windows gets its real size back at the first check that sees it, before it is zoomed, and the record of a window that has not come back by then is dropped. A remembered zoom that cannot be applied for a passing reason (the app is slow to answer, the picture does not come in time, or the event tap is off at that moment) is tried again at every check of that half minute. One that fails for such a reason when the agent starts, or after the displays or the session settled, is owed to its app: every check tries it again for half a minute while the app shows a window, until the app is zoomed, the user zooms or resets it, it ends, or the user asks for every window back. A try that finds no window to zoom holds nothing for one that the app opens after the half minute; once a try has zoomed a window, the app is zoomed as after any zoom, also when that window closes. A window that closes while a try moves it is dropped as any closed window is, and nothing names it as away; one that closes while the way back of a failed try moves it is named as away, as for a zoom by hand. When its app quits in that moment, the window's real size stays on record for the app's next launch if the answer to the try's last move of it showed the window away from where it began: a window that refused its move, was put back or already sat where the try put it, as one on another app's level can, one whose last move got no answer, so that where it was is not known, and one that a later move of the same step found gone, since it may have taken that move before it closed, leave no record, as in a zoom by hand. A change of displays or of the session ends it too, and when they have settled every remembered zoom is tried anew. A launch of the same process that the agent waits for goes first: it tries the same zoom at the same checks, and a lasting refusal there ends both. It is not applied when another percentage is remembered for the app by then, which the user gave this copy of the app or another: the user has decided since. An app whose windows still owe something, the real sizes it saved when it quit while zoomed, a frame that a restore could not give back or one that a repaired record names, is not tried again: its next zoom gives that back first, as before, and not by itself against what the user did with the window meanwhile. Nor is any app tried again while the record cannot be read: it may name the app's windows. A try that leaves a window away says so, with the way to try again, and ends it. A process that ended or whose number another app got, and a clock that was set back, end the half minute as well. A record waits for the next launch of its app. A second copy of the app that was running beside the one that quit is not that launch: it neither spends the record nor gets a size from it. A process that was launched in the last ten seconds before that end may be the app coming back, because some apps start their successor before they are gone. Since it may as well be a copy, a record is only lent to it: its window gets the size once, and the record stays as it was, neither spent nor bound to that window, for the launch it may still be waiting for. When that process quits while it is zoomed, it leaves a record of its own beside the one it was lent, and the two can name a window of one size and one title. The next launch is matched against the records of the end that came last first, because a window comes back as the process that ended last saved it. What the engine knows about that is kept in memory, so after a restart of the tool every copy counts again.

The journal's recovery fields never change meaning. Later versions only add fields, and a reader ignores fields it does not know. The first such field is the bounds of the real display at the time the real frame was recorded; an entry without it is restored as before.

### Why a keeper

The first design had the agent hold the virtual displays, and a guardian that restarted the tool to restore windows after a crash. A probe during the engineering review showed that this cannot work: when the process that owns a virtual display is killed, the display vanishes, and macOS puts the windows that were on it on the first desktop, off screen, where Accessibility no longer lists them. The pointer lands on the corner where the two displays touched. (Measured with `spikes/g5-display-loss.sh`; the table is in [gates.md](gates.md).)

So a separate, small process holds the displays. A crash of the agent leaves them standing, and the windows on them can still be reached.

```
 agent ── connection ──▶ multi-scale-keeper   holds every virtual display and outlives the agent
   create, place, remove      a display is removed only on request, and only when it is empty
   A  armed, before the first window is moved      the keeper expects a byte every second
   H  heartbeat: sent only when the main thread and the engine queue answered within 5 s
      and the event tap is enabled       10 s of silence while armed ─▶ SIGKILL the agent
      (a request to an app or to the keeper that came back on the engine queue is an answer too)
   D  disarmed: nothing is zoomed
   C  clean exit                         ─▶ the keeper exits once it holds no display
   Q  a quit that owes its record, or    ─▶ restore-only is started, and told that no crash
      left a window or a display            happened (--after-quit); for the record alone also
                                            when no display is held any more
   the connection ends without a word    ─▶ restore-only is started (--after-crash): through
                                            Launch Services for an app bundle, directly for a
                                            development build

 agent and restore-only: take the one lock file first. No lock ─▶ touch neither socket nor journal.
 restore, always from the journal: for each entry: does the process still have that bundle id?
   ─▶ find the window (number, then title, then size)
   ─▶ set the real frame, or the same relative place on a surviving display when its display is gone
   ─▶ read it back ─▶ drop the entry
   ─▶ return the pointer to its mapped place ─▶ ask the keeper to remove the emptied displays
   All restored ─▶ a notice for 4 s.   Some missing ─▶ MS5001; "Try again" brings each app forward.

 If the keeper itself dies, its displays vanish: macOS puts their windows on the first desktop
   and Accessibility no longer lists them (measured). The next start reports them with MS5001.
```

- Restore-only mode is started through Launch Services when the tool is an app bundle, so it runs under the app's own Accessibility grant. A development build is started directly and runs under the terminal's grants.
- Measured on 2026-11-29 with a development build under the terminal's grants: after `kill -9` of the agent, restore-only mode put a zoomed window back at its exact frame in about 150 ms. The same measurement for an installed bundle under its own grants waits for the owner's grant ([issue #11](https://github.com/laststance/multi-scale/issues/11)).
- A hang is turned into a crash: after 10 seconds without a heartbeat while a window is away from its real frame, the keeper kills the agent, and the crash path restores the windows. The watch begins when the first window of a step is on record as on its way, before it moves, and ends when no window is away any more, also not one that could not be put back. `MULTI_SCALE_NO_WATCHDOG=1` turns this off for debugging. A request of the agent that the keeper has answered counts as a heartbeat: while the keeper works on one (a request that changes the displays may take up to 30 seconds), the agent waits and cannot send any. An event tap that is off counts as silence too, so no zoom starts while it is off: the zoom is refused with MS1003, and the popover offers a restart. A window that a zoomed app opens in that state is not taken in either, and stays on the real display until the tap is on again.
- Busy is not hanging. An app that does not answer costs the engine one second per request, and several such apps keep its queue busy without a pause. So every request to an app or to the keeper that comes back, answered or timed out, counts as a sign of life, and the periodic check never queues up more than once. A queue that really hangs marks nothing and is ended as before.
- After a lost connection the agent connects to the keeper again and asks to be watched again. A keeper that ended took its displays with it: the agent notices that its slots are gone and makes new ones at the next zoom.
- The keeper acts only on the end of the agent's newest connection, so the end of an older one changes nothing. It ends a silent agent by the process number the kernel reports for that connection, never by a number a message claims, and it refuses an agent whose number does not match. An agent that is refused does not go on: a zoom then fails with MS3001 instead of running without its safety net.
- A connection has to say who it is before the keeper does anything with the displays for it, and the requests that switch the watch over the agent on or off count on the agent's own newest connection only. The other end is always a process of the same user, who could end the keeper with a signal just as well, so for the displays this is no defence against that user; it keeps a confused or outdated client from changing what it does not own.
- What a process of the same user must never get from the keeper is the tool's permissions. macOS counts a program that the keeper starts directly as the tool's own, with its Accessibility and Screen Recording. So the keeper starts restore-only mode from where it is itself on disk: the app bundle it lives in, through Launch Services, or the `multi-scale` executable beside it in a build folder. A hello carries no program and no folder, and one that is sent anyway is not read.
- A quit is the engine's last act. Once its restore has run, a zoom that was still waiting is refused and events are ignored: the displays are removed a moment later, and a window that was moved onto one of them in between would go with it. Whether the end is clean is read from the journal at that moment. The record of the restore has to be in the file by then. A write that failed is tried again for a second; a record that names no window any more is removed instead when it cannot be written, which needs no room on a full disk. When the file still does not say what the restore did, the end is not clean. The agent tells the keeper that it quit with only its record owed, and the keeper starts restore-only mode with that word: the run writes the record and tells of no crash, or tells of the record when it cannot write it either. A state folder that is gone, with its volume, is the exception. The lock that run takes lies in the folder, so the run could not start. The keeper's socket lies there too, unless its path is too long. A keeper that kept the displays could then not be reached any more, also once the volume is back, and no zoom could start beside them. With every window back, the displays therefore go as at a clean end. The quit's answer says that the record is owed (MS9001), and the next start puts the windows it names back once more. A quit from the menu has nobody to answer, and shows nothing in that state. What the tool read or wrote in that folder last is its word on the file until the folder is back, so a quit or a restore that would write nothing else owes nothing, and a damaged record that was left in its place is not taken for repaired. A read that finds the file but cannot read it leaves no word: what was read or written before no longer says what the file holds. A start whose folder was not there before and after its read, and whose read failed or found no record, has read nothing: the volume went away between the lock, which lies in that folder, and the read. Such a tool says so in a notice at its start, and answers `multi-scale restore` and `multi-scale quit` with it (MS5001). It zooms no app, writes no record and moves none aside until it is started again, also once the folder is back. So nothing goes over the record, and the next start does with it what a start does, before anything else has happened. A read that found a record did read the file, as the volume came back or before it went away, and the windows on it are put back. That a quit happened is never concluded from where the windows are. An agent that crashes in the middle of a step, before a window has moved, leaves every window in its place as well, and that is told as the crash it is.
- `multi-scale restore` starts a run of restore-only mode when no agent runs, and reads what the run did from a file: the run can be started through Launch Services, where the command sees neither its exit code nor its output. The file has a name that no other invocation of the command had, so the answer of another run is never read for it. It lies in the state folder, or, when that takes no file, in the folder that macOS keeps for the user's temporary files, which is asked of the system and not read from `TMPDIR`. Without such a folder, or with one that other users can write to or look into, there is no second place, and a run that cannot leave its answer leaves none, which the command says.
- An event tap that could not be created although Accessibility is granted is tried again at the earliest five seconds after that try ended. The interface asks for it at every refresh and the engine before every zoom, and each try starts a thread and waits for it; the log names the first of a row of failures.
- Restore-only mode, when the keeper starts it, waits up to five seconds for the agent's lock: an agent whose quit left a window away closes its connection before its process is gone.
- An app is started through Launch Services, which gives it a clean environment. A state folder set with `MULTI_SCALE_HOME` is therefore named to `open` itself (`--env`), by the keeper, by `multi-scale restore` and when an installed app is started from a terminal.
- If the keeper itself is killed, the windows on its displays are stranded on the first desktop. The next start reports them with MS5001. Bringing each app forward and running `multi-scale restore` puts them back.
- The keeper runs as a child of the agent, not under launchd, because launchd can refuse a rebuilt ad-hoc agent. Moving it to launchd waits for signed releases ([issue #13](https://github.com/laststance/multi-scale/issues/13)).

### Why slots

A virtual display hangs from a corner of the real display. The corner is chosen to have no hot-corner action, tried in the order bottom-right, bottom-left, top-right, top-left, because the pointer lands on that corner if a display ever vanishes. On the test Mac the bottom-right corner puts the display to sleep.

The first build created one display per level when the level was needed and removed it when the level emptied. That failed in practice, for a measured reason: macOS reacts to a change of the *set* of displays by moving displays and windows back to places it remembers, including windows that sit on a different virtual display.

So the displays are kept as **slots**:

- When the agent starts, one slot is created per free corner of the screen, all together. Each slot is speculatively sized for one zoom step.
- A level takes the idle slot that already has its size when one is there, and resizes another idle slot otherwise. Resizing a slot does not change the set of displays. While a step finishes, an idle slot is resized for the next step when no slot already has that size.
- When a level empties, its slot becomes idle. About two minutes (120 s) after the last level went away, all slots are removed together.
- A slot keeps its corner and takes the size of its level. With several real displays, a level of a larger display can be too large for a corner that was free for the display zoomed first: it would reach over another real display, and macOS would rearrange the displays. So a level takes only a slot at a corner where its display's largest level has room. When no slot has room, or the slots are too small for a display that came later, a new set is made, once no slot is in use and nothing sits on the old ones.
- No new set is made beside displays the keeper still holds from an earlier run, or from a request whose answer came too late: they are let go first, and while a window sits on one of them, nothing is zoomed.
- One slot stays spare, because moving an app from one percentage to another needs both levels for a moment. So a screen carries one fewer different percentage at once than it has free corners: two on a Mac with one hot corner. A further percentage is refused with MS2006.

The first zoom of a session can still wait for the slots when it comes before their creation finished. Later steps are much faster because most level displays already have the size they need. While anything is zoomed, a capture whose level has just emptied stays running but hidden, so stepping back to that level does not pay ScreenCaptureKit startup again; it is stopped when nothing is zoomed. Once the new live picture is visible, the reply does not wait for the scan that proves an empty display has no foreign windows: overlay and pointer cleanup happen at once, and that scan removes the empty level record immediately after the reply on the engine queue.

## The tool's own windows

The tool's displays are screens like any other to macOS. While a zoomed app is in front, one of them is even the main screen, and its menu bar is the active one. Four rules follow, each from something that went wrong in a live run:

- **Every window of the tool's own opens on a real screen.** The HUD, notices, Settings, the setup window and the popover ask `DisplayAdapter.realScreens` where to go, never the main screen. The popover opens under the same item of the real display's menu bar when the item that was pressed (by the keyboard or VoiceOver) is on one of the tool's displays.
- **Only windows with a title bar are "the app's windows" of the tool itself.** The setup window is zoomed by its own demo, so the tool can be its own target. Its pictures, stills, HUD and popover are the tool at work and are never zoomed, moved or measured (`AccessibilityWindows.isOwnHelper`).
- **Accessibility requests to the tool's own windows run on the main thread.** A request to another app travels to that app. A request to this process is served by AppKit on the calling thread, and AppKit stops the process when a window changes its display off the main thread (`AccessibilityWindows.ownWindows`).
- **The demo window goes back before it closes.** "Done" and the close button reset its zoom and close the window when the reset has finished.

While a zoomed app is in front, the menu bar on the real display is drawn dimmed, as on any display that is not the active one. Its menus and items work with one click ([issue #14](https://github.com/laststance/multi-scale/issues/14)).

## Keys

The rule is a pure function in `ShortcutPolicy.swift`, unit tested for US and JIS layouts.

- Keys are matched by the character the keyboard produces under the current input source, so the rule holds on US and JIS layouts.
- An event without Command leaves the event tap before it is decoded. Nothing about any key is stored.
- Plain ⌘ +, ⌘ − and ⌘ 0 are taken only in apps whose menus have no item for them, unless the user decided otherwise for that app. ⌘ 0 is taken only while the app is zoomed. It is judged by its own menu item: an app with its own ⌘ + and nothing on ⌘ 0 is reset with ⌘ 0.
- ⌃ ⌘ + and ⌃ ⌘ − are always taken. ⌃ ⌘ 0 is taken only while the frontmost app is zoomed, and ⌃ ⌥ ⌘ 0 only while something is zoomed or waits to be restored, because Finder uses both combinations.
- Reading an app's menus takes 75 to 558 ms (measured), too long for the moment a key is pressed. So menus are read in the background when an app becomes active. Until a reading exists, or when a reading fails, the plain keys go to the app. A reading older than a minute is read again, also in the background, when a plain zoom key is pressed; that press is still judged by the reading that exists.
- A key the tool took stays the tool's until it is released. After ⌘ 0 has reset an app nothing is zoomed, and the rule alone would hand the repeats of the held key to the app.

## What is measured and what is assumed

Measured on macOS 27.2.1, Apple silicon, the 16-inch built-in display at "looks like 1728x1117":

- A HiDPI virtual display is created in about 225 ms and removed cleanly (gate G1).
- A display capture with the wallpaper excluded has alpha 0 where nothing is drawn; a content change reaches the capture in a mean of 10.8 ms at 120 Hz (gate G2).
- The motivating app re-lays out at 110% and 125%, and its 732-point minimum height caps a maximized window at 148% (gate G0).
- In a first bridge run with posted clicks, 30 of 30 clicks reached the fixture, and the picture trailed the window by a mean of 11.2 ms.
- Reading an app's menus takes 75 to 558 ms.
- A window on a display that vanishes leaves the current desktop and Accessibility's reach.
- After `kill -9` of the agent, a development build put a zoomed window back in 130 to 230 ms.
- In the macOS 26.5.2 virtual machine, after startup slot preparation, zoom steps to 110%, 125%, 150% and 175% took 291 to 531 ms over three consecutive gate runs; stepping back down took 191 to 474 ms in a follow-up run. A key pressed while startup slot preparation is still running can still wait for it. A reset takes about 0.2 seconds.
- Through the running tool, with posted input: the zoom keys zoom, fold five quick presses into one step and reset; 30 of 30 clicks on the pictures of two zoomed apps at two levels reached the right window; typed text arrived (gates `keys` and `bridge`).
- Asking the window server which windows are above the overlay took 24 to 37 ms on the event tap's thread with about 270 windows open; two hit tests answer the same question in under 20 ms.
- A capture that is stopped behind an unanswered `updateContentFilter` leaves nine pipes open in `replayd`: five of five times with ScreenCaptureKit alone, in the virtual machine. With the build from before the fix, 20 changes of level left 36 pipes open.

- The first-run demo, where the tool zooms its own setup window: 110% and 125% and back with the real keys, "Done", and the agent still running (gate `demo`, in the virtual machine).

Not measured yet:

- Clicks, typing and menus with a hand on the mouse: the gates post their input, and a posted click does not always bring an app forward as a real one does.
- A context menu, a real window overlapping a zoomed one, and a desktop switch (the rest of gate G3).
- The pointer's handoff between the real pointer and the drawn cursor, frame by frame ([issue #17](https://github.com/laststance/multi-scale/issues/17)).
- The real panels in Dark, Increase Contrast and Reduce Transparency, with the keyboard alone, and with VoiceOver ([issue #20](https://github.com/laststance/multi-scale/issues/20)).
- The zoom transition at 120 frames a second, next to a still window of another app. It was recorded at 60 frames a second with no other window, in the virtual machine ([gates.md](gates.md#the-zoom-transition-on-a-recording)).
- Whether the zoomed app is pleasant to use, and the added click-to-highlight delay against the proposed 50 ms threshold (gate G4).
- Recovery for an installed bundle under its own grants, and `multi-scale restore` from a shell that holds no permission ([issue #11](https://github.com/laststance/multi-scale/issues/11)).
- Whether one pointer warp per event stays smooth at 120 Hz.
- A second display, or "Displays have separate Spaces" turned off ([issue #12](https://github.com/laststance/multi-scale/issues/12)).
- Whether an input method's candidate window appears at the right place in the picture.
