# tracksteward Q419: look-alike names in prune-scan and the scope guard

Date: 2026-12-30. Track Q419, branch `claude/q419-port-repairs`, baseline 33e0ec7 (#51). Session model: Opus 5.6.
No version bump and no release in this slice. It finishes what Q416 (`2026-12-28-tracksteward-q416-lookalike-names.md`)
left out, with the repairs the private toolkit has by now.

## What is wrong

Points 1 and 2 have the cause of Q416: Windows PowerShell 5.1 skips invisible characters when it compares text, and hands git a name
without its double quote; reading a file or trimming a line can drop a character at either end of a name.

1. `prune-scan.ps1`: the base of a merged pull request, the branches a rebase or a bisect holds, the branch of a worktree
   right before its removal, ignored files, origin's default branch, and the branch of a live ledger row. A mix-up could read
   SAFE, and `-Apply` deletes what is SAFE.
2. `coord-scope-guard.ps1`: a second ledger row granted a write in a tree whose branch only looks like the row's.
3. `repo-snapshot.ps1` has another cause: its filter for the `origin/HEAD` pointer dropped every remote branch with `HEAD`
   in its name (any case), and git's short form of a branch that shares its name with a tag is `heads/<name>`, so a stale
   one was not found.

## The repair

1. Names are compared ordinally and read whole. A name with a double quote is KEEP.
2. The guard compares the exact branch name for a grant. For the session's own row it takes the exact name, then the
   row of the session's folder, then a name that only looks the same, so that no session is left unguarded.
3. Only the `HEAD` pointer of a remote is left out of the remote list; local names are read with `lstrip=2`, not `short`.

## The tests, red first

`prune-scan` P30 and F37g; the guard's G1-29, G1-30, G1-32 and G1-33 (G1-31 is a control); `repo-snapshot` N28. `coord-common` C5
gets a row for two conflicted files that differ only by case: Q416 repaired that already, but no row showed it.

## What stays as it is (defaults taken)

- The row of the session's own folder applies also when its scope is wider than the row its branch looks like.
- A default branch with a double quote in its name has no rule of its own (the maintainer dropped it). With `de"v` as
  the default and a plain `dev` beside it, `prune-scan.ps1` would check against `dev`, and could call a branch SAFE whose
  work never reached the default.
- Older, found in review, not changed here: the guard and `prune-scan.ps1` read the path of a worktree without white space
  at its end, so two worktree folders that differ only there can be taken for one, and `prune-scan.ps1` can miss a rebase or a bisect
  in such a folder, so that the branch it holds could read SAFE; a backtick in a branch name is lost in
  a ledger cell, so a live row does not protect such a branch from `prune-scan.ps1`; and `prune-scan.ps1` compares the push
  URL with the fetch URL by language rules.
- `coord-status.ps1` is not in this slice.
