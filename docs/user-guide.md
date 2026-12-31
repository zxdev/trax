# User guide

## Install

**From the disk image** (easiest; Apple silicon only): download `Trax-<version>.dmg` from the
[latest release](https://github.com/zxdev/trax/releases/latest), open it, and drag **Trax** onto **Applications**.
Because the app is not yet signed with a Developer ID, macOS blocks it the first time. Open it once, then go to
*System Settings → Privacy & Security* and choose **Open Anyway**. (On macOS 14 you can also right-click it and choose **Open**.) Or, from a terminal:
`xattr -dr com.apple.quarantine /Applications/Trax.app`.

**From source** (needs the Swift toolchain: `xcode-select --install`):

```sh
git clone https://github.com/zxdev/trax.git && cd trax
scripts/install.sh            # builds and installs to /Applications (or ~/Applications)
```

**Requirements:** macOS 14+, and the `claude` command from [Claude Code](https://claude.com/claude-code) installed
and logged in. Trax finds it through your login shell, plus `~/.local/bin`, `/opt/homebrew/bin` and `/usr/local/bin`.

To remove it: `scripts/uninstall.sh` stops Trax and its sessions and removes the app; add `--purge` to also remove
`~/.trax` and preferences, or `--dry-run` to see what it would do. It won't purge while a branch worktree has
uncommitted work: it stops the sessions, looks again, and only then deletes. Files that git ignores in a worktree are
deleted with it. Run a purge from Terminal, not from a session inside Trax. Secrets in your Keychain, your projects and `~/.claude` are left alone.

## The window

Left: the **sidebar**. Middle: **terminal tabs**. Right: the **editor** (hide it with the toolbar's right-hand button).

### Sidebar

**Project sections** group sessions by project directory. The icons on a project's header are:

| Icon | Does |
|---|---|
| document | open that project's `CLAUDE.md` in the editor |
| ⊖ | remove a project you added by hand (only shown for those) |
| terminal | new **shell** in that project |
| shield | new **isolated** Claude session (see below) |
| + | new Claude session |

Add a project folder with the toolbar's folder-plus button. Projects with sessions appear on their own.

**Projects and Recent.** The switch at the top of the sidebar picks the view. *Projects* is the grouped view
described here. *Recent* is a single flat list of every session, newest first, each with its project and how long
ago it was active (`4m`, `10h`, `3d`). In Recent, use the filter menu to narrow by **status** (needs input, working, idle, not running) and by **tabs**
(open or closed). Choices within a group are OR'd; the two groups and the search text are AND'd, and the menu shows how
many sessions each choice would match. The toolbar's *Previous Sessions* window and the 8-per-project cap still decide
which ended sessions exist to list. Recent shows only sessions: switch back to *Projects* for Teammates, Forges and
Skills & Tools. Your choice of view is remembered; the search text and filters reset on relaunch.

**Searching.** Type in the box under the switch to keep only the sessions whose title, project or branch contains the
words, in either view. It doesn't search what was said in them. In *Projects*, matching projects open even if collapsed,
and Teammates, Forges and Skills & Tools are hidden until you clear the box.

**Titles.** A session shows the name you gave it, else the title Claude gave it, else your first prompt. To rename one,
right-click it and choose **Rename…**. That name is only used in Trax, so it works while the session is busy and after it
has ended. Leave it empty to go back to the session's own title. Typing `/rename <new name>` in the session also works, but
a name given with *Rename…* wins. A fork keeps the name you chose when forking until you use *Rename…*.

**Waiting for you.** While any session needs your input, it is listed above everything else in the sidebar; click it to
go to it. This includes sessions running outside Trax (marked `EXTERNAL`), which the Dock badge doesn't count.

**Collapsing sections.** Every section title (each project, Teammates, Forges, Skills & Tools) starts with a
chevron: **›** when collapsed, rotating to **⌄** when open. Click the chevron or the title to toggle. A collapsed
section shows how many items it holds, and Trax remembers which sections you collapsed.

**Previous sessions.** The toolbar's clock menu (*Previous Sessions*) controls how far back **ended** sessions
(the hollow circles) are listed. Sessions that are running always show.

| Choice | Lists |
|---|---|
| Current only | running sessions only, no history |
| Last 24 hours / 7 days / 30 days | ended sessions last active within that time |
| All | the newest 8 ended sessions per project, however old |

The default is **Last 7 days**, and your choice is remembered. This only hides entries from the sidebar: nothing is
deleted, and a project with nothing left to show drops out of the list (projects you added by hand stay). How long
the transcripts themselves are kept is up to Claude Code, not Trax.

Just after launch, running sessions are listed first. Trax then reads the ended ones, which can take a few seconds if
they are long; the sidebar says *Loading sessions…* until they are in.

**Session rows** show a status dot and badges:

| Marker | Meaning |
|---|---|
| green dot | working |
| orange dot | needs your input |
| blue dot | idle |
| hollow circle | not running: click to see it, then **Resume** |
| `LIVE` | running under Trax, attachable any time |
| `SHELL` | a plain shell |
| `EXTERNAL` | a Claude running somewhere else (another terminal or an editor); can be **taken over** |
| `ISOLATED` | an isolated session |
| `BRANCH` / `MERGED` / `ABANDONED` | forked from another session; listed under it (hover for what it explores) |

Token counts (e.g. `19.7k tok`) exclude cache reads, which would otherwise dwarf everything; hover for the
breakdown. They are tokens, not money.

Right-click a session for: Resume, Take Over…, Stop Session, Rename…, Find Related, Fork…, Merge into Parent…, Export Transcript…, Discard Sandbox….

**Teammates** lists your agents (`~/.claude/agents` and the project's `.claude/agents`) plus any subagent type
seen in transcripts. The dot and text show **Active / Complete / Failed / Idle**, with run counts and tokens.
**Spawn** starts a Claude session as that agent.

**Forges** and **Skills & Tools** are described below.

### When a session needs you

While a session Trax runs is waiting for your answer (a permission prompt, for example), the Dock icon shows how many
are waiting and you get a notification; click it to go to the session. macOS asks whether to allow notifications the
first time. You don't get one for the terminal you're looking at.

The **menu bar** icon lists every session Trax is running, waiting ones first, and works with the window closed. It
changes to a `!` bubble while something is waiting. A `claude` you start by hand inside a Trax shell, or in another
terminal or editor, isn't counted.

### Terminal tabs

Every session you open becomes a tab. Open tabs stay connected, so switching is instant and each keeps its own
4,000 lines of scrollback. **Closing a tab only detaches it: the session keeps running** (find it in the sidebar,
or *Stop Session* from the tab's context menu to end it). The **+ ▾** at the right of the tab strip starts a
new Claude session or shell in the selected session's project (your home folder if nothing is selected), or in any
project you pick.

## Sessions

**New Claude session** — the **+** on a project, the toolbar button, or **⇧⌘N**. The **+** starts in that
project; the toolbar button and **⇧⌘N** start in the selected session's project, or your **home folder** if nothing
is selected. The first time Claude runs in a folder it asks whether you trust it; answer in the terminal as usual.

**New shell** — the terminal icon, the toolbar button, or **⌘T**. A normal interactive login shell, started in the
same place as a new Claude session would be.

**Resume** — select a hollow-circle session and press **Resume in Trax**. It continues the same conversation.

**Take over** — select an `EXTERNAL` session and press **Take Over**. Trax asks first, then stops the other
`claude` process (SIGTERM) and resumes the same conversation inside Trax. Unsaved work in that other
terminal or editor is not protected.

**Quit and come back** — sessions run in background daemons, so they can carry on without the app. If a Claude
session is open, or a shell has something running in it, quitting asks: **Keep Running** (they reappear when you reopen
Trax), **Stop All**, or **Cancel**. Shells with nothing running in them are simply closed. Logging out or shutting down
doesn't ask about sessions (unsaved documents are still offered for saving), and neither does a crash or force quit, which leave everything running.

**Stop** — *Stop Session* (right-click) ends one session; **Session ▸ Stop All Sessions…** ends every one Trax runs.

## Forking and merging

Try a second direction without losing the first.

**Fork** — select a session and press **⇧⌘B** (or right-click → *Fork…*). Give it a name and, if you like, say what
it should explore. A new session starts with everything said so far; the original carries on unchanged. Leave *its own
copy of the code* on to put the branch in a git worktree under `~/.trax/worktrees/`, on a new git branch
`trax/<name>`. It starts with your uncommitted and untracked files, but not ignored ones (`.env`, build output). Claude
asks whether you trust the new folder; its default answer is No, which ends the session.

**Merge** — select the branch and press **⇧⌘M** (or right-click → *Merge into Parent…*), then **Compare**. Claude lists
the decisions, facts, constraints, rejected options and open questions on each side since the fork. Trax compares the
two lists and shows what is new, what was withdrawn, and where the sides disagree. Untick what you don't want and settle
each conflict: the parent's, the branch's, both, or your own wording. **Paste into Parent** types a note into the parent
session **without sending it**; review it and press Return. If the parent isn't running in Trax, use **Copy Note**.

Good to know:

- Comparing takes one to three Claude requests, each about as large as the conversation. Neither session is changed.
- Quotes are checked against the transcript. A record with none is marked, so treat it with more suspicion.
- The lists are Claude's summary, so read them. Two records that disagree under *different* topics aren't flagged.
- **Only the conversation is merged.** The code stays on its git branch; merge it with git as usual.
- You can keep working in a branch and merge again: only what is new since the last note you sent is offered.
- *Mark Branch Abandoned* is only a label. *Remove Worktree* (once the session has ended) deletes the folder but keeps
  the git branch, and refuses if anything in it is uncommitted.
- Shells and isolated sessions can't be forked.

## Forge: reusable agents, skills, instructions, prompts

A **forge** is a git repository with any of these folders:

```
agents/        *.md     one agent per file (frontmatter: name, description, model, tools)
skills/        <name>/SKILL.md   (plus anything else the skill needs)
instructions/  *.md     rules to load into a project's CLAUDE.md
prompts/       *.md     text to paste into a session
```

(`.claude/agents` and `.claude/skills` are scanned too, so an ordinary project repository works as a forge.)

**Add one:** *Forges → Add Forge…* and paste a clone URL, or choose a folder on disk to use in place. Only add
repositories you trust: their content is instructions Claude will act on.

**Use an item:** the **⋯** menu on any item.

- **Open in Editor** to read or edit it.
- **Load into Project ▸** copies it into that project (`.claude/agents/`, `.claude/skills/`, or
  `.claude/forge/` for instructions, which are then `@`-imported from the project's `CLAUDE.md`). A
  `.claude/forge.lock.json` records the forge and commit each item came from.
- **Unload from Project ▸** removes exactly what was loaded.
- **Paste into Selected Session** (prompts) types the prompt into the current session without submitting it, so
  you can review it and press Return.

Trax never overwrites a file you wrote yourself, and never follows symlinks out of a forge. Update a cloned
forge with its ↓ button; remove one with ⊖ (this deletes a clone Trax made, but never a folder you pointed it at).

## Secrets

Toolbar **key** icon. Add an environment variable (name, value, optional note). Values are stored in your macOS
Keychain, never in a file; only the names, notes and scopes are kept in `~/.trax/keystore.json` (mode 0600).

- **Only for selected projects** limits a secret to the projects you tick; otherwise every project gets it.
- **Allow in isolated sessions** is off by default: isolated sessions get no secrets unless you grant them.
- The value is masked; **Reveal** shows it on request.
- Secrets reach a session as ordinary environment variables. Names such as `PATH`, `HOME`, `DYLD_*` are refused.

Changes apply to sessions started *after* the change.

If `~/.trax/keystore.json` is damaged, Trax says so and leaves the file alone. Until you repair it or move it away, no
secrets are given to sessions, and exporting or merging a transcript is refused, because Trax can't tell what to redact.

## Isolated sessions

For running tests blind to the rest of your work. Press the **shield** on a project, write (or load from a forge)
the **test instructions**, and start. Trax:

- clones the project to `~/.trax/sandboxes/<id>/work` (instant on APFS, and your original is never written to);
- starts a fresh Claude there with your instructions appended to its system prompt and a minimal environment;
- makes that session **unable to read your other sessions**: their transcripts, plans, saved pastes, debug logs, to-do and task lists, the live-session
  list, your global history, Claude's settings file (`~/.claude.json`) with its backups, and Trax's own state are blocked, and Claude's peer-discovery tools are removed.

This is enforced by Claude Code's own sandbox and permission settings. It is not a hard security boundary: the
network is open, other files on your Mac can be read, and a sandbox created *after* an isolated session started is not hidden from that session's
file-reading tool. Plans made in the session are saved in the clone, under `.claude/plans`. Shell commands inside an isolated session are auto-approved so unattended tests can run.

Variables your shell profile exports don't reach an isolated session either, apart from `PATH`, the language settings and a
few others it needs to run. If Claude signs in with a key from your profile (`ANTHROPIC_API_KEY`), or needs a proxy setting
from it, add that as a secret with *Allow in isolated sessions* on. A command in the session can still open the profile
file itself.

Resume an isolated session from the sidebar and it returns to the same sandbox with its rules re-applied.
*Discard Sandbox…* (right-click) permanently deletes the clone, its conversation and any transcripts exported from it once
you're done. Copy out what you want to keep first. Claude's own prompt history (`~/.claude/history.jsonl`) still lists what you typed.

**Export a transcript:** toolbar share icon, or right-click → *Export Transcript…*. You get a readable `.md` and
a trimmed `.jsonl` (conversation only, no system-prompt snapshots), with every secret value you've stored
replaced by `«NAME»`. Files are written with owner-only permissions and revealed in Finder.

## The editor

Open files from the sidebar (a project's document icon, a skill, an agent, a forge item) or with **Open…**.
Each file is a tab; an orange dot marks unsaved changes. **⌘S** saves.
Closing a tab with changes asks Save / Discard / Cancel. A file that doesn't exist yet (a new `CLAUDE.md`) opens
empty and is created when you save.

For Markdown files, **Edit / Split / Preview** chooses between the text, the text beside the formatted page, and the
formatted page alone. Trax remembers your choice. The preview shows tables, task lists, code blocks, simple HTML, front
matter and images stored on your Mac. Links to other files open in a tab, and web links open in your browser. Images from
the web aren't loaded, scripts never run, and code isn't coloured.

### Graph: finding related concepts

Press **Graph** in the editor's toolbar (or **⌃⌘G**) to map the Markdown in the open document's folder and everything below
it. It opens in a window of its own; use the folder menu there to widen it by a level or choose another folder.

- **Concepts** shows words and phrases. A line means the two turn up in the same paragraph, heading or list item more
  often than chance explains. Bigger dots are mentioned more.
- **Notes** shows files. A solid line is a link you wrote (`[[note]]` or `[text](file.md)`); a dashed one means Trax
  found that the two share distinctive vocabulary, which is how you find notes that *should* be linked.

Click a dot to see what it is related to, the passages behind it, and which notes they come from; click a note's name
to open it in the editor. For two similar notes, the list says which concepts they share. Type in **Find** and press
Return to go to a concept, even one too minor to be drawn.

Scroll with two fingers or drag to move, pinch or use a mouse wheel to zoom (names appear as there is room), and drag a
dot to move it. The slider sets how many are drawn. **Hide** removes a word that means nothing in your notes ("chapter")
or a contents page that links to everything; Trax remembers it, and *Show Again* brings them back.

It reads what is saved on disk, so save first, then press ↻. Code blocks, URLs and front matter other than tags are
ignored. Filler words are only known for English, and languages written without spaces (Chinese, Japanese, Thai) show only
their links and tags. Nothing leaves your Mac and no Claude requests are used. Your whole home folder can't be mapped, and
files over 1 MB or past the first 5,000 are left out.

### Graph of sessions and memories

The same map works on what Claude has on record. Right-click a session and choose **Find Related** to see the others,
and the memories, about the same things; or press **⌥⌘G** for the whole map. The window's first menu switches between
*Sessions*, *Memories*, both, one project or all of them, and a folder.

- A **session** (round) is what you and Claude said. Tool output, thinking and system text are left out.
- A **memory** (square) is something Claude saved for itself (`~/.claude/projects/*/memory`, subagents' memory) or an
  instruction file you wrote (`CLAUDE.md`, `CLAUDE.local.md`, rules).
- **Solid lines** are real connections: a session forked from another, a memory and the session that wrote it, or a link
  between memory files. **Dashed lines** join things that share distinctive vocabulary.

**Go to Session** selects it in the main window, listing it there even if it's older than *Previous Sessions* allows. A
memory opens in the editor; what you save there is what Claude reads next time.

The newest 500 sessions are read, including any run by scripts (`claude -p`). Text that a fork copied from its parent
counts once. Secrets stored in Trax are replaced by their names. Memories kept by the claude.ai apps are stored online,
not on your Mac, so they aren't included.

## Agents and skills

Toolbar **chip** icon (or *Manage Skills, Agents & MCPs*): create a teammate (agent) or a skill (written to
`~/.claude/agents/` and `~/.claude/skills/`), and see the MCP servers defined at the top level of `~/.claude.json`.
Connectors hosted by claude.ai are not listed.

## Text size

**⌘+** (or **⌘=**) larger, **⌘−** smaller, **⌘0** reset. It resizes whichever pane has the keyboard — the editor if
you're typing in it, otherwise the terminal — and each remembers its own size (8–36 pt, default 13). The
**Text Size** menu has explicit Terminal/Editor items too.

## Keyboard shortcuts

| Keys | Action |
|---|---|
| ⌘T | new shell |
| ⇧⌘N | new Claude session |
| ⇧⌘B | fork the selected session |
| ⇧⌘M | merge the selected branch into its parent |
| ⇧⌘] / ⇧⌘[ | next / previous terminal tab |
| ⇧⌘W | close terminal tab (session keeps running) |
| ⌘S | save the current document |
| ⌃⌘G | graph of the notes in the document's folder |
| ⌥⌘G | graph of Claude's sessions and memories |
| ⌘+ / ⌘= / ⌘− / ⌘0 | larger / larger / smaller / reset text |

## Where things live

| Path | Contents |
|---|---|
| `~/.trax/sockets/` | one socket and one `.json` per running session (mode 0600; directory 0700) |
| `~/.trax/projects.json` | projects you added by hand |
| `~/.trax/forges/`, `forges.json` | cloned forges and the forge list |
| `~/.trax/keystore.json` | secret *names*, notes and scopes (no values) |
| `~/.trax/sandboxes/<id>/` | an isolated session: `work/`, `settings.json`, `test-instructions.md`, `exports/` |
| `~/.trax/branches.json` | which sessions were forked from which, and what was last merged (mode 0600) |
| `~/.trax/names.json` | names you gave sessions with *Rename…* (mode 0600) |
| `~/.trax/worktrees/<name>-<id>/` | a branch's copy of the code |
| `~/.trax/exports/` | exported transcripts of non-isolated sessions |
| macOS Keychain, service `com.trax.keystore` | secret values |
| macOS preferences, `dev.zxdev.trax` | text sizes, the *Previous Sessions* choice, collapsed sections, what is hidden in the graph |
| `<project>/.claude/forge.lock.json` | what was loaded into that project from forges |

Trax never changes Claude's transcripts or session registry in `~/.claude`. It writes there only when you ask: when you
create a teammate (`agents/`) or a skill (`skills/`), or save a file you opened in the editor.

## Troubleshooting

- **"Trax can't be opened"** — see *Install* above (System Settings → Privacy & Security → Open Anyway).
- **A new session says `claude: command not found`** — Trax launches Claude through your login shell. Make sure
  `claude` works in a fresh Terminal window.
- **A session sits on "Do you trust this folder?"** — answer it in the terminal; it's Claude Code's first-run prompt.
- **A session I expect isn't in the sidebar** — check the toolbar's *Previous Sessions* menu: ended sessions older
  than the chosen window are hidden. Pick *All* to see the newest 8 per project.
- **A session shows as `EXTERNAL` but I closed it** — the list refreshes every two seconds; press the refresh button.
- **Stuck state** — quit Trax, then `pkill -f TraxPTYDaemon` ends all daemons, and removing stale files in
  `~/.trax/sockets/` is safe once no daemon is running.
