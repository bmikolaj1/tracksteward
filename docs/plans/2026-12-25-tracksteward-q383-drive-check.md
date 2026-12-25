# tracksteward Q383: the network drive check misses two spellings

Date: 2026-12-25. Track Q383, branch `claude/q383-drive-check`, baseline e802a31 (#44). Session model: Opus 5.6.
No version bump and no release in this slice.

## The gap

`Test-CsgTarget` in `hooks/coord-scope-guard.ps1` refuses a target on a network drive. #44 moved that check ahead of
the path's expansion and made it only for a full drive path. A drive-relative target (`Z:x`) and one that starts with
a single separator (`\x`) skip it. 0.3.0 asks the expanded path, so no release holds the gap.

## The fix

1. A target that starts with one separator gets the drive (or share) of the hook process put in front.
2. The check before the expansion asks every target that starts with a letter and a colon.
3. The drive is asked once more of the expanded path.

## Proof

- G3-59: a copy of the hook that takes a fixed drive for a network one refuses four spellings and names the path
  with its `..` still in it. The first of the four, a full drive path, is a control. That the drive is asked before
  the expansion was only read in the code: a check that ran later but printed the same path would pass.
- G3-64: the same copy without the first check still refuses, by the expanded path. Its two rows (the fixture check
  and the run) pin fix 3 from now on. On the unchanged hook they fail because the text they swap out is new, so their
  red there does not show the missing second check by itself.
- G3-56 to G3-58 pin that a target with no drive letter is still judged by the scope; they hold without the fix too.
- G3-55 needs a mapped network drive and is UNCHECKED on a machine without one.
- Order: group G3 on the unchanged hook, where the other three G3-59 spellings and both G3-64 rows must fail; then
  the guard suite and the scrub suite on the fix; reviewer and adversary on the diff. The results go in the PR.

## Not in this slice

- No test runs the hook from a network share as its current directory; that case of fix 1 was only read in the code.
- An event cwd that is relative, or has a space before its drive letter, still has its target expanded before a
  drive check; the check of the expanded path then refuses it. Reasoned from the code, not run.
- A short name below a local link to a share is expanded before the link check refuses it. Reasoned, not run.
- Other places expand a path with no drive check first and are not changed, among them: an index entry
  (`Test-CsgPureCanonical`), a ledger's Repo and Cwd cells (`ConvertTo-CsgCellPath`), a session anchor
  (`New-CsgAnchor`), and the coordinator warning (already in the hook's header). On a disconnected mapped drive
  these could stall the hook until its timeout.
