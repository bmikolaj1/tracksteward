# tracksteward

**One thin coordinator session over many parallel Claude Code sessions.** It gives you a daily
ledger, scoped briefs, a findings protocol, and one verified merge at a time.

> **Status:** v0.3.0, 2026-12-16. The numbers are a snapshot as of 0.1.1 (2026-10-14) of a pattern run
> for 10 coordination days: 57 merges verified, 127 findings with recorded outcomes, up to 16 tracks in
> a day. The scripts and the scope guard came to this plugin in 0.2.0, after those days.
>
> **Maintenance:** the project is maintained. The maintainer keeps updating it with improvements
> and bug fixes, with no promised dates or roadmap. Feedback is welcome through
> [issues](https://github.com/bmikolaj1/tracksteward/issues).
>
> **Platform:** the scripts and the scope guard are PowerShell, verified on Windows 11 with Windows
> PowerShell 5.1 only. macOS, Linux and PowerShell 7 are not verified, and the scope guard is
> Windows-only (see Requirements).
>
> The numbers come from the author's own ledgers. This is a pattern and its templates, published
> as they are, with no support promise. It is not affiliated with or endorsed by Anthropic.

## The problem

Running several agent sessions on one repo at once is easy. Merging what they produce is the hard
part. A study of 33,596 agent-authored pull requests in 2,807 GitHub repositories found agent PRs
open at the same time as another one in 40.2% of the repositories (53.4% within a one-week window).
It replayed the merges of 747 such co-active pairs, one per repository:

- Pairs from **the same agent** hit a textual merge conflict **19.8%** of the time, about one in
  five. Several Claude Code sessions on one repo are like this case, but Claude Code
  was only one of the agents studied (459 of the 33,596 PRs), so read the rate as a pointer, not as
  a measurement of Claude Code sessions.
- Pairs from **two different agents** conflicted **41.7%** of the time, but they were rare: 0.5% of
  the co-active pairs, in 122 of the 2,807 repositories.
- These are textual conflicts only, a lower bound. Build breaks and semantic clashes come on top.

Source: Xu, Subramanian and Karthik, *AI Agent Pull Requests on GitHub: Frequency, Structure, and
Merge Conflict Rates*, [arXiv:2607.04697](https://arxiv.org/abs/2607.04697). The paper measures
the problem and calls for orchestration mechanisms; it does not prescribe one.

A [write-up of the study](https://www.agentpatterns.ai/workflows/concurrent-agent-pr-merge-conflicts/)
proposes a ladder of defences, where you stop at the first rung that removes the overlap:

1. **Measure** how often agent PRs are open at the same time.
2. **Partition** the work by file ownership.
3. **Isolate and reserve**: one worktree or branch per agent, plus claims on shared areas.
4. **Serialize dispatch** for the high-overlap cases only: one agent, merge, then the next. The
   write-up warns against doing this by default, because it gives up the parallelism.

This pattern sits on rungs 2 and 3. Each track declares its file scope, works in its own worktree,
and the scope is checked against the PR's real file list before it merges. It then adds one thing
the ladder does not have: it serializes the **merge**, not the work. Every track develops in
parallel. At merge time they go one at a time: a PR gets its slot only once it contains the newest
main and its checks (if the repo has CI) have passed on that head, and each merge is verified on
origin before the next slot opens. The price is queueing time, since after each merge every
waiting track merges the new main and reruns its suites. The work itself stays parallel, and
"merged" means merged. A ledger on disk keeps all of this intact through a day of compactions.

## What this is, and what it is not

**It is** a process layer over two things Claude Code already has: git worktrees (`claude -w`, one
isolated checkout per session) and cross-session messaging (`ListAgents` and `SendMessage`, which
let one local session message another). One ordinary session, the **coordinator**, keeps the state
and the order. The human stays in the loop for every decision and every merge.

**It is not:**

- a session manager. You start the sessions; the pattern coordinates them.
- a merge bot. Nothing merges without the user's typed go.
- Claude Code's agent teams. A team is a lead with teammates inside one session's lifetime. This
  pattern coordinates independent sessions, across repos, with its state in a file.
- a service. It is a skill, four templates, a set of PowerShell scripts that do the mechanical
  checks, and an edit-time scope guard hook. Nothing runs in the background.

### Terms

| Term | Meaning |
|---|---|
| **Coordinator** | One ordinary Claude Code session that owns the *order* of work across parallel sessions. It writes no product code and reads no diffs. |
| **Track** | One unit of parallel work: one session, in its own worktree, on its own branch, with a declared file scope, ending in one PR. |
| **Ledger** | One markdown file per day holding the coordination state of record: Baseline, Tracks, Merge slots, Owed checks, Queue, Decisions, Findings, Log. |
| **Slot** | The coordinator's permission for one track to do one serialized thing: usually a merge, sometimes a write to a shared checkout. One slot is open at a time. |
| **Brief** | The file that tells one track its task, baseline, scope, siblings and rules, announced to the track in one pointer line and acknowledged with an ACK. |
| **Finding** | Something a track noticed outside its own scope. The track reports it in a fixed shape instead of fixing it, filing it or ignoring it. |
| **Handover** | A markdown file a fresh session reads to resume: state, decisions, open items, and a paste-ready first message. |

## The contract

1. **Thin.** The coordinator writes no code, reads no diffs and does no reviewing. It reads each
   track's report and re-verifies the few facts that decide the order.
2. **Verify before stating.** Every status line comes from `git` or `gh` output run now. A track's
   "merged" is only a claim until origin shows the merge commit on main.
3. **State on disk.** The day lives in the ledger, not in the coordinator's context. A compaction
   must lose nothing.
4. **Relay, never approve.** The user's words are relayed as verbatim quotes. A track that needs
   the user's OK still asks in its own window, and a peer's message is never approval.
5. **One merge at a time,** across all tracks and repos. The next slot opens only after the
   previous merge is verified on origin.
6. **Never spawn work, never drop a finding.** No session starts side work on its own, and every
   finding gets an outcome that the user decided.

## Requirements

- Claude Code with cross-session messaging: v2.1.224 or later (v2.1.234 or later on native
  Windows). Without it, the pattern still works: the coordinator saves each brief as a file and you
  paste its pointer line into the track's window, and you paste the track's messages (ACKs, pointer
  lines, findings, blockers) back.
- `git` 2.38 or later (the repo snapshot's conflict preview uses `git merge-tree --write-tree`), and
  the GitHub CLI `gh` for the PR and merge checks. `repo-snapshot` runs without `gh`.
- PowerShell for the scripts and the guard hook. **Verified: Windows 11 with Windows PowerShell
  5.1.** PowerShell 7 is **not verified**: the scripts are written to run on it, but no suite has been
  run under it, and the guard hook always starts `powershell.exe`. macOS and Linux are not verified
  either, and the scope guard is Windows-only as shipped. Six scripts (`coord-brief`, `coord-handoff`,
  `coord-log`, `merge-verify`, `slot-check`, `repo-snapshot`) refuse to start on a git older than
  2.38 (exit 2, one line); `coord-set`, `coord-status` and `coord-get` do so when they use git to find
  the ledger (no `-Ledger`); the guard hook does not check it.
- Claude Code can hold a message from another session for your approval. Whether it does is set
  by "Messages from your other sessions" in `/config`. A message held by default is dropped after
  five minutes unless `dialogExpiry` says otherwise; one held by an explicit `hold` setting is
  kept. If you step away while tracks are reporting, check
  both; see the [cross-session messaging docs](https://code.claude.com/docs/en/cross-session-messaging).

## Install

This repo is both a Claude Code plugin and a one-plugin marketplace. The marketplace is called
`tracksteward`; the plugin and its skill are called `coordinate`. In a Claude Code session:

```
/plugin marketplace add bmikolaj1/tracksteward
/plugin install coordinate@tracksteward
```

The shell equivalents are `claude plugin marketplace add bmikolaj1/tracksteward` and
`claude plugin install coordinate@tracksteward`. To try it without installing, clone the repo and
start a session with `claude --plugin-dir ./tracksteward`.

In each repo you coordinate, gitignore the live ledger, the worktrees and the handovers:

```
.claude/coordination/
.claude/worktrees/
.claude/handovers/
```

## Your first coordinated day

Before you start: a repo with its `origin` on GitHub, `gh auth status` green (the merge checks need
it), and three or more tasks whose files you can name, or one piece of work across two repos.

1. **Start the coordinator** in the repo's main checkout: run `claude` there and say "coordinate
   these sessions" (or run `/coordinate:coordinate`). It creates today's ledger, snapshots the
   repo, and gives you a list of what is done, what is open, and a recommended order.
2. **Pick the tracks** to run today, and agree a file scope for each with the coordinator. Two
   tracks that would edit the same files are one track, or two tracks in sequence.
3. **Start each track** in its own worktree, from the main checkout:
   `claude -w <track> -n <track>` (`-n` names the session, so the coordinator can find it). Tell it
   its task in your own words, and to wait for the coordinator's brief before editing anything.
4. **The coordinator briefs each track.** It saves the brief as a file in the main checkout and sends
   the track one pointer line (`SendMessage`, or printed for you to paste); the track answers
   `ACK <track>` once it has read the file. The brief carries the baseline sha, what landed
   since the task was written, the sibling tracks and their files, the track's scope, the merge
   order (wait for a slot message naming your sha), the WIP line to write after each review round
   and before any external reviewer runs, and how to report back. Every brief gets an owed check on
   the coordinator's ledger with a 15-minute ACK deadline.
5. **Work happens in parallel.** Each track asks *you* for decisions in its own window. Anything a
   track notices outside its scope comes to the coordinator as a FINDING, and you decide what it
   becomes.
6. **Merges go one at a time.** A track that is done reports its final head. The coordinator checks
   the PR's real files against the scope, checks that it contains the newest main and that CI
   (if any) passed, and grants a slot naming that sha. You give the go in the track's window, the
   merge is bound to that sha, and the coordinator verifies it on origin before releasing the next track
   with the new main sha.
7. **Close the day.** The coordinator writes a handover from the ledger, with tomorrow's first
   message ready to paste, and archives a copy of the ledger and the day's briefs next to it.

When a named track session exits, Claude Code asks whether to keep its worktree (an unnamed,
clean one is removed without asking). Keep it while anything in it is unmerged or uncommitted.

The full procedure, including the stop protocol and the mid-day handoff between coordinators, is
in [the skill](skills/coordinate/SKILL.md).

To see the scripts at work before you install anything, read [the demo](docs/demo/README.md): a made-up
repo with three made-up tracks, a brief, an ACK, a finding, the status board, and two slot checks (one
HOLD for a file outside its scope, one READY), each the real output of the scripts.

## What is in the box

| File | What it is |
|---|---|
| [skills/coordinate/SKILL.md](skills/coordinate/SKILL.md) | The coordinator skill: the contract, the ledger, briefing, findings, merge, stop, handoff, day close |
| [templates/ledger-template.md](templates/ledger-template.md) | The daily ledger: current state at the top, append-only history at the bottom |
| [templates/brief-template.md](templates/brief-template.md) | The brief a coordinator saves as a file for each track |
| [templates/finding.md](templates/finding.md) | The FINDING shape and its five outcomes, with an example |
| [templates/report.md](templates/report.md) | The REPORT BACK shape a track leaves in its PR body |
| [scripts/](scripts/) | The verdict scripts, the ledger appender, the brief renderer, the handoff, and their shared library |
| [hooks/](hooks/) | The edit-time scope guard (`hooks.json` and `coord-scope-guard.ps1`) |
| [tests/](tests/) | The suites for the scripts and the guard, and `run.ps1` to run them all |
| [docs/demo/](docs/demo/README.md) | A made-up coordinator day, rendered by `make-demo.ps1` from the scripts' real output |
| [.claude-plugin/](.claude-plugin/) | The plugin and marketplace manifests |
| [CHANGELOG.md](CHANGELOG.md) | What changed in each version |

## When not to use it

With one or two tracks in one repo, use subagents instead: they return a summary and keep the main
session small. The pattern pays off with three or more live sessions, or as soon as one piece of
work spans two repos. Three to five tracks whose file ownership you can name is comfortable; the
busiest recorded day ran sixteen.

## Updates

The version lives in `.claude-plugin/plugin.json`, and each release bumps it; the one exception is
0.2.2, whose fixes merged while the file still said 0.2.1 (the bump followed; see the CHANGELOG).
Installed copies stay on their version until you update: `claude plugin update
coordinate@tracksteward`, or turn on auto-update for this marketplace in `/plugin`. 0.1.1, 0.1.2
and 0.2.3 onward are tagged `vX.Y.Z` (0.1.0 has no commit of its own); 0.2.0, 0.2.1 and 0.2.2 are not
tagged, so the CHANGELOG is the record of what each one holds.

## Scripts and the scope guard

The merge check used to be a recipe of `git` and `gh` commands that a coordinator followed by hand;
it was the part every review round found more to fix in, so it is code now, with tests. The skill
calls these from the plugin folder (`${CLAUDE_PLUGIN_ROOT}/scripts/`):

- `repo-snapshot.ps1`: a start-of-window snapshot per repo, with each ledger track's files checked
  against its scope and a conflict preview.
- `slot-check.ps1`: prints a PR's full head sha, its files outside scope and its checks, ending
  `READY | WAIT | HOLD`.
- `merge-verify.ps1`: confirms the merge commit on origin and checks the shared checkout and git
  config. It deletes the branch only with `-DeleteBranch`, and only when its tip is still the merged
  head.
- `prune-scan.ps1`: which worktrees and branches can go. One `SAFE (<evidence>)` or `KEEP <reason>`
  line per worktree, local branch and origin branch, and a last `PRUNE-SCAN:` count line. It removes
  nothing unless told to (`-Apply`, Windows only, after the user's OK); every unknown is KEEP.
- `coord-log.ps1`: appends to the ledger, stamping the time from the clock, expanding every `{now}`
  in the text (`{{now}}` writes a literal `{now}`) and refusing typed times, BOM and bidi marks;
  `-Register` records the day's ledger for the guard.
- `coord-brief.ps1`: renders a track's brief from the template and, with `-Check`, verifies it
  before the pointer line is printed.
- `coord-handoff.ps1`: hands the coordinator role to a new session.
- `coord-set.ps1`: changes one Tracks cell (Status or Model) with a time from the clock;
  `-State <word>` writes a Status cell as one of ten state words (`QUEUED`, `BRIEFED`, `RUNNING`,
  `PR-OPEN`, `WAIT-USER`, `WAIT-SLOT`, `WAIT-QUOTA`, `BLOCKED`, `MERGED`, `DONE`).
- `coord-status.ps1`: the status board, one read-only pass over the structured ledger sections
  (Tracks, Merge slots, Owed checks, Findings, Queue) grouped as running, waiting, queued,
  blocked and done, each line ending in the ledger line it came from; `-Verify` checks the
  claims it can against `gh`.
- `coord-get.ps1`: a read-only lookup over one ledger. `-Id <token>` prints every line that holds
  the token whole (plain comment blocks aside), by section, each with its line number (cut at about 4,000 characters unless
  `-Full`); `-Section <name>` prints one section. It judges nothing.

Every script ends with one verdict line and prints text for you to send; none sends a message.

**The scope guard.** `hooks/hooks.json` registers a `PreToolUse` hook that blocks an `Edit`,
`Write`, `MultiEdit` or `NotebookEdit` outside the file scope of the ledger row for the session's
branch, and a `SessionStart` hook that, once a ledger is registered, writes a small anchor file per
session under the index folder and prunes old ones. It is on when the plugin is installed and
**inert until a coordinator registers a ledger**
(`coord-log.ps1 -Register`). To turn it off, set `TRACKSTEWARD_GUARD=off` in the environment of the
session; that is a convenience, not a lock, since anything that can set the environment or write
Claude's settings can do the same. It does not cover edits made through a shell command, and a
path outside every git working tree is allowed. If the hook's launcher fails before the script runs
(probed once, with the plugin root unset), the edit goes ahead and the model is not told. It is
Windows-only as shipped, and its stated limits are in the header of `hooks/coord-scope-guard.ps1`.

**The pre-push gate (maintainers).** `.githooks/pre-push` runs `tests\scrub.test.ps1 -HistoryStdin` once per
push, over the commits it sends that the remote does not already have, and over the ref names it writes. A private
name in a commit message or header (its signature included), an author, committer or tagger line, a file name, a file version, an annotated tag or
a ref name
refuses the push, and so does a missing private denylist (`TRACKSTEWARD_SCRUB_DENYLIST`). A deletion is not scanned.
The public identities your own commits carry go, one exact `Name <email>` per line, in a second private file named by
`TRACKSTEWARD_SCRUB_ALLOW_IDENT`; without it every author and committer line is scanned. The hook is on only where
`core.hooksPath` names the folder: set it in the main checkout to that checkout's absolute
`<main checkout>\.githooks` path, not the relative `.githooks`, so a worktree whose branch predates the hook is still
covered (its pushes run the main checkout's hook and scrub suite, whose work-tree rows then read the main checkout's
files, not the worktree's). The hook hands the suite its range on stdin, so a remote that advertises thousands of
commits does not pass the Windows command-line limit. The gate's own lines name a ref by its position in the push,
and the suite's lines name a file by its path only when the denylist and pattern rules find nothing in the path
(otherwise by its position or its blob); a hit in a message or in an author, committer or tagger line is named by
its commit or tag and line, without its matched text; of a failed run only the FAIL lines and their details are shown, never an
error record; a failed git call in a reason is named by its exit code and the kind of message git printed, and no
detail quotes git's own text (which can name a path, a ref or a URL). git's own push output still
names the refs. `git push --no-verify` skips it. A clone without
the denylist (and CI) reads the scrub suite's denylist rows as UNCHECKED, not passed.

## What is not done

- PowerShell 7, macOS and Linux are not verified (see Requirements).
- `coord-set` does not refuse a dotted time (`10.22`): that would also refuse "Opus 4.15" and "git 2.38". It
  refuses a typed time with a colon, a fullwidth colon or `10h22`.
- `coord-status`, `coord-set` and `coord-get` check the git 2.38 floor only when they use git to find the ledger
  (no `-Ledger`).
- One CI workflow ships (`.github/workflows/test.yml`): it runs `tests\run.ps1` under Windows PowerShell 5.1 on
  pull requests and manual runs only (no push or schedule trigger). On the runner the scrub suite skips its
  private-denylist rows and the guard suite skips its five G9 timing rows; both print as UNCHECKED, so a green
  CI run does not cover them. Run `tests\run.ps1` locally for those.

## License

[MIT](LICENSE). Claude and Claude Code are trademarks of Anthropic; this project only describes
how to use them.
