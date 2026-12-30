# Welcome to Trax 🐑

*A field guide for people who have more Claudes than hands.*

## The problem

You started one Claude session. Then a second, in another project, because the first was busy. Then a third
to try something risky. Now there are six terminal tabs, one of them is waiting for you to press Enter and has
been for forty minutes, another one is quietly spending tokens in a directory you've forgotten, and somewhere
there's a session you *swore* you'd resume.

Herding cats is a cliché. Herding Claudes is a Tuesday.

## The idea

Trax is a small macOS app that stands in the middle of the field and counts heads.

- **Everything in one sidebar.** Every Claude session on the machine, grouped by project: the ones Trax
  started, the ones running in other terminals, and the ones that finished yesterday and are happy to resume.
- **Sessions that outlive the window.** Each session runs inside its own little background daemon. Close
  Trax, make coffee, come back: they're all still there, mid-thought.
- **Shells too.** A plain shell is one keystroke away (⌘T), as a tab next to your Claudes.
- **A tap on the shoulder.** When a session is waiting for you, the Dock icon counts it and a notification says
  so. The menu bar lists what's running, window or no window, and the sidebar keeps the waiting ones on top.
- **Teammates, tallied.** See which specialised agents are active, finished or idle, and what they cost in
  tokens.
- **A shelf of reusable things.** Point Trax at a git repository of agents, skills, instructions and prompts
  (a *forge*) and load what you need into a project, when and where you need it. Unload it again just as easily.
- **A key cabinet.** API keys live in your macOS Keychain, handed to sessions by project, never written to a
  file.
- **A quiet room.** Start a fresh session on a throwaway copy of your project that can't see any of your other
  sessions, to run a test *blind*. Export the transcript afterwards, with your secrets blacked out.
- **A scratch pad.** Edit `CLAUDE.md`, a skill or an agent in a tabbed editor right beside the terminal.

## What it is not

Trax doesn't replace Claude Code. It runs the real `claude` in a real terminal and gets out of the way. It
isn't a cloud service, it phones nothing home, and it is not a security product: the "quiet room" keeps one
session from *seeing* another, it does not build a vault around it (see [architecture](architecture.md#isolated-sessions)
for exactly what it does and doesn't promise).

## A thirty-second tour

1. Open Trax. Your projects and sessions are already in the sidebar.
2. Press **⌘T** for a shell, or **⇧⌘N** for a new Claude session (in the selected session's project, or your home folder if none is selected).
3. Click a session to open it as a tab. Click another. They keep their scrollback.
4. Quit the app. Reopen it. Everything's still running.

Then read the [user guide](user-guide.md), or skip to the [executive summary](executive-summary.md) if you're
deciding whether this is worth your afternoon.
