#!/bin/bash
# Probe for gate G5: what happens to a window on a virtual display when the
# process that owns the display is killed? Uses the fixture app only.
# Usage: spikes/g5-display-loss.sh   (from the repository root, in a terminal
# that holds Accessibility and Screen Recording)
set -u
D=$(mktemp -d "${TMPDIR:-/tmp}/ms-display-loss.XXXXXX")
FLAGS="-fobjc-arc -Wno-deprecated-declarations -framework Cocoa -framework ScreenCaptureKit -framework CoreMedia -framework CoreVideo -framework CoreImage -framework QuartzCore"
clang $FLAGS spikes/fixture.m -o "$D/fixture" || exit 1
clang $FLAGS spikes/g3-bridge.m -o "$D/g3-bridge" || exit 1
swiftc -O spikes/winlist.swift -o "$D/winlist" 2>/dev/null || exit 1
swiftc -O spikes/spaces.swift -o "$D/spaces" 2>/dev/null || exit 1
nap() { perl -e "select(undef,undef,undef,$1)"; }

"$D/fixture" "$D/fixture.log" & FIX=$!
for _ in $(seq 1 40); do grep -q LAUNCHED "$D/fixture.log" 2>/dev/null && break; nap 0.25; done
nap 0.8
WID=$("$D/winlist" "$FIX" | awk '/name=multi-scale fixture/ {print $3}')
echo "BEFORE:"; "$D/winlist" "$FIX" | grep -E "fixture|ax window|displays="; "$D/spaces" "$WID"

# A pseudo-terminal makes the spike's output line-buffered, so the kill lands after the move.
script -q "$D/g3.out" "$D/g3-bridge" "$FIX" "$D/fixture.log" "$D" >/dev/null 2>&1 &
for _ in $(seq 1 100); do grep -q "WINDOW real" "$D/g3.out" 2>/dev/null && break; nap 0.05; done
# Anchored at the start of the command line: the `script` wrapper's command
# line holds the same words and must not be the one that is killed.
G3=$(pgrep -f "^$D/g3-bridge $FIX" | head -1)
if [ -z "$G3" ]; then echo "the probe is not running; nothing was killed"; kill "$FIX" 2>/dev/null; rm -r "$D"; exit 1; fi
echo "ON THE VIRTUAL DISPLAY:"; "$D/winlist" "$FIX" | grep -E "fixture|ax window|displays="
kill -9 "$G3"
nap 2
echo "2 s AFTER kill -9 OF THE DISPLAY'S OWNER:"; "$D/winlist" "$FIX" | grep -E "fixture|ax window|displays="; "$D/spaces" "$WID"
kill "$FIX" 2>/dev/null
rm -r "$D"
