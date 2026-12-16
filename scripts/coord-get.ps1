# Ported from the private coordinate toolkit (coord-get.ps1), 2026-12-16.
#
# coord-get.ps1 - a read-only filter over ONE coordination ledger: every line that names one id, or one section.
#
# It prints lines and judges nothing: whether a finding or a slot is open is the status board's job
# (coord-status.ps1), so the two share no rule.
#
# -Id <token>: every ledger line holding the token as a WHOLE token (F9 matches "F9" and "F9 (2026-10-28)", not
#   "F90", "F9b" or "F9-a"; #25 not #251), grouped by section, each with its L<n>. A Tracks row is printed as
#   labelled cells, Repo first, Scope cut to its first 3 globs and a count unless -Full; rows of two repos under one
#   name are both printed. No line is cut inside: output stops before the line that would pass 4,000 characters
#   (one match is always printed whole: the first, or with -Newest the last) and says "+<k> more matches (-Full)".
#   A comment block ("<!--" at the start of a line, its first "-->" at the end of that line or of a later one) is
#   not searched: the ledger template's examples are not matches. -Section prints it. A "<!--" with a heading, a
#   timed line, a table row, a tick box or a "#<n>" slot before its "-->" is searched like any line.
# -Newest: the same cap keeps the LAST matches in the file instead of the first, still printed in file order, the
#   "+<k> more" line saying they are older ones. For an id with many lines where the latest state is what counts.
# -Since <HH:mm>: a line that starts with a time (Queue, Decisions, Findings, Log) is kept only at or after it, the
#   minute included; a line with no time (a Tracks row, a Merge slot, an Owed check) is always shown.
# -Section <name>: one section whole, no cap.
# History is not searched: that is a text search over .claude/handovers/archive/.
#
# Without -Ledger: today's ledger, from the repo's MAIN checkout only (from a linked worktree or another repo pass
# -Ledger).
# Last line: "COORD-GET <token>: <n> matches" (source lines), exit 0; "COORD-GET <token>: nothing found", exit 1;
# with -Section, "COORD-GET ## <name>: <n> lines", exit 0;
# "COORD-GET: could not read <file> - <reason>", exit 2; a bad argument prints "COORD-GET: <reason>", exit 2.
# No lock, writes nothing; the file is read once.
# Usage, from the PowerShell tool, in process:
#   & "<plugin root>/scripts/coord-get.ps1" (-Id <token> [-Since <HH:mm>] [-Newest] [-Full] | -Section <name>) [-Ledger <path>]
# From the Bash tool (Git Bash), the script path goes through cygpath -w and a -Ledger is written in Windows form (C:/...):
#   MSYS_NO_PATHCONV=1 powershell.exe -ExecutionPolicy Bypass -File "$(cygpath -w "<plugin root>/scripts/coord-get.ps1")" ...

param(
    [string]$Id = '',
    [string]$Ledger = '',
    [string]$Since = '',
    [switch]$Full,
    [string]$Section = '',
    [switch]$Newest
)

$ErrorActionPreference = 'Continue'
. (Join-Path $PSScriptRoot 'coord-common.ps1')
Initialize-CoordConsole
$cap = 4000

function Exit-Unreadable([string]$File, [string]$Reason) {
    Write-Output "COORD-GET: could not read $File - $Reason"
    exit 2
}
function Exit-Usage([string]$Reason) {
    Write-Output "COORD-GET: $Reason"
    exit 2
}

$Id = $Id.Trim()
if ([bool]$Id -eq [bool]$Section) { Exit-Usage 'pass exactly one of -Id <token> or -Section <name>' }
if ($Id -match '[\r\n]') { Exit-Usage '-Id must be one token' }
if ($Since -and $Since -notmatch '^([01]\d|2[0-3]):[0-5]\d\z') { Exit-Usage "-Since '$Since' is not HH:mm" }
if (($Since -or $Newest) -and $Section) { Exit-Usage '-Since and -Newest go with -Id, not -Section' }

$arg = Resolve-CoordLedgerArg $Ledger
if (-not $arg.Ok) { Exit-Unreadable $(if ($Ledger) { $Ledger } else { "today's ledger" }) $arg.Error }
$path = $arg.Ledger
if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { Exit-Unreadable $path 'no ledger there' }
$file = Read-CoordLedgerFile $path
if (-not $file.Ok) { Exit-Unreadable $path $file.Error }
$lines = $file.Lines

if ($Section) {
    $s = Find-CoordSectionEnd $lines $Section $path
    if (-not $s.Ok) { Exit-Unreadable $path $s.Error }
    # the whole section, blank lines before the next heading included (the empty item after a final newline is not a line)
    $end = $s.End
    if ($end -eq $lines.Count -and $end -gt 0 -and $lines[$end - 1] -eq '') { $end-- }
    for ($k = $s.Header; $k -lt $end; $k++) { Write-Output ('L' + ($k + 1) + ' ' + $lines[$k]) }
    Write-Output "COORD-GET ## ${Section}: $($end - $s.Header - 1) lines"
    exit 0
}

# A boundary is asked only next to a word character of the token, so "#25" still matches "owner/repo#25".
$pattern = [regex]::Escape($Id)
if ($Id -match '^\w') { $pattern = '(?<!\w)(?<!\w-)' + $pattern }
if ($Id -match '\w\z') { $pattern = $pattern + '(?!\w)(?!-\w)' }
$rx = New-Object System.Text.RegularExpressions.Regex($pattern, [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)

function Format-Row([string[]]$Head, [string[]]$Cells) {
    $order = @(0..($Head.Length - 1))
    $repo = [array]::IndexOf($Head, 'Repo')
    if ($repo -gt 0) { $order = @($repo) + @($order | Where-Object { $_ -ne $repo }) }
    $parts = foreach ($i in $order) {
        $value = $Cells[$i]
        if (-not $Full -and $Head[$i] -eq 'Scope') {
            $globs = Split-CoordScope $value  # it returns the array itself; @() would wrap it into one item
            if ($globs.Count -gt 3) { $value = (@($globs[0..2]) -join ', ') + ", +$($globs.Count - 3) more globs" }
        }
        "$($Head[$i]): $value"
    }
    return ($parts -join ' | ')
}

$matched = New-Object System.Collections.Generic.List[object]
$name = '(top)'
$head = $null
# a heading, a timed line, a table row, a tick box, a merge slot
$entry = '^(##\s|\s*(?:[-*]\s+)?\d{2}:\d{2}|\s*\||\s*[-*]\s+\[|\s*(?:\d+\.\s+)?#\d)'
for ($k = 0; $k -lt $lines.Count; $k++) {
    $line = [string]$lines[$k]
    if ($line -match '^\s*<!--') {
        # Skip to the line that closes the block. The search gives up at a heading or at a line shaped like a
        # ledger entry, and on a line that closes its comment and goes on: then nothing is skipped.
        $c = $k
        if (-not $line.Contains('-->')) {
            do { $c++ } while ($c -lt $lines.Count -and -not $lines[$c].Contains('-->') -and $lines[$c] -notmatch $entry)
        }
        if ($c -lt $lines.Count -and $lines[$c] -match '^(?:(?!-->).)*-->\s*$' -and ($c -eq $k -or $lines[$c] -notmatch $entry)) { $k = $c; continue }
    }
    if ($line -match '^##\s+(.+?)\s*$') { $name = $Matches[1]; $head = $null; continue }
    $isRow = $false
    if ($name -eq 'Tracks' -and $line.TrimStart().StartsWith('|')) {
        if ($null -eq $head) { $head = Split-CoordTableRow $line; continue }
        if ($line -match '^[\s|:-]+$' -and $line.Contains('-')) { continue }
        $isRow = $true
    }
    if (-not $rx.IsMatch($line)) { continue }
    if ($Since -and $line -match '^\s*(?:[-*]\s+)?(\d{2}:\d{2})(?!\d)' -and [string]::CompareOrdinal($Matches[1], $Since) -lt 0) { continue }
    $text = $line
    if ($isRow) {
        $cells = Split-CoordTableRow $line
        # a ragged row is printed as it stands: hiding it would hide the fault
        if ($cells.Length -eq $head.Length) { $text = Format-Row $head $cells }
    }
    $matched.Add([pscustomobject]@{ Section = $name; Text = ('L' + ($k + 1) + ' ' + $text) })
}

if ($matched.Count -eq 0) {
    Write-Output "COORD-GET ${Id}: nothing found"
    exit 1
}
# Which matches fit, counted from the first one (or, with -Newest, from the last), a section header counted once.
$used = 0
$shown = 0
$counted = @{}
for ($i = 0; $i -lt $matched.Count; $i++) {
    $m = $matched[$(if ($Newest) { $matched.Count - 1 - $i } else { $i })]
    $size = $m.Text.Length + 1
    if (-not $counted.ContainsKey($m.Section)) { $size += $m.Section.Length + 4 }
    if (-not $Full -and $shown -gt 0 -and $used + $size -gt $cap) { break }
    $counted[$m.Section] = $true
    $used += $size
    $shown++
}
$from = if ($Newest) { $matched.Count - $shown } else { 0 }
$group = $null
for ($i = $from; $i -lt $from + $shown; $i++) {
    $m = $matched[$i]
    if ($m.Section -ne $group) { Write-Output "## $($m.Section)"; $group = $m.Section }
    Write-Output $m.Text
}
if ($shown -lt $matched.Count) {
    Write-Output "+$($matched.Count - $shown) more $(if ($Newest) { 'older ' })matches (-Full)"
}
Write-Output "COORD-GET ${Id}: $($matched.Count) matches"
exit 0
