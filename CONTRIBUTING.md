# Contributing

multi-scale is a SwiftPM package with no third-party package, on purpose: everything that runs with Accessibility and Screen Recording is in this repository. You need Swift 6.0 or later. The Command Line Tools alone build, install and test the tool (measured with Swift 6.3 on macOS 26). Use `make test` there, not a bare `swift test`: without Xcode, SwiftPM does not find Swift Testing by itself, and `make test` adds the flags that say where it is (`scripts/test-flags.sh`). The tool is tested on macOS 27 on Apple silicon and on macOS 26 in a virtual machine.

`make` lists every target. The design, with the reason for each decision, is [docs/designs/per-app-zoom.md](docs/designs/per-app-zoom.md); the short version is [docs/how-it-works.md](docs/how-it-works.md).

## Architecture map

```
Sources/
  MultiScaleCore/     pure logic; imports no UI framework; everything runs in `swift test`
    Engine/             ZoomEngine, the only owner of zoom state, and the ports it drives
    Geometry/           zoom steps, LevelGeometry (sizes and the mapping), FitPlanner (the fit rule)
    Recovery/           the journal, the one restore path, the keeper protocol
    Shortcuts/          ShortcutPolicy: who gets ⌘ +
    Bridge/             BridgeLogic: when the pointer enters and leaves the picture
    Control/            the command table, the parser, the help, the control protocol
    Errors/             MSError.swift: every error code, defined once
    Strings/            every sentence the tool shows
    Support/            paths, settings, files, Unix sockets, redaction
  MultiScaleApp/      the `multi-scale` executable: agent, command-line client, restore-only mode
    Adapters/           the system behind the engine's ports: displays, Accessibility, apps, the keeper client
    Runtime/            the agent, the control socket, restore-only mode, doctor, the log
    Client/             the command line as a thin client of the agent
    UI/                 the interface and its design tokens
  Keeper/             `multi-scale-keeper`: holds the virtual displays, watches the heartbeat
  CPrivateAPI/        declarations of Apple private API; only the app and the keeper import it
  FixtureApp/         `multi-scale-fixture`: a window that logs what it receives
  Gates/              `multi-scale-gates`: the live gates
Tests/
  MultiScaleCoreTests/  unit tests of the core, against fakes of the ports
spikes/               the throwaway gate spikes and their results; reference only
```

Rules that keep this shape:

- **The core is pure.** `MultiScaleCore` imports no AppKit, ApplicationServices, ScreenCaptureKit, Cocoa, SwiftUI or `CPrivateAPI`. A unit test fails the build when a file in it does. Logic goes into the core, behind a port, so that `swift test` reaches it without permissions.
- **The app holds the adapters.** Code that talks to the system lives in `Sources/MultiScaleApp/Adapters` and stays thin: it does what the engine asks and reports what really happened.
- **The keeper is small.** It holds the virtual displays and watches the heartbeat. It needs no permission, and it should stay the process least likely to die.
- **One definition each.** The zoom steps are in `ZoomSteps.swift`, the error codes in `MSError.swift` (with an entry per code in [docs/errors.md](docs/errors.md), checked by a test), the commands in the command table in `CommandLine.swift`, and every string in `Strings.swift`.
- **One restore path.** Every restore reads the journal. Do not add a second way to put a window back.
- **Privacy.** Never log a window title or anything about a key. An event without Command must leave the event tap before it is decoded. Print the home folder as `~`.

## Live tests

Live tests and gates run against a real window server with real permissions. Two rules:

- **Live tests touch only the fixture app** (`multi-scale-fixture`). Never zoom, move or click a window of another app in a test.
- **A test must never warp the pointer into a hot corner.** A hot corner can put the display to sleep or lock the screen in the middle of a run. The tool hangs its virtual displays from corners without a hot-corner action for the same reason.
- **Run the gates where nothing else uses the pointer or the keyboard**: a Mac nobody is working on, or a macOS virtual machine. The gates post pointer and key events as hardware would. Another person or program moving the pointer makes them fail, and a window in front of the fixture hides its picture. A key goes to whichever app is in front, so the gates send no key unless that app is the fixture.

## Commands

| Command | What it does | Needs permissions |
|---|---|---|
| `make test` | `swift test`: the unit tests of the core | no |
| `make lint` | `swift format lint --strict` over `Sources`, `Tests` and `Package.swift` | no |
| `make format` | the same files, formatted in place | no |
| `make build` | release build of every product | no |
| `make run` | debug build, then the agent in your terminal with its log on stderr | yes, your terminal's |
| `make gates` | debug build, then the live gates against the fixture app; `GATES="..."` passes arguments through | yes, your terminal's |
| `make screenshots` | debug build, then every surface drawn in English to `docs/screenshots` and in Japanese to `docs/screenshots-ja`, in each appearance | no |
| `make signing-identity` | create the stable local signing identity once | no |
| `make bundle` | release build, then `build/multi-scale.app`, signed with the stable identity when present and ad hoc otherwise | no |
| `make install` | the full install from the README's quick start | grants for the new build |

A development build (`make run`, `make gates`) is not an app bundle, so it runs under the permission grants of the terminal that starts it. Grant Accessibility and Screen Recording to your terminal for live work.

`make gates` is the runner for the gates in [docs/gates.md](docs/gates.md). When you close or rerun a gate, record its result, the command and the date there.

The gates post their events, and posted events are not hardware: after a warp, a real trackpad or mouse holds movement back and reports the warp's jump as movement, and a posted event shows neither. A change to how the pointer bridge measures movement or warps the pointer is therefore not verified by the tests or the gates ([issue #79](https://github.com/laststance/multi-scale/issues/79)). Record what real hardware reports with `open -a multi-scale --env MULTI_SCALE_EXPERIMENTAL_KEEP_POINTER_SPEED=1 --env MULTI_SCALE_TRACE_BRIDGE=2` and read the `bridge: t` lines of `~/Library/Logs/multi-scale/agent.log`.

## Environment variables

| Variable | Effect |
|---|---|
| `MULTI_SCALE_HOME=/path` | Points the whole tool at another state folder, with its logs in `logs/` inside it. Use it for an isolated run, so that your real journal and settings in `~/Library/Application Support/multi-scale` are never touched. The unit tests and the live gates use it. |
| `MULTI_SCALE_NO_WATCHDOG=1` | The keeper does not kill an agent that has been silent for 10 seconds. Set it when you debug the agent and stop it at a breakpoint. |
| `MULTI_SCALE_NO_SETUP=1` | The setup window stays closed, also when the settings are new. The live gates set it. |
| `MULTI_SCALE_ONLY=<bundle id>` | The zoom keys act in this one app and are left alone everywhere else. The live gates set it to the fixture, so a test run never takes a key in another app. |
| `MULTI_SCALE_TRACE_BRIDGE=1` | Every mouse-down and every change of the pointer bridge's session goes to the log, with coordinates. It answers "why did my click not reach the zoomed window". Coordinates are logged only with this switch on. |
| `MULTI_SCALE_TRACE_FRAMES=1` | Every five seconds the log says how many frames each level's capture delivered, how many of them carried a new picture, and what the newest one reported as changed. It answers "why is the tool busy while nothing moves": a still window should bring almost none, a window with a blinking insertion point brings sixty a second. |

For example:

```
MULTI_SCALE_HOME=/tmp/ms-dev MULTI_SCALE_NO_WATCHDOG=1 make run
```

## Test style

- **Swift Testing**, not XCTest: `import Testing`, `@Suite`, `@Test`, `#expect`.
- **Name a test by the behaviour it protects**, in `@Test("…")`, so that a failure says which feature broke: `@Test("A 125% level on the test display is 1382 by 867 points")`, not `@Test("virtualUsableSize returns a size")`.
- **Arrange, Act, Assert**, with a `// Arrange`, `// Act` and `// Assert` comment in each test.
- **Hard-code the expected value.** Write `1382 by 867`, not a value computed with the same formula as the code under test.
- Prefer a test that reads on its own over shared helpers. Repetition in tests is fine when it makes each test clear.
- Tests run against fakes of the ports (`TestSupport.swift`) and need no permissions.
- The promises the engine keeps whatever happens, the random-sequence tests that bind them, and the `FUZZ_RUNS` and `FUZZ_SEED` variables that change how many sequences they play are in [docs/invariants.md](docs/invariants.md).

## Pull requests

- `make test` and `make lint` pass. CI runs `swift build`, `swift test` and the lint on every pull request; it runs no live gate.
- A change of behaviour that a user can see gets a line in [CHANGELOG.md](CHANGELOG.md) under `[Unreleased]`.
- A new error code gets an entry in [docs/errors.md](docs/errors.md); the test fails without one.
- A change to a surface gets fresh screenshots from `make screenshots` in the pull request. Check both the English and Japanese galleries for overflow or wrapping.
- Follow-up work goes to a GitHub issue, not to a comment in the code.

## License

MIT, see [LICENSE](LICENSE).
