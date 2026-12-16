# Tests for scripts/coord-get.ps1 (a read-only filter over one ledger).
# Ported from the private coordinate toolkit (coord-get.test.ps1), 2026-12-16.
#
#   G1  whole-token matching for each id shape: F9, Q12, #25, a track name, a local_ id; a name that is a prefix of
#       another is not matched by it
#   G2  a dated and a plain finding of one number are both printed, as written
#   G3  Tracks rows: labelled cells, Repo first, Scope cut to 3 globs and a count (-Full keeps it); two repos under
#       one track name are both printed; the header and separator rows are never matches
#   G4  matches are grouped by section, each with its L<n>, and the last line counts source lines
#   G5  nothing found: exit 1
#   G6  the 4,000 character cap: stops before the line that would pass it, says how many more; -Full prints all;
#       a single match longer than the cap is printed whole
#       -Newest keeps the last matches instead, in file order
#   G7  -Since: timed lines at or after it (the minute included), untimed lines always
#   G8  -Section: the whole section, over 4,000 characters, uncapped; an unknown section is exit 2
#   G9  -Ledger from a second checkout; without -Ledger, today's ledger from the main checkout, and a linked
#       worktree is refused
#   G10 unreadable: no file, not UTF-8, bad arguments -> one "COORD-GET: ..." line, exit 2
#   G11 read-only: the ledger bytes and the folder listing are unchanged
#   G12 comment blocks are not searched: the shipped ledger template's examples; an unclosed one is
#
# Run:  powershell -NoProfile -ExecutionPolicy Bypass -File tests\scripts\coord-get.test.ps1 [-ScriptPath <mutant copy>]
#       (a mutant copy needs coord-common.ps1 next to it: it dot-sources it)
# Exit: 0 = all passed, 1 = a case failed.
param([string]$ScriptPath = '')

$testsDir = Split-Path -Parent $PSScriptRoot
$fixturesDir = Join-Path $testsDir 'fixtures'
try { . (Join-Path $fixturesDir 'hook-test-fixture.ps1') } catch { Write-Error "could not load hook-test-fixture.ps1: $_"; exit 1 }
Clear-HookRunnerGitEnv
. (Join-Path $fixturesDir 'coord-test-fixture.ps1')
. (Join-Path $coordScriptsDir 'coord-common.ps1')
$ErrorActionPreference = 'Stop'

$root = Join-Path ([System.IO.Path]::GetTempPath()) ('coord-get-test-' + [Guid]::NewGuid().ToString('N').Substring(0, 8))
[void][IO.Directory]::CreateDirectory($root)
$script:caseN = 0

function New-Ledger {
    param([string[]]$Rows = @(), [string[]]$Slots = @(), [string[]]$Owed = @(), [string[]]$Findings = @(), [string[]]$Log = @())
    $script:caseN++
    $dir = Join-Path $root "c$script:caseN"
    $t = @('# Coordination ledger - 2026-12-12', '', 'Coordinator: session `local_coordinator-1`', '',
        '## Tracks', '', '| Track | Repo | Session | Model | Cwd | Branch | Scope | PR | Status |', '|---|---|---|---|---|---|---|---|---|')
    $t += $Rows
    $t += @('', '## Merge slots', '') + $Slots + @('', '## Owed checks', '') + $Owed + @('', '## Findings', '') + $Findings + @('', '## Log', '') + $Log
    $p = Join-Path $dir '2026-12-12.md'
    Set-CoordTextFile $p (($t -join "`n") + "`n")
    return [pscustomobject]@{ Dir = $dir; Path = $p; Lines = $t }
}
function Invoke-Get {
    param($L, [string]$ScriptArgs, [string]$Cwd = '')
    if (-not $Cwd) { $Cwd = $L.Dir }
    $a = if ($L) { "-Ledger `"$($L.Path)`" $ScriptArgs" } else { $ScriptArgs }
    $r = Invoke-CoordScript -Name 'coord-get.ps1' -Cwd $Cwd -ScriptArgs $a -ScriptPath $ScriptPath
    $r | Add-Member -NotePropertyName Lines -NotePropertyValue @($r.Out -split "`r?`n" | Where-Object { $_.Trim() }) -Force
    return $r
}
# The L<n> numbers of the printed matches, in order.
function Get-Ns($R) { @($R.Lines | ForEach-Object { if ($_ -cmatch '^L(\d+) ') { [int]$Matches[1] } }) }
# The ledger line number (1-based) of the first line holding $Text.
function Get-LineNo($L, [string]$Text) {
    for ($i = 0; $i -lt $L.Lines.Count; $i++) { if ($L.Lines[$i].Contains($Text)) { return $i + 1 } }
    throw "fixture: no line holds $Text"
}

try {
    Write-Host 'G1-G5 matching'
    $l = New-Ledger -Rows @(
        '| Q180 | C:\repos\a | local_abcd-ef01 | Opus | C:\w\a | claude/q180 | a/**, b/**, c/**, d/**, e/** | #25 | RUNNING |',
        '| Q180R | C:\repos\a | local_1111 | Opus | C:\w\r | claude/q180r | x/** | #251 | RUNNING |',
        '| Q180 | C:\repos\b | local_2222 | Opus | C:\w\b | claude/q180-b | y/** | owner/repo#25 | DONE |'
    ) -Findings @(
        '13:00 F9 from Q180: plain nine',
        '13:01 F9 (2026-10-28) from Q180R: dated nine',
        '13:02 F90 from Q180R: ninety',
        '13:03 F9b from Q180R: nine b',
        '13:04 F9-a from Q180R: nine dash',
        '13:05 pre-F9 from Q180R: pre'
    ) -Log @('14:00 Q12 queued', '14:01 Q120 queued', '14:02 session local_1111 told', '14:03 local_11119 other')

    $r = Invoke-Get $l '-Id F9'
    Assert-Coord 'G1/G2 F9 matches the plain and the dated finding only' ($r.Code -eq 0 -and (@(Get-Ns $r) -join ',') -eq ((Get-LineNo $l 'plain nine'), (Get-LineNo $l 'dated nine') -join ',')) $r.Out
    Assert-Coord 'G2 the date tag is printed as written' ($r.Out -match 'F9 \(2026-10-28\) from Q180R: dated nine') $r.Out
    Assert-Coord 'G4 grouped by section, counting source lines on the last line' ($r.Lines[0] -ceq '## Findings' -and $r.Last -ceq 'COORD-GET F9: 2 matches') $r.Out

    $r = Invoke-Get $l '-Id Q12'
    Assert-Coord 'G1 Q12 not Q120' ($r.Code -eq 0 -and (@(Get-Ns $r) -join ',') -eq "$(Get-LineNo $l 'Q12 queued')") $r.Out
    $r = Invoke-Get $l '-Id #25'
    $want = (Get-LineNo $l 'claude/q180 '), (Get-LineNo $l 'owner/repo#25') -join ','
    Assert-Coord 'G1 #25 not #251, and matches owner/repo#25' ($r.Code -eq 0 -and (@(Get-Ns $r) -join ',') -eq $want) $r.Out
    $r = Invoke-Get $l '-Id local_1111'
    $want = (Get-LineNo $l 'claude/q180r'), (Get-LineNo $l 'local_1111 told') -join ','
    Assert-Coord 'G1 a local_ id, not a longer one' ($r.Code -eq 0 -and (@(Get-Ns $r) -join ',') -eq $want) $r.Out
    $r = Invoke-Get $l '-Id local_abcd'
    Assert-Coord 'G1 a uuid cut at a dash is not a whole token' ($r.Code -eq 1) $r.Out

    $r = Invoke-Get $l '-Id Q180'
    $rows = @($r.Lines | Where-Object { $_ -cmatch '^L\d+ Repo: ' })
    Assert-Coord 'G3 both repos under Q180 printed, Q180R not' ($rows.Count -eq 2 -and ($rows -join ' ') -notmatch 'Q180R') $r.Out
    Assert-Coord 'G3 Repo first, cells labelled, Scope cut to 3 globs and a count' ($rows[0] -cmatch '^L\d+ Repo: C:\\repos\\a \| Track: Q180 \| ' -and $rows[0] -match 'Scope: a/\*\*, b/\*\*, c/\*\*, \+2 more globs \| PR: #25') $r.Out
    $r = Invoke-Get $l '-Id Q180 -Full'
    Assert-Coord 'G3 -Full keeps the whole Scope' ($r.Out -match 'Scope: a/\*\*, b/\*\*, c/\*\*, d/\*\*, e/\*\*') $r.Out
    $r = Invoke-Get $l '-Id PR'
    Assert-Coord 'G3 the header row is not a match' ($r.Code -eq 1) $r.Out

    $r = Invoke-Get $l '-Id F77'
    Assert-Coord 'G5 nothing found: exit 1' ($r.Code -eq 1 -and $r.Lines.Count -eq 1 -and $r.Last -ceq 'COORD-GET F77: nothing found') $r.Out

    Write-Host 'G12 comment blocks'
    $tpl = Join-Path $coordTemplatesDir 'ledger-template.md'
    foreach ($id in 'F3', 'F4', 'F5', 'T2', 'T3', '#12') {
        $r = Invoke-Get $null "-Ledger `"$tpl`" -Id $id" $root
        Assert-Coord "G12 $id in the template's comment examples is not a match" ($r.Code -eq 1) $r.Out
    }
    $m = New-Ledger -Findings @('<!-- F8 one line -->', '<!-- F8 opens', '     F8 closes -->', '09:00 F8 real <!-- note', '<!-- F8 never closed')
    $r = Invoke-Get $m '-Id F8'
    $want = (Get-LineNo $m 'F8 real'), (Get-LineNo $m 'never closed') -join ','
    Assert-Coord 'G12 only closed blocks are skipped; a mid-line or unclosed one is searched' ($r.Code -eq 0 -and (@(Get-Ns $r) -join ',') -eq $want) $r.Out

    $m = New-Ledger -Findings @('<!-- old --> 09:00 F8 after a comment', 'F8 prose', '<!-- x -->', '<!-- old --> 09:00 F8 two <!-- note -->', '<!-- a', 'b --> F8 close <!-- c -->', '- [ ] F8 owed', '<!-- a note never closed', '09:01 F8 stamped, ends -->', '<!-- another', '- [ ] F8 box -->', '<!-- last opener') -Log @('F8 plain -->')
    $r = Invoke-Get $m '-Id F8'
    $want = (@('after a comment', 'F8 prose', 'F8 two', 'F8 close', 'F8 owed', 'stamped, ends', 'F8 box', 'F8 plain') | ForEach-Object { Get-LineNo $m $_ }) -join ','
    Assert-Coord 'G12 an opener that goes on, or runs into an entry or a heading, hides nothing' ($r.Code -eq 0 -and (@(Get-Ns $r) -join ',') -eq $want) $r.Out

    Write-Host 'G6 cap'
    $many = 1..80 | ForEach-Object { "10:$('{0:d2}' -f ($_ % 60)) F5 line $_ " + ('x' * 100) }
    $c = New-Ledger -Findings $many
    $r = Invoke-Get $c '-Id F5'
    $shown = @(Get-Ns $r).Count
    $body = ($r.Lines[0..($r.Lines.Count - 3)] -join "`n") + "`n"
    Assert-Coord 'G6 cut before the line that would pass 4,000 characters' ($r.Code -eq 0 -and $shown -gt 0 -and $shown -lt 80 -and $body.Length -le 4000 -and $body.Length -gt 3800) "shown=$shown chars=$($body.Length)"
    Assert-Coord 'G6 says how many more, then the total' ($r.Lines[$r.Lines.Count - 2] -ceq "+$(80 - $shown) more matches (-Full)" -and $r.Last -ceq 'COORD-GET F5: 80 matches') $r.Out
    $r = Invoke-Get $c '-Id F5 -Full'
    Assert-Coord 'G6 -Full prints all 80' (@(Get-Ns $r).Count -eq 80 -and $r.Out -notmatch 'more matches') "n=$(@(Get-Ns $r).Count)"
    $r = Invoke-Get $c '-Id F5 -Newest'
    $ns = @(Get-Ns $r)
    $last = Get-LineNo $c 'F5 line 80 '
    Assert-Coord 'G6 -Newest keeps the last matches, in file order, and says the rest are older' ($r.Code -eq 0 -and $ns[$ns.Count - 1] -eq $last -and $ns[0] -eq $last - $ns.Count + 1 -and $ns.Count -lt 80 -and $r.Lines[$r.Lines.Count - 2] -ceq "+$(80 - $ns.Count) more older matches (-Full)") $r.Out
    $u = New-Ledger -Findings @((1..30 | ForEach-Object { "10:00 F7 short $_" }) + (1..60 | ForEach-Object { "11:00 F7 long $_ " + ('w' * 200) }))
    $r = Invoke-Get $u '-Id F7 -Newest'
    $body = ($r.Lines[0..($r.Lines.Count - 3)] -join "`n") + "`n"
    Assert-Coord 'G6 -Newest measures the cap from the last match, not the first' ($r.Code -eq 0 -and $r.Out -match 'F7 long 60 ' -and $r.Out -notmatch 'F7 short ' -and $body.Length -le 4000 -and $body.Length -gt 3700) "chars=$($body.Length)"
    $long = '10:00 F6 ' + ('y' * 5000)
    $g = New-Ledger -Findings @($long, '10:01 F6 second')
    $r = Invoke-Get $g '-Id F6'
    Assert-Coord 'G6 a first match over the cap is printed whole, the next is counted' (@(Get-Ns $r).Count -eq 1 -and $r.Out.Contains($long) -and $r.Out -match '\+1 more matches') $r.Out

    Write-Host 'G7 -Since'
    $s = New-Ledger -Findings @('13:59 F9 from a: early', '14:00 F9 outcome: done') -Owed @('- [ ] F9: fix owed by a')
    $r = Invoke-Get $s '-Id F9 -Since 14:00'
    $want = (Get-LineNo $s 'fix owed'), (Get-LineNo $s 'outcome: done') -join ','
    Assert-Coord 'G7 the outcome and the Owed check, 2 matches' ($r.Code -eq 0 -and (@(Get-Ns $r) -join ',') -eq $want -and $r.Last -ceq 'COORD-GET F9: 2 matches') $r.Out

    Write-Host 'G8 -Section'
    $b = New-Ledger -Log (1..90 | ForEach-Object { "09:00 entry $_ " + ('z' * 60) })
    $r = Invoke-Get $b '-Section Log'
    Assert-Coord 'G8 the whole section, uncapped' ($r.Code -eq 0 -and $r.Out.Length -gt 4000 -and $r.Out -match 'entry 90 ' -and $r.Lines[0] -cmatch '^L\d+ ## Log$' -and $r.Last -ceq 'COORD-GET ## Log: 91 lines') "len=$($r.Out.Length) last=$($r.Last)"
    $f = New-Ledger -Findings @('09:00 F1 a', '', '09:01 F2 b', '')
    $r = Invoke-Get $f '-Section Findings'
    $from = Get-LineNo $f '## Findings'
    $to = (Get-LineNo $f '## Log') - 1
    Assert-Coord 'G8 every line of the section, the blank ones too, with its own number' ($r.Code -eq 0 -and (@(Get-Ns $r) -join ',') -eq (@($from..$to) -join ',') -and $r.Last -ceq "COORD-GET ## Findings: $($to - $from) lines") $r.Out
    $r = Invoke-Get $b '-Section Nope'
    Assert-Coord 'G8 an unknown section: exit 2' ($r.Code -eq 2 -and $r.Last -cmatch '^COORD-GET: could not read ') $r.Out

    Write-Host 'G9 which ledger'
    $first = New-CoordCanonRepo $root 'first' -Commit
    $second = New-CoordCanonRepo $root 'second' -Commit
    $today = Get-CoordToday
    $canon = New-CoordCanonLedger $first $today "# Coordination ledger - $today`n`n## Log`n`n09:00 F1 here`n"
    $r = Invoke-Get $null "-Ledger `"$canon`" -Id F1" $second
    Assert-Coord 'G9 an explicit -Ledger read from a second checkout' ($r.Code -eq 0 -and $r.Out -match 'F1 here') $r.Out
    $r = Invoke-Get $null '-Id F1' $first
    Assert-Coord 'G9 without -Ledger: today''s ledger of the main checkout' ($r.Code -eq 0 -and $r.Out -match 'F1 here') $r.Out
    $wt = Join-Path $root 'first-wt'
    Invoke-HookTestGit $first @('worktree', 'add', '--quiet', '-b', 'side', $wt)
    $r = Invoke-Get $null '-Id F1' $wt
    Assert-Coord 'G9 without -Ledger from a linked worktree: exit 2' ($r.Code -eq 2 -and $r.Last -cmatch '^COORD-GET: could not read ') $r.Out

    Write-Host 'G10 unreadable and bad arguments'
    $gone = [pscustomobject]@{ Dir = $root; Path = (Join-Path $root 'absent.md') }
    $r = Invoke-Get $gone '-Id F1'
    Assert-Coord 'G10 no ledger file' ($r.Code -eq 2 -and $r.Lines.Count -eq 1 -and $r.Last -cmatch '^COORD-GET: could not read .*absent\.md - ') $r.Out
    $bad = Join-Path $root 'bad.md'
    [IO.File]::WriteAllBytes($bad, [byte[]](0x23, 0x20, 0xFF, 0xFE, 0x41))
    $r = Invoke-Get ([pscustomobject]@{ Dir = $root; Path = $bad }) '-Id F1'
    Assert-Coord 'G10 not UTF-8' ($r.Code -eq 2 -and $r.Last -match 'not valid UTF-8') $r.Out
    foreach ($case in @(@('no -Id or -Section', ''), @('both', '-Id F9 -Section Log'), @('a bad -Since', '-Id F9 -Since 9:00'), @('-Since with -Section', '-Section Log -Since 09:00'), @('-Newest with -Section', '-Section Log -Newest'))) {
        $r = Invoke-Get $l $case[1]
        Assert-Coord "G10 $($case[0]): exit 2, one line" ($r.Code -eq 2 -and $r.Lines.Count -eq 1 -and $r.Last -cmatch '^COORD-GET: ') $r.Out
    }

    Write-Host 'G11 read-only'
    $before = Get-CoordFileHashOrAbsent $l.Path
    $listing = @(Get-ChildItem -LiteralPath $l.Dir -Force).Name -join ','
    $null = Invoke-Get $l '-Id F9'
    $null = Invoke-Get $l '-Section Findings'
    Assert-Coord 'G11 ledger bytes and folder listing unchanged' ((Get-CoordFileHashOrAbsent $l.Path) -eq $before -and (@(Get-ChildItem -LiteralPath $l.Dir -Force).Name -join ',') -eq $listing)
}
finally {
    Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue
}

Write-CoordUncheckedSummary
Write-Host ""
Write-Host "Passed: $script:coordPass  Failed: $script:coordFail"
if ($script:coordFail -gt 0) { exit 1 }
exit 0
