# Security policy

Trax hands your secrets to programs, reads your Claude Code transcripts and can stop running sessions, so security
problems in it matter. It is an early version (0.x) and has had no outside security review.

## What to report

- A secret that ends up where it shouldn't: in a file, in process arguments, in an exported transcript, or in a session it
  wasn't meant for.
- An isolated session that can read another session, or change the original project.
- A forge repository, a transcript or terminal output that makes Trax run something, or write outside its folder.
- Another user on the same Mac who can reach a session or Trax's files.
- Work or settings that Trax deletes or overwrites without asking.

## Known limits, not vulnerabilities

- Isolation is not a security boundary. It relies on Claude Code's own sandbox and permission rules, and leaves the
  network open. See [architecture](docs/architecture.md#isolated-sessions).
- Programs running as your own user can connect to your session sockets.
- Builds aren't signed with a Developer ID.

## How to report

Report it privately: open the repo's **Security** tab on GitHub and choose **Report a vulnerability**. Please do not open
a public issue. Say which version or commit, what happens, and how to reproduce it, and leave real secrets out.

Fixes are made on `main` only; there are no maintained older versions.
