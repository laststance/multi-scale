#!/usr/bin/env bash
# shellcheck disable=SC2088 # ~ in messages is text for the reader, not a path to expand
# restore-through-installed.sh: asks the installed multi-scale to put every window back
# and stop, then checks that nothing is left away from its real frame.
#
# Why: a source build is signed ad hoc, and macOS ties the Accessibility grant
# to that exact build. The installed build is the one that holds a working
# grant, so it is the one that must restore windows before it is replaced
# (`make install`) or removed (`make uninstall`). A new build would have no
# grant yet and could not move a window.
#
# Usage: scripts/restore-through-installed.sh "make install"
#   The argument names the caller in messages. Does nothing when no build is
#   installed at ~/Applications/multi-scale.app.
#
# Exit codes: 0 every window is home (or nothing is installed), 1 windows are
# still away, the restore itself failed, or the state could not be read; the
# message says what and how to fix it, with the fix on the last line.
#
# MULTI_SCALE_HOME is taken out of the environment: the installed app was
# opened through Launch Services and uses the default state folder, whatever
# folder a developer's shell points `make run` at.
#
# MULTI_SCALE_INSTALL_FORCE=1 turns the stop into a warning. Use it only when
# the installed build cannot run at all.
set -euo pipefail
unset MULTI_SCALE_HOME

readonly caller="${1:-make install}"
readonly app="$HOME/Applications/multi-scale.app"
readonly exe="$app/Contents/MacOS/multi-scale"
readonly shown_exe="~/Applications/multi-scale.app/Contents/MacOS/multi-scale"
# The word for what did not happen to the installed app.
if [[ "$caller" == *uninstall* ]]; then verb="removed"; else verb="replaced"; fi
readonly verb

# Nothing installed: nothing to restore.
if [[ ! -e "$app" ]]; then
  exit 0
fi

# stop <what> <left changed> <fix>: the error contract, fix on the last line.
stop() {
  if [[ "${MULTI_SCALE_INSTALL_FORCE:-}" == "1" ]]; then
    echo "==> Warning: $1 (MULTI_SCALE_INSTALL_FORCE=1, going on)" >&2
    exit 0
  fi
  {
    echo "$caller: $1"
    echo "  left changed: $2"
    echo "  why: the installed build holds the permission grant that restore needs; a new build would not"
    echo "  fix: $3"
  } >&2
  exit 1
}

# An app that is there but cannot be run is not "nothing installed": windows
# may be away, and only that build holds the grant that brings them back.
if [[ ! -x "$exe" ]]; then
  stop "$shown_exe is there but cannot be run, so the installed build cannot put its windows back" \
    "nothing; the installed app was not $verb" \
    "look for windows that are away with another copy of the tool (\`multi-scale status\`), then rerun with MULTI_SCALE_INSTALL_FORCE=1 to go on without the installed build"
fi

printf '==> Putting windows back through the installed build ... '

# 1. Ask the running agent to restore and stop. Exit 4 means it was not running.
set +e
"$exe" quit >/dev/null 2>&1
quit_code=$?
set -e

# 2. Restore from the journal. Without an agent this starts the installed app
#    in restore-only mode through Launch Services, under its own grant.
set +e
restore_output="$("$exe" restore 2>&1)"
restore_code=$?
set -e
# The first line of what restore said, for the message when it failed.
restore_said="$(printf '%s\n' "$restore_output" | head -n 1)"

# A restore that failed is a stop of its own, before anything is counted: a
# record that could not be read would count as "0 windows away".
if ((restore_code != 0)); then
  echo "failed"
  stop "the installed build's restore failed with exit code $restore_code: ${restore_said:-no message}" \
    "windows may still be zoomed or on an invisible display; the installed app was not $verb" \
    "run \`$shown_exe restore\` and follow its fix line, then rerun \`$caller\`"
fi

# 3. Read what is left. The agent can take a moment to exit after `quit`, so
#    wait up to 5 seconds for status to report it stopped.
status_json=""
agent_running="true"
for _ in 1 2 3 4 5 6 7 8 9 10; do
  set +e
  status_json="$("$exe" status --json 2>/dev/null)"
  set -e
  agent_running="$(printf '%s' "$status_json" | plutil -extract status.agentRunning raw -o - - 2>/dev/null || echo unknown)"
  if [[ "$agent_running" == "false" ]]; then
    break
  fi
  sleep 0.5
done

# An agent that was only just starting did not hear the first quit (it had
# no socket yet, so quit said "not running"). It is asked once more.
if [[ "$agent_running" == "true" && "$quit_code" != "0" ]]; then
  set +e
  "$exe" quit >/dev/null 2>&1
  quit_code=$?
  set -e
  for _ in 1 2 3 4 5 6 7 8 9 10; do
    set +e
    status_json="$("$exe" status --json 2>/dev/null)"
    set -e
    agent_running="$(printf '%s' "$status_json" | plutil -extract status.agentRunning raw -o - - 2>/dev/null || echo unknown)"
    if [[ "$agent_running" == "false" ]]; then
      break
    fi
    sleep 0.5
  done
fi

if [[ "$agent_running" == "true" ]]; then
  echo "failed"
  stop "the installed agent is still running after \`multi-scale quit\` (quit exited $quit_code)" \
    "nothing; the installed app was not $verb" \
    "quit multi-scale from its menu bar item or run \`$shown_exe quit\`, then rerun \`$caller\`"
fi

away="$(printf '%s' "$status_json" | plutil -extract status.windowsAwayFromHome raw -o - - 2>/dev/null || true)"
waiting="$(printf '%s' "$status_json" | plutil -extract status.windowsWaitingForRestore raw -o - - 2>/dev/null || true)"
if [[ ! "$away" =~ ^[0-9]+$ || ! "$waiting" =~ ^[0-9]+$ ]]; then
  echo "failed"
  stop "could not read \`$shown_exe status --json\` (quit exited $quit_code, restore exited $restore_code)" \
    "unknown; the installed app was not $verb" \
    "run \`$shown_exe status\` to see the state; if the installed build cannot run at all, rerun with \`MULTI_SCALE_INSTALL_FORCE=1 $caller\`"
fi

if ((away > 0 || waiting > 0)); then
  echo "failed"
  stop "the installed build could not put every window back: $away away from their real frames, $waiting waiting to be restored (restore exited $restore_code)" \
    "those windows are still zoomed or on an invisible display; the installed app was not $verb" \
    "bring each zoomed app forward, run \`$shown_exe restore\` (up to three times; also look on your first desktop), then rerun \`$caller\`"
fi

echo "ok"
