#!/usr/bin/env bash
# shellcheck disable=SC2016 # backticks in messages are literal text for the reader
# check-tools.sh: checks that the tools needed to build multi-scale are present.
#
# Why: `make install` must fail in its first second, with the fix on the last
# line, instead of failing deep inside a build with a compiler message. The
# package needs Swift 6.0 or later (swift-tools-version 6.0 in Package.swift).
#
# On success it prints one progress line, for example:
#   ==> Checking tools: Xcode 27.2, Swift 6.4 ... ok
# With the Command Line Tools alone the line reads:
#   ==> Checking tools: Command Line Tools, Swift 6.3 ... ok
# On failure it prints the error contract (what, the code, the fix on the last
# line) on stderr and exits 3, the exit code for "a precondition is not met".
# `make` then adds a line of its own, "make: *** [install] Error 3".
#
# Test hook: MULTI_SCALE_FAKE_SWIFT_VERSION=5.10 pretends that this Swift
# version was found, so the failure message can be checked on any Mac.
set -euo pipefail

readonly required_major=6
readonly required_minor=0

# fail_too_old <found>: the MS0001 message, in the shape the plan specifies.
fail_too_old() {
  local found="$1"
  {
    echo "make install: Swift ${required_major}.${required_minor} or later is required, found ${found} (MS0001)"
    echo '  fix: update the Command Line Tools in Software Update, or install Xcode 16 or later and run `sudo xcode-select -s /Applications/Xcode.app`, then rerun `make install`'
  } >&2
  exit 3
}

# The Swift version, from the test hook or from the toolchain.
if [[ -n "${MULTI_SCALE_FAKE_SWIFT_VERSION:-}" ]]; then
  swift_version="$MULTI_SCALE_FAKE_SWIFT_VERSION"
elif command -v swift >/dev/null 2>&1; then
  # "Apple Swift version 6.4.2 (swiftlang-...)" -> "6.4.2"
  # A swift that is on the PATH and fails (a broken toolchain, a license that
  # was not accepted) gives no version: that is the case below, with its fix,
  # and not the end of this script by `set -e`.
  swift_version="$(swift --version 2>&1 | sed -nE 's/.*Swift version ([0-9]+(\.[0-9]+)+).*/\1/p' | head -n 1 || true)"
else
  swift_version=""
fi

# No swift at all, or output we cannot read: the Command Line Tools are the
# smallest thing that brings one.
if [[ -z "$swift_version" ]]; then
  {
    echo "make install: no Swift toolchain was found (MS0001)"
    echo '  fix: run `xcode-select --install`, wait until the Command Line Tools are installed, then rerun `make install`'
  } >&2
  exit 3
fi

major="${swift_version%%.*}"
rest="${swift_version#*.}"
minor="${rest%%.*}"
# A version without a minor part ("6") reads as "6.0".
if [[ "$rest" == "$swift_version" ]]; then
  minor=0
fi

if ((major < required_major)) || { ((major == required_major)) && ((minor < required_minor)); }; then
  fail_too_old "$swift_version"
fi

# Xcode is reported for context only; the Command Line Tools alone also build.
if xcode_line="$(xcodebuild -version 2>/dev/null | head -n 1)" && [[ "$xcode_line" == Xcode* ]]; then
  xcode="$xcode_line"
else
  xcode="Command Line Tools"
fi

# codesign signs the bundle; it ships with Xcode and the Command Line Tools.
if ! command -v codesign >/dev/null 2>&1; then
  {
    echo "make install: codesign was not found on PATH (MS0001)"
    echo '  fix: run `xcode-select --install`, wait until the Command Line Tools are installed, then rerun `make install`'
  } >&2
  exit 3
fi

echo "==> Checking tools: ${xcode}, Swift ${major}.${minor} ... ok"
