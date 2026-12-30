# Shared helpers, sourced by the other scripts. Not meant to be run directly.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
VERSION="$(tr -d '[:space:]' < "$ROOT/VERSION")"
DIST="$ROOT/dist"
APP="$DIST/Trax.app"

say()  { printf '\033[1m==> %s\033[0m\n' "$*"; }
warn() { printf '\033[33mwarning:\033[0m %s\n' "$*" >&2; }
die()  { printf '\033[31merror:\033[0m %s\n' "$*" >&2; exit 1; }

# `swift build` or `swift test`, falling back to the older native build system. SwiftPM's default backend fails on
# some Command-Line-Tools-only setups with "Could not initialize build system"; the native one still works.
# Usage: swift_retry build|test <args>
swift_retry() {
  local verb="$1" log; shift
  log="$(mktemp)"
  if swift "$verb" "$@" 2>&1 | tee "$log"; then rm -f "$log"; return 0; fi
  if grep -q "Could not initialize build system" "$log"; then
    warn "SwiftPM's default build system failed here; retrying with --build-system native"
    rm -f "$log"; swift "$verb" --build-system native "$@"
  else
    rm -f "$log"; return 1
  fi
}
