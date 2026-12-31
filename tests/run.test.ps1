# Tests for tests/run.ps1, the runner. A copy of the runner is started in a scratch
# folder that holds fake suites (each a few lines of output and an exit code), so
# nothing here runs the real suites.
#
#   R1 a suite passes only with exit 0 and a "Passed: <n>  Failed: 0" line, n > 0:
#      no summary, "Passed: 0", a non-zero exit with a clean summary, and exit 0
#      with "Failed: 1" each fail the suite, and the failure line names the suite
#   R2 UNCHECKED lines and the "Unchecked: <n>" line of a passing suite are
#      forwarded, and counted in the total line
#   R3 -Strict: a suite with an unchecked row fails; without it, the run is green
#   R4 the total line, and the exit code for a filter that matches nothing
#   R5 -Group / -List: the groups test.yml runs together cover every real suite
#      exactly once (none dropped, none twice), 'rest' is among them, and an
#      unknown group exits 1
#   R6 a suite still running after -TimeoutMinutes fails, whatever it printed, its
#      child processes are stopped, and the next suite runs (takes a minute)
#
# Run:  powershell -NoProfile -ExecutionPolicy Bypass -File tests\run.test.ps1
# Exit: 0 = all passed, 1 = a case failed.
param()

$testsDir = $PSScriptRoot
$fixturesDir = Join-Path $testsDir 'fixtures'
try { . (Join-Path $fixturesDir 'hook-test-fixture.ps1') } catch { Write-Error "could not load hook-test-fixture.ps1: $_"; exit 1 }
Clear-HookRunnerGitEnv
. (Join-Path $fixturesDir 'coord-test-fixture.ps1')
$ErrorActionPreference = 'Stop'

$root = Join-Path ([System.IO.Path]::GetTempPath()) ('run-test-' + [Guid]::NewGuid().ToString('N').Substring(0, 8))
[void][IO.Directory]::CreateDirectory($root)
Copy-Item -LiteralPath (Join-Path $testsDir 'run.ps1') -Destination (Join-Path $root 'run.ps1')
$fakes = [ordered]@{
    'a-pass.test.ps1'      = "Write-Host 'Passed: 3  Failed: 0'`nexit 0`n"
    'b-nosummary.test.ps1' = "Write-Host 'hello'`nexit 0`n"
    'c-zero.test.ps1'      = "Write-Host 'Passed: 0  Failed: 0'`nexit 0`n"
    'd-failed.test.ps1'    = "Write-Host '  FAIL: a case'`nWrite-Host 'Passed: 1  Failed: 1'`nexit 1`n"
    'e-exit1.test.ps1'     = "Write-Host 'Passed: 2  Failed: 0'`nexit 1`n"
    'f-unchecked.test.ps1' = "Write-Host '  UNCHECKED: row one (no tool)'`nWrite-Host 'Unchecked: 1 (see the UNCHECKED lines above)'`nWrite-Host 'Passed: 2  Failed: 0'`nexit 0`n"
    'g-failed-exit0.test.ps1' = "Write-Host 'Passed: 2  Failed: 1'`nexit 0`n"
}
foreach ($k in $fakes.Keys) { [System.IO.File]::WriteAllText((Join-Path $root $k), $fakes[$k], $coordUtf8) }

function Invoke-FakeRun([string]$RunArgs) {
    return Invoke-HookTestPowerShell -Script (Join-Path $root 'run.ps1') -StartDir $root -ScriptArgs $RunArgs -Seconds 300
}

Write-Host "(R1) a suite passes only with exit 0 and a Passed: n  Failed: 0 line, n > 0"
$all = Invoke-FakeRun ''
$o = [string]$all.Out
Assert-Coord 'R1 a suite with no summary line fails, and the failure names it and the missing line' ($o -cmatch 'FAILED SUITE b-nosummary\.test\.ps1: [^\r\n]*no summary line') "out=$o err=$($all.Err)"
Assert-Coord 'R1 a suite whose summary says Passed: 0 fails' ($o -cmatch 'FAILED SUITE c-zero\.test\.ps1: [^\r\n]*Passed: 0') $o
Assert-Coord 'R1 a suite with Failed: 1 fails, and its FAIL line is shown' ($o -cmatch 'FAILED SUITE d-failed\.test\.ps1: [^\r\n]*Failed: 1' -and $o -cmatch 'FAIL: a case') $o
Assert-Coord 'R1 a suite with a clean summary but exit code 1 fails' ($o -cmatch 'FAILED SUITE e-exit1\.test\.ps1: [^\r\n]*exit code is 1') $o
Assert-Coord 'R1 a suite with exit code 0 but Failed: 1 in its summary fails' ($o -cmatch 'FAILED SUITE g-failed-exit0\.test\.ps1: [^\r\n]*Failed: 1') $o
Assert-Coord 'R1 a suite with Passed: 3 Failed: 0 and exit 0 is not reported as failed' ($o -cnotmatch 'FAILED SUITE a-pass') $o

Write-Host "(R2) unchecked rows are forwarded and counted"
Assert-Coord 'R2 the UNCHECKED line and the Unchecked: n line of a passing suite are printed' ($o -cmatch 'UNCHECKED: row one \(no tool\)' -and $o -cmatch 'Unchecked: 1 ') $o
Assert-Coord 'R2 the passing suite with an unchecked row is not reported as failed (not -Strict)' ($o -cnotmatch 'FAILED SUITE f-unchecked') $o

Write-Host "(R4) the total line and the exit code"
Assert-Coord 'R4 the total counts 7 suites, 2 passed, 5 failed, 1 unchecked, and the run exits 1' ($o -cmatch '(?m)^RUN: 7 suites, 2 passed, 5 failed, 1 unchecked\s*$' -and $all.Code -eq 1) "code=$($all.Code) out=$o"
$one = Invoke-FakeRun '-Filter "a-pass*"'
Assert-Coord 'R4 a filter on the passing suite: RUN: 1 suites, 1 passed, 0 failed, 0 unchecked, exit 0' ($one.Code -eq 0 -and ([string]$one.Out) -cmatch '(?m)^RUN: 1 suites, 1 passed, 0 failed, 0 unchecked\s*$') "code=$($one.Code) out=$($one.Out)"
$none = Invoke-FakeRun '-Filter "no-such-suite*"'
Assert-Coord 'R4 a filter that matches nothing exits 1 with a zero total line' ($none.Code -eq 1 -and ([string]$none.Out) -cmatch '(?m)^RUN: 0 suites, 0 passed, 0 failed, 0 unchecked\s*$') "code=$($none.Code) out=$($none.Out)"

Write-Host "(R3) -Strict"
$un = Invoke-FakeRun '-Filter "f-unchecked*"'
Assert-Coord 'R3 without -Strict a suite with an unchecked row passes: exit 0, 1 unchecked in the total' ($un.Code -eq 0 -and ([string]$un.Out) -cmatch '(?m)^RUN: 1 suites, 1 passed, 0 failed, 1 unchecked\s*$') "code=$($un.Code) out=$($un.Out)"
$st = Invoke-FakeRun '-Filter "f-unchecked*" -Strict'
Assert-Coord 'R3 with -Strict that suite fails, naming the unchecked rows: exit 1' ($st.Code -eq 1 -and ([string]$st.Out) -cmatch 'FAILED SUITE f-unchecked\.test\.ps1: [^\r\n]*-Strict: 1 unchecked' -and ([string]$st.Out) -cmatch '(?m)^RUN: 1 suites, 0 passed, 1 failed, 1 unchecked\s*$') "code=$($st.Code) out=$($st.Out)"

Write-Host "(R5) -Group: the CI groups cover every real suite exactly once, and test.yml runs each group"
$realRun = Join-Path $testsDir 'run.ps1'
function Get-ListedSuite([string]$ListArgs) {
    $r = Invoke-HookTestPowerShell -Script $realRun -StartDir $testsDir -ScriptArgs ('-List ' + $ListArgs) -Seconds 120
    $names = @(([string]$r.Out -split "`r?`n") | Where-Object { $_.Trim() -and $_ -cnotmatch '^LIST: ' } | ForEach-Object { $_.Trim() })
    return [pscustomobject]@{ Code = $r.Code; Names = $names; Out = [string]$r.Out }
}
$everySuite = Get-ListedSuite ''
$yml = [System.IO.File]::ReadAllText((Join-Path (Split-Path -Parent $testsDir) '.github\workflows\test.yml'))
$matrixLine = [regex]::Match($yml, '(?m)^\s*group:\s*\[([^\]]*)\]\s*$')
$ymlGroups = if ($matrixLine.Success) { @($matrixLine.Groups[1].Value -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ }) } else { @() }
Assert-Coord 'R5 test.yml has a matrix group list' ($ymlGroups.Count -gt 0 -and $everySuite.Code -eq 0 -and $everySuite.Names.Count -gt 0) "groups=$($ymlGroups -join ',') out=$($everySuite.Out)"
$seen = New-Object System.Collections.Generic.List[string]
foreach ($g in $ymlGroups) {
    $l = Get-ListedSuite "-Group $g"
    Assert-Coord "R5 group '$g' lists at least one suite" ($l.Code -eq 0 -and $l.Names.Count -gt 0) $l.Out
    foreach ($n in $l.Names) { $seen.Add($n) }
}
$dups = @($seen | Group-Object | Where-Object { $_.Count -gt 1 } | ForEach-Object { $_.Name })
$missing = @($everySuite.Names | Where-Object { $seen -notcontains $_ })
$extra = @($seen | Where-Object { $everySuite.Names -notcontains $_ })
Assert-Coord 'R5 the groups in test.yml together run every suite exactly once' ($dups.Count -eq 0 -and $missing.Count -eq 0 -and $extra.Count -eq 0) "duplicated=$($dups -join ',') missing=$($missing -join ',') extra=$($extra -join ',')"
Assert-Coord 'R5 test.yml names the rest group (a new suite is never left out)' ($ymlGroups -contains 'rest') ($ymlGroups -join ',')
$bogus = Get-ListedSuite '-Group no-such-group'
Assert-Coord 'R5 an unknown group exits 1 and names the known groups' ($bogus.Code -eq 1 -and $bogus.Out -cmatch 'unknown group') $bogus.Out
$grpFake = Invoke-FakeRun '-Group rest'
Assert-Coord 'R5 -Group rest on a folder with no named-group suite runs all of them' ((([string]$grpFake.Out) -cmatch '(?m)^RUN: 7 suites,')) $grpFake.Out

Write-Host "(R6) -TimeoutMinutes"
$slow = "$root-slow"
[void][IO.Directory]::CreateDirectory($slow)
Copy-Item -LiteralPath (Join-Path $testsDir 'run.ps1') -Destination (Join-Path $slow 'run.ps1')
$sleeper = "`$c = Start-Process powershell.exe -ArgumentList '-NoProfile', '-Command', 'Start-Sleep 600' -NoNewWindow -PassThru`n" +
    "[System.IO.File]::WriteAllText((Join-Path `$PSScriptRoot 'child.pid'), `"`$(`$c.Id) `$(`$c.StartTime.Ticks)`")`nWrite-Host 'Passed: 4  Failed: 0'`nStart-Sleep 600`nexit 0`n"
[System.IO.File]::WriteAllText((Join-Path $slow 'a-sleeps.test.ps1'), $sleeper, $coordUtf8)
[System.IO.File]::WriteAllText((Join-Path $slow 'b-after.test.ps1'), $fakes['a-pass.test.ps1'], $coordUtf8)
$clock = [System.Diagnostics.Stopwatch]::StartNew()
$t = Invoke-HookTestPowerShell -Script (Join-Path $slow 'run.ps1') -StartDir $slow -ScriptArgs '-TimeoutMinutes 1' -Seconds 300
$took = [int]$clock.Elapsed.TotalSeconds
$o = [string]$t.Out
$pidFile = Join-Path $slow 'child.pid'
$childId, $childStart = if (Test-Path -LiteralPath $pidFile) { [System.IO.File]::ReadAllText($pidFile) -split ' ' } else { 0, 0 }
# Its start time tells the child from a later process that got the same id.
$child = if ([int]$childId) { Get-Process -Id $childId -ErrorAction SilentlyContinue | Where-Object { [string]$_.StartTime.Ticks -eq $childStart } }
Assert-Coord 'R6 a suite over its time fails, though its summary was clean and was read' ($o -cmatch '(?m)FAILED SUITE a-sleeps\.test\.ps1: exit code is timed out after 1 min, not 0\s*$' -and $o -cmatch 'Passed: 4  Failed: 0   exit code: timed out') "code=$($t.Code) out=$o err=$($t.Err)"
Assert-Coord 'R6 it had the whole minute' ($took -ge 60) "took $took s"
Assert-Coord 'R6 the process that suite had started is stopped too' ([int]$childId -gt 0 -and [long]$childStart -gt 0 -and -not $child) "child=$childId"
Assert-Coord 'R6 the next suite still runs, and the run exits 1' ($t.Code -eq 1 -and $o -cmatch '(?m)^RUN: 2 suites, 1 passed, 1 failed, 0 unchecked\s*$') "code=$($t.Code) out=$o"
if ($child) { Stop-Process -Id $childId -Force -ErrorAction SilentlyContinue }
Remove-Item -LiteralPath $slow -Recurse -Force -ErrorAction SilentlyContinue

Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue
Write-CoordUncheckedSummary
Write-Host ""
Write-Host "Passed: $script:coordPass  Failed: $script:coordFail"
if ($script:coordFail -gt 0) { exit 1 }
exit 0
