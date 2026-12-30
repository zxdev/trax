#!/usr/bin/env bash
# Run the unit tests. With full Xcode installed this is plain `swift test`. With only the Command Line Tools,
# Swift Testing lives in a framework directory SwiftPM does not search, so pass it explicitly.
source "$(dirname "$0")/lib.sh"
cd "$ROOT"

# Expanded below as ${args[@]+"${args[@]}"}: macOS's bash 3.2 calls an empty array an unbound variable under `set -u`.
args=()
CLT_FW="/Library/Developer/CommandLineTools/Library/Developer/Frameworks"
if [ "$(xcode-select -p 2>/dev/null)" = "/Library/Developer/CommandLineTools" ] && [ -d "$CLT_FW" ]; then
  args+=(-Xswiftc -F -Xswiftc "$CLT_FW" -Xlinker -F -Xlinker "$CLT_FW" -Xlinker -rpath -Xlinker "$CLT_FW")
fi

say "Running tests"
swift_retry test ${args[@]+"${args[@]}"} "$@"
