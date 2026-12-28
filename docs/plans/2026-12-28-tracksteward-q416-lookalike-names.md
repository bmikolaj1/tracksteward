# tracksteward Q416: names that only look alike

Date: 2026-12-28. Track Q416, branch `claude/q416-lookalike-names`, baseline b0e53ab (#47). Session model: Opus 5.6.
No version bump and no release in this slice. The board and snapshot slice (Q411) merges first; this branch takes `main`
in before its review.

## What is wrong

Windows PowerShell 5.1 compares text with `-ceq` by language rules, which skip invisible characters, and drops a byte order
mark at the start of a program's output. It also hands git an argument without the double quote inside it. So two different names
can be read as one:

1. `slot-check.ps1`: the base branch, the head branch against a ledger row, and the first changed file.
2. `merge-verify.ps1`: the checked-out branch against the base, the merged track's own row in the NOTIFY lines, and a branch
   name with a double quote.
3. `repo-snapshot.ps1`: the attention list, a stale branch whose name looks like `main`, and the names it prints.
4. `Get-CoordConflictPreview`: two conflicted files whose names look alike are counted as one.

And one point of the printed text: a tab is spelled out (`<U+0009>`), also the one git itself puts in the snapshot's
behind/ahead counts.

## The repair

1. Names are compared ordinally, with `[string]::Equals(a, b, 'Ordinal')` or an ordinal `HashSet`.
2. `Get-CoordChangedFiles` asks git for `--name-status`, so the output never starts with a name.
3. `merge-verify.ps1` reads the checked-out branch as a full ref, untrimmed. A head name with a double quote is kept, a base
   with one is COULD NOT CHECK; neither is handed to git.
4. `Format-CoordShown`: a tab stays, a soft hyphen and format characters above U+FFFF are spelled out, and a cut never
   halves a character. This removes a known limit from the CHANGELOG.
5. From review round 1, all older than this change: a file name with a backslash is never in scope for `slot-check.ps1` and
   `repo-snapshot.ps1` (it was read as a file in that folder, a false READY); `merge-verify.ps1` reads origin's default branch
   whole; `repo-snapshot.ps1` does not look up a ledger branch with a double quote, and reads the first local branch whole;
   `slot-check.ps1` does not check a base with a double quote.
6. From review round 2: `repo-snapshot.ps1` refuses a `-Base` with a double quote and reads the branch behind `origin/HEAD`
   whole; a finished ledger row with a double quote in its branch is no attention item.

## The tests, red first

`coord-common` C3b, C4, C5; `slot-check` S22; `merge-verify` V27; `repo-snapshot` N27. In N27 the pull request whose branch
looks like a ledger row's is a control: that compare was exact already.

## What stays as it is (defaults taken)

- The form of the result lines, and every line for ordinary names (but the tab).
- `merge-verify.ps1` still compares the head with the base, with origin's default branch and with `main`/`master` loosely:
  a name that looks like one of them is kept, which is the safe side.
- Shas and fixed words are compared as before.
- Invisible characters that are no format character (U+3164, U+FE0F, U+E0100) print as they are; none starts a line.
- Two names that hold bytes that are not UTF-8 can print the same, and count as one conflicted file.
- A ledger's Branch cell loses white space at its ends and backticks. Only the coordinator writes that cell.
- `prune-scan.ps1`, `coord-status.ps1` and the scope guard are not in this slice; what is left there is reported.
