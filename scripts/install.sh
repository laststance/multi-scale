#!/usr/bin/env bash
# shellcheck disable=SC2088 # ~ in messages is text for the reader, not a path to expand
# install.sh: builds multi-scale from source and installs it for the current user.
#
# Why: the first version is distributed as source (signed releases are issue
# #1). This is the one golden path from the README: check the tools, let an
# older install put its windows back, build, bundle, install to
# ~/Applications, link the command line, and open the app.
#
# Steps:
#   1. scripts/check-tools.sh: Swift 6.0 or later, else MS0001 and exit 3.
#   2. scripts/restore-through-installed.sh: an older install quits, restores
#      every window and is checked; the install stops if any window is away.
#   3. swift build -c release, then scripts/bundle.sh.
#   4. copy build/multi-scale.app into ~/Applications beside the installed
#      app, and let it take that app's place only once the copy is complete.
#   5. link ~/.local/bin/multi-scale to the app's executable.
#   6. open the app.
#
# Every failure prints what failed with the real values and the fix on the
# last line. Nothing in the state folder is touched.
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
readonly root
readonly target="$HOME/Applications/multi-scale.app"
readonly bin_dir="$HOME/.local/bin"
readonly link="$bin_dir/multi-scale"
readonly log="$root/build/install-build.log"

# fail <what> <left changed> <fix>: the error contract, fix on the last line.
fail() {
  {
    echo "make install: $1"
    echo "  left changed: $2"
    echo "  fix: $3"
  } >&2
  exit 1
}

cd "$root"

# An earlier run that was ended between its two moves (a kill, a power cut)
# left the app that worked under its hidden name. It goes back before
# anything else is looked at: step 2 has to find it, to put its windows
# back, and a build that fails below must not leave the Mac without the app.
readonly staged="$HOME/Applications/.multi-scale.app.installing"
readonly replaced="$HOME/Applications/.multi-scale.app.replaced"
if [[ ! -e "$target" && -e "$replaced" ]]; then
  mv "$replaced" "$target"
  echo "==> Put back the app that an interrupted install had moved aside"
fi

# 1. Tools. check-tools.sh prints its own line and its own failure (exit 3).
scripts/check-tools.sh

# 2. An older install restores first, under the grant it holds.
scripts/restore-through-installed.sh "make install"

# 3. Build and bundle. The compiler output goes to a log; it is shown on failure.
mkdir -p "$root/build"
printf '==> Building multi-scale (release) ... '
started=$SECONDS
set +e
swift build -c release >"$log" 2>&1
build_code=$?
set -e
if ((build_code != 0)); then
  echo "failed"
  tail -n 20 "$log" >&2
  # Step 2 has asked a running installed build to stop. It is still installed.
  if [[ -d "$target" ]]; then
    left="the installed app was not replaced, but it was asked to quit; open it again with \`open ~/Applications/multi-scale.app\`"
  else
    left="nothing"
  fi
  fail "\`swift build -c release\` exited $build_code; the last lines are above, the whole output is in build/install-build.log" \
    "$left" \
    "fix the first error in the log, or run \`make build\` to see the whole output, then rerun \`make install\`"
fi
echo "done in $((SECONDS - started))s"
scripts/bundle.sh >/dev/null

# 4. Install. The new bundle is copied beside the installed one first and
#    takes its place only when the copy is complete: a copy that fails (a
#    full disk, an interrupted run) must not cost the user the app that worked.
mkdir -p "$HOME/Applications"
if [[ -d "$target" ]]; then kept="nothing; the app that was installed before is still in place"; else kept="nothing"; fi
rm -rf "$staged" "$replaced"
if ! ditto "$root/build/multi-scale.app" "$staged"; then
  rm -rf "$staged"
  fail "could not copy build/multi-scale.app into ~/Applications" \
    "$kept" \
    "check that ~/Applications is writable and that the disk has room, then rerun \`make install\`"
fi
# From here until the new app is in place, an interruption puts the old one
# back at once, without waiting for the next run to do it.
put_old_app_back() {
  if [[ ! -e "$target" && -e "$replaced" ]]; then mv "$replaced" "$target"; fi
}
trap 'put_old_app_back; exit 130' INT TERM HUP
# The old bundle was asked to stop in step 2; a running file keeps its old
# copy until it exits, so moving it away is safe.
if [[ -e "$target" ]] && ! mv "$target" "$replaced"; then
  rm -rf "$staged"
  fail "could not move the installed ~/Applications/multi-scale.app out of the way" \
    "$kept" \
    "check that ~/Applications is writable, then rerun \`make install\`"
fi
if ! mv "$staged" "$target"; then
  # The app that worked goes back to its place.
  if [[ -e "$replaced" ]]; then mv "$replaced" "$target"; fi
  rm -rf "$staged"
  fail "could not put the new app at ~/Applications/multi-scale.app" \
    "$kept" \
    "check that ~/Applications is writable, then rerun \`make install\`"
fi
trap - INT TERM HUP
rm -rf "$replaced"
echo "==> Installed ~/Applications/multi-scale.app"

# 5. The command line. Never replace a file that is not our own link.
mkdir -p "$bin_dir"
if [[ -e "$link" && ! -L "$link" ]]; then
  fail "~/.local/bin/multi-scale exists and is not a link made by \`make install\`" \
    "the app is installed; the command-line link was not made" \
    "move ~/.local/bin/multi-scale away, then rerun \`make install\`"
fi
# A link is ours only when it points into this app. Another tool's link, or a
# link to another install, is left alone.
if [[ -L "$link" && "$(readlink "$link")" != "$target/"* ]]; then
  fail "~/.local/bin/multi-scale is a link to $(readlink "$link"), which \`make install\` did not make" \
    "the app is installed; the command-line link was not changed" \
    "remove ~/.local/bin/multi-scale if you no longer need it, then rerun \`make install\`"
fi
ln -sfn "$target/Contents/MacOS/multi-scale" "$link"
echo "==> Command-line tool: ~/.local/bin/multi-scale"
# A hint, not a failure: the app works without the command line on PATH.
case ":$PATH:" in
  *":$bin_dir:"*) ;;
  *) echo "    ~/.local/bin is not on your PATH. Add it, for example: export PATH=\"\$HOME/.local/bin:\$PATH\"" ;;
esac

# 6. Open the app through Launch Services, so that it runs under its own grants.
if ! open "$target"; then
  fail "\`open ~/Applications/multi-scale.app\` failed" \
    "the app and the command-line link are installed" \
    "open multi-scale from ~/Applications in Finder"
fi
echo "==> Opening multi-scale. Grant the two permissions in the window that appears."
