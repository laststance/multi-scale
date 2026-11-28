---
name: Bug report
about: Something went wrong, a window went missing, or a zoom did not work
title: ""
labels: bug
---

<!--
If a window is missing right now, first put it back:
press Control-Option-Command-0, or choose "Restore all windows" in the menu bar
popover, or run `multi-scale restore`. If it is still missing, look on your
first desktop. See docs/troubleshooting.md.
-->

## What happened

What you did, what you expected, and what happened instead. Name the app you zoomed and the percentage.

## What was left changed

Is any window still at a zoomed size, in the wrong place, or missing? Did `multi-scale restore` put it back? Copy the output of `multi-scale status`.

```
paste `multi-scale status` here
```

## The error, if one was shown

Copy the whole message, including the code (for example MS2001) and the `fix:` line.

```
paste the error here
```

## multi-scale doctor --json

Run `multi-scale doctor --json` and paste the output. It holds no window title and shows your home folder as `~`, so it is safe to post.

```json
paste `multi-scale doctor --json` here
```

## macOS version

The output of `sw_vers`, and your Mac's chip (Apple silicon or Intel):

```
paste `sw_vers` here
```

## Logs (optional)

The last lines of `~/Library/Logs/multi-scale/agent.log` and `~/Library/Logs/multi-scale/keeper.log` around the time of the problem. They hold bundle ids, sizes and codes, never window titles.
