#!/usr/bin/env bash
# Uninstall Trax.
#
#   scripts/uninstall.sh            stop Trax and its sessions, and remove the app
#   scripts/uninstall.sh --purge    also remove its data (~/.trax) and preferences
#   --dry-run   only say what would be done
#   --yes       don't ask for confirmation (required when not run from a terminal)
#   INSTALL_DIR=~/Apps scripts/uninstall.sh   look ONLY there (default: /Applications and ~/Applications)
#
# Safety: it only removes a bundle whose CFBundleIdentifier is dev.zxdev.trax, shows what it will do and asks first.
# --purge refuses while a branch worktree holds uncommitted work. It stops the sessions first and looks again before
# it deletes anything, in case one saved something on its way out. Claude's own data (~/.claude), your projects and
# Keychain secrets (service com.trax.keystore) are never touched.
source "$(dirname "$0")/lib.sh"

ID="dev.zxdev.trax"
DATA="$HOME/.trax"
YES=0; PURGE=0; DRY=0
for a in "$@"; do case "$a" in
  --yes) YES=1;; --purge) PURGE=1;; --dry-run) DRY=1;; *) die "unknown option: $a";;
esac; done

if [ -n "${INSTALL_DIR:-}" ]; then DIRS=("$INSTALL_DIR"); else DIRS=(/Applications "$HOME/Applications"); fi

apps=()
for d in "${DIRS[@]}"; do
  app="$d/Trax.app"
  [ -d "$app" ] || continue
  id="$(defaults read "$app/Contents/Info" CFBundleIdentifier 2>/dev/null || true)"
  if [ "$id" = "$ID" ]; then apps+=("$app")
  else warn "skipping $app: bundle identifier is '${id:-unknown}', not $ID"; fi
done

# Processes started from the bundles being removed. A copy run from a build folder is left alone.
running() {   # running <executable name>
  local app pid command
  [ ${#apps[@]} -gt 0 ] || return 0
  ps -axww -o pid=,command= | while read -r pid command; do
    for app in "${apps[@]}"; do
      case "$command" in "$app/Contents/MacOS/$1"|"$app/Contents/MacOS/$1 "*) echo "$pid";; esac
    done
  done
}
ui="$(running Trax | tr '\n' ' ')"
daemons="$(running TraxPTYDaemon | tr '\n' ' ')"

# Worktrees live inside ~/.trax. Anything git can't vouch for counts as unsaved.
refuse_unsaved() {   # refuse_unsaved <message>
  local w changes unsaved
  unsaved=()
  for w in "$DATA"/worktrees/*; do
    [ -d "$w" ] || continue
    if ! changes="$(git -C "$w" status --porcelain 2>/dev/null)" || [ -n "$changes" ]; then unsaved+=("$w"); fi
  done
  [ ${#unsaved[@]} -gt 0 ] || return 0
  printf '  %s\n' "${unsaved[@]}" >&2
  die "$1"
}

# Is this script running in one of the sessions it would stop?
inside_session() {
  local pid=$$
  while [ "${pid:-0}" -gt 1 ]; do
    case " $daemons " in *" $pid "*) return 0;; esac
    pid="$(ps -o ppid= -p "$pid" 2>/dev/null | tr -d ' ')"
  done
  return 1
}

children_of() {   # children_of <pid>…
  local pid
  for pid in "$@"; do ps -axo pid=,ppid= | awk -v p="$pid" '$2 == p { printf "%s ", $1 }'; done
}

stop_and_wait() {   # stop_and_wait <pids to stop> [<pids that must end as well>]
  local pid left
  for pid in $1; do kill "$pid" 2>/dev/null || true; done
  for _ in $(seq 100); do
    left=""
    for pid in $1 ${2:-}; do if kill -0 "$pid" 2>/dev/null; then left="$left $pid"; fi; done
    [ -n "$left" ] || return 0
    sleep 0.1
  done
  die "still running after 10 seconds (process$left); nothing was removed"
}

files=()
if [ "$PURGE" = 1 ]; then
  for f in "$DATA" "$HOME/Library/Preferences/$ID.plist" "$HOME/Library/Saved Application State/$ID.savedState" \
           "$HOME/Library/Caches/$ID" "$HOME/Library/HTTPStorages/$ID"; do
    [ -e "$f" ] && files+=("$f")
  done
  if inside_session; then die "this is running inside a Trax session, which --purge has to stop first; run it from Terminal"; fi
  # A daemon from a build folder, or from a bundle that has been moved or binned, still works in ~/.trax.
  others=()
  for f in "$DATA"/sockets/*.json; do
    [ -f "$f" ] || continue
    pid="$(sed -n 's/.*"pid":\([0-9]*\).*/\1/p' "$f")"
    [ -n "$pid" ] || continue
    case " $daemons " in *" $pid "*) continue;; esac
    case "$(ps -o comm= -p "$pid" 2>/dev/null || true)" in *TraxPTYDaemon) others+=("$pid");; esac
  done
  [ ${#others[@]} -eq 0 ] || die "sessions are still running from another copy of Trax (process ${others[*]}); stop them first"
  refuse_unsaved "these worktrees have uncommitted work; commit or remove them first (or uninstall without --purge)"
fi

[ $((${#apps[@]} + ${#files[@]})) -gt 0 ] || { echo "Nothing to remove."; exit 0; }

say "This will:"
[ -n "$daemons" ] && echo "  stop $(echo "$daemons" | wc -w | tr -d ' ') running session(s), including anything they are doing"
[ -n "$ui" ] && echo "  quit Trax"
for f in ${apps[@]+"${apps[@]}"} ${files[@]+"${files[@]}"}; do echo "  remove $f"; done
[ "$PURGE" = 1 ] && [ -d "$DATA/sandboxes" ] && echo "  (that includes isolated sessions' copies and exported transcripts)"
[ "$PURGE" = 1 ] && [ -d "$DATA/worktrees" ] && echo "  (and branch worktrees, with any files git ignores there)"
[ "$DRY" = 1 ] && { echo "Dry run: nothing changed."; exit 0; }
if [ "$YES" != 1 ]; then
  [ -t 0 ] || die "not a terminal; pass --yes to confirm"
  read -r -p "Proceed? [y/N] " reply; [[ "$reply" =~ ^[Yy]$ ]] || { echo "Cancelled."; exit 1; }
fi

# Without --purge this may be running inside a Trax session: ignore the hang-up, and stop the sessions last.
trap '' HUP PIPE
if [ "$PURGE" = 1 ]; then
  stop_and_wait "$ui"                                 # first, so that it can't start another session
  daemons="$(running TraxPTYDaemon | tr '\n' ' ')"
  # shellcheck disable=SC2086
  stop_and_wait "$daemons" "$(children_of $daemons)"
  refuse_unsaved "a session saved work here while it was being stopped, so nothing was removed; commit it, then run this again"
  daemons=""
else
  for pid in $ui; do kill "$pid" 2>/dev/null || true; done
fi
[ "$PURGE" = 1 ] && { defaults delete "$ID" >/dev/null 2>&1 || true; }
for f in ${apps[@]+"${apps[@]}"} ${files[@]+"${files[@]}"}; do rm -rf "$f"; echo "removed $f" || true; done
if [ "$PURGE" = 1 ]; then echo "Keychain secrets remain. To see them, open Keychain Access and search for com.trax.keystore." || true
else echo "Your data is still in ~/.trax; run again with --purge to remove it." || true; fi
for pid in $daemons; do kill "$pid" 2>/dev/null || true; done
