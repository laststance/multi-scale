# Security

multi-scale runs with Accessibility and Screen Recording. Please treat anything that lets another program use those permissions through multi-scale, or read what it captures, as a security problem, and report it privately.

## How to report

Use GitHub's private vulnerability reporting for this repository: the **Security** tab, then **Report a vulnerability** (<https://github.com/laststance/multi-scale/security/advisories/new>). Please do not open a public issue for it.

Say which version you run (`multi-scale --version`), your macOS version, and how to reproduce it. `multi-scale doctor --json` holds no window title and shows your home folder as `~`, so its output is safe to attach.

## What the tool does with its permissions

- **Accessibility** moves the zoomed app's windows and passes the pointer to them. Keys pressed without Command leave the tool before they are decoded, and nothing about any key is stored.
- **Screen Recording** shows the zoomed window. Frames stay in memory and are never saved or sent.
- **No telemetry.** The tool makes no network connection.
- The control socket and the journal are in a folder with mode 0700, and the journal has mode 0600. It holds window numbers and frames until its windows are restored, and no window title: a file can be read by every process of the user, also by one that macOS does not let read window titles. Titles are kept in memory only. Logs hold bundle ids, sizes and error codes, never titles.
- The two sockets take connections from the same user only. A process of that user can ask the tool to zoom, restore or quit, and can ask the keeper for displays. It cannot make either of them start a program: after a crash the keeper starts the tool it sits beside, found from its own place on disk, so no other program runs under the tool's permissions.

The details are in [docs/how-it-works.md](docs/how-it-works.md).

## Supported versions

The project is at its first version and is built from source. Fixes go to `main`.
