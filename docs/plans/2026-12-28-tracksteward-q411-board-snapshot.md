# tracksteward Q411: open slots on the board, failed CI in the snapshot, names as they are

Date: 2026-12-28. Track Q411, branch `claude/q411-board-port`, baseline b0e53ab (#47). Session model: Opus 5.6.
Status: approved by the maintainer 2026-12-28, with two Codex runs. No version bump and no release in this slice.

Points 1 to 3 were repaired in the private twin of these scripts first; what fits is carried over, not copied whole.

## What is wrong, checked on b0e53ab

1. **The board hides an open slot.** `coord-status.ps1` calls a Merge slots line closed when `MERGED`, `VOIDED` or
   `slot free` stands anywhere in it, so "NOT MERGED yet" and "waits until #81 is MERGED" hide an open slot.
2. **The board mixes up two repos.** A slot is matched to a track by the pull request number only. A slot for #81 of
   one repo shows on the track with #81 of another.
3. **The snapshot is quiet about failed CI on main.** `repo-snapshot.ps1` reads one run, prints it, and says
   `attention: none` also when it failed. A list it cannot read is not named either.
4. **The snapshot can compare with an old main.** It runs `git fetch --prune` only. In a clone whose fetch refspec
   leaves main out, `origin/main` stays where it was.
5. **Two scripts print branch names as they are.** `merge-verify.ps1` and `prune-scan.ps1`: a character that cannot be
   seen stays unseen.
6. **A carriage return in a file name is read as a line feed** (`Get-CoordChangedFiles`). Only the printed code is
   wrong; no scope verdict changes.

## The repair

1. `Test-CoordSlotClosed` in `coord-common.ps1`: a closing word counts only when the line says it of its own slot. In
   doubt the slot stays open: an open one is seen, a hidden one is not.
2. When the slot's line names a repo the ledger knows (Tracks, Baseline) right before or after its number, only a row of that repo carries it; without such a row it is listed under BLOCKED. A slot that names none goes by its
   number, as today.
3. The last 50 runs on main, those of pull requests left out (a fork's own `main` is listed too), and of each workflow the newest one that succeeded or failed. A failed one, or a list that
   cannot be read, is an attention item. A failure in which no step ran is named as "billing or runner?".
4. After the plain fetch, the base is fetched by its full name. When that fails: a line and an attention item.
5. Every line of both scripts is printed through `Format-CoordShown`, as in `slot-check.ps1`. Git still gets the real name.
6. File names are read in git's quoted form, one per line, and unquoted.

Also: the skill's sentences on slots and on the snapshot, and a CHANGELOG line.

## The tests, red first

`coord-common` C26 (slot lines, one by one) and C4 (odd file names); `coord-status` T7d to T7j; `repo-snapshot` N25 and N26;
`merge-verify` V26; `prune-scan` F40.

## What stays as it is (defaults taken)

- `1. (none) #12 ...` is still an open slot here (T15a); the twin reads it as free.
- A slot that names two known repos, or a row without a repo, goes by the number: shown twice rather than hidden.
- Some rare slot wordings are still read wrong, for example another merge named without `#`.
- Without `gh` the CI section says so, and it is no attention item: `gh` is optional in this repo.
- A workflow whose last run on main is more than 50 runs back is not seen.
- Track branches come with the plain fetch only, so with a narrowed refspec the head of one can still be old or missing.
- Not in this slice: names that look alike, and cancelled checks that a newer run replaced.

## After the review

Round 1 and 2 repaired: a VOIDED slot "granted" again was hidden; a repo named only in passing; runs of a fork's pull
request counted as CI on main; `-Base origin/HEAD`; a section of one line that vanished; a label that was too sure of
its cause. They also widened the slot rule to more wordings, and the next look showed that some of the new
wordings broke others, and that the Baseline names were no longer read.

Last round, agreed with the maintainer: the slot rule is again the one of the private twin plus the word "granted",
the wordings it reads wrong are listed in the function, with examples in the skill and the CHANGELOG, and the Baseline
names are read again.

Reported, not changed: a file list without a submodule whose changes git is told to ignore; and a finished run that
`gh` lists without a conclusion counts as not failed (never seen from the real `gh`).

## Check at the end

The five suites on the final head. The old board against the new one, read-only, on copies of real ledgers: every row
that changes is looked at. Review: reviewer and adversary, and two Codex runs; two repair rounds, and one last small round agreed with the maintainer.
