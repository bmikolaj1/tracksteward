# tracksteward Q374: gaps in the scope guard

Date: 2026-12-25. Track Q374, branch `claude/q374-scope-guard`, baseline 5a85cc2 (0.3.0, #43). Session model: Opus 5.6.
No version bump and no release in this slice.

## Goal

A Scope cell, a ledger or a repository layout that the guard cannot use must never switch the guard off without a
word, and the refusals that already hold must have a test.

## The gaps (as read in the code; G-A to G-D then seen red on the old scripts)

| # | Gap | Where |
|---|---|---|
| G-A | `!src/{a,b}/**` is split at its comma: the exclusion is lost and `b}/**` becomes a positive glob. `! docs/**` (a space after the `!`) loses the `!` and becomes a positive glob. | `Split-CoordScope` |
| G-B | One tracked file with `~` and a digit anywhere in its name makes the ledger untrusted, and an untrusted ledger is skipped with no warning. `coord-brief.ps1 -Check` does say it, so the silent case is a file tracked after that check. | `Test-CoordLedgerTrusted`, `Test-CsgLedgerUsable` |
| G-C | In a repository with the reftable ref storage, HEAD is a stub (`ref: refs/heads/.invalid`). The file-read view takes `.invalid` as the branch, finds no row, and allows before git is asked. | `Get-CsgPureInfo` |
| G-D | The handoff checks that a ledger is canonical, not that it is trusted, and a network path in a Repo cell reaches `Test-Path` and git. | `coord-handoff.ps1` |
| G-E | The refusal of network and device paths has no test. | guard suite |
| G-F | A target under a `.git` folder is judged in the tree that holds the folder; no test pins it. | guard suite |
| G-G | The hooks.json row accepts a timeout of 1 to 30 s, while the guard's budget assumes 10 s. | guard suite |

## Design

**G-A, an unreadable cell closes the scope.** A new internal `ConvertFrom-CoordScope` returns `{ Globs; Problems }`;
`Split-CoordScope` returns its Globs, so every caller (guard, slot-check, repo-snapshot, coord-get) gets the same
reading and no signature changes. A problem is: a brace in an item; a `!` that is not the first character of its item,
or has nothing after it; an exclusion that would not exclude what it seems to (an empty part, one ending in a dot, a
character no Windows name can hold, a stray quote or parenthesis; one shape is missed, see Known limits). With a problem the globs are `!**` alone, so nothing
is in scope for any caller, and the guard's refusal names the item.

The first draft expanded braces. Review round 1 found two cells it read wrongly, both granting too much, and
expansion gives nothing that one glob per folder does not, so it was removed: no Scope cell grants more than before.

**G-B, warn and narrow.** Every ledger that is not trusted is named in a warning with its reason; a ledger that is
missing from the start, or is a folder, stays silent as the header states (a new `Missing` flag on the result tells them apart).
The `~<digit>` rule applies only where such a name can open as the ledger's path: a first component `cl...~<n>`, a
second component `co...~<n>` below `.claude`, or any `~<n>` name inside `.claude/coordination`. That covers the
plain short names and the hashed ones (two letters, four hex digits). git quotes a path with non-ASCII characters, so
the leading quote is removed before the compare. The `ls-files` call itself does not change.

**G-C.** A HEAD of `refs/heads/.invalid` makes the file-read view "unusual", which already means "ask git, and warn if
git cannot answer". The coordinator-checkout warning reads its target by file only, so for every
layout the files do not settle it asks git too; otherwise it would lose a warning it gives today. A layout where git answers but names no main checkout
warns as well, for an anchor and for a target.

**G-D.** A live row's Repo must be on a local fixed drive (`Test-CoordLocalFixedPath`, as `coord-brief.ps1 -Check`
does) before anything touches the path. A canonical ledger must also pass `Test-CoordLedgerTrusted`, checked under the
ledger's lock, before the fetch and again after it.

**G-E to G-G**, tests only. UNC, `//server`, `\\?\` and `\\.\` targets; a mapped network drive when the machine has
one, else UNCHECKED; targets under the main checkout's `.git`; both timeouts exactly 10.

## Order and proof

1. Tests first. Rows for G-A to G-D are seen red on the unchanged scripts. G-E to G-G hold on today's code, so their
   red is a mutant copy with the guarded line removed (G-G: a changed hooks.json copy).
2. Fixes: `coord-common.ps1`, then the guard, then the handoff, with the header text that describes each.
3. Suites: `coord-common*`, `coord-scope-guard*`, `coord-handoff*`, then the other users of the shared helpers:
   `slot-check*`, `repo-snapshot*`, `coord-get*`, `coord-brief*`. Last, `scrub*`.
4. reviewer and adversary on the diff; again on the fix diff. Two repair rounds at most.
5. CHANGELOG under Unreleased, then the PR.

## Known limits, accepted by the maintainer

The last review found the first and the third; repairs had reached their agreed limit, so they are written down.

- A stray parenthesis, closing or opening, is missed when the same exclusion also holds a matched pair:
  `!src/(auth)/private/**)` and `!(src/(auth)/private/**` match nothing, and the edit they were written to stop is
  allowed with no word when another glob covers the path. 0.3.0 reads both the same way. The repair is to count parentheses through the whole exclusion.
- The mapped-drive checks (guard and handoff) have not been run against a real mapped drive; those rows are UNCHECKED
  on a machine without one.
- The network rows prove the refusal, not that it comes before the path is expanded; a test that watches the path
  helpers would. The timeout row also accepts the text `"10"`.

## Not in this slice

- `!dir` excludes that one path, not what is below it (`!dir/**` does). `!dir/*` has a meaning of its own, so this is
  not changed in passing.
- `[ab]` in an exclusion is literal. A folder can be called `[id]`, so it is not read as a set; the ledger template
  could say so.
- A scope of `**` also covers `.git` in the track's own tree.
- `coord-status.ps1 -Verify` tests a Repo cell for existence without ruling out a network path.
