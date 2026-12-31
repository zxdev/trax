# Executive summary

**Trax** is a native macOS app for people who run several Claude Code sessions at once. It gives them one
place to see, start, switch between, resume and take over those sessions, with the supporting tools they keep
reaching for: reusable agents and skills, secret management, an editor and a way to run tests in isolation.

| | |
|---|---|
| **Version** | 0.4.2 (early; see *Maturity*) |
| **Platform** | macOS 14 or later, Apple silicon (built and tested on arm64) |
| **Licence** | Apache-2.0 |
| **Size** | ~7,000 lines of Swift, one dependency ([SwiftTerm](https://github.com/migueldeicaza/SwiftTerm), MIT) |
| **Network use** | None of its own. Claude Code talks to Anthropic as it always does. |

## Why it exists

Claude Code sessions are individual terminal programs. With more than a couple, three things go wrong: you lose
track of which is waiting for you; sessions die when a terminal closes; and the supporting material (agents,
skills, prompts, API keys) gets copied between projects by hand. Trax addresses those directly.

## What it does

1. **Session overview.** Discovers every Claude session (Trax's own, ones running in other terminals, and
   past ones from `~/.claude`), grouped by project, with live status and token counts.
2. **Durable sessions.** Each session lives in a small background daemon behind a user-only Unix socket, so it
   survives closing the app. Plain shells are supported alongside Claude sessions.
3. **Tabs.** Open terminals stay connected; switching is instant and keeps 4,000 lines of scrollback.
4. **Resume and take over.** One click resumes a past session; sessions running elsewhere can be taken over
   (after confirmation) and continued inside Trax.
5. **Forge.** A git repository of agents, skills, instructions and prompts that can be loaded into (and removed
   from) projects on demand, with a lock file recording exactly what came from where.
6. **Secrets.** Environment secrets in the macOS Keychain, scoped per project, injected into sessions without
   appearing in process arguments or files.
7. **Isolated sessions.** Fresh sessions on a copy-on-write clone of the project that cannot read other sessions'
   transcripts, the live-session list or history, with exportable, secret-redacted transcripts.
8. **Editor.** Tabbed Markdown/text editor with a formatted preview, for `CLAUDE.md`, skills and agents.
9. **Alerts.** A Dock badge and a notification when a session needs input, and a menu bar list of running sessions.
   The sidebar lists waiting sessions on top, and searches sessions by title, project or branch.

## Maturity: what is and isn't established

**Verified by running the real app** (not just compiling): session discovery, attach, resume, takeover, shells and
tabs, project sections, the editor, the organizer, Forge loading, the keystore (including scoping), the Dock badge, notifications and menu bar list, the waiting block and search, isolated
sessions end to end (including resume and the blocking of cross-session reads), transcript export, text sizing,
and the packaged `.app` and disk image. Automated tests cover the logic, the daemon's environment and the uninstaller.

**Not established or known limits**

- **Isolation is not a security boundary.** It stops a session *seeing* other sessions using Claude Code's own
  sandbox and permission rules. It does not restrict the network, and it does not hide a sandbox created after an
  isolated session started from that session's file-reading tool.
- **Cost is shown as tokens, not currency.** No price table is bundled.
- **Distribution is unsigned by default.** Other Macs will show a Gatekeeper warning until the app is signed with a
  Developer ID and notarized (see [releasing](releasing.md)).
- **Not exercised yet:** https/ssh Forge URLs and Intel Macs.
- **Its protocol is private.** The daemon speaks a small binary framing over its socket, not a published API.

## Risks worth knowing

- It reads `~/.claude` (transcripts, session registry). That is local, but it is sensitive data; Trax never
  uploads it or changes it. It adds files to `~/.claude` only when you create a teammate or a skill.
- *Take over* sends SIGTERM to the other `claude` process. It always asks first.
- Anyone who can run code as your user can connect to a session socket. The socket is mode 0600, so other users
  cannot.

## Where it could go next

Signing and notarization for friction-free installs; a Homebrew cask; cost estimates; a published, versioned
daemon protocol so other front ends can attach; Intel/universal builds.
