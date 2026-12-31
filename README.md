<p align="center"><img src="docs/images/icon.png" width="128" alt="Trax app icon"></p>

# Trax

**One window for all your Claude Code sessions.** Trax is a native macOS app that lists every Claude session on
your machine by project, starts new ones (and plain shells) as tabs, keeps them running when you close the window,
and resumes or takes over sessions started elsewhere. It also carries the things you keep reaching for around them:
a shelf of reusable agents and skills, a Keychain-backed secret store, a tabbed editor, and *isolated* sessions
that can't read your other Claude sessions.

![The Trax window: sessions grouped by project on the left, a terminal tab in the middle, and the editor on the right](docs/images/window.png)

*Trax with example projects.*

> **Status: 0.4.2, early.** It works and has been exercised end to end on macOS 26 / Apple silicon, but it is young.
> Read the [executive summary](docs/executive-summary.md) for exactly what is and isn't established.

New here? Start with the [welcome](docs/00-welcome.md), then the [user guide](docs/user-guide.md).

## Features

- **Session overview** by project: Trax's own sessions, ones running in other terminals, and resumable history,
  with live status and token counts. Search by title, project or branch; sessions waiting for you are listed on top.
- **Alerts**: when a session needs your input, a Dock badge and a notification say so; a menu bar list reaches any
  running session, even with the window closed.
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
- **Editor** with tabs and a formatted Markdown preview, alone or side by side; **text size** controls (⌘+ / ⌘− / ⌘0).

## Privacy and safety

- Trax reads your Claude transcripts on your Mac and never uploads or changes them. It makes no network connections of
  its own; Claude Code talks to Anthropic as usual (comparing a branch with its parent asks Claude to read both), and git
  fetches any forge you add by URL.
- Secrets are stored in the macOS Keychain. A session gets them as environment variables, so what runs in it can read them.
- *Take over* stops the other `claude` process and resumes its conversation in Trax. It always asks first.

**Known limits**

- *Isolated* sessions are not a security boundary: they can't read your other sessions, but they can read other files on your
  Mac and use the network.
- Builds aren't signed with a Developer ID, and there has been no outside security review.

## Install

You need **macOS 14 or later** and [Claude Code](https://claude.com/claude-code) (`claude`), installed and logged in.
The disk image is for Apple silicon only.

| | |
|---|---|
| **Disk image** | Download it from the [latest release](https://github.com/zxdev/trax/releases/latest) and drag **Trax** to **Applications**. It isn't signed with a Developer ID, so macOS blocks it the first time: open it once, then go to *System Settings → Privacy & Security* and choose **Open Anyway**. |
| **From source** | `git clone https://github.com/zxdev/trax.git && cd trax && scripts/install.sh` (needs the Swift toolchain: `xcode-select --install`) |
| **Homebrew** | A cask is prepared (`packaging/homebrew/`) but not yet published; see [releasing](docs/releasing.md#homebrew). |

To remove it, run `scripts/uninstall.sh` from a copy of the source, or quit Trax, choosing **Stop All**
if it asks, and drag it to the Trash. Your projects
and `~/.claude` are left alone; Trax's own files are in `~/.trax`.

## Quick start

1. Open Trax. Your recent Claude sessions are already listed on the left, by project.
2. Click one and choose **Resume in Trax**, or press **⇧⌘N** for a new session.
3. Close the window when you like. When you quit, Trax asks whether to keep sessions running.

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

## Documentation

| | |
|---|---|
| [Welcome](docs/00-welcome.md) | a friendly introduction |
| [Executive summary](docs/executive-summary.md) | one page: what it is, maturity, risks |
| [User guide](docs/user-guide.md) | everything you can do, with shortcuts and file locations |
| [Architecture](docs/architecture.md) | processes, protocol, discovery, isolation design, decisions |
| [Releasing](docs/releasing.md) | versioning, signing, notarizing, disk image, Homebrew |

## Feedback

Report bugs and ideas in [Issues](https://github.com/zxdev/trax/issues). Leave secrets and private transcripts out.
For a security problem, follow [SECURITY.md](SECURITY.md) instead.

## Licence

Apache License 2.0; see [LICENSE](LICENSE) and [NOTICE](NOTICE). Trax links
[SwiftTerm](https://github.com/migueldeicaza/SwiftTerm) (MIT); its licence is in
[THIRD_PARTY_LICENSES.md](THIRD_PARTY_LICENSES.md) and ships inside the app.
