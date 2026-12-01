# Invariants

Six promises hold whatever the user, the apps and the Mac do. Each one is bound to a property test: a test that plays thousands of random sequences of events against the engine, and fails when one sequence breaks the promise.

A unit test checks a case that somebody thought of. A property test checks the promise itself, in cases that nobody thought of. The engine runs there over the fakes of its ports (`World`, in `Tests/MultiScaleCoreTests/TestSupport.swift`), so a property test needs no permission, like every other unit test.

| # | The promise | Bound by |
|---|---|---|
| 1 | A window's real size is never lost | `theRealSizeIsNeverLost`, `sizesComeBackWhenTheAppAnswersAtTheStart`, `everyWindowCanGetItsRealSizeBackWhateverTheStartFound`; one case is a known issue (below) |
| 2 | The user's last action wins over any automatic retry | `aResetByHandHoldsAgainstEveryRetry`, `aCopyThatWasResetStaysSo` |
| 3 | Every automatic retry ends within its deadline, and the periodic check stops when nothing is owed | `aRetryEndsWithinItsHalfMinute`, `aRememberedZoomComesOnceItsReasonHasPassed` |
| 4 | Every record has one owner | `aCopyThatRanBesideNeverTakesTheRecord` |
| 5 | The record on disk never names fewer windows away than the engine knows | `theRecordOnDiskIsTrueWhenNothingIsOwed`, `aWriteThatWasOwedIsWrittenOnceTheVolumeIsBack`, `aQuitThatSaysWrittenDidWrite`, `aWindowOnAVirtualDisplayIsAlwaysOnRecord` |
| 6 | A window on a virtual display always has a record and a way back, with a notice | `aWindowOnAVirtualDisplayIsAlwaysOnRecord`, `aWindowThatCannotComeBackIsToldAndComesBackLater` |

The tests are in `Tests/MultiScaleCoreTests`: `SizePropertyTests.swift`, `UserActionPropertyTests.swift`, `RetryPropertyTests.swift`, `OwnerPropertyTests.swift`, `RecordPropertyTests.swift` and `RecordAtStartPropertyTests.swift`. What they share (the knobs, the random source, the failure message) is in `PropertySupport.swift`.

## 1. A window's real size is never lost

**What you see.** An app quits while it is zoomed and opens again. Its window comes back smaller than it was, because the app saved the zoomed size. Whatever happens next, a zoom and a reset give the window the size it had before you ever zoomed it.

**The promise.** The record of a window holds its real size until the window has it back. A shrunken window is never zoomed from its shrunken size, because that size would then pass for the real one.

**Bound by.**

- `theRealSizeIsNeverLost`: Homebrew quit at 125% and runs again with the smaller size it saved. Twelve random events follow: the app goes silent or answers, the window will not move, the event tap goes off, the live picture fails, a listing fails, the user zooms or resets, Restore all windows, the displays change, the session pauses, half a minute goes by, the tool quits and starts again after a crash's restore. Then every obstacle ends, a check passes, the user zooms to 125% and resets. The window has 900 by 632 points again.
- `sizesComeBackWhenTheAppAnswersAtTheStart`: the same world, with the app answering when the tool starts. Obstacles come and go for up to 24 seconds, then they end and two checks pass. Without a remembered zoom the window has its real size, and nothing is owed: the periodic check has stopped. With 125% remembered, the app is zoomed from its real size.
- `everyWindowCanGetItsRealSizeBackWhateverTheStartFound`: two apps that an earlier run zoomed or not, each of which may have quit and be back, with its window or before it, and a tool that starts on what that run left. Its record can be read, or is out of reach with its volume. Fourteen random events follow: zooms and resets by hand, Restore all windows, "Try again", checks, half a minute, apps that quit and are launched with the size they saved, the displays changing, a disk that takes no write, the event tap off, no live picture, an app that goes silent, the tool quitting or ending without a word and starting again, and the volume going away or coming back, also in the middle of any of them. Then everything works again, a tool that could not read its record is started again as it asks, every app is zoomed and reset by hand, and every window is asked back: each has its real size. Three things lose a size by design and are not played: a window that is not seen by the end of the half minute after its app's launch, a zoom by hand of an app that shows no window, and a tool that ends beside a write it owes. A damaged record that stays in its place and is repaired while the tool runs is not played either: a zoom by hand right after the repair takes the size a window has for the real one (issue #REPAIRED).

**Known issue.** If the app does not answer when the tool starts, or its window does not take its real size then, nothing tries again at a later check. The window keeps the smaller size until the next zoom of the app, which gives the real size back first. That case is left as it is on `main`, and it is tracked in [issue #43](https://github.com/laststance/multi-scale/issues/43). `sizesComeBackWithinTheHalfMinute` plays it, inside `withKnownIssue(isIntermittent: true)`: it fails within its first sequences, and the run goes on. When the case is fixed, remove the wrapper, and the test becomes a plain check.

## 2. The user's last action wins over any automatic retry

**What you see.** You reset an app, or press Restore all windows. Nothing zooms it again behind your back: not the retry of a zoom that was refused at the start, not the check every two seconds, not the wait for an app's launch.

**The promise.**

- An app that was reset by hand, or that Restore all windows put back, stays at 100% until the user zooms it, or until the displays or the session have settled, which apply every remembered zoom again on purpose.
- What the tool zooms by itself is the zoom remembered at that moment. A retry that was refused at the start with 125% does not zoom a copy to 125% after you zoomed the other copy to 150%.

**Bound by.**

- `aResetByHandHoldsAgainstEveryRetry`: Homebrew, sometimes with a copy, and 125% sometimes remembered. The tool starts under obstacles, and twelve random events follow: zooms and resets by hand, Restore all windows, checks, half a minute, the obstacles and the volume coming and going, a window minimized, a change of displays, a pause. After each event, an app that was put at 100% by hand is at 100%, and every zoom that the tool applied by itself is the zoom that was remembered before the event.
- `aCopyThatWasResetStaysSo`: two copies, both owed 125% because the event tap was off at the start. Nine random events close together. A copy that was reset is not zoomed by a check, by the other copy, or by a window that comes back from the Dock, and no retry applies an older zoom.

## 3. Every automatic retry ends within its deadline, and the periodic check stops when nothing is owed

**What you see.** A zoom that was refused for a passing reason (the app was slow, the picture did not come, the event tap was off) is tried again at every check for half a minute. It comes as soon as the reason has passed. After the half minute nothing is tried again, and the tool does not wake every two seconds for nothing.

**The promise.** A remembered zoom that was refused for a passing reason is applied at a later check once its reason has passed, within the half minute. A retry that cannot succeed ends at its deadline, with the periodic check, and a change that comes later brings no zoom. The same holds for the wait for an app that was launched.

**Bound by.**

- `aRememberedZoomComesOnceItsReasonHasPassed`: up to four reasons stand in the way at the start (event tap off, no live picture, no stills, the app silent), each going away at a check of its own within 24 seconds. After 28 seconds Homebrew is at 125%.
- `aRetryEndsWithinItsHalfMinute`: the same reasons, and none of them goes away. A copy of Homebrew is launched at one of the first checks. After 54 seconds nothing is zoomed and the periodic check has stopped. Then every obstacle ends, two checks pass, and still nothing is zoomed.
- `sizesComeBackWhenTheAppAnswersAtTheStart` (invariant 1) also ends with "nothing is owed" when no zoom is remembered: the periodic check has stopped.

## 4. Every record has one owner

**What you see.** An app that quit zoomed leaves a record of each window: its real size, for the app's next launch. A second copy of the app that was running beside it is not that launch. It does not get a size from the record, and it does not use the record up. The app that is launched again does.

**The promise.** A record is spent by the app that is launched again, once, and never by a copy that ran beside the app that quit.

**Bound by.** `aCopyThatRanBesideNeverTakesTheRecord`: Homebrew runs with a copy, and is zoomed to 125%, and quits. Eight random events follow: checks, half a minute, the copy opening a window of the very size and title the record waits for, the copy brought to the front, a change of displays, a pause, and the app launched again once, with the size it saved. No window of the copy is given the record's real size. Until the app is launched again the record is still there. Afterwards it is spent, and the window has its real size.

**Not bound.** The app that starts its successor a moment before it quits (the successor is lent the record once, and the record stays), and a restart of the tool, which forgets which processes ran beside (so every copy counts again, on purpose). Example tests cover both: see "A copy that was opened a few seconds before the other one quit…" in `EngineEventsTests.swift`.

## 5. The record on disk never names fewer windows away than the engine knows

**What you see.** After a crash or a kill, the tool finds every window it moved and puts it back. A window is never lost because the file did not say where it was.

**The promise.**

- Before a window moves, the file names it, and it names it for as long as the window is away.
- When the tool owes no write, the file says exactly what the engine knows. When it does owe one (the volume is gone, the disk is full), it says so: it tells the user once, and writes again at every check until the file is true.
- A quit that says the record is written has written it.

**Bound by.**

- `theRecordOnDiskIsTrueWhenNothingIsOwed`: two apps, sometimes a copy, and a volume that goes away and comes back at any moment, also in the middle of a step, in the middle of a read of the file, or while the stills go up. Fourteen random events: zooms, resets, checks, Restore all, changes of displays, pauses, obstacles, a copy started, the tool started again (as the agent starts it: what an earlier run left away is put back first). After each event, the file and the engine agree, unless the tool says that it owes the write.
- `aWriteThatWasOwedIsWrittenOnceTheVolumeIsBack`: the walk of `aResetByHandHoldsAgainstEveryRetry` (invariant 2), which also takes the volume away and brings it back, for twelve events. Then the volume comes back, the obstacles end, and one check passes. Nothing is owed, and the file says what the engine knows.
- `aQuitThatSaysWrittenDidWrite`: the same walk, then a quit with its last write, tried twice as the agent does. When the quit says "written", the file says what the engine knows.
- `aWindowOnAVirtualDisplayIsAlwaysOnRecord`: the walk of `theRecordOnDiskIsTrueWhenNothingIsOwed` (`VolumeWalk`). At every move, and after every event, each window that sits on a virtual display is named by the file, also while the volume is gone and the file is the one that was written last.

## 6. A window on a virtual display always has a record and a way back, with a notice

**What you see.** A zoomed window lives on an invisible display. If it cannot come back (its app does not answer, it will not move), Restore all windows tells you which windows are still away, and "Try again" brings them back once nothing is in the way.

**The promise.** A window on a virtual display is on record, in the file, and a restore never drops the record of a window that did not come back. It marks it as owed, names it in the notice, and the next try puts the window back.

**Bound by.**

- `aWindowOnAVirtualDisplayIsAlwaysOnRecord`: see above.
- `aWindowThatCannotComeBackIsToldAndComesBackLater`: the same `VolumeWalk`, then Restore all windows with the obstacles still there. Every window that stays on a virtual display is in the notice (the report names at least as many windows) and on record as unresolved, and the snapshot says that windows wait. Then the obstacles end, the volume is back, and "Try again" is pressed: every window is back on a real display, and the notice says so.

## What is not bound yet

- The fakes have one real display. Several real displays, windows on another desktop, windows in full screen and windows that close are left to the example tests.
- The keeper, the window server, the event tap and the pointer bridge are not in the fakes. The live gates cover them ([gates.md](gates.md)).
- Invariant 1 is bound for an app that quit while zoomed. A window of an app that never quit goes back to its exact frame by the example test "Reset returns the window to its exact frame, removes the level and forgets the step".

## Running the property tests

Every `make test`, and every pull request, plays **3000 sequences of each property**. They start at seed 1, so that a run plays the same sequences everywhere. Together they add about 1.6 seconds to the run of the tests (2.0 seconds instead of 0.4, measured four times each), and take 5.0 seconds when they run one after another. The Mac was Apple silicon with 16 cores, and busy with other builds.

Two variables change that:

| Variable | Effect |
|---|---|
| `FUZZ_RUNS=<n>` | The number of sequences of each property. A number above zero. |
| `FUZZ_SEED=<n>` | The seed of the first sequence; the others follow in order. Default 1. |

```
FUZZ_RUNS=100000 make test                                                                  # a long run of everything
FUZZ_SEED=500000 FUZZ_RUNS=100000 swift test $(scripts/test-flags.sh) --filter 'Properties/'  # only the properties, other seeds
```

The property tests have type names that end in `Properties`, so `--filter 'Properties/'` picks them and nothing else.

**A failure** names the invariant, the seed, and every event of the sequence in words. This one is from an engine that was broken on purpose, so that a retry ignores the zoom the user chose since:

```
The user's last action wins over any automatic retry: an app that was reset stays at 100%, and what the tool zooms by itself is the zoom remembered at that moment.
It broke in 1 of the 400 sequences played (the run stops at 3).
seed 257: process 101 was zoomed to 125% by the tool itself while 100% was remembered
  events: a copy of Homebrew runs as process 101, 125% is remembered for Homebrew, event tap off, no live picture, Homebrew silent, the tool starts, reset 100, event tap on, live picture works, Homebrew answers, check
  replay: SWIFT_DETERMINISTIC_HASHING=1 FUZZ_SEED=257 FUZZ_RUNS=1 make test
  or only this test: SWIFT_DETERMINISTIC_HASHING=1 FUZZ_SEED=257 FUZZ_RUNS=1 swift test $(scripts/test-flags.sh) --filter 'UserActionProperties/aResetByHandHoldsAgainstEveryRetry'
```

**A seed means the same sequence on every Mac.** The tests do their own random picks (`SequenceRandom`) and do not use the standard library's, whose results no release promises to keep.

**One more variable replays exactly.** Swift hashes with a new random seed in every run, and the engine walks tables of apps and windows, so a sequence with two apps can take another path in another run. `SWIFT_DETERMINISTIC_HASHING=1` fixes it: one seed is then one path. A failure that was found without it can pass at its replay; run it again a few times, with the variable and without.

**Every night** `.github/workflows/nightly-properties.yml` plays 1,000,000 sequences of each property, in 4 shards of consecutive seeds, on a range of seeds of the day, with `SWIFT_DETERMINISTIC_HASHING=1`. The workflow can also be started by hand, with other numbers of sequences and another first seed. Its basis: with 100,000 sequences of each property, the thirteen tests took 160 seconds one after another on the Mac above (the slowest, `aRetryEndsWithinItsHalfMinute`, 25 seconds; the known issue stops at once). A million sequences of each are 27 minutes there, and 80 minutes on a runner that is three times slower with the tests one after another. That is more than one job should take, so the work is shared by 4 shards of about 20 minutes each (less when the tests run in parallel), with 60 minutes as the limit of a shard.

## When a property fails

1. Replay the seed (above). The events say what happened, in order.
2. If the engine is wrong, fix the engine and keep the seed's test: the property stays as it is.
3. If the sequence is one that the real tool can never reach, say why in the test and change the test. `VolumeWalk` once started the tool without putting back what an earlier run left away, which the agent never does, and it found a window that stayed on a virtual display; it now starts the tool as the agent does. Do not loosen what a property asserts to make it pass.
4. A real defect that is not fixed in the same change goes to an issue, as every follow-up does (see [CONTRIBUTING.md](../CONTRIBUTING.md)).
