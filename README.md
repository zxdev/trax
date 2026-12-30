# Trax

**One window for all your Claude Code sessions.** Trax is a native macOS app that lists every Claude session on
your machine by project, starts new ones (and plain shells) as tabs, keeps them running when you close the window,
and resumes or takes over sessions started elsewhere. It also carries the things you keep reaching for around them:
a shelf of reusable agents and skills, a Keychain-backed secret store, a tabbed editor, and *isolated* sessions
that can't see your other work.

> **Status: 0.2.0, early.** It works and has been exercised end to end on macOS 27 / Apple silicon, but it is young.
> Read the [executive summary](docs/executive-summary.md) for exactly what is and isn't established.

New here? Start with the [welcome](docs/00-welcome.md), then the [user guide](docs/user-guide.md).

## Features

- **Session overview** by project: Trax's own sessions, ones running in other terminals, and resumable history,
  with live status and token counts.
- **Durable sessions**: each runs in a background daemon behind a user-only (0600) Unix socket, so it survives
  closing the app. **Tabs** keep open terminals connected, with 4,000 lines of scrollback.
- **Resume and take over** with one click (take over asks first).
- **Fork and merge**: branch a conversation (optionally with its own git worktree), explore, then merge what it
  learned back into the parent, with conflicts for you to settle.
- **Shells** alongside Claude sessions (⌘T); **⇧⌘N** for a new Claude session.
- **Teammates** panel: active / complete / failed / idle, runs and tokens per agent.
- **Forge**: load agents, skills, instructions and prompts from a git repository into projects, and unload them.
- **Secrets**: environment secrets in the macOS Keychain, scoped per project.
- **Isolated sessions**: a fresh Claude on a copy-on-write clone that cannot read your other sessions, with
  exportable, secret-redacted transcripts.
- **Graph**: a map of related concepts across your Claude sessions and memories, or a folder of Markdown, in its own
  window. *Find Related* on a session shows the others about the same things.
- **Editor** with tabs and preview; **text size** controls (⌘+ / ⌘− / ⌘0).

## Install

| | |
|---|---|
| **From source** | `git clone https://github.com/zxdev/trax.git && cd trax && scripts/install.sh` (needs the Swift toolchain: `xcode-select --install`) |
| **Disk image** | Download it from the [latest release](https://github.com/zxdev/trax/releases/latest) (Apple silicon only) and drag **Trax** to **Applications**. It isn't signed with a Developer ID, so *right-click → Open* the first time. |
| **Homebrew** | A cask is prepared (`packaging/homebrew/`) but not yet published; see [releasing](docs/releasing.md#homebrew). |

Requires **macOS 14+** and [Claude Code](https://claude.com/claude-code) (`claude`) installed and logged in.

## Build, test, package

```sh
scripts/test.sh          # unit tests (Swift Testing)
scripts/build-app.sh     # dist/Trax.app  (release build, assembled and signed)
scripts/make-dmg.sh      # dist/Trax-<version>.dmg
scripts/install.sh       # build and install
scripts/uninstall.sh     # remove (asks first; --purge also removes ~/.trax)
```

For development you can also run `swift build` and launch `.build/debug/Trax` directly. If SwiftPM's default
build system fails with *"Could not initialize build system"* (it does on some Command-Line-Tools-only setups), use
`swift build --build-system native`; the scripts do this automatically.

## Repository layout

```
Sources/Trax/            the app (SwiftUI)          Tests/TraxTests/   unit tests
Sources/TraxPTYDaemon/   the per-session daemon     scripts/             build, test, package
Resources/                 icon, Info.plist template  packaging/homebrew/  cask template
docs/                      welcome, executive summary, user guide, architecture, releasing
```

## Documentation

| | |
|---|---|
| [Welcome](docs/00-welcome.md) | a friendly introduction |
| [Executive summary](docs/executive-summary.md) | one page: what it is, maturity, risks |
| [User guide](docs/user-guide.md) | everything you can do, with shortcuts and file locations |
| [Architecture](docs/architecture.md) | processes, protocol, discovery, isolation design, decisions |
| [Releasing](docs/releasing.md) | versioning, signing, notarizing, disk image, Homebrew |

## Licence

Apache License 2.0; see [LICENSE](LICENSE) and [NOTICE](NOTICE). Trax links
[SwiftTerm](https://github.com/migueldeicaza/SwiftTerm) (MIT); its licence is in
[THIRD_PARTY_LICENSES.md](THIRD_PARTY_LICENSES.md) and ships inside the app.

To report a security problem, see [SECURITY.md](SECURITY.md).
