# Architecture

## Shape of the system

Trax is two executables and a handful of files.

```
                         ┌───────────────────────────────┐
   you ── clicks/keys ──▶│  Trax.app   (SwiftUI, 1 proc)│
                         │  sidebar · tabs · editor      │
                         └──────┬─────────────────┬──────┘
          reads (never writes)  │                 │ Unix socket, one per session
   ~/.claude/{sessions,projects}│                 │ (mode 0600)
                                ▼                 ▼
                       discovery & token     ┌──────────────────────┐   spawns   ┌──────────┐
                       accounting            │ TraxPTYDaemon      │ ─────────▶ │ claude / │
                                             │ one per session      │ ◀─ PTY ──▶ │ zsh -l   │
                                             └──────────────────────┘            └──────────┘
```

- **`Trax`** (`Sources/Trax`): the UI. It owns no sessions. It discovers them, draws them, and connects
  terminals to them. Sessions don't depend on it: quitting asks whether to keep them running or stop them, and only
  shells with nothing running are closed without asking (`RunningSessions`).
- **`TraxPTYDaemon`** (`Sources/TraxPTYDaemon`, a single file): one per session. It owns the pseudo-terminal
  and the child process (`claude`, or a login shell), listens on a Unix socket, relays bytes both ways, and
  exits (removing its socket) when the child exits or it receives SIGTERM.

This split is the whole point of the design: sessions are durable because they don't belong to the UI process.

## The daemon

**Start-up.** `TraxPTYDaemon --daemon <id> <project> [--agent n] [--resume uuid] [--shell] [--isolated dir]
[--claude-arg a]… [--scrub-env]`. It calls `setsid()`, creates `~/.trax/sockets/<id>.sock` (umask 0177, then
`chmod 0600`, in a 0700 directory), writes `<id>.json` metadata, and **waits up to four seconds for the first
client's terminal size** before launching the child, so the child never renders at one size and is then resized.

**The child.** Launched with `posix_spawn` under `POSIX_SPAWN_SETSID` with the PTY slave opened by path, through the
daemon's own `--exec` step, which makes that terminal the controlling one (opening it doesn't, on macOS, and then
Ctrl-C, resize and hang-up do nothing) and restores the signals the daemon ignores. Claude is started through the user's login shell (`$SHELL -l -c 'exec claude "$@"'`)
so `PATH` and aliases match their terminal; `--shell` runs `$SHELL -l -i` instead.

**Environment.** Variables that mark a Claude Code *parent* session (`CLAUDECODE`, `CLAUDE_CODE_*` session/message
markers, …) are removed, otherwise Claude believes it is a child session and doesn't save its transcript. Secrets
arrive as `TRAX_SECRET_<NAME>` in the daemon's environment (never its arguments, which `ps` shows) and are handed
to the child as `<NAME>`; `PATH`, `HOME`, `SHELL`, `USER`, `TERM`, `TMPDIR`, `DYLD_*`, `LD_*` can never be set this
way. With `--scrub-env` the child gets only a minimal environment: the login shell ends in the daemon's own
`--exec-minimal` step, which drops whatever the user's profile exported (all but `PATH`, locale and a few basics) and only
then names the secrets and runs claude.

**Wire protocol.** Frames in both directions: `[type: 1 byte][length: 4 bytes, big-endian][payload]`.

| Direction | Type | Meaning |
|---|---|---|
| daemon → client | `0x01` | PTY output |
| daemon → client | `0x03` | child exited (1 byte: exit status) |
| client → daemon | `0x01` | keyboard input |
| client → daemon | `0x02` | resize: cols (u16), rows (u16) |

A new client first receives a 256 KB ring buffer of recent output so it can repaint; its first resize (if the size
is unchanged) is nudged by one row to force the program to redraw. Output to slow clients is buffered up to 4 MB,
then that client is dropped. The protocol is private and unversioned.

## Discovery (`SessionDiscoveryService`)

Every two seconds, off the main thread, it merges four sources into project sections:

1. **Trax daemons**: `~/.trax/sockets/*.json` (stale ones whose process died are cleaned up).
2. **Claude running elsewhere**: `~/.claude/sessions/<pid>.json` (Claude writes one per process: pid, session id,
   cwd, name, status), excluding the ones that belong to a Trax daemon.
3. **History**: the 8 newest transcripts per project in `~/.claude/projects/*/*.jsonl`.
4. **Hand-added projects**: `~/.trax/projects.json`.

*Which Claude belongs to which daemon?* Claude is the daemon's direct child, so a session file whose process has the
daemon as its **parent pid** (via `proc_pidinfo`) is that daemon's. Matching on working directory instead would
wrongly claim an unrelated Claude in the same folder.

*Project paths* come from the `cwd` recorded inside a transcript, not from the directory name, because the
directory name encodes `/` and `-` identically and is lossy.

**Titles.** A name given with *Rename…* wins. It is Trax's own label, kept in `~/.trax/names.json` by Claude session id (by
daemon id for a shell); nothing is typed into the session or written to its transcript. A fork's name is in
`branches.json`, and *Rename…* changes it there. Without either, a running session shows the name in Claude's live-session
list. Otherwise the title comes from the transcript: the last `custom-title` record (`/rename`), else the last `ai-title`,
else the first prompt.

**First scan.** Reading every listed transcript from the start takes seconds, so launch scans twice: first the running
sessions without opening a transcript (no token counts yet), then everything. Scans never overlap. A change made during
one, such as another *Previous Sessions* choice, starts a new scan when it ends.

**Token accounting** (`TranscriptIndex`) parses transcripts incrementally: it remembers the byte offset and reads only
what was appended, holding back an incomplete last line. Usage is keyed by API message id, because one response is
written once per content block with the same id; the last record wins. Subagent runs come from `Agent`/`Task`
tool calls: a foreground run completes with its result (including `totalTokens`); a background run stays active
until a later `<task-notification>` message reports `completed` or `failed`. Totals exclude cache reads.

**Waiting sessions** (`Attention`): after each scan, Trax daemon sessions whose Claude reports `"status": "waiting"`
set the Dock badge, and each newly waiting one posts a notification. The menu bar list (`SessionMenu`) and the sidebar's
waiting block read the same scan; the block also includes sessions running outside Trax.

## Terminal and tabs

Terminals are [SwiftTerm](https://github.com/migueldeicaza/SwiftTerm) views (4,000 lines of scrollback) inside a
container that insets them and owns focus. `TerminalTabs` tracks which sessions are open; open terminals are kept in a
`ZStack` and only the selected one is visible, so switching keeps connections and scrollback. Closing a tab detaches
the view; the daemon is untouched.

## Isolated sessions

**Goal:** a session that is *blind to other Claude sessions*, started fresh. **Non-goal:** a security boundary.

What a normal session can see of its siblings (measured, against a real transcript): their transcripts under
`~/.claude/projects`, their plans, saved pastes and debug logs, the live-session registry `~/.claude/sessions` (which also lists each session's messaging
socket), global `history.jsonl`, Claude's settings file `~/.claude.json` and its backups (every project's path, and MCP
server settings that can hold keys), and the peer tools `ListAgents`/`SendMessage`.

What Trax does (all through Claude Code's own supported settings, passed as `--settings`; it does **not** use the
deprecated `sandbox-exec`):

| Control | Effect |
|---|---|
| `sandbox.filesystem.denyRead` on those paths, `~/.trax`, and the peer sockets; `allowRead` re-allowing only the session's own transcript directory and sandbox | Bash and child processes can't read them |
| `permissions.deny` `Read(...)` rules for the same (one list feeds both) | the Read tool can't either |
| Trax state denied *by name* and other sandboxes individually | not a blanket `~/.trax/**` rule, which would also block the session's own working directory |
| `denyWrite` + `Edit(...)` on the original project (both `/tmp` and `/private/tmp` spellings) | the original is never written |
| `--disallowedTools ListAgents,SendMessage` | no peer discovery or messaging |
| `plansDirectory` inside the clone | plan mode still works; a Read deny on `~/.claude/plans` also stops writes there |
| clone with `cp -c` (APFS copy-on-write) into `~/.trax/sandboxes/<id>/work` | fresh working copy |
| `--scrub-env`, secrets only if flagged *allow in isolated* | minimal environment |

**Limits, stated plainly.** The sandbox governs commands Claude runs and its file tools, not the Claude process
itself. The network is open, and files outside the denied paths can be read. A sandbox created *after* another isolated session started is not hidden from that
session's Read tool (its Bash is still blocked). The settings are rewritten on every launch, so resuming can't keep
older, weaker rules.

## Branches

A fork is Claude's own: `claude --resume <parent> --fork-session --session-id <new> --name <name>`, launched through
the daemon's `--claude-arg`. Trax picks the id, so it knows the child before it exists, and records the link in
`~/.trax/branches.json` (transcripts don't).

**Merge base.** A forked transcript repeats its parent's messages with the same `uuid`s, so the base is the newest
assistant message the two share, computed at merge time rather than remembered.

**Extraction.** `claude -p --resume <id> --fork-session --no-session-persistence --tools "" --json-schema …` answers in a
copy that is never saved, so neither session changes. The base uses `--resume-session-at <uuid>`, which `claude --help`
doesn't list (checked on 2.1.358; if it goes away, comparing fails with claude's message). Hooks and MCP servers are off.
The prompt goes in on stdin, not the arguments. Quotes not found in the transcript are dropped, and stored secrets redacted.

**Merging** (`ThreeWayMerge`) is ordinary code, not a model. Records from the base are matched by id, new ones by kind
and topic. A base record that a side fails to mention counts as unchanged; only an explicit withdrawal removes one.

**Delivery.** The note is pasted, not submitted, and carries `trax-merge:<id>`. The next merge uses the last one as its
base only if that marker is in the parent's transcript, so a discarded note isn't mistaken for a merged one.

**Worktrees.** `git worktree add`, then the parent's tracked edits via `git stash create` (which leaves its files, index
and stash list alone) and copies of untracked files. Isolated sessions can't read `worktrees/`, `branches.json` or `names.json`.

## Graph

All counting, no model: `MarkdownText` turns a file into passages of words, `ConceptIndex` finds concepts and relations,
`GraphLayout` places them, and `GraphWindow` draws them on a SwiftUI `Canvas`. The same notes always give the same map.

- **Concepts.** Words minus an English stop list. "Borrowing" folds into "borrow" only if "borrow" also occurs in the
  folder. Adjacent words become a phrase ("merge base") when they pass a significance test and account for at least a
  quarter of the rarer word's uses. Links and tags are taken as concepts as they stand. Ranking is frequency × rarity.
- **Relations between concepts.** Shared passages, tested with Dunning's G² (p < 0.01) and ranked by normalized pointwise
  mutual information. Raw counts would only show that common words are common.
- **Relations between notes.** Links, resolved as Obsidian does; and cosine similarity over each note's 40 most
  distinctive concepts (at least 0.10).
- **Drawing.** Each node keeps its three (concepts) or two (notes) strongest found edges, so the map stays readable; the
  side list shows more. No colour-coded clusters: any two dots can end up side by side, and more than about three
  colours can't be told apart reliably. Position shows grouping, size shows weight, and the accent colour the selection.
- **Sessions and memories** (`ClaudeNotes`) become notes for the same index. Transcript lines are screened with `memmem`
  before any JSON is parsed, since nearly all of them are tool output (about a second per gigabyte). A fork repeats its
  parent's messages with the same `uuid`s, so sessions are read oldest first and each message counts for the first that had
  it; that also reveals forks made outside Trax. A memory is tied to its session by `originSessionId` in its front
  matter (written by Claude Code but undocumented) or by the Write/Edit call in the transcript. The index is only ever in
  memory; nothing derived from transcripts is written to disk.
- `GraphMap` (pan, hover, positions) is separate from `GraphModel`, so moving the pointer doesn't rebuild the list.

## Keystore

Values: macOS Keychain, generic passwords, service `com.trax.keystore`, account = variable name. Metadata (name,
note, project scope, allow-in-isolated flag) in `~/.trax/keystore.json` (0600), never values. `env(for:isolated:)`
applies both the project scope and the isolation flag. Transcript export asks the keystore for all values and
replaces them with `«NAME»` (longest first; values under 4 characters are ignored to avoid mangling text).

**Damaged state files.** `keystore.json`, `forges.json`, `branches.json`, `names.json` and a project's `forge.lock.json` are never
overwritten if they exist but can't be read: the feature is off, with a message, until the file is repaired or moved. A
keystore that can't be read also refuses to supply values for redaction, so nothing is exported unredacted.

## Forge

A forge is a directory (a clone under `~/.trax/forges/` or a user folder used in place) scanned for `agents/`,
`skills/`, `instructions/`, `prompts/` (and `.claude/agents`, `.claude/skills`). Installing **copies** into the
project and records `{forge, kind, name, commit}` in `.claude/forge.lock.json`. Defences: names must be plain slugs;
symlinks are skipped on scan and copy; an existing file not installed by a forge is never overwritten; git runs with
`protocol.ext.allow=never` and `GIT_ALLOW_PROTOCOL=https:ssh:git:file`, sources starting with `-` or `ext::` are
refused; removing a local-folder forge never deletes it.

## Code map

```
Sources/
  TraxPTYDaemon/main.swift       the daemon (single file)
  Trax/
    TraxApp.swift                app entry, menus, shortcuts
    Models/                        ClaudeModels (sessions, usage, runs), BranchModels, ForgeModels, KeystoreModels
    Services/                      SessionDiscoveryService, TranscriptIndex, TranscriptExporter, Isolation,
                                   ForgeService, KeystoreService, ConfigStoreService, FontSettings,
                                   BranchService, BranchMerge, ClaudeRunner, Worktrees, UnixSocket, RunningSessions, TextFile, Frontmatter, Attention,
                                   MarkdownHTML, MarkdownText, ConceptIndex, ClaudeNotes, GraphLayout, GraphModel
    Views/                         MainWorkspaceView, SidebarView, TerminalPaneView, TerminalTabs, MarkdownEditorView, MarkdownPreview,
                                   ForgeViews, KeystoreSheet, IsolatedSessionSheet, OrganizerSheetView, BranchViews, GraphWindow, SessionMenu
Tests/TraxTests/                 Swift Testing suites
Resources/                         app icon, Info.plist template
scripts/                           build-app, make-dmg, install, uninstall, test
packaging/homebrew/                cask template
docs/                              welcome, executive summary, user guide, architecture, releasing, images
```

## Decisions worth knowing

- **SwiftTerm, not a custom terminal.** It already implements xterm emulation, synchronized output and SGR mouse.
- **No `@State`.** SwiftUI's `@State` is a macro whose compiler plugin ships only with full Xcode; window state lives
  in small `ObservableObject`s so the project builds with only the Command Line Tools.
- **Single executable target for the app, tested with `@testable import`.** Avoids making the whole service layer
  `public` just to test it.
- **Swift Testing, not XCTest.** XCTest isn't present without Xcode; `scripts/test.sh` supplies the framework path.
- **The Markdown preview is a locked-down web view.** Foundation parses the text and `MarkdownHTML` writes the tags, so
  there is no extra dependency. Documents can come from anyone's repository, so raw HTML is rebuilt from a short list of
  tags and attributes, web images are dropped, the view blocks every network request, and a link never opens a local file
  in another app. (A Content-Security-Policy doesn't help: WebKit ignores it for HTML that an app inserts.)
- **Build fallback.** SwiftPM's default build system fails on some Command-Line-Tools-only machines ("Could not
  initialize build system"); `scripts/lib.sh` retries with `--build-system native`.
- **Disk image via `diskutil image create`**, the replacement for the deprecated `hdiutil create -srcfolder`
  (with the old command as a fallback on older macOS).

## Testing

`scripts/test.sh` runs the unit suites. The Keychain tests use the real Keychain under a dedicated service name
and delete what they create. UI and daemon behaviour was verified by driving the real app (see the executive summary
for the list); there are no automated UI tests.
