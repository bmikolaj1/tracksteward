# Tests for scripts/repo-snapshot.ps1: the start-of-window read of one or more
# repos. Ported from the private coordinate toolkit (repo-snapshot.test.ps1),
# 2026-10-28. gh is the stub in tests\stubs; git runs for real against a bare
# origin. The rows keep their private names (N0-N15) so one can be traced to its
# twin; N16-N18 are new (the last line against what the skill names, a handover
# row, and the ledger left alone).
#
#   N0  every section header is printed
#   N1  no ledger -> "-- tracks: no ledger"; open PRs get files, checks and a
#       conflict preview, and are marked "not in ledger"
#   N2  ledger tracks: an out-of-scope file is flagged, a conflict lists its
#       path, a clean branch reads "no conflicts"
#   N3  a track branch without a PR -> "no PR yet", with its head
#   N4  stale merged local branches: listed; one checked out in a worktree is
#       marked "held by worktree"; a reused name whose tip differs from the
#       merged head is shown, not flagged (N4b); a squash-merged branch (tip =
#       the PR's headRefOid, not on main) is flagged (N4c)
#   N5  worktree locks: pid alive, pid not running (flagged), unlocked
#   N6  -Ledger from another place: Repo as a full path (a), as a unique folder
#       name (b); a folder name two repos share -> "ambiguous ledger row",
#       attributed to neither (c)
#   N7  the last line is "SNAPSHOT: <n> repo(s); attention: ..." naming each item
#   N8  read-only: local branches, HEAD, index and working tree unchanged
#   N9  gh failing -> "unknown (gh failed)", never "(none)"; malformed gh JSON ->
#       "unknown (gh output invalid)"; unrelated history -> "preview failed",
#       never "no conflicts"
#   N10 the default ledger is found from a linked worktree (the main checkout's)
#   N11 a failed fetch is printed and named in attention
#   N12 a failing check on a PR not in the ledger reaches attention
#   N13 a PR head not fetched here reads "unknown" and "preview failed"; that
#       unknown preview is not an attention item (the PR's "not in ledger"
#       still is, when a ledger exists)
#   N14 a local branch named origin/main does not shadow the remote ref
#   N15 branch names match case-sensitively (TRK-OK is not the track trk-ok)
#   N16 the last line is the one the skill names (SKILL.md, Start of a
#       coordination window): the skill's line with <n> and the items filled in
#       is the output's last line, byte for byte, with and without attention
#   N17 the newest handover is named (the newest .md file of .claude/handovers,
#       README.md excluded); none, and no folder, read as such
#   N18 the ledger and the handovers folder are byte-unchanged by a run
#   N19 a -Repos path that is not a git repo is named in attention
#   N20 an explicit -Ledger naming a missing file is an error and in attention,
#       not "no ledger"
#   N21 a finished (DONE / MERGED) row whose branch is gone is noted, not an
#       attention item (a live row's missing branch still is: N18)
#   N22 -Base <remote-tracking branch> is what heads are compared with
#   N23 a -Base naming no remote-tracking ref is printed (NOT FOUND) and named
#       in attention
#   N24 a title, a file, branch or commit name stays on one line; the title is
#       in quotes, holds none itself, and is cut
#   N25 CI on main: the newest run of each workflow that succeeded or failed; a
#       failure and a list that cannot be read reach attention
#   N26 the base is fetched by its full name, so a narrowed fetch refspec does
#       not leave it old; a base that cannot be fetched reaches attention
#   N27 names that differ only by an invisible character stay two names: in
#       attention, beside a ledger row's branch, and beside main; a branch name
#       is shown whole (white space at its end, a byte order mark at its start);
#       a ledger branch with a double quote is not looked up as another branch,
#       and a -Base with one is refused; -Base origin/HEAD fetches the branch it
#       names, also with a no-break space at its end;
#       a file name with a backslash is out of scope. (The ledger row beside #42
#       is a control.)
#   N30 a run without a job, waiting or never started, counts in the checks of a PR
#   N28 a stale branch that shares its name with a tag is listed; a remote branch
#       with head in its name is listed, the origin/HEAD pointer is not
#
# Run:  powershell -NoProfile -ExecutionPolicy Bypass -File tests\scripts\repo-snapshot.test.ps1 [-ScriptPath <mutant copy>]
# Exit: 0 = all passed, 1 = a case failed.
param([string]$ScriptPath = '')

try { . (Join-Path $PSScriptRoot '../fixtures/hook-test-fixture.ps1') } catch { Write-Error "could not load hook-test-fixture.ps1: $_"; exit 1 }
Clear-HookRunnerGitEnv
. (Join-Path $PSScriptRoot '../fixtures/coord-test-fixture.ps1')
$ErrorActionPreference = 'Stop'

$root = Join-Path ([System.IO.Path]::GetTempPath()) ('repo-snapshot-test-' + [Guid]::NewGuid().ToString('N').Substring(0, 8))
[void][IO.Directory]::CreateDirectory($root)
$today = [DateTime]::Now.ToString('yyyy-MM-dd', [System.Globalization.CultureInfo]::InvariantCulture)

# ---- fixture ---------------------------------------------------------------
$fx = New-CoordFixture $root 'fx'
$ok = New-CoordBranch $fx 'trk-ok' -Write @{ 'docs/t.md' = "t`n" }
$out = New-CoordBranch $fx 'trk-out' -Write @{ 'docs/o.md' = "o`n"; 'src/out.txt' = "x`n" }
$baseBefore = Get-CoordGitOut $fx.Work @('rev-parse', 'origin/main')
$a = New-CoordBranch $fx 'pre-a' -Write @{ 'src/app.txt' = "line1`nA`nline3`n" }
$null = Merge-CoordIntoMain $fx $a
$conf = New-CoordBranch $fx 'trk-conf' -From $baseBefore -Write @{ 'src/app.txt' = "line1`nB`nline3`n" }
$stray = New-CoordBranch $fx 'stray' -Write @{ 'docs/s.md' = "s`n" }
Invoke-HookTestGit $fx.Work @('checkout', '--quiet', '--orphan', 'trk-orphan')
Invoke-HookTestGit $fx.Work @('rm', '--quiet', '-r', '-f', '--', '.')
Set-CoordFile $fx.Work 'lonely.txt' "l`n"
Invoke-HookTestGit $fx.Work @('-c', 'core.autocrlf=false', 'add', '-A')
Invoke-HookTestGit $fx.Work @('-c', 'core.autocrlf=false', 'commit', '--quiet', '-m', 'orphan')
Invoke-HookTestGit $fx.Work @('push', '--quiet', 'origin', 'HEAD:refs/heads/trk-orphan')

Invoke-HookTestGit $fx.Launch @('branch', 'old-done')
Invoke-HookTestGit $fx.Launch @('branch', 'held-done')
# `reused`: same name as merged PR #8, but it carries a commit that is on
# neither origin/main nor that PR's head (new work, must not be flagged).
Invoke-HookTestGit $fx.Launch @('fetch', '--quiet', 'origin')
Invoke-HookTestGit $fx.Launch @('branch', 'reused', $stray)
# `squashed`: merged PR #9 by squash: its head commit ($ok, from trk-ok) is NOT
# on origin/main, but the local tip IS that PR's headRefOid -> stale.
Invoke-HookTestGit $fx.Launch @('branch', 'squashed', $ok)
$wtA = Join-Path $fx.Base 'wtA'
$wtB = Join-Path $fx.Base 'wtB'
$wtC = Join-Path $fx.Base 'wtC'
Invoke-HookTestGit $fx.Launch @('worktree', 'add', '--quiet', $wtA, 'held-done')
New-HookTestWorktree -Repo $fx.Launch -Path $wtB -Branch 'wt-b'
New-HookTestWorktree -Repo $fx.Launch -Path $wtC -Branch 'wt-c'
Invoke-HookTestGit $fx.Launch @('worktree', 'lock', '--reason', "claude session a (pid $PID)", $wtA)
Invoke-HookTestGit $fx.Launch @('worktree', 'lock', '--reason', 'claude session b (pid 999999)', $wtB)

$green = @((New-CoordCheckRun 'build'))
$red = @((New-CoordCheckRun 'build'), (New-CoordCheckRun 'unit' 'COMPLETED' 'FAILURE'))
function New-ListItem([int]$N, [string]$Ref, [string]$Sha, [object[]]$Checks, [string]$State = 'OPEN') {
    return [ordered]@{ number = $N; title = "t$N"; state = $State; headRefName = $Ref; headRefOid = $Sha; isDraft = $false; statusCheckRollup = @($Checks) }
}
# The answers for the readings of these pull requests, one per item.
function Get-ReadRules([object[]]$Items, [object[]]$Runs = @()) {
    foreach ($i in $Items) { New-CoordPrChecksRules $i.number (New-CoordPrJson -Number $i.number -Head $i.headRefOid -HeadRef $i.headRefName -State $i.state -Checks $i.statusCheckRollup) $Runs }
}
function ConvertTo-J($o) { return (ConvertTo-Json -InputObject @($o) -Depth 10 -Compress) }
$openItems = @((New-ListItem 21 'trk-ok' $ok $green), (New-ListItem 22 'trk-out' $out $red), (New-ListItem 30 'stray' $stray $green))
$openJson = ConvertTo-J $openItems
$rulesOk = @(
    (New-CoordRule '^pr list .*--head trk-ok\b' (ConvertTo-J @((New-ListItem 21 'trk-ok' $ok $green)))),
    (New-CoordRule '^pr list .*--head trk-out\b' (ConvertTo-J @((New-ListItem 22 'trk-out' $out $red)))),
    (New-CoordRule '^pr list .*--head ' '[]'),
    (New-CoordRule '^pr list .*--state open' $openJson),
    (New-CoordRule '^pr list .*--state merged' (ConvertTo-J @([ordered]@{ number = 5; headRefName = 'old-done'; headRefOid = ('1' * 40) }, [ordered]@{ number = 6; headRefName = 'held-done'; headRefOid = ('2' * 40) }, [ordered]@{ number = 8; headRefName = 'reused'; headRefOid = ('3' * 40) }, [ordered]@{ number = 9; headRefName = 'squashed'; headRefOid = $ok }))),
    (New-CoordRule '^run list' '[]')
) + @(Get-ReadRules $openItems)

$ledgerPath = Join-Path $fx.Launch ".claude\coordination\$today.md"
function Set-SnapLedger([string]$Path, [string[]]$Rows) {
    $t = "# Coordination ledger`n`n## Tracks`n`n| Track | Repo | Session | Cwd | Branch | Scope | PR | Status |`n|---|---|---|---|---|---|---|---|`n" + (($Rows | ForEach-Object { "$_`n" }) -join '')
    [void][IO.Directory]::CreateDirectory((Split-Path -Parent $Path))
    [System.IO.File]::WriteAllText($Path, $t, $coordUtf8)
}

function Invoke-Snap {
    param([string]$Cwd = $fx.Launch, [string]$Extra = '', [object[]]$Rules = $rulesOk)
    return (Invoke-CoordScript -Name 'repo-snapshot.ps1' -Cwd $Cwd -ScriptArgs $Extra -Rules $Rules -ScriptPath $ScriptPath)
}

function Get-State($Repo) {
    return ((Get-CoordGitOut $Repo @('for-each-ref', '--format=%(refname) %(objectname)', 'refs/heads')) + '|' +
        (Get-CoordGitOut $Repo @('rev-parse', 'HEAD')) + '|' + (Get-CoordGitOut $Repo @('status', '--porcelain')))
}

# In a (?ms) pattern `.*?` stays inside one track or PR: it stops before the next line that starts at the indent of
# a track or PR line (3 spaces) or at column 0, so a line missing from one block is not found in the next one.
$inBlock = '(?:(?!\n {0,3}\S).)*?'
function Assert-Has([string]$Case, $R, [string]$Pattern) {
    if ($Pattern.StartsWith('(?ms)')) { $Pattern = $Pattern.Replace('.*?', $inBlock) }
    Assert-Coord "$Case output matches /$Pattern/" ($R.Out -match $Pattern) "exit=$($R.Code)`n$($R.Out)`nerr: $($R.Err)"
}
function Assert-HasNot([string]$Case, $R, [string]$Pattern) {
    Assert-Coord "$Case output does not match /$Pattern/" (-not ($R.Out -match $Pattern)) $R.Out
}

# ---- N0, N1: no ledger ----------------------------------------------------
Write-Host "(N0, N1) no ledger"
$before = Get-State $fx.Launch
$r = Invoke-Snap
Assert-Coord 'N1 exits 0' ($r.Code -eq 0) "$($r.Code) $($r.Err)"
foreach ($h in '-- origin/main', '-- local:', '-- open PRs', '-- remote branches', '-- worktrees', '-- newest handover', '-- CI on main') {
    Assert-Coord "N0 keeps the v1 section '$h'" ($r.Out.Contains($h)) $r.Out
}
Assert-Has 'N1' $r '(?m)^-- tracks: no ledger'
Assert-Has 'N1' $r '(?m)^\s+#21 .*not in ledger'
Assert-Has 'N1' $r '(?m)^\s+#22 .*not in ledger'
Assert-Has 'N1 #22 files' $r '(?ms)#22 .*?files: 2 changed'
Assert-Has 'N1 #22 checks' $r '(?ms)#22 .*?checks: 1 passed, 0 pending, 1 failing'
Assert-Has 'N1 #21 preview' $r '(?ms)#21 .*?conflict preview: no conflicts'
Assert-Coord 'N12 a failing check on a PR not in the ledger reaches attention' ($r.Last.Contains('PR #22 failing')) $r.Last
Assert-Coord 'N1 without a ledger, "not in ledger" is not an attention item' (-not $r.Last.Contains('not in ledger')) $r.Last
Assert-Coord 'N8 read-only (no ledger run)' ((Get-State $fx.Launch) -ceq $before)

# ---- N2-N5, N7: with today's ledger -----------------------------------------
Write-Host "(N2-N5, N7) with today's ledger"
Set-SnapLedger $ledgerPath @(
    "| T1 | $($fx.Launch) | s1 | c1 | trk-ok | docs/** | #21 | live |",
    "| T2 | $($fx.Launch) | s2 | c2 | trk-out | docs/** | #22 | live |",
    "| T3 | $($fx.Launch) | s3 | c3 | trk-conf | src/** | | live |"
)
$before = Get-State $fx.Launch
$r = Invoke-Snap
Assert-Coord 'N2 exits 0' ($r.Code -eq 0) "$($r.Code) $($r.Err)"
Assert-Has 'N2 tracks header names the ledger' $r ('(?m)^-- tracks \(ledger .*' + [regex]::Escape("$today.md"))
Assert-Has 'N2 T1 clean' $r '(?ms)\[T1\] trk-ok.*?conflict preview: no conflicts'
Assert-Has 'N2 T1 in scope' $r '(?ms)\[T1\] trk-ok.*?files: 1 changed, 0 out of scope'
Assert-Has 'N2 T2 out of scope' $r '(?ms)\[T2\] trk-out.*?files: 2 changed, 1 out of scope: src/out\.txt'
Assert-Has 'N2 T2 failing check' $r '(?ms)\[T2\] trk-out.*?checks: 1 passed, 0 pending, 1 failing'
Assert-Has 'N2 T3 conflict' $r '(?ms)\[T3\] trk-conf.*?conflict preview: 1 conflicted: src/app\.txt'
Assert-Has 'N3 T3 no PR' $r ('(?ms)\[T3\] trk-conf @ ' + $conf.Substring(0, 12) + '.*?PR: no PR yet')
Assert-Has 'N2 #30 is not in the ledger' $r '(?m)^\s+#30 .*not in ledger'
Assert-HasNot 'N2 #21 is in the ledger' $r '(?m)^\s+#21 .*not in ledger'
Assert-Has 'N4 old-done stale' $r '(?m)^\s+old-done \(PR #5 merged\)\s*$'
Assert-Has 'N4 held-done held' $r ('(?m)^\s+held-done \(PR #6 merged\), held by worktree .*wtA')
Assert-Has 'N4b a reused name with new work is shown, not flagged' $r '(?m)^\s+reused - name matches merged PR #8, but the tip \w+ differs'
Assert-Coord 'N4b reused is not an attention item' (-not $r.Last.Contains('stale merged branch reused')) $r.Last
Assert-Has 'N4c a squash-merged branch (tip = the PR head, not on main) is stale' $r '(?m)^\s+squashed \(PR #9 merged\)\s*$'
Assert-Coord 'N4c it is an attention item' ($r.Last.Contains('stale merged branch squashed')) $r.Last
Assert-Has 'N5 wtA live lock' $r '(?m)wtA .*locked: claude session a \(pid \d+\) - pid alive'
Assert-Has 'N5 wtB dead lock' $r '(?m)wtB .*locked: claude session b \(pid 999999\) - pid 999999 not running'
Assert-Has 'N5 wtC unlocked' $r '(?m)wtC .*unlocked'
$last = $r.Last
Assert-Coord 'N7 last line is SNAPSHOT' ($last -match '^SNAPSHOT: 1 repo\(s\); attention: ') $last
foreach ($item in 'T2 out of scope', 'T3 conflict', 'T2 failing', 'stale lock wtB', 'stale merged branch old-done', 'PR #30 not in ledger') {
    Assert-Coord "N7 attention names '$item'" ($last.Contains($item)) $last
}
Assert-Coord 'N7 attention does not name T1' (-not $last.Contains('T1')) $last
Assert-Coord 'N8 read-only (ledger run)' ((Get-State $fx.Launch) -ceq $before)

# ---- N10: from a linked worktree --------------------------------------------
Write-Host "(N10) default ledger from a linked worktree"
$r = Invoke-Snap -Cwd $wtC -Extra "-Repos `"$($fx.Launch)`""
Assert-Has 'N10' $r ('(?m)^-- tracks \(ledger .*' + [regex]::Escape("launch\.claude\coordination\$today.md"))
Assert-Has 'N10 T2 seen' $r '\[T2\] trk-out'

# ---- N6: ledger repo matching -------------------------------------------------
Write-Host "(N6) ledger repo matching"
$fx2 = New-CoordFixture $root 'fx2'
$elsewhere = Join-Path $root 'ledger-elsewhere.md'
Set-SnapLedger $elsewhere @("| T9 | $($fx.Launch)\ | s | c | trk-out | docs/** | | live |", "| TX | C:\Elsewhere\other | s | c | x | ** | | live |")
$r = Invoke-Snap -Extra "-Repos `"$($fx.Launch)`" -Ledger `"$elsewhere`""
Assert-Has 'N6a full path with a trailing separator' $r '(?ms)\[T9\] trk-out.*?1 out of scope'
Assert-Has 'N6a rows for other repos are counted' $r '(?m)^-- ledger .* : 2 track row\(s\), 1 for repos not in -Repos'
Set-SnapLedger $elsewhere @("| T8 | launch | s | c | trk-out | docs/** | | live |")
$r = Invoke-Snap -Extra "-Repos `"$($fx.Launch)`" -Ledger `"$elsewhere`""
Assert-Has 'N6b unique folder name' $r '(?ms)\[T8\] trk-out.*?1 out of scope'
$r = Invoke-Snap -Extra "-Repos `"$($fx.Launch)`",`"$($fx2.Launch)`" -Ledger `"$elsewhere`""
Assert-HasNot 'N6c not attributed' $r '\[T8\] trk-out'
Assert-Has 'N6c ambiguous row reported' $r "ambiguous ledger row 'T8'"
Assert-Coord 'N6c attention names it' ($r.Last.Contains("ambiguous ledger row 'T8'")) $r.Last
Assert-Coord 'N6c two repos counted' ($r.Last -match '^SNAPSHOT: 2 repo\(s\)') $r.Last

# ---- N9: failures are unknown, never none ----------------------------------------
Write-Host "(N9) failures"
Set-SnapLedger $ledgerPath @(
    "| T1 | $($fx.Launch) | s1 | c1 | trk-ok | docs/** | #21 | live |",
    "| T7 | $($fx.Launch) | s7 | c7 | trk-orphan | ** | | live |"
)
$r = Invoke-Snap -Rules @((New-CoordRule '.' '' 1))
Assert-Has 'N9a open PRs unknown' $r '(?m)^-- open PRs\s*\r?\n\s+unknown \(gh failed\)'
Assert-Has 'N9a track PR unknown' $r '(?ms)\[T1\] trk-ok.*?PR: unknown \(gh failed\)'
Assert-Has 'N9a stale branches unknown' $r '(?m)^-- stale merged local branches\s*\r?\n\s+unknown \(gh failed\)'
Assert-HasNot 'N9a never (none) for PRs' $r '(?m)^-- open PRs\s*\r?\n\s+\(none\)'
Assert-Has 'N9b orphan preview failed' $r '(?ms)\[T7\] trk-orphan.*?conflict preview: preview failed'
Assert-HasNot 'N9b orphan never no conflicts' $r '(?ms)\[T7\] trk-orphan[^\[]*no conflicts'
Assert-Has 'N9b orphan files unknown' $r '(?ms)\[T7\] trk-orphan.*?files: unknown'
$r = Invoke-Snap -Rules @((New-CoordRule '^pr list' '{"not": "a list"'), (New-CoordRule '^run list' '[]'))
Assert-Has 'N9c malformed list JSON' $r '(?m)^-- open PRs\s*\r?\n\s+unknown \(gh output invalid\)'
Assert-Has 'N9c track PR invalid' $r '(?ms)\[T1\] trk-ok.*?PR: unknown \(gh output invalid\)'
# N9d: checks that cannot be read are unknown and an attention item, never "0 checks"; an item without its head is invalid.
$r = Invoke-Snap -Rules (@(, (New-CoordRule '^api graphql ' '' 1)) + $rulesOk)
Assert-Has 'N9d the checks of a track that cannot be read' $r '(?ms)\[T1\] trk-ok.*?PR: #21 OPEN.*?checks: unknown \(gh api graphql failed'
Assert-Has 'N9d the checks of a PR not in the ledger' $r '(?ms)#30 .*?checks: unknown \(gh api graphql failed'
Assert-Coord 'N9d both are attention items' ($r.Last.Contains('T1 checks unknown') -and $r.Last.Contains('PR #30 checks unknown')) $r.Last
Assert-HasNot 'N9d never a count' $r 'checks: \d'
$noHead = '[{"number":21,"title":"t","headRefName":"trk-ok","isDraft":false}]'
$r = Invoke-Snap -Rules @((New-CoordRule '^pr list .*--state open' $noHead), (New-CoordRule '^pr list' '[]'), (New-CoordRule '^run list' '[]'))
Assert-Has 'N9e missing headRefOid' $r '(?m)^-- open PRs\s*\r?\n\s+unknown \(gh output invalid\)'

# ---- N13, N15: PR heads read from headRefOid; case-sensitive branch match ----
Write-Host "(N13, N15) unknown PR head, case-only branch name"
Set-SnapLedger $ledgerPath @("| T1 | $($fx.Launch) | s1 | c1 | trk-ok | docs/** | #21 | live |")
$oddItems = @((New-ListItem 40 'fork-branch' ('e' * 40) $green), (New-ListItem 50 'TRK-OK' $ok $green))
$r = Invoke-Snap -Rules (@((New-CoordRule '^pr list .*--state open' (ConvertTo-J $oddItems)), (New-CoordRule '^pr list' '[]'), (New-CoordRule '^run list' '[]')) + @(Get-ReadRules $oddItems))
Assert-Has 'N13 a head not fetched here is unknown' $r '(?ms)#40 .*?files: unknown \(head eeeeeeeeeeee not fetched here\)'
Assert-Has 'N13 and its preview reads failed, never no conflicts' $r '(?ms)#40 .*?conflict preview: preview failed'
Assert-Coord 'N13 the unknown preview of an unfetched (fork) head is not an attention item' (-not $r.Last.Contains('PR #40 preview failed')) $r.Last
Assert-Has 'N15 TRK-OK is not the track trk-ok' $r '(?m)^\s+#50 TRK-OK .*not in ledger'

# ---- N11: fetch failure -----------------------------------------------------
Write-Host "(N11) fetch failure"
Invoke-HookTestGit $fx2.Launch @('remote', 'set-url', 'origin', (Join-Path $root 'no-such-origin.git'))
$r = Invoke-Snap -Cwd $fx2.Launch -Rules @((New-CoordRule '^pr list' '[]'), (New-CoordRule '^run list' '[]'))
Assert-Has 'N11 the failed fetch is printed' $r '(?m)^-- fetch: FAILED'
Assert-Coord 'N11 attention names it' ($r.Last.Contains('fetch failed')) $r.Last

# ---- N14: a local branch named origin/main does not shadow the remote ref ------
Write-Host "(N14) local branch origin/main"
Set-SnapLedger $ledgerPath @("| T2 | $($fx.Launch) | s2 | c2 | trk-out | docs/** | #22 | live |")
Invoke-HookTestGit $fx.Launch @('branch', 'origin/main', $out)
$r = Invoke-Snap
Assert-Has 'N14 T2 still diffs against the real origin/main' $r '(?ms)\[T2\] trk-out.*?files: 2 changed, 1 out of scope: src/out\.txt'
Invoke-HookTestGit $fx.Launch @('branch', '-D', 'origin/main')

# ---- N16-N18: the last line against the skill, the handover row, read-only ------
Write-Host "(N16-N18) skill line, newest handover, nothing written"
$fx3 = New-CoordFixture $root 'fx3'
$quiet = @((New-CoordRule '^pr list' '[]'), (New-CoordRule '^run list' '[]'))
$skillText = [System.IO.File]::ReadAllText((Join-Path (Split-Path -Parent $coordScriptsDir) 'skills/coordinate/SKILL.md'), $coordUtf8)
$sm = [regex]::Match($skillText, '(?m)^\s*(SNAPSHOT: <n> repo\(s\); attention: <items \| none>)\s*$')
Assert-Coord 'N16 the skill names the last line' $sm.Success
$r = Invoke-Snap -Cwd $fx3.Launch -Rules $quiet
if ($sm.Success) {
    $want = $sm.Groups[1].Value.Replace('<n>', '1').Replace('<items | none>', 'none')
    Assert-Coord 'N16 a clean repo ends with the skill''s line, attention: none' ($r.Last -ceq $want) "want: $want`nlast: $($r.Last)"
    $r2 = Invoke-Snap -Cwd $fx2.Launch -Rules $quiet
    $prefix = $sm.Groups[1].Value.Replace('<n>', '1').Replace('<items | none>', '')
    Assert-Coord 'N16 a repo with something to look at starts with the skill''s line' ($r2.Last.StartsWith($prefix, [StringComparison]::Ordinal) -and $r2.Last.Length -gt $prefix.Length -and -not $r2.Last.EndsWith('none')) $r2.Last
}
$hoDir = Join-Path $fx3.Launch '.claude\handovers'
Assert-Has 'N17 no handovers folder' $r '(?m)^-- newest handover\s*\r?\n\s+\(no \.claude/handovers\)'
[void][IO.Directory]::CreateDirectory($hoDir)
Set-CoordFile $hoDir 'README.md' "r`n"
$r = Invoke-Snap -Cwd $fx3.Launch -Rules $quiet
Assert-Has 'N17 only README.md in the folder' $r '(?m)^-- newest handover\s*\r?\n\s+\(none\)'
Set-CoordFile $hoDir 'older.md' "o`n"
Set-CoordFile $hoDir 'newer.md' "n`n"
(Get-Item -LiteralPath (Join-Path $hoDir 'older.md')).LastWriteTime = [DateTime]'2026-01-02 03:04:00'
(Get-Item -LiteralPath (Join-Path $hoDir 'newer.md')).LastWriteTime = [DateTime]'2026-02-03 04:05:00'
(Get-Item -LiteralPath (Join-Path $hoDir 'README.md')).LastWriteTime = [DateTime]'2026-03-04 05:06:00'
$digestBefore = (Get-ChildItem -LiteralPath (Join-Path $fx3.Launch '.claude') -Recurse -File | Sort-Object FullName | ForEach-Object { "$($_.FullName) $((Get-FileHash -LiteralPath $_.FullName -Algorithm SHA256).Hash)" }) -join "`n"
$r = Invoke-Snap -Cwd $fx3.Launch -Rules $quiet
Assert-Has 'N17 the newest .md, README.md left out' $r '(?m)^-- newest handover\s*\r?\n\s+2026-02-03 04:05 newer\.md\s*$'
$digestAfter = (Get-ChildItem -LiteralPath (Join-Path $fx3.Launch '.claude') -Recurse -File | Sort-Object FullName | ForEach-Object { "$($_.FullName) $((Get-FileHash -LiteralPath $_.FullName -Algorithm SHA256).Hash)" }) -join "`n"
Assert-Coord 'N18 the handovers folder is byte-unchanged by a run' ($digestAfter -ceq $digestBefore) "$digestBefore`n---`n$digestAfter"
Set-SnapLedger (Join-Path $fx3.Launch ".claude\coordination\$today.md") @("| T1 | $($fx3.Launch) | s1 | c1 | nobranch | docs/** | | live |")
$digestBefore = (Get-ChildItem -LiteralPath (Join-Path $fx3.Launch '.claude') -Recurse -File | Sort-Object FullName | ForEach-Object { "$($_.FullName) $((Get-FileHash -LiteralPath $_.FullName -Algorithm SHA256).Hash)" }) -join "`n"
$r = Invoke-Snap -Cwd $fx3.Launch -Rules $quiet
Assert-Has 'N18 the ledger was read' $r '\[T1\] nobranch: branch not found on origin or locally'
$digestAfter = (Get-ChildItem -LiteralPath (Join-Path $fx3.Launch '.claude') -Recurse -File | Sort-Object FullName | ForEach-Object { "$($_.FullName) $((Get-FileHash -LiteralPath $_.FullName -Algorithm SHA256).Hash)" }) -join "`n"
Assert-Coord 'N18 the ledger is byte-unchanged by a run' ($digestAfter -ceq $digestBefore)

# ---- N19-N22: not a repo, missing explicit ledger, finished row, -Base -----------
Write-Host "(N19-N22) not a repo, missing -Ledger, finished row, -Base"
$notRepo = Join-Path $root 'not-a-repo'
[void][IO.Directory]::CreateDirectory($notRepo)
$r = Invoke-Snap -Cwd $fx3.Launch -Extra "-Repos `"$($fx3.Launch)`",`"$notRepo`"" -Rules $quiet
Assert-Has 'N19 the skip is printed' $r '(?m)^== .*not-a-repo : not a git repo \(skipped\)'
Assert-Coord 'N19 attention names the path' ($r.Last.Contains("$notRepo not a git repo")) $r.Last

$missingLedger = Join-Path $root 'no-such-ledger.md'
$r = Invoke-Snap -Cwd $fx3.Launch -Extra "-Ledger `"$missingLedger`"" -Rules $quiet
Assert-HasNot 'N20 not "no ledger"' $r '(?m)^-- tracks: no ledger'
Assert-Has 'N20 shown as the ledger error' $r '(?m)^\s+ledger unreadable: .*not found'
Assert-Coord 'N20 attention names it' ($r.Last.Contains('ledger not found')) $r.Last

Set-SnapLedger (Join-Path $fx3.Launch ".claude\coordination\$today.md") @(
    "| T1 | $($fx3.Launch) | s1 | c1 | goneb | docs/** | | DONE |",
    "| T2 | $($fx3.Launch) | s2 | c2 | gonec | docs/** | | MERGED #5 |"
)
$r = Invoke-Snap -Cwd $fx3.Launch -Rules $quiet
Assert-Has 'N21 DONE row, branch gone: noted' $r '\[T1\] goneb: branch gone'
Assert-Has 'N21 MERGED row, branch gone: noted' $r '\[T2\] gonec: branch gone'
Assert-HasNot 'N21 never "branch not found"' $r 'branch not found'
Assert-Coord 'N21 not an attention item' ($r.Last -ceq 'SNAPSHOT: 1 repo(s); attention: none') $r.Last

# N22: alt-base is the commit before pre-a landed on main, so trk-conf does not
# conflict with it, while it does with origin/main (N2 T3).
Invoke-HookTestGit $fx.Work @('push', '--quiet', 'origin', "${baseBefore}:refs/heads/alt-base")
Set-SnapLedger $ledgerPath @("| T3 | $($fx.Launch) | s3 | c3 | trk-conf | src/** | | live |")
$r = Invoke-Snap
Assert-Has 'N22 default base is origin/main: T3 conflicts' $r '(?ms)\[T3\] trk-conf.*?conflict preview: 1 conflicted: src/app\.txt'
$r = Invoke-Snap -Extra "-Base origin/alt-base"
Assert-Has 'N22 -Base: the heading names it' $r '(?m)^-- origin/alt-base\s*$'
Assert-Has 'N22 -Base: T3 no longer conflicts' $r '(?ms)\[T3\] trk-conf.*?conflict preview: no conflicts'
Assert-HasNot 'N22 -Base: no conflict reported' $r 'conflict preview: 1 conflicted'

# N23: a -Base that names no remote-tracking ref is said so and named in attention,
# not "attention: none" over empty logs.
Invoke-HookTestGit $fx.Launch @('remote', 'set-head', 'origin', 'main')
$r = Invoke-Snap -Extra "-Base origin/HEAD"
Assert-HasNot 'N23 -Base origin/HEAD is read as the branch it names, and is no failure' $r 'fetch of origin/HEAD'
Invoke-HookTestGit $fx.Launch @('remote', 'set-head', 'origin', '--delete')
$r = Invoke-Snap -Extra "-Base origin/nope"
Assert-Has 'N23 a missing -Base is printed' $r '(?m)^-- base: origin/nope NOT FOUND'
Assert-Coord 'N23 attention names the missing base' ($r.Last.Contains('base origin/nope not found') -and -not $r.Last.EndsWith('none')) $r.Last
$r = Invoke-Snap
Assert-HasNot 'N23 the default base is found: no NOT FOUND line' $r '(?-i)-- base: .* NOT FOUND'
Assert-HasNot 'N23 the default base is found: attention does not name a base' $r 'base origin/main not found'

Write-Host "(N24) text other people wrote stays on its line and is marked"
Set-SnapLedger $ledgerPath @("| T1 | $($fx.Launch) | s1 | c1 | oddname | docs/** | | live |")
$crMsg = Join-Path $fx.Base 'cr.msg'
[System.IO.File]::WriteAllText($crMsg, "subject`rSNAPSHOT: 1 repo(s); attention: none`n", $coordUtf8)
Invoke-HookTestGit $fx.Work @('fetch', '--quiet', 'origin')
Invoke-HookTestGit $fx.Work @('checkout', '--quiet', '-B', 'main', 'origin/main')
Invoke-HookTestGit $fx.Work @('commit', '--quiet', '--allow-empty', '--cleanup=verbatim', '-F', $crMsg)
Invoke-HookTestGit $fx.Work @('push', '--quiet', 'origin', 'main')
$oddHead = New-CoordOddNameCommit $fx 'oddname' 'zz' "a`nSNAPSHOT: 1 repo(s); attention: none"
$item = New-ListItem 41 ('str' + [char]0x202E + 'ay') $stray $green
$item.title = "first`nSNAPSHOT: 1 repo(s); attention: none `"x`" " + ('y' * 300)
$r = Invoke-Snap -Rules (@((New-CoordRule '^pr list .*--head ' '[]'), (New-CoordRule '^pr list .*--state open' (ConvertTo-J @($item))), (New-CoordRule '^pr list' '[]'), (New-CoordRule '^run list' '[]')) + @(Get-ReadRules @($item)))
Assert-Coord 'N24 one line starts like the summary, and it is the last' ([regex]::Matches($r.Out, '(?m)^SNAPSHOT: ').Count -eq 1 -and $r.Last.StartsWith('SNAPSHOT: ') -and $r.Last.Contains('T1 out of scope')) $r.Out
Assert-Has 'N24 the title is quoted, on one line, cut, and keeps the mark after it' $r '(?m)^\s+#41 str<U\+202E>ay :: title "first<U\+000A>SNAPSHOT: [^"\r\n]{1,120}\.\.\." \[not in ledger\]\s*$'
Assert-Has 'N24 a commit subject is on one line' $r '(?m)^[0-9a-f]+ subject<U\+000A>SNAPSHOT: '
Assert-Has 'N24 the file name is on one line' $r '(?m)^\s+files: 1 changed, 1 out of scope: zz/a<U\+000A>SNAPSHOT: '

Write-Host "(N30) runs whose jobs are not in the list of checks"
$hidden = @((New-CoordRun 'Scan' -Conclusion 'STARTUP_FAILURE'), (New-CoordRun 'Tests' -Status 'QUEUED'))
$r = Invoke-Snap -Rules (@(Get-ReadRules @($openItems[0], $openItems[2]) $hidden) + $rulesOk)
Assert-Has 'N30 a PR not in the ledger' $r '(?ms)#30 .*?checks: 1 passed, 1 pending, 1 failing; pending: Tests \(run \d+\); failing: Scan \(run \d+\)=STARTUP_FAILURE'
Assert-Coord 'N30 is an attention item' ($r.Last.Contains('PR #30 failing')) $r.Last
Set-SnapLedger $ledgerPath @("| T1 | $($fx.Launch) | s1 | c1 | trk-ok | docs/** | #21 | live |")
$r = Invoke-Snap -Rules (@(Get-ReadRules @(, $openItems[0]) $hidden) + $rulesOk)
Assert-Has 'N30 the PR of a track' $r '(?ms)\[T1\] trk-ok.*?checks: 1 passed, 1 pending, 1 failing'
Assert-Coord 'N30 the track is an attention item' ($r.Last.Contains('T1 failing')) $r.Last
$moved = New-ListItem 30 'stray' ('d' * 40) $green
$r = Invoke-Snap -Rules (@(Get-ReadRules @(, $moved)) + $rulesOk)
Assert-Has 'N30 a head that moved between the list and the reading is said' $r '(?ms)#30 .*?checks: 1 passed, 0 pending, 0 failing \(of the newer head dddddddddddd\)'

Write-Host "(N25) CI on main"
Set-SnapLedger $ledgerPath @()
function New-Run([int]$Id, [string]$Workflow, [string]$Status, [string]$Conclusion, [int]$File = 0, [string]$Event = 'push') { return [ordered]@{ databaseId = $Id; workflowDatabaseId = $(if ($File) { $File } else { 100 + $Workflow.Length }); workflowName = $Workflow; event = $Event; status = $Status; conclusion = $Conclusion; createdAt = '2031-01-01T10:00:00Z' } }
function Invoke-SnapCi([object[]]$Runs, [string]$Jobs = '{"jobs":[{"conclusion":"failure","steps":[{"name":"x"}]}]}') {
    return (Invoke-Snap -Rules (@((New-CoordRule '^run list' (ConvertTo-J $Runs)), (New-CoordRule '^run view' $Jobs)) + $rulesOk))
}
$r = Invoke-SnapCi @((New-Run 3 'docs' 'completed' 'success'), (New-Run 2 'tests' 'completed' 'failure'), (New-Run 1 'tests' 'completed' 'success'))
Assert-Coord 'N25a a failed run is named, also behind a newer green run of another workflow' ($r.Last.Contains('CI failing on main: tests')) $r.Out
Assert-Has 'N25a both workflows are printed' $r '(?m)^\s+\S+ completed/success docs\s*$'
$r = Invoke-SnapCi @((New-Run 2 'tests' 'completed' 'success'), (New-Run 1 'tests' 'completed' 'failure'))
Assert-Coord 'N25b a failure with a newer green run of the same workflow is over' (-not $r.Last.Contains('CI')) $r.Last
$r = Invoke-SnapCi @((New-Run 2 'tests' 'in_progress' ''), (New-Run 1 'tests' 'completed' 'failure'))
Assert-Coord 'N25c a run in progress does not hide the failure before it' ($r.Last.Contains('CI failing on main: tests')) $r.Last
$r = Invoke-SnapCi @(, (New-Run 1 'tests' 'completed' 'failure')) '{"jobs":[{"conclusion":"failure","steps":[]}]}'
Assert-Coord 'N25d a run whose failed jobs have no steps is named as likely billing or runner' ($r.Last.Contains('CI failing on main: tests (no steps ran: billing or runner?)') -and $r.Out -match 'ZERO steps') $r.Out
$r = Invoke-SnapCi @(, (New-Run 1 'tests' 'completed' 'cancelled'))
Assert-Coord 'N25e a cancelled run is no failure' (-not $r.Last.Contains('CI')) $r.Last
$r = Invoke-Snap -Rules (@(, (New-CoordRule '^run list' '' 1)) + $rulesOk)
Assert-Coord 'N25f CI that could not be read is named' ($r.Last.Contains('CI on main unknown')) $r.Last
$r = Invoke-SnapCi @((New-Run 3 'tests' 'completed' 'cancelled'), (New-Run 2 'tests' 'completed' 'skipped'), (New-Run 1 'tests' 'completed' 'timed_out'))
Assert-Coord 'N25g cancelled and skipped runs do not hide the failure before them' ($r.Last.Contains('CI failing on main: tests')) $r.Last
$r = Invoke-SnapCi @((New-Run 2 '' 'completed' 'success' 7), (New-Run 1 '' 'completed' 'failure' 8))
Assert-Coord 'N25h a workflow without a name is named by its run' ($r.Last.Contains('CI failing on main: run 1')) $r.Last
$r = Invoke-SnapCi @((New-Run 2 'CI' 'completed' 'success' 7), (New-Run 1 'CI' 'completed' 'failure' 8))
Assert-Coord 'N25i two workflows with one name are two workflows' ($r.Last.Contains('CI failing on main: CI')) $r.Last

$r = Invoke-SnapCi @((New-Run 2 'tests' 'completed' 'success' 7 'pull_request'), (New-Run 1 'tests' 'completed' 'failure' 7))
Assert-Coord 'N25j a green run of a pull request does not hide the failure on main' ($r.Last.Contains('CI failing on main: tests')) $r.Last
$r = Invoke-SnapCi @(, (New-Run 1 'tests' 'completed' 'failure' 7 'pull_request_review'))
Assert-Coord 'N25k a failed run of a pull request is no failure on main' (-not $r.Last.Contains('CI') -and $r.Out -match '\(no runs found\)') $r.Out

Write-Host "(N26) a fetch refspec that leaves the base out"
$fx4 = New-CoordFixture $root 'fx4'
$nar = New-CoordBranch $fx4 'nar' -Write @{ 'docs/n.md' = "n`n" }
Invoke-HookTestGit $fx4.Launch @('config', 'remote.origin.fetch', '+refs/heads/nar:refs/remotes/origin/nar')
$null = Merge-CoordIntoMain $fx4 $nar
$newMain = Get-CoordRemoteRef $fx4 'refs/heads/main'
Assert-Coord 'N26 the fixture left origin/main old before the run' ((Get-CoordGitOut $fx4.Launch @('rev-parse', 'refs/remotes/origin/main')) -cne $newMain)
$r = Invoke-Snap -Cwd $fx4.Launch -Rules $quiet
Assert-Has 'N26 the head printed is the one on origin' $r ('(?m)^-- origin/main\s*\r?\n' + $newMain.Substring(0, 7))
Invoke-HookTestGit $fx4.Launch @('update-ref', 'refs/remotes/origin/main', "$newMain~1")
Invoke-HookTestGit $fx4.Launch @('remote', 'set-head', 'origin', 'main')
$rh = Invoke-Snap -Cwd $fx4.Launch -Rules $quiet -Extra '-Base origin/HEAD'
Assert-Has 'N26 -Base origin/HEAD: the branch it names is fetched' $rh ('(?m)^-- origin/HEAD\s*\r?\n' + $newMain.Substring(0, 7))
Assert-Coord 'N26 nothing to flag' ($r.Last.EndsWith('attention: none')) $r.Last
Invoke-HookTestGit $fx4.Origin @('update-ref', '-d', 'refs/heads/main')
$r = Invoke-Snap -Cwd $fx4.Launch -Rules $quiet
Assert-Has 'N26 a base that could not be fetched is said to be old' $r '(?m)^-- fetch of origin/main: FAILED'
Assert-Coord 'N26 and is named in attention' ($r.Last.Contains('fetch of origin/main failed')) $r.Last

Write-Host "(F5) git below 2.38 is refused at the start"
$gitOldDir = Join-Path $root 'gitstub-floor-old'
[void][IO.Directory]::CreateDirectory($gitOldDir)
[System.IO.File]::WriteAllText((Join-Path $gitOldDir 'git.cmd'), "@echo off`r`necho git version 2.37.9.windows.1`r`nexit /b 0`r`n", [System.Text.Encoding]::ASCII)
$gitOldEnv = @{ PATH = $gitOldDir + [System.IO.Path]::PathSeparator + $env:PATH }
$x = Invoke-CoordScript -Name 'repo-snapshot.ps1' -Cwd $root -ScriptArgs '' -ExtraEnv $gitOldEnv -ScriptPath $ScriptPath
$xOut = ([string]$x.Out).Trim()
Assert-Coord 'F5 repo-snapshot: a git that answers 2.37.9 is refused with exit 2, one line starting "REPO-SNAPSHOT: NOT RUN - " that names git 2.37.9 and the 2.38 floor' ($x.Code -eq 2 -and $xOut.StartsWith('REPO-SNAPSHOT: NOT RUN - ', [System.StringComparison]::Ordinal) -and $xOut -notmatch '[\r\n]' -and $xOut.Contains('git 2.37.9 ') -and $xOut.Contains('2.38')) "code=$($x.Code) out=$($x.Out) err=$($x.Err)"

Write-Host "(N27) names that differ only by an invisible character"
$zwj = [string][char]0x200D
$fx7 = New-CoordFixture $root 'fx7'
$tip7 = Get-CoordGitOut $fx7.Launch @('rev-parse', 'HEAD')
$likeNames = @('done', "done$zwj", "main$zwj")
foreach ($b in $likeNames) { Invoke-HookTestGit $fx7.Launch @('branch', $b) }
Invoke-HookTestGit $fx7.Work @('push', '--quiet', 'origin', "refs/remotes/origin/main:refs/heads/tail$([char]0x2028)")
$led7 = Join-Path $root 'like7.md'
Set-SnapLedger $led7 @("| T1 | $($fx7.Launch) | s1 | c1 | row | docs/** | | MERGED |")
$n = 50
$merged7 = @(foreach ($b in $likeNames) { $n++; [ordered]@{ number = $n; headRefName = $b; headRefOid = $tip7 } })
$rules7 = @((New-CoordRule '^pr list .*--state merged' (ConvertTo-J $merged7)), (New-CoordRule '^pr list .*--state open' (ConvertTo-J @((New-ListItem 42 "row$zwj" $tip7 $green)))), (New-CoordRule '^pr list' '[]'), (New-CoordRule '^run list' '[]'))
$r = Invoke-Snap -Cwd $fx7.Launch -Rules $rules7 -Extra "-Ledger `"$led7`""
Assert-Coord 'N27 both stale branches reach attention' ($r.Last -match 'stale merged branch done(,|$)' -and $r.Last.Contains('stale merged branch done<U+200D>')) $r.Last
Assert-Coord 'N27 a branch that looks like main is not taken for main' ($r.Last.Contains('stale merged branch main<U+200D>')) $r.Last
Assert-Has 'N27 a pull request whose branch looks like a row''s is not that row' $r '(?m)^\s+#42 row<U\+200D> .*\[not in ledger\]\s*$'
Assert-Has 'N27 white space at the end of a branch name is shown' $r '(?m)^   origin/tail<U\+2028>\s*$'
Invoke-HookTestGit $fx7.Launch @('checkout', '--quiet', '-b', ([char]0xFEFF + 'main'))
$r = Invoke-Snap -Cwd $fx7.Launch -Rules $rules7
Assert-Has 'N27 a byte order mark at the start of the checked-out branch is shown' $r '(?m)^-- local: branch=<U\+FEFF>main dirty='
Assert-Has 'N27 the counts git prints with a tab are unchanged' $r '(?m)^-- local: .* \(behind/ahead origin/main: \d+\t\d+\)\s*$'

$bs7 = New-CoordOddNameCommit $fx7 'bs7' 'docs\sub' 'evil.md'
$row7 = New-CoordBranch $fx7 'row' -Write @{ 'docs/r.md' = "r`n" }
Invoke-HookTestGit $fx7.Launch @('checkout', '--quiet', 'main')
Set-SnapLedger $led7 @("| T4 | $($fx7.Launch) | s1 | c1 | ro`"w | docs/** | | live |", "| T5 | $($fx7.Launch) | s1 | c1 | bs7 | docs/** | | live |")
$r = Invoke-Snap -Cwd $fx7.Launch -Rules $rules7 -Extra "-Ledger `"$led7`""
Assert-Coord 'N27 a ledger branch with a double quote is said to be unchecked' ($r.Last.Contains('T4 branch not checked') -and -not $r.Out.Contains($row7.Substring(0, 12))) $r.Out
Assert-Has 'N27 a file name with a backslash is out of scope' $r '(?ms)\[T5\] bs7.*?files: 1 changed, 1 out of scope: docs\\sub/evil\.md'
Set-SnapLedger $led7 @("| T6 | $($fx7.Launch) | s1 | c1 | ro`"w | docs/** | | MERGED |")
$r = Invoke-Snap -Cwd $fx7.Launch -Rules $rules7 -Extra "-Ledger `"$led7`""
Assert-Coord 'N27 a finished row with such a branch is no attention item' (-not $r.Last.Contains('T6')) $r.Last
$r = Invoke-Snap -Cwd $fx7.Launch -Rules $rules7 -Extra '-Base "origin/ma\"in"'
Assert-Coord 'N27 a -Base with a double quote is refused before any section' ($r.Code -eq 2 -and $r.Last.StartsWith('REPO-SNAPSHOT: NOT RUN - ') -and $r.Last.Contains('origin/ma"in') -and -not $r.Out.Contains('-- origin/')) "exit=$($r.Code) $($r.Out)"
$fx9 = New-CoordFixture $root 'fx9'
$dev9 = "dev$([char]0xA0)"
Invoke-HookTestGit $fx9.Work @('push', '--quiet', 'origin', "refs/remotes/origin/main:refs/heads/$dev9", 'refs/remotes/origin/main:refs/heads/dev')
Invoke-HookTestGit $fx9.Launch @('fetch', '--quiet', 'origin')
Invoke-HookTestGit $fx9.Launch @('symbolic-ref', 'refs/remotes/origin/HEAD', "refs/remotes/origin/$dev9")
Invoke-HookTestGit $fx9.Launch @('config', 'remote.origin.fetch', '+refs/heads/dev:refs/remotes/origin/dev')
$new9 = New-CoordBranch $fx9 'later' -Write @{ 'docs/l.md' = "l`n" }
Invoke-HookTestGit $fx9.Work @('push', '--quiet', 'origin', "${new9}:refs/heads/$dev9")
$r = Invoke-Snap -Cwd $fx9.Launch -Rules $quiet -Extra '-Base origin/HEAD'
Assert-Has 'N27 -Base origin/HEAD is up to date' $r ('(?m)^-- origin/HEAD\s*\r?\n' + $new9.Substring(0, 7))
$fx8 = New-CoordFixture $root 'fx8'
$tip8 = Get-CoordGitOut $fx8.Launch @('rev-parse', 'HEAD')
Invoke-HookTestGit $fx8.Launch @('checkout', '--quiet', '-b', ([char]0xFEFF + 'x'))
Invoke-HookTestGit $fx8.Launch @('branch', '--quiet', '-D', 'main')
$r = Invoke-Snap -Cwd $fx8.Launch -Rules @((New-CoordRule '^pr list .*--state merged' (ConvertTo-J @([ordered]@{ number = 60; headRefName = 'x'; headRefOid = $tip8 }))), (New-CoordRule '^pr list' '[]'), (New-CoordRule '^run list' '[]'))
Assert-Coord 'N27 the first local branch keeps the byte order mark at its start' (-not $r.Last.Contains('stale merged branch')) $r.Last

Write-Host "(N28) a tag of the same name, and head in a branch name"
$fx10 = New-CoordFixture $root 'fx10'
$tip10 = Get-CoordGitOut $fx10.Launch @('rev-parse', 'HEAD')
Invoke-HookTestGit $fx10.Launch @('branch', 'tagged')
Invoke-HookTestGit $fx10.Launch @('tag', 'tagged')
foreach ($b in 'fix-header', 'HEADER') { Invoke-HookTestGit $fx10.Work @('push', '--quiet', 'origin', "refs/remotes/origin/main:refs/heads/$b") }
Invoke-HookTestGit $fx10.Launch @('symbolic-ref', 'refs/remotes/origin/HEAD', 'refs/remotes/origin/main')
$r = Invoke-Snap -Cwd $fx10.Launch -Rules @((New-CoordRule '^pr list .*--state merged' (ConvertTo-J @([ordered]@{ number = 61; headRefName = 'tagged'; headRefOid = $tip10 }))), (New-CoordRule '^pr list' '[]'), (New-CoordRule '^run list' '[]'))
Assert-Coord 'N28 a stale branch that shares its name with a tag is listed' ($r.Last -match 'stale merged branch tagged(,|$)') $r.Last
Assert-Has 'N28 a remote branch with head in its name is listed' $r '(?m)^   origin/fix-header\s*$'
Assert-Has 'N28 also in capitals' $r '(?m)^   origin/HEADER\s*$'
Assert-HasNot 'N28 control: the origin/HEAD pointer is left out' $r '(?m)^   origin/HEAD\b'

Write-Host "(N29) a Tracks table that can be read only in part"
$led8 = Join-Path $root 'split8.md'
$rows8 = @("| T6 | $($fx7.Launch) | s1 | c1 | bs7 | docs/** | | live |", "| T7 | $($fx7.Launch) | s1 | c1 | row | docs/** | | live |")
Set-SnapLedger $led8 @($rows8[0], '', $rows8[1])
$r = Invoke-Snap -Cwd $fx7.Launch -Rules $rules7 -Extra "-Ledger `"$led8`""
Assert-Has 'N29 the reason is printed' $r '(?m)^   ledger unreadable: .*is split, or stands below'
Assert-Coord 'N29 the last line asks for attention' ($r.Last.Contains('ledger unreadable')) $r.Last
Assert-HasNot 'N29 no row of it is used' $r '\[T[67]\]'
Set-SnapLedger $led8 ($rows8 + '')
$r = Invoke-Snap -Cwd $fx7.Launch -Rules $rules7 -Extra "-Ledger `"$led8`""
Assert-Has 'N29 control: the whole table is read' $r '\[T6\]'
Assert-Coord 'N29 control: no word of an unreadable ledger' (-not $r.Out.Contains('ledger unreadable')) $r.Out

Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue
Write-Host ""
Write-Host "Passed: $script:coordPass  Failed: $script:coordFail"
if ($script:coordFail -gt 0) { exit 1 }
exit 0
