#!/usr/bin/env bash
# test-flags.sh: prints the extra flags `swift test` needs on this Mac, or nothing.
#
# Why: with Xcode selected, SwiftPM finds Swift Testing by itself. With the
# Command Line Tools alone it does not, although they ship the framework: the
# build ends in "no such module 'Testing'", and with only the framework's
# folder the test bundle then fails to load its helper library. These flags
# name the framework, the helper library and the macros, so that `make test`
# works on a Mac without Xcode (checked with Swift 6.3 on macOS 26).
#
# `make test` calls it. It never fails: without a developer folder it prints
# nothing and `swift test` says what is wrong.
set -euo pipefail

developer="$(xcode-select -p 2>/dev/null || true)"
readonly developer
readonly frameworks="$developer/Library/Developer/Frameworks"
readonly libraries="$developer/Library/Developer/usr/lib"
readonly plugins="$developer/usr/lib/swift/host/plugins/testing"

# The caller splits the flags at spaces, so a folder with a space in its name
# cannot be passed on this way. The Command Line Tools live at a path without
# one; for anything else `swift test` is left to say what is missing.
if [[ "$developer" == *" "* ]]; then
  exit 0
fi

# Xcode's developer folder holds a Platforms folder; the Command Line Tools' does not.
if [[ -n "$developer" && ! -d "$developer/Platforms" && -d "$frameworks/Testing.framework" ]]; then
  echo "-Xswiftc -F -Xswiftc $frameworks -Xlinker -F -Xlinker $frameworks -Xlinker -rpath -Xlinker $frameworks -Xlinker -rpath -Xlinker $libraries -Xswiftc -plugin-path -Xswiftc $plugins"
fi
