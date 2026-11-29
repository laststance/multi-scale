#!/usr/bin/env bash
# uninstall.sh: removes the installed multi-scale after it has put every window back.
#
# Why: removing the app while a window is zoomed would leave that window on an
# invisible display, and only the installed build holds the grant that can
# move it back. So the installed build quits and restores first, and the
# removal stops if any window is still away.
#
# What it removes: ~/Applications/multi-scale.app and the ~/.local/bin/multi-scale
# link. What it never removes: the state folder and the logs, and the two
# permission grants. It prints the commands for those instead, so that nothing
# is deleted without the user seeing it.
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
readonly root
readonly target="$HOME/Applications/multi-scale.app"
readonly link="$HOME/.local/bin/multi-scale"

# 1. Restore through the installed build; stops with the reason if a window is away.
"$root/scripts/restore-through-installed.sh" "make uninstall"

# 2. The app.
if [[ -d "$target" ]]; then
  rm -rf "$target"
  echo "==> Removed ~/Applications/multi-scale.app"
else
  echo "==> No app at ~/Applications/multi-scale.app; nothing to remove"
fi

# 3. The link, only when it is ours (a link into the app bundle).
if [[ -L "$link" ]]; then
  if [[ "$(readlink "$link")" == "$target/"* ]]; then
    rm "$link"
    echo "==> Removed ~/.local/bin/multi-scale"
  else
    echo "==> Kept ~/.local/bin/multi-scale: it points somewhere else ($(readlink "$link"))"
  fi
fi

# 4. What is left, and how to remove it by hand.
cat <<'EOF'
==> Kept your settings and logs. To remove them too:
      rm -rf ~/Library/Application\ Support/multi-scale ~/Library/Logs/multi-scale
==> To reset the two permissions:
      tccutil reset Accessibility io.laststance.multi-scale
      tccutil reset ScreenCapture io.laststance.multi-scale
EOF
