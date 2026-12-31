# Ported from the private coordinate toolkit (coord-common.ps1), 2026-10-18.
#
# coord-common.ps1 - helpers shared by the coordinate scripts. Today
# coord-log.ps1, coord-set.ps1, coord-status.ps1, coord-brief.ps1,
# coord-handoff.ps1, coord-get.ps1, repo-snapshot.ps1, slot-check.ps1 and merge-verify.ps1
# dot-source it, from the same folder:
# `. (Join-Path $PSScriptRoot 'coord-common.ps1')`. The scope guard hook
# (hooks/coord-scope-guard.ps1) shares it too.
#
# Runs under Windows PowerShell 5.1 and PowerShell 7. Windows is the verified
# platform; every behaviour that differs elsewhere branches on
# Test-CoordWindows, and each non-Windows branch is marked "Not verified off
# Windows."
#
# Nothing here prints. Failures come back as values ({ Ok = $false; Error = ... })
# so that a caller can never read a failed git or gh call as "nothing found":
# a failure is "could not check", "unknown" or "preview failed", never READY,
# "none" or "no conflicts".

# Native output (git, gh) is decoded with [Console]::OutputEncoding in
# Windows PowerShell 5.1; UTF-8 keeps non-ASCII paths and titles intact.
# The set is inside try/catch: a console that refuses it (redirected, or a
# host without one) leaves the encoding as it was and the script runs on.
function Initialize-CoordConsole {
    try { [Console]::OutputEncoding = New-Object System.Text.UTF8Encoding($false) } catch { }
}

# $true on Windows: Windows PowerShell 5.1 (edition Desktop, which has no
# $IsWindows), PowerShell 7 with $IsWindows set, or a Windows PowerShell 5.0
# or older (no PSEdition at all) on a Win32NT platform. Every Windows-only
# behaviour in these scripts branches on it.
function Test-CoordWindows {
    if ($PSVersionTable.PSEdition -eq 'Desktop') { return $true }
    if (Test-Path -LiteralPath 'variable:IsWindows') { return ((Get-Variable -Name IsWindows -ValueOnly) -eq $true) }
    if (-not $PSVersionTable.PSEdition) { return ([System.Environment]::OSVersion.Platform -eq [System.PlatformID]::Win32NT) }
    return $false
}

# How two paths compare: ignoring case on Windows and macOS (their default
# file systems ignore it), exactly on Linux. Returns a StringComparison for
# [string]::Equals; with -Comparer, the matching StringComparer (for a
# HashSet).
function Get-CoordPathComparison {
    param([switch]$Comparer)
    $ignore = $true
    if (-not (Test-CoordWindows)) {
        # Not verified off Windows.
        $ignore = ((Test-Path -LiteralPath 'variable:IsMacOS') -and ((Get-Variable -Name IsMacOS -ValueOnly) -eq $true))
    }
    if ($Comparer) {
        if ($ignore) { return [System.StringComparer]::OrdinalIgnoreCase }
        return [System.StringComparer]::Ordinal
    }
    if ($ignore) { return [System.StringComparison]::OrdinalIgnoreCase }
    return [System.StringComparison]::Ordinal
}

function Get-CoordToday {
    return [DateTime]::Now.ToString('yyyy-MM-dd', [System.Globalization.CultureInfo]::InvariantCulture)
}

# The date a ledger's file-name leaf (no extension) stands for: the leaf when
# ALL of it is yyyy-MM-dd, else today. \z, not '$': '$' also matches before a
# final line feed (a name Windows cannot hold, so this is latent there).
function Get-CoordLedgerDate([string]$Leaf) {
    # [0-9], not \d (which also matches other scripts' digits), and a real date.
    $d = [DateTime]::MinValue
    if ($Leaf -match '^[0-9]{4}-[0-9]{2}-[0-9]{2}\z' -and
        [DateTime]::TryParseExact($Leaf, 'yyyy-MM-dd', [System.Globalization.CultureInfo]::InvariantCulture, [System.Globalization.DateTimeStyles]::None, [ref]$d)) { return $Leaf }
    return (Get-CoordToday)
}

# The ledger stamp, HH:mm: the one clock coord-set.ps1 writes a time from.
# Never typed by a model: hand-typed times drift.
function Get-CoordStamp([datetime]$At) {
    return $At.ToString('HH:mm', [System.Globalization.CultureInfo]::InvariantCulture)
}

# {now} in a text is the stamp of $At (lower case, exactly; {NOW} and other
# braces stay as typed). {{now}} (lower case, exactly) is the escape: it is
# written as the literal {now}, not expanded.
function Expand-CoordNow([string]$Text, [datetime]$At) {
    $stamp = Get-CoordStamp $At
    return [regex]::Replace($Text, '\{\{now\}\}|\{now\}', { param($m) if ($m.Value -ceq '{{now}}') { '{now}' } else { $stamp } })
}

# True when $Text holds a BOM (U+FEFF) or a bidi mark (U+200E, U+200F, U+202A-U+202E,
# U+2066-U+2069): they draw nothing or reorder the line. Written as escapes: this file stays ASCII.
function Test-CoordBidiOrBom([string]$Text) {
    return ($Text -match '[\uFEFF\u200E\u200F\u202A-\u202E\u2066-\u2069]')
}

# True when $Text holds a time somebody typed: H:mm or HH:mm that is not part
# of a longer number, so "9:05pm", "09:12Z", "T10:22", "ACK08:40" and the start
# of "09:12:30" count. So do the same shapes with the fullwidth colon (U+FF1A),
# and with an h ("10h22"). A dotted "10.22" is NOT a time here: a decimal
# ("0.25") or a version ("git 2.38", "Opus 4.15") must pass.
# A caller refuses it and says to write {now}; "1.5",
# "v1:2" and "10:420" are not times, and neither is the line number of a file
# reference such as "coord-brief.ps1:96" (a dot and a word right before the
# digits). A ratio ("1:30"), a port map ("80:80") and an id with a colon
# ("F3:12") ARE refused: rephrase them. NOT caught: a time glued right after a
# dotted word ("done.T10:22"), because that shape cannot be told from
# "x.ps1:96".
function Test-CoordTypedTime([string]$Text) {
    return ($Text -match '(?<![\d:\uFF1A])(?<!\.\w+)\d{1,2}(?:[:\uFF1A]|h)\d{2}(?!\d)')
}

function Test-CoordSha40([string]$Value) {
    return ($Value -cmatch '^[0-9a-f]{40}\z')
}

# Runs `git -C $Repo <args>`; returns { Code; Out (string[]) }. stderr dropped.
# @(...) and no `| Select-Object -First`: stopping a native pipeline early
# leaves $LASTEXITCODE at -1.
function Invoke-CoordGit {
    param([string]$Repo, [string[]]$GitArgs)
    $prev = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $out = @(& git -C $Repo @GitArgs 2>$null)
        $code = $LASTEXITCODE
    }
    finally { $ErrorActionPreference = $prev }
    return [pscustomobject]@{ Code = $code; Out = [string[]]@($out | ForEach-Object { [string]$_ }) }
}

# A git invoker given as -Git (a scriptblock called as `& $Git <repo> <args>`
# that returns { Code; Out }), or Invoke-CoordGit when none is given.
function Invoke-CoordGitWith {
    param([scriptblock]$Git, [string]$Repo, [string[]]$GitArgs)
    if ($Git) { return (& $Git $Repo $GitArgs) }
    return (Invoke-CoordGit $Repo $GitArgs)
}

# The git floor (README, CHANGELOG): git 2.38 or newer, for `git merge-tree
# --write-tree`. Reads `git --version` (the first git application on PATH, as
# Invoke-CoordGit finds it), or the text given as -VersionText (a test passes
# one; an empty one is "unreadable"). Returns { Ok; Version; Error }: Ok is
# false when git is missing, its answer is not "git version <major>.<minor>...",
# a number in it is too large for an int (read as unreadable), or it is older
# than 2.38; Error is one line naming the version found and the
# floor. "git version 2.45.1.windows.1" reads as 2.45.1.
function Test-CoordGitFloor {
    param([string]$VersionText = $null)
    $floorText = '2.38'
    if (-not $PSBoundParameters.ContainsKey('VersionText')) {
        $VersionText = ''
        $prev = $ErrorActionPreference
        $ErrorActionPreference = 'Continue'
        try {
            $o = @(& git --version 2>$null)
            if ($o.Count) { $VersionText = [string]$o[0] }
        }
        catch { $VersionText = '' }
        finally { $ErrorActionPreference = $prev }
    }
    $m = [regex]::Match([string]$VersionText, '^git version ([0-9]+)\.([0-9]+)(?:\.([0-9]+))?')
    if (-not $m.Success) {
        $shown = ([string]$VersionText).Trim()
        if (-not $shown) { $shown = 'nothing' }
        return [pscustomobject]@{ Ok = $false; Version = ''; Error = "git version could not be read (git --version gave '$shown'); git $floorText or newer is required" }
    }
    $maj = 0
    $min = 0
    $pat = 0
    # A part too large for an int (git version 99999999999.1) is as unreadable as no version.
    if (-not ([int]::TryParse($m.Groups[1].Value, [ref]$maj) -and [int]::TryParse($m.Groups[2].Value, [ref]$min) -and
            (-not $m.Groups[3].Success -or [int]::TryParse($m.Groups[3].Value, [ref]$pat)))) {
        return [pscustomobject]@{ Ok = $false; Version = ''; Error = "git version could not be read (git --version gave '$(([string]$VersionText).Trim())', a number too large); git $floorText or newer is required" }
    }
    $found = "$maj.$min" + $(if ($m.Groups[3].Success) { ".$pat" } else { '' })
    if ($maj -lt 2 -or ($maj -eq 2 -and $min -lt 38)) {
        return [pscustomobject]@{ Ok = $false; Version = $found; Error = "git $found is older than the $floorText floor; git $floorText or newer is required" }
    }
    return [pscustomobject]@{ Ok = $true; Version = $found; Error = '' }
}

# One argument list for ProcessStartInfo.Arguments, quoted by the rules the
# C runtime parses (git.exe): an argument holding a space, a tab or a quote,
# or an empty one, is quoted; backslashes before a quote are doubled.
function ConvertTo-CoordArgLine([string[]]$Items) {
    $parts = foreach ($a in $Items) {
        $s = [string]$a
        if ($s.Length -gt 0 -and $s -notmatch '[\s"]') { $s }
        # \z, not '$': '$' also matches before a final line feed, which would
        # double a backslash that is not in front of the closing quote.
        else { '"' + (($s -replace '(\\*)"', '$1$1\"') -replace '(\\+)\z', '$1$1') + '"' }
    }
    return (@($parts) -join ' ')
}

# Moves every finished read of a bounded git call into its buffer (stdout) or
# drops it (stderr), and starts the next read; a read of 0 bytes, or one that
# failed, is the end of that stream.
function Step-CoordGitReads($S) {
    while (-not $S.OutEof -and $S.OutT.IsCompleted) {
        $n = 0
        if ($S.OutT.Status -eq [System.Threading.Tasks.TaskStatus]::RanToCompletion) { $n = $S.OutT.Result }
        if ($n -le 0) { $S.OutEof = $true; break }
        $S.OutMs.Write($S.OutBuf, 0, $n)
        $S.OutT = $S.OutS.ReadAsync($S.OutBuf, 0, $S.OutBuf.Length)
    }
    while (-not $S.ErrEof -and $S.ErrT.IsCompleted) {
        $n = 0
        if ($S.ErrT.Status -eq [System.Threading.Tasks.TaskStatus]::RanToCompletion) { $n = $S.ErrT.Result }
        if ($n -le 0) { $S.ErrEof = $true; break }
        $S.ErrT = $S.ErrS.ReadAsync($S.ErrBuf, 0, $S.ErrBuf.Length)
    }
}

# Runs `git -C $Repo <args>` with a time bound, for the scope guard,
# whose whole run has a 3 s budget. Returns { Code; Out (string[]); TimedOut }.
# git is the first git application on PATH (as `& git` in Invoke-CoordGit
# finds it; a .cmd there runs too). Both streams are read asynchronously into
# buffers, never to their end: stdout is decoded as UTF-8 (whatever the
# console code page), stderr is dropped. The process is waited on only with
# WaitForExit(<ms left>), never the unbounded overload, and the bound counts
# from the call's start. A git still running at the bound is killed with its
# children (on Windows `taskkill /T /F /PID`, waited on for at most 500 ms;
# elsewhere Kill($true) on its process object, the whole tree, then waited on
# for at most 500 ms; never by name) and the call returns TimedOut = $true,
# Code = -1, without waiting for the streams. A git that exits in time gets
# at most 250 ms more for its streams to end (a child that keeps stdout open
# is not waited for; Out holds what arrived). A
# TimeoutMs of 0 or less starts nothing and returns TimedOut = $true. git not
# found, or not startable: Code = -1, TimedOut = $false.
$script:coordGitExe = $null
$script:coordGitExeForPath = $null
function Invoke-CoordGitBounded {
    param([string]$Repo, [string[]]$GitArgs, [int]$TimeoutMs)
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $none = [string[]]@()
    if ($TimeoutMs -le 0) { return [pscustomobject]@{ Code = -1; Out = $none; TimedOut = $true } }
    if (-not $script:coordGitExe -or $script:coordGitExeForPath -cne [string]$env:PATH) {
        $script:coordGitExe = $null
        $found = @(Get-Command git -CommandType Application -ErrorAction SilentlyContinue)
        if ($found.Count) { $script:coordGitExe = [string]$found[0].Source }
        $script:coordGitExeForPath = [string]$env:PATH
    }
    if (-not $script:coordGitExe) { return [pscustomobject]@{ Code = -1; Out = $none; TimedOut = $false } }
    if ($TimeoutMs - [int]$sw.ElapsedMilliseconds -le 0) { return [pscustomobject]@{ Code = -1; Out = $none; TimedOut = $true } }
    $utf8 = New-Object System.Text.UTF8Encoding($false)
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $script:coordGitExe
    $psi.Arguments = ConvertTo-CoordArgLine (@('-C', $Repo) + @($GitArgs))
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    $psi.RedirectStandardInput = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.StandardOutputEncoding = $utf8
    $psi.StandardErrorEncoding = $utf8
    try { $p = [System.Diagnostics.Process]::Start($psi) }
    catch { return [pscustomobject]@{ Code = -1; Out = $none; TimedOut = $false } }
    try { $p.StandardInput.Close() } catch { }
    $st = @{ OutS = $p.StandardOutput.BaseStream; ErrS = $p.StandardError.BaseStream
        OutBuf = (New-Object byte[] 65536); ErrBuf = (New-Object byte[] 4096)
        OutMs = (New-Object System.IO.MemoryStream); OutEof = $false; ErrEof = $false }
    $st.OutT = $st.OutS.ReadAsync($st.OutBuf, 0, $st.OutBuf.Length)
    $st.ErrT = $st.ErrS.ReadAsync($st.ErrBuf, 0, $st.ErrBuf.Length)

    $exited = $false
    while ($true) {
        Step-CoordGitReads $st
        if ($p.HasExited) { $exited = $true; break }
        $left = $TimeoutMs - [int]$sw.ElapsedMilliseconds
        if ($left -le 0) { break }
        $pending = @()
        if (-not $st.OutEof) { $pending += $st.OutT }
        if (-not $st.ErrEof) { $pending += $st.ErrT }
        if ($pending.Count) { [void][System.Threading.Tasks.Task]::WaitAny([System.Threading.Tasks.Task[]]$pending, [int][Math]::Min($left, 50)) }
        else { $exited = $p.WaitForExit($left); break }
    }
    if (-not $exited) {
        if (Test-CoordWindows) {
            try {
                $tk = New-Object System.Diagnostics.ProcessStartInfo
                $tk.FileName = Join-Path $env:SystemRoot 'System32\taskkill.exe'
                if (-not [System.IO.File]::Exists($tk.FileName)) { $tk.FileName = 'taskkill.exe' }
                $tk.Arguments = "/T /F /PID $($p.Id)"
                $tk.UseShellExecute = $false
                $tk.CreateNoWindow = $true
                # Redirected: taskkill's SUCCESS lines must not reach the hook's stdout.
                $tk.RedirectStandardOutput = $true
                $tk.RedirectStandardError = $true
                $kp = [System.Diagnostics.Process]::Start($tk)
                [void]$kp.WaitForExit(500)
            }
            catch { }
        }
        else {
            # Not verified off Windows. Kill($true) ends the started git and
            # its whole process tree through its process object, never by
            # name. That overload exists on .NET Core 3.0 and later only, so
            # in PowerShell 7 only, the PowerShell that runs off Windows.
            try { $p.Kill($true) } catch { }
            try { [void]$p.WaitForExit(500) } catch { }
        }
        return [pscustomobject]@{ Code = -1; Out = $none; TimedOut = $true }
    }
    $graceEnd = $sw.ElapsedMilliseconds + 250
    while ($true) {
        Step-CoordGitReads $st
        if ($st.OutEof -and $st.ErrEof) { break }
        $left = [int]($graceEnd - $sw.ElapsedMilliseconds)
        if ($left -le 0) { break }
        $pending = @()
        if (-not $st.OutEof) { $pending += $st.OutT }
        if (-not $st.ErrEof) { $pending += $st.ErrT }
        [void][System.Threading.Tasks.Task]::WaitAny([System.Threading.Tasks.Task[]]$pending, $left)
    }
    $code = $p.ExitCode
    $text = $utf8.GetString($st.OutMs.ToArray())
    if ($text.EndsWith("`n")) {
        $text = $text.Substring(0, $text.Length - 1)
        if ($text.EndsWith("`r")) { $text = $text.Substring(0, $text.Length - 1) }
    }
    $out = $none
    if ($st.OutMs.Length -gt 0) { $out = [string[]]($text -split '\r?\n') }
    if ($st.OutEof -and $st.ErrEof) { $p.Dispose() }
    return [pscustomobject]@{ Code = $code; Out = [string[]]$out; TimedOut = $false }
}

# The repository's main worktree: the first entry of `git worktree list
# --porcelain`. $null outside a repo or for a bare main. A --separate-git-dir
# repo lists its git dir there (git does not record the main checkout): then
# $Dir's own top level when $Dir is in the main checkout, else $null.
# Paths compare as Get-CoordPathComparison says.
# -Git: the git invoker every git call here goes through (see
# Invoke-CoordGitWith; the scope guard passes a
# bounded one); default
# Invoke-CoordGit.
function Get-CoordMainRoot {
    param([string]$Dir, [scriptblock]$Git = $null)
    $r = Invoke-CoordGitWith $Git $Dir @('worktree', 'list', '--porcelain')
    if ($null -eq $r -or $r.Code -ne 0 -or $r.Out.Count -eq 0 -or -not ([string]$r.Out[0]).StartsWith('worktree ')) { return $null }
    for ($k = 1; $k -lt [Math]::Min(3, $r.Out.Count); $k++) { if ($r.Out[$k].Trim() -eq 'bare') { return $null } }
    $main = [System.IO.Path]::GetFullPath($r.Out[0].Substring(9).Trim())
    if (Test-Path -LiteralPath (Join-Path $main '.git')) { return $main }
    $gd = Invoke-CoordGitWith $Git $Dir @('rev-parse', '--path-format=absolute', '--absolute-git-dir')
    $top = Invoke-CoordGitWith $Git $Dir @('rev-parse', '--show-toplevel')
    if ($gd.Code -eq 0 -and $top.Code -eq 0 -and $gd.Out.Count -and $top.Out.Count -and
        [string]::Equals((ConvertTo-CoordFullPath $gd.Out[0].Trim()), $main.TrimEnd([System.IO.Path]::DirectorySeparatorChar), (Get-CoordPathComparison))) {
        return [System.IO.Path]::GetFullPath($top.Out[0].Trim())
    }
    return $null
}

# Today's (or $Date's) ledger path at the canonical location of the repo that
# holds $Dir. The file may not exist. $null outside a repo.
function Get-CoordLedgerPath {
    param([string]$Dir, [string]$Date = (Get-CoordToday))
    $main = Get-CoordMainRoot $Dir
    if (-not $main) { return $null }
    $sep = [string][System.IO.Path]::DirectorySeparatorChar
    return (Join-Path $main ('.claude' + $sep + 'coordination' + $sep + $Date + '.md'))
}

function ConvertTo-CoordFullPath([string]$Path) {
    return ([System.IO.Path]::GetFullPath($Path)).TrimEnd('\', '/')
}

# ---- the ledger index
# The scope guard finds the day's ledgers
# through <index dir>/<date>.ledgers, one full path per line; coord-log.ps1
# writes it. <index dir> is $env:COORD_INDEX_DIR when set (the coord-common
# and coord-log suites point it at a scratch folder), as a full path; else
# $HOME/.claude/coordination.
function Get-CoordIndexDir {
    $d = [string]$env:COORD_INDEX_DIR
    if ($d) { return [System.IO.Path]::GetFullPath($d) }
    $sep = [string][System.IO.Path]::DirectorySeparatorChar
    return ("$HOME" + $sep + '.claude' + $sep + 'coordination')
}

function Get-CoordIndexPath {
    param([string]$Date = (Get-CoordToday))
    return [System.IO.Path]::Combine((Get-CoordIndexDir), $Date + '.ledgers')
}

# The session token of a Tracks Session cell: the cell trimmed, one pair of
# surrounding backticks or double quotes removed, must be exactly ONE session
# id: `local_` and 8 or more hex digits, `local_` and a UUID, or a bare UUID
# (8-4-4-4-12 hex digits). Its token comes back (see below); anything else
# (empty, a name such as 'none', 'TBD' or 'main', two words, an id plus a
# note, two ids) is $null: two rows share a session only through one id each.
# Names are for display; only ids bind, because names repeat across repos and
# an ordinary word would become a shared token.
function Get-CoordSessionToken([string]$Cell) {
    if (-not $Cell) { return $null }
    $t = $Cell.Trim()
    if ($t.Length -ge 2 -and (($t.StartsWith('`') -and $t.EndsWith('`')) -or ($t.StartsWith('"') -and $t.EndsWith('"')))) {
        $t = $t.Substring(1, $t.Length - 2)
    }
    # \A and \z, not ^ and $: $ also matches before a final line feed.
    $uuid = '[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}'
    # A local_ id binds by its leading hex run, as the private toolkit did: the
    # short form (local_<8 hex>) and the full local_<uuid> of one session are
    # the same token. A bare UUID binds as itself.
    if ($t -cmatch ('\A(?:local_[0-9a-fA-F]{8,}|local_' + $uuid + ')\z')) {
        return ('local_' + [regex]::Match($t.Substring(6), '\A[0-9a-fA-F]+').Value).ToLowerInvariant()
    }
    if ($t -cmatch ('\A' + $uuid + '\z')) { return $t.ToLowerInvariant() }
    return $null
}

# Whether $Path is the canonical ledger of $Date:
# <Get-CoordMainRoot of its folder>/.claude/coordination/<Date>.md, compared
# after GetFullPath, as Get-CoordPathComparison says (ignoring case on
# Windows). Refused before any git call (a network open can stall past any
# deadline): on Windows a UNC path or a drive that is not a local fixed drive;
# elsewhere a path that starts with //. Refused after: no main root (outside
# a repo, or git failed), any other path (a stale copy the app made in a
# linked worktree, another day's ledger). Returns { Ok; Canonical (the canonical path, $null when there is no
# main root); Undecided ($true only when no main root was found: outside a
# repo and a failed git look the same, so the answer is "could not tell");
# Error }.
function Test-CoordLedgerCanonical {
    param([string]$Path, [string]$Date = (Get-CoordToday), [scriptblock]$Git = $null)
    if ($Date -notmatch '^\d{4}-\d{2}-\d{2}\z') { return [pscustomobject]@{ Ok = $false; Canonical = $null; Undecided = $false; Error = "the date '$Date' is not yyyy-MM-dd" } }
    try { $full = [System.IO.Path]::GetFullPath($Path) }
    catch { return [pscustomobject]@{ Ok = $false; Canonical = $null; Undecided = $false; Error = "'$Path' is not a usable path: $($_.Exception.Message)" } }
    if (Test-CoordWindows) {
        if ($full.StartsWith('\\')) { return [pscustomobject]@{ Ok = $false; Canonical = $null; Undecided = $false; Error = "$full is a network (UNC) path; only a ledger on a local fixed drive is used" } }
        $type = 'unknown'
        try { $type = [string]([System.IO.DriveInfo]::new([System.IO.Path]::GetPathRoot($full))).DriveType } catch { }
        if ($type -ne 'Fixed') { return [pscustomobject]@{ Ok = $false; Canonical = $null; Undecided = $false; Error = "$full is not on a local fixed drive (drive type $type)" } }
    }
    else {
        # Not verified off Windows. No drive letters here: a path is local
        # unless it starts with // (checked as given too: GetFullPath may
        # collapse the doubled separator).
        if ($Path.StartsWith('//') -or $full.StartsWith('//')) { return [pscustomobject]@{ Ok = $false; Canonical = $null; Undecided = $false; Error = "$full is a network path (it starts with //); only a ledger on a local drive is used" } }
    }
    $main = Get-CoordMainRoot ([System.IO.Path]::GetDirectoryName($full)) -Git $Git
    if (-not $main) { return [pscustomobject]@{ Ok = $false; Canonical = $null; Undecided = $true; Error = "$full is not in a git repository with a main checkout (or git failed)" } }
    $sep = [string][System.IO.Path]::DirectorySeparatorChar
    $canon = [System.IO.Path]::GetFullPath([System.IO.Path]::Combine($main, '.claude' + $sep + 'coordination' + $sep + $Date + '.md'))
    if (-not [string]::Equals($full, $canon, (Get-CoordPathComparison))) {
        return [pscustomobject]@{ Ok = $false; Canonical = $canon; Undecided = $false; Error = "$full is not the canonical ledger; the coordinator's ledger is $canon" }
    }
    return [pscustomobject]@{ Ok = $true; Canonical = $canon; Undecided = $false; Error = $null }
}

# The ledger leaf's own attributes, read without following it. A seam for tests (a file
# symlink cannot be created on every host). $null when the read fails.
function Get-CoordLeafAttributes([string]$Path) {
    try { return [System.IO.File]::GetAttributes($Path) } catch { return $null }
}

# True when the file at $Path is a symbolic link or another reparse point, decided from its
# own attributes before the ledger is opened or read (an open would follow the link, to a network path
# perhaps; a Test-Path before it already stats the target). One check, used by Test-CoordLedgerTrusted and by the ledger readers that do not
# run the whole trust check (a scratch -Ledger is allowed there): Read-CoordLedgerTracks,
# Read-CoordLedgerTracksBounded, Read-CoordLedgerFile and coord-brief.ps1's own read. Only the
# leaf is checked, not the folders above it (Test-CoordLedgerTrusted does those). A failed
# attribute read is not a link here: the open that follows reports its own failure.
# Every reparse point is refused, not only symlinks and junctions (Q19, F6): a cloud
# placeholder (OneDrive Files On-Demand) and a scratch -Ledger in a synced folder too.
# Reason: the ledger is read and replaced in place, and an open through any reparse point
# can leave the folder or trigger a network recall; the real ledger normally lives in the main
# checkout, not in a synced folder (nothing enforces that), and the refusal names the cause so
# the fix is to move the file. Measured on this host (by the Q19 adversary, not re-run by me): a
# dehydrated OneDrive placeholder has attributes 0x401620 (ReparsePoint, Offline, Sparse,
# RecallOnDataAccess, Archive) and a hydrated one 0x420 (Archive + ReparsePoint), so a ledger in a synced folder is refused.
function Test-CoordLeafIsLink([string]$Path) {
    $attrs = Get-CoordLeafAttributes $Path
    return ($null -ne $attrs -and [bool]($attrs -band [System.IO.FileAttributes]::ReparsePoint))
}

# The file open for the two bounded readers below. With -TimeoutMs given to
# them the file is opened for asynchronous I/O. The open itself is not bounded
# (.NET Framework has no timeout on a local open); Test-CoordLedgerCanonical
# keeps network paths out.
function Open-CoordReadStream([string]$Path, [bool]$Bounded) {
    if ($Bounded) {
        return [System.IO.FileStream]::new($Path, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read,
            [System.IO.FileShare]::ReadWrite, 4096, [System.IO.FileOptions]::Asynchronous)
    }
    return [System.IO.FileStream]::new($Path, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::ReadWrite)
}

# True when the failure of an open (PowerShell wraps a constructor's exception
# in another) is the file system saying the file, or a folder on its way, is not
# there: the only failure that means "absent". Access denied is not.
function Test-CoordNotFoundException($Exception) {
    $inner = $Exception
    while ($inner.InnerException) { $inner = $inner.InnerException }
    return ($inner -is [System.IO.FileNotFoundException] -or $inner -is [System.IO.DirectoryNotFoundException])
}

# Whether a file is there to be read, asked of the open itself because
# File.Exists can be false for a file this user is denied: 'present' (it opened for
# reading), 'missing' (the open reports not found) or 'unreadable' (any other
# failure: access denied, a folder, a path the open rejects). Callers that gate
# on "is there an index at all" use it so an unreadable one is not "no index".
function Get-CoordFileState([string]$Path) {
    try { $fs = Open-CoordReadStream $Path $false; $fs.Dispose(); return 'present' }
    catch {
        if (Test-CoordNotFoundException $_.Exception) { return 'missing' }
        return 'unreadable'
    }
}

# The chunk read both bounded readers below use: up to $MaxBytes from
# $Stream, until that many are in or the stream ends. Without -TimeoutMs:
# synchronous reads, no bound. With it: each read is one ReadAsync waited on
# for the time left from this call's start; a read still pending when the time
# runs out is abandoned (the caller disposes the stream), and a TimeoutMs of 0
# or less reads nothing. Returns { Ok; Bytes (what was read); TimedOut; Error }:
# timed out is Ok = $false, TimedOut = $true, Error 'read timed out after
# <ms> ms'; a failed read is Ok = $false with the failure in Error.
function Read-CoordStreamBounded {
    param([System.IO.Stream]$Stream, [int]$MaxBytes, [int]$TimeoutMs = 0)
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $bounded = $PSBoundParameters.ContainsKey('TimeoutMs')
    $timedOut = [pscustomobject]@{ Ok = $false; Bytes = [byte[]]@(); TimedOut = $true; Error = "read timed out after $TimeoutMs ms" }
    if ($bounded -and $TimeoutMs -le 0) { return $timedOut }
    $buf = New-Object byte[] ([Math]::Max(0, $MaxBytes))
    $count = 0
    try {
        while ($count -lt $buf.Length) {
            if ($bounded) {
                $left = $TimeoutMs - [int]$sw.ElapsedMilliseconds
                if ($left -le 0) { return $timedOut }
                $t = $Stream.ReadAsync($buf, $count, $buf.Length - $count)
                if (-not $t.Wait($left)) { return $timedOut }
                $n = $t.Result
            }
            else { $n = $Stream.Read($buf, $count, $buf.Length - $count) }
            if ($n -le 0) { break }
            $count += $n
        }
    }
    catch {
        $e = $_.Exception
        while ($e.InnerException) { $e = $e.InnerException }
        return [pscustomobject]@{ Ok = $false; Bytes = [byte[]]@(); TimedOut = $false; Error = $e.Message }
    }
    $out = $buf
    if ($count -lt $buf.Length) {
        $out = New-Object byte[] $count
        [Array]::Copy($buf, 0, $out, 0, $count)
    }
    return [pscustomobject]@{ Ok = $true; Bytes = $out; TimedOut = $false; Error = $null }
}

# The bounded discovery read of an index, for the scope guard and
# coord-brief.ps1 -Check. From -Path (a file;
# at most its first 65536 bytes are read, through a handle that lets a writer keep it open) or -Bytes (the same
# rules over bytes in hand; Register-CoordLedger checks its proposed index this
# way). Lines end in LF (one CR before it is dropped); a last line with no LF
# inside the bytes read (a torn write, or a line cut by the 64 KiB bound) is
# dropped; blank lines are skipped. Each entry is GetFullPath'd with trailing
# separators trimmed; a line GetFullPath rejects is skipped; a repeat (compared
# as Get-CoordPathComparison says: ignoring case on Windows) counts once, as
# first spelled. Returns { Ok; Entries (the first 8
# distinct, in file order); Overflow (a 9th distinct entry, or more than 65536
# bytes); Missing (no file: Ok, no entries); TimedOut; Error }. A file that
# cannot be read (a folder named without a trailing separator, a refused open) is Ok = $false.
# -TimeoutMs (with -Path; default: no bound): the read is waited on for at
# most that long from the call's start (Read-CoordStreamBounded); when the time
# runs out, or TimeoutMs is 0 or less (then nothing is read), the result is
# Ok = $false, TimedOut = $true, Error 'read timed out after <ms> ms'.
# Missing is only what the open itself reports as not found (the file, or a
# folder on its way); an index this user is denied (the deny that hides it from
# File.Exists included) or a path the open rejects is Ok = $false, not "no index".
function Get-CoordIndexedLedgers {
    param([string]$Path = '', [byte[]]$Bytes = $null, [int]$TimeoutMs = 0)
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $cap = 65536
    $bounded = $PSBoundParameters.ContainsKey('TimeoutMs')
    $timedOut = [pscustomobject]@{ Ok = $false; Entries = [string[]]@(); Overflow = $false; Missing = $false; TimedOut = $true; Error = "read timed out after $TimeoutMs ms" }
    if ($PSBoundParameters.ContainsKey('Bytes')) {
        # Not `$data = if ...`: a statement's output is unrolled, and the bytes
        # would come back as object[].
        $data = $Bytes
        if ($null -eq $data) { $data = [byte[]]@() }
        $total = $data.Length
        $count = [Math]::Min($total, $cap)
    }
    else {
        if ($bounded -and $TimeoutMs -le 0) { return $timedOut }
        # No File.Exists / Directory.Exists gate: both can be false for a file this
        # user may not look at (an access-denied index would read as "no index").
        # The open decides: only a not-found failure is Missing.
        try {
            $fs = Open-CoordReadStream $Path $bounded
            try {
                $total = $fs.Length
                $readArgs = @{ Stream = $fs; MaxBytes = [int][Math]::Min($total, [long]$cap) }
                if ($bounded) { $readArgs['TimeoutMs'] = $TimeoutMs - [int]$sw.ElapsedMilliseconds }
                $rd = Read-CoordStreamBounded @readArgs
            }
            finally { $fs.Dispose() }
        }
        catch {
            if (Test-CoordNotFoundException $_.Exception) {
                return [pscustomobject]@{ Ok = $true; Entries = [string[]]@(); Overflow = $false; Missing = $true; TimedOut = $false; Error = $null }
            }
            return [pscustomobject]@{ Ok = $false; Entries = [string[]]@(); Overflow = $false; Missing = $false; TimedOut = $false; Error = "cannot read the ledger index ${Path}: $($_.Exception.Message)" }
        }
        if ($rd.TimedOut) { return $timedOut }
        if (-not $rd.Ok) { return [pscustomobject]@{ Ok = $false; Entries = [string[]]@(); Overflow = $false; Missing = $false; TimedOut = $false; Error = "cannot read the ledger index ${Path}: $($rd.Error)" } }
        $data = $rd.Bytes
        $count = $data.Length
    }
    $overflow = ($total -gt $cap)
    $entries = New-Object System.Collections.Generic.List[string]
    $pathComparer = Get-CoordPathComparison -Comparer
    $seen = New-Object 'System.Collections.Generic.HashSet[string]' ($pathComparer)
    $rawSeen = New-Object 'System.Collections.Generic.HashSet[string]' ($pathComparer)
    $lastLf = if ($count -gt 0) { [Array]::LastIndexOf($data, [byte]10, $count - 1) } else { -1 }
    if ($lastLf -ge 0) {
        $start = 0
        if ($count -ge 3 -and $data[0] -eq 0xEF -and $data[1] -eq 0xBB -and $data[2] -eq 0xBF) { $start = 3 }
        $lines = (New-Object System.Text.UTF8Encoding($false)).GetString($data, $start, [Math]::Max(0, $lastLf + 1 - $start)).Split([char]10)
        # The element after the last LF is the dropped (empty or torn) one.
        for ($i = 0; $i -lt $lines.Length - 1; $i++) {
            $l = $lines[$i]
            if ($l.EndsWith("`r")) { $l = $l.Substring(0, $l.Length - 1) }
            if (-not $l.Trim()) { continue }
            if (-not $rawSeen.Add($l)) { continue }
            try { $e = ConvertTo-CoordFullPath $l } catch { continue }
            if ($seen.Contains($e)) { continue }
            if ($entries.Count -ge 8) { $overflow = $true; break }
            [void]$seen.Add($e)
            $entries.Add($e)
        }
    }
    return [pscustomobject]@{ Ok = $true; Entries = [string[]]$entries.ToArray(); Overflow = $overflow; Missing = $false; TimedOut = $false; Error = $null }
}

# Adds the canonical ledger $Ledger (Test-CoordLedgerCanonical for $Date) to
# the index of $Date, once. Under <index>.lock (opened with no sharing, deleted
# on close, retried every 100 ms for 5 s: coord-log.ps1's lock, because two
# coordinators' ledger locks do not cover one shared index) it builds the
# proposed index (the current bytes, an LF first when they end without one,
# then the entry and an LF) and appends, in one write, only when
# Get-CoordIndexedLedgers over the proposed bytes returns the entry; so a
# ledger that registers is one the guard reads. Refused, the index unchanged:
# not canonical (nothing is created), 8 distinct ledgers already, the 64 KiB
# bound passed, the lock not taken. Returns { Ok; Added; Index; Error }.
function Register-CoordLedger {
    param([string]$Ledger, [string]$Date = (Get-CoordToday))
    $index = Get-CoordIndexPath -Date $Date
    $c = Test-CoordLedgerCanonical -Path $Ledger -Date $Date
    if (-not $c.Ok) { return [pscustomobject]@{ Ok = $false; Added = $false; Index = $index; Error = $c.Error } }
    $entry = $c.Canonical
    try { [void][System.IO.Directory]::CreateDirectory([System.IO.Path]::GetDirectoryName($index)) }
    catch { return [pscustomobject]@{ Ok = $false; Added = $false; Index = $index; Error = "cannot create the index folder of ${index}: $($_.Exception.Message)" } }
    $lockPath = $index + '.lock'
    $lock = $null
    for ($try = 1; ; $try++) {
        try {
            $lock = [System.IO.FileStream]::new($lockPath, [System.IO.FileMode]::OpenOrCreate, [System.IO.FileAccess]::ReadWrite,
                [System.IO.FileShare]::None, 1, [System.IO.FileOptions]::DeleteOnClose)
            break
        }
        catch {
            $e = $_.Exception
            while ($e.InnerException) { $e = $e.InnerException }
            if ($e -is [System.UnauthorizedAccessException] -or $e -is [System.IO.DirectoryNotFoundException]) {
                return [pscustomobject]@{ Ok = $false; Added = $false; Index = $index; Error = "cannot create ${lockPath}: $($e.Message)" }
            }
            if ($try -ge 50) { return [pscustomobject]@{ Ok = $false; Added = $false; Index = $index; Error = "cannot take $lockPath within 5 s: $($e.Message)" } }
            Start-Sleep -Milliseconds 100
        }
    }
    try {
        $cur = [byte[]]@()
        # The open decides (Get-CoordFileState), not File.Exists: false for an index this
        # user is denied, which would read as empty here and append to what it cannot read.
        $idxState = Get-CoordFileState $index
        if ($idxState -eq 'unreadable') { return [pscustomobject]@{ Ok = $false; Added = $false; Index = $index; Error = "cannot read the ledger index ${index}; nothing was appended" } }
        if ($idxState -eq 'present') { $cur = [System.IO.File]::ReadAllBytes($index) }
        foreach ($have in @((Get-CoordIndexedLedgers -Bytes $cur).Entries)) {
            if ([string]::Equals($have, $entry, (Get-CoordPathComparison))) {
                return [pscustomobject]@{ Ok = $true; Added = $false; Index = $index; Error = $null }
            }
        }
        $lead = if ($cur.Length -gt 0 -and $cur[$cur.Length - 1] -ne 10) { "`n" } else { '' }
        $delta = (New-Object System.Text.UTF8Encoding($false)).GetBytes($lead + $entry + "`n")
        $proposed = New-Object byte[] ($cur.Length + $delta.Length)
        [Array]::Copy($cur, 0, $proposed, 0, $cur.Length)
        [Array]::Copy($delta, 0, $proposed, $cur.Length, $delta.Length)
        $found = $false
        foreach ($have in @((Get-CoordIndexedLedgers -Bytes $proposed).Entries)) {
            if ([string]::Equals($have, $entry, (Get-CoordPathComparison))) { $found = $true }
        }
        if (-not $found) {
            $why = if ($proposed.Length -gt 65536) { "index $index passed 64 KiB" } else { "index $index is full (8 distinct ledgers)" }
            return [pscustomobject]@{ Ok = $false; Added = $false; Index = $index; Error = $why }
        }
        $fs = [System.IO.FileStream]::new($index, [System.IO.FileMode]::Append, [System.IO.FileAccess]::Write, [System.IO.FileShare]::Read)
        try { $fs.Write($delta, 0, $delta.Length); $fs.Flush() }
        finally { $fs.Dispose() }
        return [pscustomobject]@{ Ok = $true; Added = $true; Index = $index; Error = $null }
    }
    catch { return [pscustomobject]@{ Ok = $false; Added = $false; Index = $index; Error = "cannot update ${index}: $($_.Exception.Message)" } }
    finally { $lock.Dispose() }
}

# Whether a path git lists (from the top of the repo, '/' separated) can open as
# .claude, .claude/coordination or a file in it through an NTFS short name. The
# short name of a long one starts with its first letters, a leading dot dropped:
# .claude -> CLAUDE~1, or CL and four hex digits and ~1 once a few names collide;
# coordination -> COORDI~1 or CO....~1. So: a first component cl...~<digit>; a
# second one co...~<digit> below .claude; any ~<digit> name inside
# .claude/coordination. That is wider than the short names themselves (a root
# clips~1.md counts too). Every other ~<digit> name (notes~1.md) is another file.
# git prints a path with a non-ASCII character in double quotes: the leading
# quote is dropped first.
function Test-CoordShortNameAlias([string]$Path) {
    $opt = [System.Text.RegularExpressions.RegexOptions]::IgnoreCase -bor [System.Text.RegularExpressions.RegexOptions]::CultureInvariant
    return [regex]::IsMatch($Path.TrimStart('"'), '\A(?:cl[^/]*~[0-9]|\.claude/co[^/]*~[0-9]|\.claude/coordination/[^/]*~[0-9])', $opt)
}

# The trust rules for a ledger, implemented once here for the scope guard,
# coord-handoff.ps1 and coord-brief.ps1 -Check: the ledger sits in
# <main root>/.claude/coordination (main root = Get-CoordMainRoot of its folder); git names that main root as
# its own top level; the ledger is an existing regular file, not a reparse
# point; .claude and .claude/coordination exist and are no junction or
# symlink; and `git --icase-pathspecs ls-files -s` over .claude,
# .claude/coordination, the ledger and (on Windows) the two 8.3-alias globs
# exits 0 and lists none of those three paths (any case) and (on Windows) no
# path whose 8.3-style component (`~` and a digit) can open as one of them
# (Test-CoordShortNameAlias). Any git failure is "not
# trusted" (fails closed). Paths compare as Get-CoordPathComparison says.
# The ledger file's own attributes are read before anything opens it, so a link AT the
# ledger path is not followed by that open (a folder in its path, .claude or coordination,
# is checked after it, as before, and when the attribute read itself fails the open
# goes ahead and the check at the end catches a link); a ledger that cannot be opened
# (denied, held with no sharing) is not trusted, with Unreadable = $true, and one that is
# not there (missing, or a folder) with Missing = $true. Returns
# { Ok; Error } and, for those two cases only, Unreadable or Missing.
function Test-CoordLedgerTrusted {
    param([string]$Path, [scriptblock]$Git = $null)
    try { $full = [System.IO.Path]::GetFullPath($Path) }
    catch { return [pscustomobject]@{ Ok = $false; Error = "'$Path' is not a usable path" } }
    $dir = [System.IO.Path]::GetDirectoryName($full)
    $main = Get-CoordMainRoot $dir -Git $Git
    if (-not $main) { return [pscustomobject]@{ Ok = $false; Error = 'not in a git repository with a main checkout (or git failed)' } }
    $win = Test-CoordWindows
    $sepChar = [System.IO.Path]::DirectorySeparatorChar
    $dotClaude = [System.IO.Path]::Combine($main, '.claude')
    $coordDir = [System.IO.Path]::Combine($main, '.claude' + [string]$sepChar + 'coordination')
    if (-not [string]::Equals($dir.TrimEnd($sepChar), $coordDir.TrimEnd($sepChar), (Get-CoordPathComparison))) {
        return [pscustomobject]@{ Ok = $false; Error = "not in the main checkout's coordination folder $coordDir" }
    }
    $top = Invoke-CoordGitWith $Git $main @('rev-parse', '--show-toplevel')
    $topOk = $false
    if ($null -ne $top -and $top.Code -eq 0 -and $top.Out.Count) {
        try { $topOk = [string]::Equals((ConvertTo-CoordFullPath (([string]$top.Out[0]).Trim())), $main.TrimEnd($sepChar), (Get-CoordPathComparison)) } catch { }
    }
    if (-not $topOk) { return [pscustomobject]@{ Ok = $false; Error = "git does not name $main as the top level of its checkout (or git failed)" } }
    # FileAttributes.ReparsePoint marks a junction or symlink on Windows and a
    # symlink on .NET Core elsewhere. Not verified off Windows.
    $reparse = [System.IO.FileAttributes]::ReparsePoint
    # The link's own attributes first: a reparse point at the ledger path is rejected before
    # anything opens it (the open would follow it, to a network path perhaps). A failed read of
    # them falls through to the open, and the $fi check below is then the only one.
    if (Test-CoordLeafIsLink $full) { return [pscustomobject]@{ Ok = $false; Error = 'the ledger is a symbolic link or another reparse point' } }
    # The open decides, not FileInfo.Exists: that can be false for a ledger this user is
    # denied, which then read as "no ledger file there". Unreadable is set so a caller can
    # tell "cannot look" from "not trusted".
    $state = Get-CoordFileState $full
    if ($state -eq 'missing' -or ($state -eq 'unreadable' -and [System.IO.Directory]::Exists($full))) {
        return [pscustomobject]@{ Ok = $false; Missing = $true; Error = 'no ledger file there (missing, or a folder)' }
    }
    if ($state -eq 'unreadable') {
        return [pscustomobject]@{ Ok = $false; Unreadable = $true; Error = "cannot read the ledger ${full} (access denied, or the open failed)" }
    }
    $fi = [System.IO.FileInfo]::new($full)
    if ($fi.Attributes -band $reparse) { return [pscustomobject]@{ Ok = $false; Error = 'the ledger is a symbolic link or another reparse point' } }
    foreach ($d in @($dotClaude, $coordDir)) {
        $di = [System.IO.DirectoryInfo]::new($d)
        if (-not $di.Exists) { return [pscustomobject]@{ Ok = $false; Error = "$d is not a folder" } }
        if ($di.Attributes -band $reparse) { return [pscustomobject]@{ Ok = $false; Error = "$d is a junction or symbolic link" } }
    }
    $rel = '.claude/coordination/' + [System.IO.Path]::GetFileName($full)
    $lsArgs = @('--icase-pathspecs', 'ls-files', '-s', '--', '.claude', '.claude/coordination', $rel)
    # 8.3 short names exist on Windows only; elsewhere neither the two globs
    # nor the component check below run. Not verified off Windows.
    if ($win) { $lsArgs += @(':(glob)**/*~[0-9]*', ':(glob)**/*~[0-9]*/**') }
    $ls = Invoke-CoordGitWith $Git $main $lsArgs
    if ($null -eq $ls -or $ls.Code -ne 0) { return [pscustomobject]@{ Ok = $false; Error = "git ls-files failed in $main (exit $(if ($ls) { $ls.Code }))" } }
    foreach ($en in @($ls.Out)) {
        $enPath = ([string]$en -split "`t", 2)[-1]
        if ($enPath -ieq '.claude' -or $enPath -ieq '.claude/coordination' -or $enPath -ieq $rel) {
            return [pscustomobject]@{ Ok = $false; Error = "git tracks $enPath (a ledger shipped in a repo is not used)" }
        }
        # A path with an 8.3-style component (CLAUDE~1, COORDI~1) may open as
        # .claude\coordination on NTFS: fail closed.
        if ($win -and (Test-CoordShortNameAlias $enPath)) { return [pscustomobject]@{ Ok = $false; Error = "git tracks $enPath, an 8.3-style name that may open as .claude\coordination" } }
    }
    return [pscustomobject]@{ Ok = $true; Error = $null }
}

# Splits one markdown table row into cells: outer pipes removed, split on '|'
# not preceded by a backslash, '\|' unescaped, backticks removed, trimmed.
function Split-CoordTableRow([string]$Row) {
    $t = $Row.Trim()
    if ($t.StartsWith('|')) { $t = $t.Substring(1) }
    if ($t.EndsWith('|') -and -not $t.EndsWith('\|')) { $t = $t.Substring(0, $t.Length - 1) }
    $parts = [regex]::Split($t, '(?<!\\)\|')
    return , ([string[]]@($parts | ForEach-Object { ($_.Replace('\|', '|') -replace '`', '').Trim() }))
}

# The ledger's `## Tracks` table as objects with the properties Track, Repo,
# Session, Model, Cwd, Branch, Scope, PR, Status (missing optional columns are
# '').
# Columns are found by header name, any order. Throws (naming the ledger) on a
# missing Repo, Branch or Scope column, a row whose cell count differs from the
# header, a section with no table, and a table that can be read only in part
# (Get-CoordTracksFault). No `## Tracks` section, or a table with no data rows:
# no output.
# Rows are written to the pipeline one by one: wrap the call in @(...).
# Also throws when the ledger path is a symbolic link or another reparse point (checked before the open).
function Read-CoordLedgerTracks {
    param([string]$Path)
    if (Test-CoordLeafIsLink $Path) { throw "the ledger $Path is a symbolic link or another reparse point" }
    $text = [System.IO.File]::ReadAllText($Path, [System.Text.Encoding]::UTF8)
    $st = Get-CoordTracksScan $text
    if (-not $st.Heading) { return }
    $fault = Get-CoordTracksFault $st $Path
    if ($fault) { throw $fault }
    if ($st.Rows.Count -eq 0) { throw "the ## Tracks section of $Path holds no table" }
    return (ConvertFrom-CoordTracksRows $st.Rows $Path)
}

# The row parser Read-CoordLedgerTracks and Read-CoordLedgerTracksBounded
# share: $Rows are the Tracks table's lines, the header first. Throws as
# Read-CoordLedgerTracks documents; writes the rows to the pipeline.
function ConvertFrom-CoordTracksRows {
    param($Rows, [string]$Path)
    $head = Split-CoordTableRow $Rows[0]
    $idx = @{}
    for ($k = 0; $k -lt $head.Length; $k++) {
        $name = $head[$k]
        if ($name -and -not $idx.ContainsKey($name)) { $idx[$name] = $k }
    }
    foreach ($req in 'Repo', 'Branch', 'Scope') {
        if (-not $idx.ContainsKey($req)) { throw "ledger ${Path}: the Tracks table has no '$req' column" }
    }
    $result = New-Object System.Collections.Generic.List[object]
    for ($j = 1; $j -lt $rows.Count; $j++) {
        $raw = $rows[$j]
        if ($raw -match '^[\s|:-]+$' -and $raw.Contains('-')) { continue }
        $cells = Split-CoordTableRow $raw
        if ($cells.Length -ne $head.Length) {
            throw "ledger ${Path}: Tracks row $j has $($cells.Length) cells, the header has $($head.Length)"
        }
        $o = [ordered]@{}
        foreach ($col in 'Track', 'Repo', 'Session', 'Model', 'Cwd', 'Branch', 'Scope', 'PR', 'Status') {
            $o[$col] = if ($idx.ContainsKey($col)) { $cells[$idx[$col]] } else { '' }
        }
        $result.Add([pscustomobject]$o)
    }
    return $result.ToArray()
}

# The section scan both readers share, one line at a time (Add-CoordTracksLine). Heading: the `## Tracks` line was seen; Rows: the
# table's lines, the header first; Ended: the table is over (the first other line after its rows, or a `# ` or `## ` line); Closed:
# the section is over (the next `## ` heading), or a fault was found; Line: the lines seen so far; Fault and FaultLine: why the table can be
# read only in part, and where. The table is over at Ended, but whether it was whole is known only at Closed or the end of the file, and after Test-CoordTracksRest.
# $Section is the table's own section: Get-CoordBaselineCi reads the `## Baseline` table through the same scan.
function New-CoordTracksScan([string]$Section = 'Tracks') { return @{ Section = $Section; Heading = $false; Ended = $false; Closed = $false; Cols = 0; Line = 0; Fault = ''; FaultLine = 0; Rows = (New-Object System.Collections.Generic.List[string]) } }
function Add-CoordTracksLine($S, [string]$Line) {
    $S['Line'] = 1 + [int]$S['Line']
    if (-not $S.Heading) {
        if ($Line -match ('^##\s+' + $S.Section + '\s*$')) { $S.Heading = $true }
        return
    }
    if ($Line -match '^##\s') { $S.Ended = $true; $S['Closed'] = $true; return }
    if ($Line.TrimStart().StartsWith('|')) {
        if (-not $S.Ended) { $S.Rows.Add($Line); return }
        $S['Fault'] = 'split'
    }
    else {
        if ($S.Rows.Count -eq 0 -and $Line -notmatch '^#\s') { return }
        # A row that lost its leading pipe: right below the table any line with a pipe, further down one with a cell for every column.
        if ($S.Rows.Count -gt 0 -and $Line.Contains('|')) {
            if (-not $S.Ended) { $S['Fault'] = 'pipe' }
            else {
                if (-not $S['Cols']) { $S['Cols'] = (Split-CoordTableRow $S.Rows[0]).Length }
                # The count of pipes first: splitting is slow, and most notes have too few.
                if ($Line.Split([char]'|').Length -ge $S['Cols'] -and (Split-CoordTableRow $Line).Length -eq $S['Cols']) { $S['Fault'] = 'row' }
            }
        }
        $S.Ended = $true
    }
    if ($S['Fault']) { $S['FaultLine'] = $S['Line']; $S['Closed'] = $true }
}

# Rows behind the heading that ends the section, a stray one in the middle of the table for example, and a second heading of the same name:
# $Rest is the text from that heading on. A table line there with as many cells as the table's header is taken for a row of it.
function Test-CoordTracksRest($S, [string]$Rest) {
    if ($S.Fault -or $S.Rows.Count -eq 0) { return }
    $cols = (Split-CoordTableRow $S.Rows[0]).Length
    $text = $Rest -replace '\r\n?', "`n"
    # A row has at least as many pipes as cells; the pattern asks for them, since splitting every table line is slow.
    foreach ($m in [regex]::Matches($text, '(?im)^(?:(?<h>##[^\S\n]+' + $S.Section + '[^\S\n]*)|[^\S\n]*\|(?:[^|\n]*\|){' + ($cols - 1) + '}.*)$')) {
        if (-not $m.Groups['h'].Success -and (Split-CoordTableRow $m.Value).Length -ne $cols) { continue }
        $S.Fault = if ($m.Groups['h'].Success) { 'twice' } else { 'behind' }
        $S.FaultLine = $S.Line + $text.Substring(0, $m.Index).Split([char]10).Length - 1
        return
    }
}

# The whole scan of a ledger's text.
function Get-CoordTracksScan([string]$Text, [string]$Section = 'Tracks') {
    $st = New-CoordTracksScan $Section
    $lines = $Text -split '\r\n|\r|\n'
    for ($k = 0; $k -lt $lines.Length; $k++) {
        Add-CoordTracksLine $st $lines[$k]
        if ($st.Closed) { Test-CoordTracksRest $st ($lines[$k..($lines.Length - 1)] -join "`n"); break }
    }
    return $st
}

# Why the scanned table can be read only in part, '' when it is whole. Its rows are never used then: the ones left out would be
# missing with no word. The kinds: a split table, a lost pipe
# right below it ('pipe') or further down ('row'), a second heading ('twice'), and rows behind another heading ('behind').
function Get-CoordTracksFault($S, [string]$Path) {
    if ($S.Fault -eq 'split') { return "the ## $($S.Section) table of $Path is split, or stands below a '# ' line (rows from line $($S.FaultLine) on would be dropped)" }
    if ($S.Fault -eq 'pipe') { return "line $($S.FaultLine) of $Path, right below the ## $($S.Section) table, holds a pipe: a row without its leading pipe, or a note that needs a blank line above it" }
    if ($S.Fault -eq 'row') { return "line $($S.FaultLine) of $Path, below the ## $($S.Section) table, has a cell for every column: a row without its leading pipe" }
    if ($S.Fault -eq 'twice') { return "line $($S.FaultLine) of $Path is a second '## $($S.Section)' heading (the rows below it would be dropped)" }
    if ($S.Fault -eq 'behind') { return "line $($S.FaultLine) of $Path, below the heading that ends the ## $($S.Section) section, reads as a row of its table (it would be dropped)" }
    return ''
}

# The ledger's Tracks table as the scope guard reads it: lines from the top,
# through a handle that lets a writer keep the file open, within the first
# 1 MiB (1048576 bytes). Line by line it goes to the next `## ` heading; the
# text behind that is searched in one step, for what Test-CoordTracksRest names.
# Malformed (Ok = $false, Error says why; never used in part): no `## Tracks`
# heading in what was read, no table in the section, a table not ended within
# the 1 MiB or before the end of the file (the newline that ends the file's
# last line is no line of its own), a section not ended within the 1 MiB (a
# split table could go on behind it), and what Read-CoordLedgerTracks throws on
# (a table that can be read only in part, a missing Repo, Branch or Scope column, a ragged row, a ledger path that is a
# symbolic link or another reparse point: refused before the open). A table with a
# header row and no data rows is Ok with no rows. Returns { Ok; Rows (the
# objects Read-CoordLedgerTracks returns); TimedOut; Error }.
# -TimeoutMs (default: no bound): each chunk read is waited on for the time
# left from the call's start (Read-CoordStreamBounded; the line handling between
# reads is not interrupted); when the time runs out, or TimeoutMs is 0 or less
# (then nothing is read), the result is Ok = $false, TimedOut = $true, Error
# 'read timed out after <ms> ms'.
function Read-CoordLedgerTracksBounded {
    param([string]$Path, [int]$TimeoutMs = 0)
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $cap = 1048576
    $bounded = $PSBoundParameters.ContainsKey('TimeoutMs')
    $timedOut = [pscustomobject]@{ Ok = $false; Rows = @(); TimedOut = $true; Error = "read timed out after $TimeoutMs ms" }
    if ($bounded -and $TimeoutMs -le 0) { return $timedOut }
    if (Test-CoordLeafIsLink $Path) { return [pscustomobject]@{ Ok = $false; Rows = @(); TimedOut = $false; Error = "the ledger $Path is a symbolic link or another reparse point" } }
    try { $fs = Open-CoordReadStream $Path $bounded }
    catch { return [pscustomobject]@{ Ok = $false; Rows = @(); TimedOut = $false; Error = "cannot open ${Path}: $($_.Exception.Message)" } }
    $late = $false
    $st = New-CoordTracksScan
    $rest = ''
    try {
        $total = $fs.Length
        $limit = [int][Math]::Min($total, [long]$cap)
        $buf = New-Object byte[] $limit
        $utf8 = New-Object System.Text.UTF8Encoding($false)
        $have = 0
        $pos = 0
        $eof = $false
        while (-not $st.Fault) {
            if ($have -lt $limit) {
                $readArgs = @{ Stream = $fs; MaxBytes = [int][Math]::Min(65536, $limit - $have) }
                if ($bounded) { $readArgs['TimeoutMs'] = $TimeoutMs - [int]$sw.ElapsedMilliseconds }
                $rd = Read-CoordStreamBounded @readArgs
                if ($rd.TimedOut) { $late = $true; break }
                if (-not $rd.Ok) { throw $rd.Error }
                $n = $rd.Bytes.Length
                if ($n -eq 0) { $eof = $true }
                else {
                    [Array]::Copy($rd.Bytes, 0, $buf, $have, $n)
                    if ($have -eq 0 -and $n -ge 3 -and $buf[0] -eq 0xEF -and $buf[1] -eq 0xBB -and $buf[2] -eq 0xBF) { $pos = 3 }
                    $have += $n
                }
            }
            # Every complete (LF-ended) line read so far; a CR before the LF is
            # part of the line end, a CR elsewhere ends a line too.
            while (-not $st.Closed -and $pos -lt $have) {
                $lf = [Array]::IndexOf($buf, [byte]10, $pos, $have - $pos)
                if ($lf -lt 0) { break }
                $line = $utf8.GetString($buf, $pos, $lf - $pos)
                $pos = $lf + 1
                if ($line.EndsWith("`r")) { $line = $line.Substring(0, $line.Length - 1) }
                $parts = $line.Split([char]13)
                for ($k = 0; $k -lt $parts.Length; $k++) { Add-CoordTracksLine $st $parts[$k]; if ($st.Closed) { $rest = $parts[$k..($parts.Length - 1)] -join "`n"; break } }
            }
            if ($st.Fault -or $eof -or $have -ge $limit) { break }
        }
        # The whole file is in hand: its last line, when it has no LF, is a line.
        if (-not $late -and -not $st.Closed -and $total -le $cap -and $pos -lt $have) {
            $parts = $utf8.GetString($buf, $pos, $have - $pos).Split([char]13)
            $pos = $have
            for ($k = 0; $k -lt $parts.Length; $k++) { Add-CoordTracksLine $st $parts[$k]; if ($st.Closed) { $rest = $parts[$k..($parts.Length - 1)] -join "`n"; break } }
        }
        if (-not $late -and $st.Closed) { Test-CoordTracksRest $st ($rest + "`n" + $utf8.GetString($buf, $pos, $have - $pos)) }
    }
    catch { return [pscustomobject]@{ Ok = $false; Rows = @(); TimedOut = $false; Error = "cannot read ${Path}: $($_.Exception.Message)" } }
    finally { $fs.Dispose() }
    if ($late) { return $timedOut }
    $where = if ($total -gt $cap) { 'within the first 1 MiB of' } else { 'in' }
    if (-not $st.Heading) { return [pscustomobject]@{ Ok = $false; Rows = @(); TimedOut = $false; Error = "no '## Tracks' heading $where $Path" } }
    $fault = Get-CoordTracksFault $st $Path
    if ($fault) { return [pscustomobject]@{ Ok = $false; Rows = @(); TimedOut = $false; Error = $fault } }
    if (-not $st.Ended) {
        $why = if ($total -gt $cap) { "the ## Tracks table of $Path does not end within the first 1 MiB" } else { "the ## Tracks table of $Path runs to the end of the file with no line after it" }
        return [pscustomobject]@{ Ok = $false; Rows = @(); TimedOut = $false; Error = $why }
    }
    if ($st.Rows.Count -eq 0) { return [pscustomobject]@{ Ok = $false; Rows = @(); TimedOut = $false; Error = "the ## Tracks section of $Path holds no table" } }
    if (-not $st.Closed -and $total -gt $cap) { return [pscustomobject]@{ Ok = $false; Rows = @(); TimedOut = $false; Error = "the ## Tracks section of $Path does not end within the first 1 MiB, so its table may go on behind that" } }
    try { $parsed = @(ConvertFrom-CoordTracksRows $st.Rows $Path) }
    catch { return [pscustomobject]@{ Ok = $false; Rows = @(); TimedOut = $false; Error = $_.Exception.Message } }
    return [pscustomobject]@{ Ok = $true; Rows = [object[]]$parsed; TimedOut = $false; Error = $null }
}

# A Tracks row is finished (terminal) when the FIRST word of its Status cell is
# MERGED or DONE, upper case and a whole word; anything else is live. A
# substring test would read "NOT MERGED" as finished and switch off a live
# "running; round 1 DONE". The one test every coordinate script uses.
function Test-CoordRowTerminal([string]$Status) {
    return ([string]$Status -cmatch '^\s*(MERGED|DONE)(?=$|[\s.,;:()])')
}

# The Status vocabulary: the first word coord-set.ps1 -State writes, mapped to
# the group coord-status.ps1 files the row under. One ordered list, so the
# writer and the board cannot drift; the copies in SKILL.md and
# ledger-template.md are prose, pinned to this list by coord-set.test.ps1 S22.
function Get-CoordStateWords {
    $m = [ordered]@{}
    $m['QUEUED'] = 'queued'; $m['BRIEFED'] = 'waiting'; $m['RUNNING'] = 'running'; $m['PR-OPEN'] = 'running'
    $m['WAIT-USER'] = 'waiting'; $m['WAIT-SLOT'] = 'waiting'; $m['WAIT-QUOTA'] = 'waiting'; $m['BLOCKED'] = 'blocked'
    $m['MERGED'] = 'done'; $m['DONE'] = 'done'
    return $m
}

# Which of $Repos a ledger Repo cell names. A cell with a path separator or a
# drive colon is a full path (compared after GetFullPath, trailing separators
# trimmed, as Get-CoordPathComparison says: ignoring case on Windows). A bare
# folder name (compared the same way) matches only when exactly one
# repo has that leaf; several -> Ambiguous. Returns { Match; Ambiguous }.
function Resolve-CoordLedgerRepo {
    param([string]$Cell, [string[]]$Repos)
    $cell = $Cell.Trim()
    if (-not $cell) { return [pscustomobject]@{ Match = $null; Ambiguous = $false } }
    $cmp = Get-CoordPathComparison
    if ($cell -match '[\\/:]') {
        $want = ConvertTo-CoordFullPath $cell
        foreach ($r in $Repos) {
            if ([string]::Equals((ConvertTo-CoordFullPath $r), $want, $cmp)) {
                return [pscustomobject]@{ Match = $r; Ambiguous = $false }
            }
        }
        return [pscustomobject]@{ Match = $null; Ambiguous = $false }
    }
    $hits = @($Repos | Where-Object { [string]::Equals((Split-Path -Leaf (ConvertTo-CoordFullPath $_)), $cell, $cmp) })
    if ($hits.Count -eq 1) { return [pscustomobject]@{ Match = $hits[0]; Ambiguous = $false } }
    return [pscustomobject]@{ Match = $null; Ambiguous = ($hits.Count -gt 1) }
}

# A ledger Repo cell as one rooted full path, or $null. Windows: a drive letter
# with a separator, or a UNC share. Elsewhere (not verified): a path that starts
# with one '/' (a leading '//' is a network path). Either way no list separator
# (, ;) and no annotation in parentheses. Anything else is $null and is never
# resolved against the process directory (`Fx\x`, `C:x` or `/c/x` would each
# name some folder, and the row would silently drop out of LIVE TRACKS and
# NOT yours).
function ConvertTo-CoordRootedPath([string]$Path) {
    $p = ([string]$Path).Trim()
    if (Test-CoordWindows) {
        if ($p -notmatch '^(?:[A-Za-z]:[\\/]|\\\\[^\\/]+[\\/][^\\/]+)') { return $null }
    }
    elseif ($p -notmatch '^/(?!/)') { return $null }
    if ($p -match '[,;()]') { return $null }
    # \\?\ and \\.\ (device paths) look like a UNC share to the test above but
    # name no share; and a drive root alone would lose its separator below
    # (C:\ -> C:, which is drive-relative).
    if ($p -match '^\\\\[?.][\\/]') { return $null }
    try { $full = ConvertTo-CoordFullPath $p } catch { return $null }
    if ($full -match '^[A-Za-z]:\z' -or $full -match '^\\\\[?.][\\/]') { return $null }
    return $full
}

# Whether a full path is on a local fixed disk, as { Ok; Type } (the guard binds
# a row by its Repo path, so a network or removable one cannot be bound).
# Windows: not UNC and a DriveInfo type of Fixed. Elsewhere (not verified): any
# path that does not start with '//'.
function Test-CoordLocalFixedPath([string]$FullPath) {
    if (Test-CoordWindows) {
        if ($FullPath.StartsWith('\\')) { return [pscustomobject]@{ Ok = $false; Type = 'Network' } }
        $type = 'unknown'
        try { $type = [string]([System.IO.DriveInfo]::new([System.IO.Path]::GetPathRoot($FullPath))).DriveType } catch { }
        return [pscustomobject]@{ Ok = ($type -eq 'Fixed'); Type = $type }
    }
    if ($FullPath.StartsWith('//')) { return [pscustomobject]@{ Ok = $false; Type = 'Network' } }
    return [pscustomobject]@{ Ok = $true; Type = 'Local' }
}

# Scope cell or -Scope argument -> { Globs; Problems }. Separators: comma,
# semicolon, whitespace. Backticks removed; backslashes become '/'; a leading './'
# or '/' is dropped; a trailing '/' means everything below ('dir/' = 'dir/**').
# Problems says which items cannot be read:
#   - an item with a brace: braces are not expanded, and one split at its comma
#     would lose an exclusion or grant something else. One glob per folder; a
#     folder whose own name holds a brace is written with '?' or '*';
#   - a '!' anywhere but at the start of an item, or with nothing after it (a
#     space after the '!' too), and the full-width '!' (U+FF01) anywhere;
#   - an exclusion that would not exclude what it seems to: an empty part, a part
#     ending in a dot ('.' and '..' too), one of : " < > |, a control or invisible
#     character, a single quote at either end, parentheses round the whole of it,
#     or a parenthesis that is only opened or only closed (known limit: missed
#     when the same item also holds a matched pair, '!src/(auth)/private/**)';
#     that exclusion then matches nothing, with no word).
# Such an item, dropped or taken as it stands, could let through what an
# exclusion was written to protect, so with any problem Globs is '!**' alone:
# nothing is in scope then, for every caller, and no other glob is matched.
# Not seen as a problem: '[ab]' is literal text (a folder can be called [id]);
# '!dir' excludes that one path, not what is below it; a space inside a name
# ends the item.
function ConvertFrom-CoordScope {
    param([string[]]$Scope)
    $globs = New-Object System.Collections.Generic.List[string]
    $problems = New-Object System.Collections.Generic.List[string]
    foreach ($s in $Scope) {
        foreach ($token in ([string]$s -replace '`', '') -split '[,;\s]+') {
            if (-not $token) { continue }
            $shown = $token
            if ($shown.Length -gt 80) { $shown = $shown.Substring(0, 77) + '...' }
            if ($token.IndexOf('{') -ge 0 -or $token.IndexOf('}') -ge 0) { $problems.Add("'$shown': braces are not read, write one glob per folder (and ? for a brace in a name)"); continue }
            $neg = $token.StartsWith('!')
            $g = $token
            if ($neg) { $g = $g.Substring(1) }
            # Not verified off Windows. There a '\' may be a literal character
            # of a file name; it is folded to '/' here all the same.
            $g = $g.Replace('\', '/')
            while ($g.StartsWith('./')) { $g = $g.Substring(2) }
            $g = $g.TrimStart('/')
            if ($g.EndsWith('/')) { $g = $g + '**' }
            if ($token.IndexOf([char]0xFF01) -ge 0) { $problems.Add("'$shown': a full-width '!' is not read, type a plain one"); continue }
            if ($g.IndexOf('!') -ge 0) { $problems.Add("'$shown': a '!' counts only as the first character of an item"); continue }
            if (-not $g) {
                if ($neg) { $problems.Add("'$shown': nothing follows the '!'") }
                continue
            }
            if ($neg -and $g -match '//|\.(?:/|\z)|[:"<>|]|[\p{Cc}\p{Cf}]|\A\(.*\)\z|\A[^(]*\)|\([^)]*\z|\A''|''\z') { $problems.Add("'$shown': this exclusion cannot be read (quotes, parentheses, a dot or an empty part where none belongs)"); continue }
            $globs.Add($(if ($neg) { '!' + $g } else { $g }))
        }
    }
    if ($problems.Count -gt 0) { $globs.Clear(); $globs.Add('!**') }
    return [pscustomobject]@{ Globs = $globs.ToArray(); Problems = $problems.ToArray() }
}

# The globs of ConvertFrom-CoordScope alone.
function Split-CoordScope {
    param([string[]]$Scope)
    return , (ConvertFrom-CoordScope $Scope).Globs
}

# One glob -> an anchored regex over a '/'-separated path (no case option of
# its own: Test-CoordInScope matches it case-sensitively unless -IgnoreCase).
# `**/` = zero or more directories, `**` elsewhere = anything (including '/'),
# `*` = anything but '/', `?` = one character but '/'.
function ConvertTo-CoordGlobRegex([string]$Glob) {
    $sb = New-Object System.Text.StringBuilder
    [void]$sb.Append('^')
    $i = 0
    while ($i -lt $Glob.Length) {
        $c = $Glob[$i]
        if ($c -eq '*' -and $i + 1 -lt $Glob.Length -and $Glob[$i + 1] -eq '*') {
            if ($i + 2 -lt $Glob.Length -and $Glob[$i + 2] -eq '/') { [void]$sb.Append('(?:.*/)?'); $i += 3 }
            else { [void]$sb.Append('.*'); $i += 2 }
            continue
        }
        if ($c -eq '*') { [void]$sb.Append('[^/]*') }
        elseif ($c -eq '?') { [void]$sb.Append('[^/]') }
        else { [void]$sb.Append([regex]::Escape([string]$c)) }
        $i++
    }
    [void]$sb.Append('\z')   # not '$': that also matches before a final LF
    return $sb.ToString()
}

# True when $Path matches at least one positive glob and no '!' glob.
# Case-sensitive; with -IgnoreCase (for the scope guard:
# NTFS paths ignore case)
# positive and '!' globs alike are matched ignoring case.
# -GitPath: $Path is a name as git has it, where '/' is the only separator. A '\'
# is then a character of the name (Windows cannot check such a file out). Folded,
# it could put the file in a folder it is not in, so it is never in scope.
function Test-CoordInScope {
    param([string]$Path, [string[]]$Globs, [switch]$IgnoreCase, [switch]$GitPath)
    if ($GitPath -and $Path.Contains('\')) { return $false }
    $opt = [System.Text.RegularExpressions.RegexOptions]::None
    if ($IgnoreCase) { $opt = [System.Text.RegularExpressions.RegexOptions]::IgnoreCase -bor [System.Text.RegularExpressions.RegexOptions]::CultureInvariant }
    # Not verified off Windows. There a '\' may be a literal character of a
    # file name; it is folded to '/' here all the same.
    $p = $Path.Replace('\', '/')
    # A path holding a control character (LF, CR, ...) is never in scope. '*' and '?' compile to [^/]* and
    # [^/], which match an LF, while '.' in '.*' and a literal name do not: a positive '*' glob could match
    # such a path that a '!' exclusion then misses, so an exclusion would fail open.
    if ($p -match '[\x00-\x1f]') { return $false }
    $in = $false
    foreach ($g in $Globs) {
        if ($g.StartsWith('!')) { continue }
        if ([regex]::IsMatch($p, (ConvertTo-CoordGlobRegex $g), $opt)) { $in = $true; break }
    }
    if (-not $in) { return $false }
    foreach ($g in $Globs) {
        if (-not $g.StartsWith('!')) { continue }
        if ([regex]::IsMatch($p, (ConvertTo-CoordGlobRegex $g.Substring(1)), $opt)) { return $false }
    }
    return $true
}

# Text that other people wrote (a file, check or branch name, a PR title), made
# safe to print on one line: a control, format or line-separator character is
# spelled out as <U+000A>; a tab stays (git prints one). U+00AD is named because
# \p{Cf} misses it in Windows PowerShell 5.1, and a surrogate pair is matched
# whole. With $Max above 0 a longer text is cut there (never inside a pair) and
# ends in '...'. For output only: a scope test or a git call gets the real text.
function Format-CoordShown([string]$Text, [int]$Max = 0) {
    $cut = ($Max -gt 0 -and $Text.Length -gt $Max)
    if ($cut) {
        if ([char]::IsHighSurrogate($Text[$Max - 1])) { $Max-- }
        $Text = $Text.Substring(0, $Max)
    }
    $Text = [regex]::Replace($Text, '[\p{Cc}\p{Cf}\p{Zl}\p{Zp}\xAD-[\t]]|[\uD800-\uDBFF][\uDC00-\uDFFF]', {
            param($m)
            if ($m.Value.Length -eq 1) { return ('<U+{0:X4}>' -f [int]$m.Value[0]) }
            if ([System.Globalization.CharUnicodeInfo]::GetUnicodeCategory($m.Value, 0) -ne [System.Globalization.UnicodeCategory]::Format) { return $m.Value }
            return ('<U+{0:X4}>' -f [char]::ConvertToUtf32($m.Value, 0))
        })
    if ($cut) { $Text += '...' }
    return $Text
}

# gh's statusCheckRollup -> { Pass; Pending; Fail } (check names). CheckRun:
# status other than COMPLETED is pending; conclusion SUCCESS, NEUTRAL or
# SKIPPED passes; anything else fails. StatusContext: SUCCESS passes, PENDING
# or EXPECTED is pending, anything else fails. An item of neither shape fails,
# and so does a null item: dropping it could leave zero checks, which reads as
# "nothing to wait for".
# $Runs (Read-CoordPrChecks): a run of GitHub Actions says something its jobs do not, because a job is a check only
# once it exists. A run that is not finished is pending (it waits, or its next job is not there yet); one that ended
# as anything but SUCCESS, NEUTRAL or SKIPPED fails (it never started, needs approval, was cancelled before it had a
# job). Named as `<workflow> (run <id>)`, and only when no check of that run says the same. A good run adds nothing:
# it is no passed check. Listed and ListedPending count the checks alone, without the runs.
# A cancelled check fails, also when a newer run replaced it: which run took its place cannot be told safely.
function Get-CoordCheckSummary {
    param($Rollup, [object[]]$Runs = @())
    $pass = New-Object System.Collections.Generic.List[string]
    $pending = New-Object System.Collections.Generic.List[string]
    $fail = New-Object System.Collections.Generic.List[string]
    foreach ($c in @($Rollup)) {
        if ($null -eq $c) { $fail.Add('<null check entry>'); continue }
        $props = $c.PSObject.Properties
        $name = if ($props['name'] -and $c.name) { [string]$c.name } elseif ($props['context'] -and $c.context) { [string]$c.context } else { '<unnamed check>' }
        if ($props['status'] -and $c.status) {
            if ([string]$c.status -ne 'COMPLETED') { $pending.Add($name) }
            elseif (@('SUCCESS', 'NEUTRAL', 'SKIPPED') -contains [string]$c.conclusion) { $pass.Add($name) }
            else { $fail.Add("$name=$($c.conclusion)") }
        }
        elseif ($props['state'] -and $c.state) {
            $st = [string]$c.state
            if ($st -eq 'SUCCESS') { $pass.Add($name) }
            elseif ($st -eq 'PENDING' -or $st -eq 'EXPECTED') { $pending.Add($name) }
            else { $fail.Add("$name=$st") }
        }
        else { $fail.Add("$name=<unknown check shape>") }
    }
    $listed = $pass.Count + $pending.Count + $fail.Count
    $listedPending = $pending.Count
    foreach ($run in $Runs) {
        $done = [string]$run.Status -ceq 'COMPLETED'
        $good = @('SUCCESS', 'NEUTRAL', 'SKIPPED') -ccontains [string]$run.Conclusion
        if ($done -and $good) { continue }
        $said = @(@($Rollup) | Where-Object {
                $null -ne $_ -and $_.PSObject.Properties['checkSuite'] -and $_.checkSuite -and [string]$_.checkSuite.databaseId -ceq [string]$run.SuiteId -and
                $(if ($done) { $_.status -eq 'COMPLETED' -and @('SUCCESS', 'NEUTRAL', 'SKIPPED') -notcontains [string]$_.conclusion } else { $_.status -ne 'COMPLETED' })
            }).Count
        if ($said) { continue }
        $name = "$(if ($run.Name) { $run.Name } else { '<unnamed workflow>' }) ($(if ($run.Id) { "run $($run.Id)" } else { "check suite $($run.SuiteId)" }))"
        if ($done) { $fail.Add("$name=$($run.Conclusion)") } else { $pending.Add($name) }
    }
    return [pscustomobject]@{ Pass = $pass.ToArray(); Pending = $pending.ToArray(); Fail = $fail.ToArray(); Listed = $listed; ListedPending = $listedPending }
}

# Whether the repo $Repo (its main checkout) has CI, from the CI cell of the
# ledger's `## Baseline` row. Returns { Ci = none | yes | unknown; Why }.
# 'none' is the one answer that lets a PR with no checks be READY, so it must
# be proven: exactly one Baseline row names this repo, no Baseline row has a
# Repo cell that is doubtful (neither a clean folder name nor one rooted path,
# or a folder name two known repos share, as coord-brief reads the Baseline),
# the table has a CI column, and the cell is `none`, in any case. `yes` is the
# same cell reading `yes`; every other outcome (no ledger, no row, two rows,
# a doubtful row, an odd cell) is 'unknown', with the reason in Why, and
# callers treat 'unknown' as 'yes'. A Repo cell is a folder name or a full
# path; the known repos are $Repo and the rooted Repo cells of the Tracks
# table (a Tracks table that cannot be read is 'unknown': it is the evidence
# a shared folder name is told apart by). A header that repeats a column name,
# in any case (blank names aside), is 'unknown', and so is a table that can be read
# only in part (Get-CoordTracksFault names the ways). Known limit: only a path in the
# Tracks table tells two checkouts of one folder name apart, so with a Baseline
# row written as a bare folder name, a second checkout of that name that has no
# Tracks row cannot be seen. Write the Baseline Repo cell as a full path when
# two checkouts share a folder name. Never throws.
function Get-CoordBaselineCi {
    param([string]$LedgerPath, [string]$Repo)
    try {
        if (-not $LedgerPath -or -not (Test-Path -LiteralPath $LedgerPath -PathType Leaf)) { return [pscustomobject]@{ Ci = 'unknown'; Why = 'no ledger' } }
        $cmp = Get-CoordPathComparison
        $known = New-Object System.Collections.Generic.List[string]
        $known.Add((ConvertTo-CoordFullPath $Repo))
        try {
            foreach ($t in @(Read-CoordLedgerTracks $LedgerPath)) {
                $p = ConvertTo-CoordRootedPath $t.Repo
                if (-not $p) { continue }
                $dup = $false
                foreach ($k in $known) { if ([string]::Equals($k, $p, $cmp)) { $dup = $true; break } }
                if (-not $dup) { $known.Add($p) }
            }
        }
        catch { return [pscustomobject]@{ Ci = 'unknown'; Why = "the Tracks table could not be read: $($_.Exception.Message)" } }
        # A row left out may be the one of this repo, or a newer one.
        $scan = Get-CoordTracksScan ([System.IO.File]::ReadAllText($LedgerPath, [System.Text.Encoding]::UTF8)) 'Baseline'
        $fault = Get-CoordTracksFault $scan $LedgerPath
        if ($fault) { return [pscustomobject]@{ Ci = 'unknown'; Why = $fault } }
        $head = $null
        $mine = New-Object System.Collections.Generic.List[object]
        $doubt = $null
        foreach ($l in $scan.Rows) {
            $cells = Split-CoordTableRow $l
            if (-not $head) {
                $head = $cells
                $names = @($head | Where-Object { $_ } | ForEach-Object { $_.ToLowerInvariant() })
                if (@($names | Select-Object -Unique).Count -ne $names.Count) { $doubt = 'the Baseline table repeats a column name' }
                continue
            }
            if ($l -match '^[\s|:-]+$' -and $l.Contains('-')) { continue }
            if ($cells.Length -ne $head.Length) { $doubt = 'a Baseline row does not have one cell per column'; continue }
            $o = @{}
            for ($k = 0; $k -lt $head.Length; $k++) { if (-not $o.ContainsKey($head[$k])) { $o[$head[$k]] = $cells[$k] } }
            $cell = ([string]$o['Repo']).Trim()
            if ($cell -notmatch '^[A-Za-z0-9._-]+$' -and -not (ConvertTo-CoordRootedPath $cell)) { $doubt = "a Baseline Repo cell is doubtful ('$cell')"; continue }
            $res = Resolve-CoordLedgerRepo $cell $known.ToArray()
            if ($res.Ambiguous) { $doubt = "the Baseline Repo cell '$cell' fits several repos"; continue }
            if ($res.Match -and [string]::Equals((ConvertTo-CoordFullPath $res.Match), $known[0], $cmp)) { $mine.Add($o) }
        }
        if (-not $head) { return [pscustomobject]@{ Ci = 'unknown'; Why = 'no Baseline table' } }
        if ($head -cnotcontains 'CI') { return [pscustomobject]@{ Ci = 'unknown'; Why = 'the Baseline table has no CI column' } }
        if ($doubt) { return [pscustomobject]@{ Ci = 'unknown'; Why = $doubt } }
        if ($mine.Count -ne 1) { return [pscustomobject]@{ Ci = 'unknown'; Why = "$($mine.Count) Baseline rows name this repo (one is needed)" } }
        $v = ([string]$mine[0]['CI']).Trim()
        if ($v -ieq 'none') { return [pscustomobject]@{ Ci = 'none'; Why = $null } }
        if ($v -ieq 'yes') { return [pscustomobject]@{ Ci = 'yes'; Why = $null } }
        return [pscustomobject]@{ Ci = 'unknown'; Why = "the Baseline CI cell is '$v', neither yes nor none" }
    }
    catch { return [pscustomobject]@{ Ci = 'unknown'; Why = "the Baseline could not be read: $($_.Exception.Message)" } }
}

# One path as git prints it with core.quotepath=off -> the real name. A name with
# a control character, a double quote or a backslash comes in double quotes with
# C escapes (\r, \", \\, \033); any other name comes as it is.
function ConvertFrom-CoordGitPath([string]$Shown) {
    if ($Shown -notmatch '^".*"\z') { return $Shown }
    $names = @{ a = 7; b = 8; t = 9; n = 10; v = 11; f = 12; r = 13 }
    return [regex]::Replace($Shown.Substring(1, $Shown.Length - 2), '\\([0-7]{3}|.)', {
            param($m)
            $e = $m.Groups[1].Value
            if ($e.Length -eq 3) { return [string][char][Convert]::ToInt32($e, 8) }
            if ($names.ContainsKey($e)) { return [string][char]$names[$e] }
            return $e
        })
}

# Files changed on $Head since its merge base with $Base. --no-renames lists a
# rename as a deletion plus an addition, so a move out of a foreign path
# cannot hide behind its new name. Local git, so gh's 100-file cap on `files`
# does not apply. --ignore-submodules=none lists a moved submodule also when
# .gitmodules or the config tells git to ignore it. Returns { Ok; Files; Error }.
# No -z: PowerShell takes a carriage return in git's output for a line end, so
# a name holding one would come back changed. Without it git writes such a name
# in quotes with C escapes, one per line, and ConvertFrom-CoordGitPath reads it
# back. --name-status, not --name-only: Windows PowerShell 5.1 drops a byte order
# mark at the start of git's output, so the output must not start with a name; a
# line that is not a status and a name is an error. Pass $Base as a full ref
# (refs/remotes/origin/<b>): a local branch or tag named origin/<b> would
# otherwise win the name lookup.
function Get-CoordChangedFiles {
    param([string]$Repo, [string]$Base, [string]$Head)
    $r = Invoke-CoordGit $Repo @('-c', 'core.quotepath=off', 'diff', '--name-status', '--no-renames', '--ignore-submodules=none', "$Base...$Head")
    if ($r.Code -ne 0) { return [pscustomobject]@{ Ok = $false; Files = @(); Error = "git diff $Base...$Head failed (exit $($r.Code))" } }
    $files = New-Object System.Collections.Generic.List[string]
    foreach ($line in $r.Out) {
        if (-not $line) { continue }
        if ($line -cnotmatch '\A[A-Z]\t(.+)\z') { return [pscustomobject]@{ Ok = $false; Files = @(); Error = "git diff $Base...$Head printed a list that cannot be read" } }
        $files.Add((ConvertFrom-CoordGitPath $Matches[1]))
    }
    return [pscustomobject]@{ Ok = $true; Files = $files.ToArray(); Error = $null }
}

# `git merge-tree --write-tree` (git 2.38+): what merging $Head into $Base
# would conflict on. It changes no ref, index or working tree, but it does
# write tree and blob objects into .git/objects. Pass $Base as a full ref.
# Returns { State = clean | conflicts | failed; Files }.
function Get-CoordConflictPreview {
    param([string]$Repo, [string]$Base, [string]$Head)
    $r = Invoke-CoordGit $Repo @('-c', 'core.quotepath=off', 'merge-tree', '--write-tree', '--name-only', '--no-messages', $Base, $Head)
    if ($r.Code -eq 0) { return [pscustomobject]@{ State = 'clean'; Files = @() } }
    if ($r.Code -eq 1 -and $r.Out.Count -ge 1 -and (Test-CoordSha40 $r.Out[0].Trim())) {
        # Not Sort-Object -Unique: it takes two names that differ only by case or an invisible character for one.
        $seen = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::Ordinal)
        $files = @($r.Out | Select-Object -Skip 1 | Where-Object { $_ -and $seen.Add($_) } | Sort-Object)
        return [pscustomobject]@{ State = 'conflicts'; Files = [string[]]$files }
    }
    return [pscustomobject]@{ State = 'failed'; Files = @() }
}

# Runs gh and parses its JSON. Returns { Ok; Data; Error }. A non-zero exit,
# empty output or unparseable JSON is Ok = $false, never empty data.
function Invoke-CoordGhJson {
    param([string[]]$GhArgs)
    $prev = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $out = @(& gh @GhArgs 2>$null)
        $code = $LASTEXITCODE
    }
    catch { return [pscustomobject]@{ Ok = $false; Data = $null; Error = "gh could not be run: $_" } }
    finally { $ErrorActionPreference = $prev }
    if ($code -ne 0) { return [pscustomobject]@{ Ok = $false; Data = $null; Error = "gh $($GhArgs[0]) $($GhArgs[1]) failed (exit $code)" } }
    $json = ($out -join "`n").Trim()
    if (-not $json) { return [pscustomobject]@{ Ok = $false; Data = $null; Error = "gh $($GhArgs[0]) $($GhArgs[1]) printed nothing" } }
    try { $data = ConvertFrom-Json -InputObject $json -ErrorAction Stop }
    catch { return [pscustomobject]@{ Ok = $false; Data = $null; Error = "gh $($GhArgs[0]) $($GhArgs[1]) printed invalid JSON" } }
    return [pscustomobject]@{ Ok = $true; Data = $data; Error = $null }
}

# The repository behind an origin address: { Ok; HostName; Owner; Name; Error }. A github.com address is read as it
# stands; any other one (a company server, ssh.github.com, a user name in the address) is asked of gh. gh does not know
# the aliases of an ssh config: such an address could not be checked with `gh pr view --repo` either. An address
# without a slash or backslash is refused: gh would take it for a repository of the user.
function Get-CoordOriginRepo {
    param([string]$OriginUrl, [scriptblock]$Gh)
    $m = [regex]::Match($OriginUrl.Trim(), '\A(?:https://github\.com/|git@github\.com:|ssh://git@github\.com/)([A-Za-z0-9-]{1,39})/([A-Za-z0-9._-]{1,100}?)(?:\.git)?/?\z')
    if ($m.Success) { return [pscustomobject]@{ Ok = $true; HostName = 'github.com'; Owner = $m.Groups[1].Value; Name = $m.Groups[2].Value; Error = $null } }
    $no = { param([string]$Why) [pscustomobject]@{ Ok = $false; HostName = ''; Owner = ''; Name = ''; Error = $Why } }
    if ($OriginUrl -notmatch '[\\/]') { return (& $no "the origin address '$OriginUrl' names no owner") }
    $r = & $Gh @('repo', 'view', $OriginUrl, '--json', 'name,owner,url')
    if (-not $r.Ok) { return (& $no $r.Error) }
    $server = [regex]::Match([string]$r.Data.url, '\Ahttps://([A-Za-z0-9.-]+)(?::\d+)?/')
    $owner = [string]$r.Data.owner.login
    $name = [string]$r.Data.name
    if ($r.Data -is [array] -or -not $owner -or -not $name -or -not $server.Success) { return (& $no 'gh repo view did not name the repository of origin') }
    return [pscustomobject]@{ Ok = $true; HostName = $server.Groups[1].Value; Owner = $owner; Name = $name; Error = $null }
}

# One reading of a pull request: { Ok; Pr; Runs; Error }. Pr has the fields of `gh pr view` that Test-CoordPrView
# and the callers read, statusCheckRollup as a list included; Runs are the GitHub Actions runs of its head commit,
# { SuiteId; Id; Name; Status; Conclusion }, with or without a job. Both come from the same answer: `gh pr view` shows no run
# without a job, and a second question would be about another moment. Other apps are left out of Runs: many never report.
# 100 checks and 100 runs fit in one answer; the rest is read page by page, and only as long as the head and the two
# counts stay the same. That alone does not prove the pages fit together: GitHub's place in the list of checks is a number, so one
# can slip from one page to the other. So GitHub's own combined state of the checks is read too: when it is not
# SUCCESS and nothing counted here fails or is pending, a check is missing. An error, a missing list, a suite without app or workflowRun, a count
# that is not reached or a commit that is not the head is Ok = $false, never "no checks". $Gh runs gh: arguments in, { Ok; Data; Error } out.
function Read-CoordPrChecks {
    param([string]$OriginUrl, [int]$Number, [scriptblock]$Gh = { param([string[]]$GhArgs) Invoke-CoordGhJson $GhArgs })
    $no = { param([string]$Why) [pscustomobject]@{ Ok = $false; Pr = $null; Runs = @(); Error = $Why } }
    $repo = Get-CoordOriginRepo $OriginUrl $Gh
    if (-not $repo.Ok) { return (& $no $repo.Error) }
    # One line and no double quote: Windows PowerShell 5.1 and cmd.exe would break the argument.
    $query = 'query($owner:String!,$name:String!,$number:Int!,$checksAfter:String,$runsAfter:String){repository(owner:$owner,name:$name){pullRequest(number:$number){' +
        'number state isDraft mergeable mergeStateStatus headRefName headRefOid baseRefName commits(last:1){nodes{commit{oid ' +
        'checkSuites(first:100,after:$runsAfter){totalCount pageInfo{hasNextPage endCursor} nodes{databaseId status conclusion app{slug} workflowRun{databaseId workflow{name}}}} ' +
        'statusCheckRollup{state contexts(first:100,after:$checksAfter){totalCount pageInfo{hasNextPage endCursor} nodes{__typename ... on CheckRun{name status conclusion checkSuite{databaseId}} ... on StatusContext{context state}}}}}}}}}}'
    $first = $null
    $notGreen = $null
    $lists = [ordered]@{
        checks = @{ What = 'checks'; Arg = 'checksAfter'; Nodes = (New-Object System.Collections.Generic.List[object]); Total = -1; After = ''; More = $true }
        runs = @{ What = 'check suites'; Arg = 'runsAfter'; Nodes = (New-Object System.Collections.Generic.List[object]); Total = -1; After = ''; More = $true }
    }
    for ($page = 1; $lists.checks.More -or $lists.runs.More; $page++) {
        if ($page -gt 50) { return (& $no 'the pull request has more than 5000 checks or runs') }
        # The server is always named: without it gh asks its default one (GH_HOST, or the only login there is).
        $ask = @('api', 'graphql', '--hostname', $repo.HostName, '-f', "owner=$($repo.Owner)", '-f', "name=$($repo.Name)", '-F', "number=$Number")
        foreach ($l in $lists.Values) { if ($l.After) { $ask += @('-f', "$($l.Arg)=$($l.After)") } }
        $r = & $Gh ($ask + @('-f', "query=$query"))
        if (-not $r.Ok) { return (& $no $r.Error) }
        if ($r.Data.errors) { return (& $no 'GitHub answered with an error beside the data') }
        $pr = $r.Data.data.repository.pullRequest
        if ($null -eq $pr) { return (& $no "GitHub's answer holds no pull request #$Number") }
        $commits = @($pr.commits.nodes)
        if ($commits.Count -ne 1 -or $null -eq $commits[0].commit) { return (& $no "GitHub's answer has no head commit") }
        $commit = $commits[0].commit
        if (-not [string]::Equals([string]$commit.oid, [string]$pr.headRefOid, 'Ordinal')) { return (& $no "the last commit GitHub lists for the pull request is not its head (headRefOid)") }
        if (-not $commit.PSObject.Properties['statusCheckRollup']) { return (& $no "GitHub's answer has no statusCheckRollup") }
        if ($null -ne $commit.statusCheckRollup -and [string]$commit.statusCheckRollup.state -cne 'SUCCESS') { $notGreen = [string]$commit.statusCheckRollup.state }
        if ($null -eq $first) { $first = $pr }
        elseif (-not [string]::Equals([string]$pr.headRefOid, [string]$first.headRefOid, 'Ordinal')) { return (& $no 'the head changed while its checks were read') }
        foreach ($k in 'checks', 'runs') {
            $l = $lists[$k]
            # Null is GitHub's word for a commit without any check; a list that is missing inside the rollup is not.
            $none = $k -ceq 'checks' -and $null -eq $commit.statusCheckRollup
            $c = if ($k -ceq 'runs') { $commit.checkSuites } elseif ($none) { [pscustomobject]@{ totalCount = 0; pageInfo = [pscustomobject]@{ hasNextPage = $false; endCursor = $null }; nodes = @() } } else { $commit.statusCheckRollup.contexts }
            if ($c.nodes -isnot [array] -or $c.pageInfo.hasNextPage -isnot [bool] -or [string]$c.totalCount -notmatch '\A\d+\z') { return (& $no "GitHub's answer has no list of $($l.What)") }
            if ($l.Total -lt 0) { $l.Total = [int]$c.totalCount }
            elseif ($l.Total -ne [int]$c.totalCount) { return (& $no "the number of $($l.What) changed while they were read") }
            if (-not $l.More) { continue }
            foreach ($n in $c.nodes) { $l.Nodes.Add($n) }
            $l.More = $c.pageInfo.hasNextPage
            if ($l.More -and -not $c.pageInfo.endCursor) { return (& $no "GitHub's answer has more $($l.What), but no endCursor") }
            if ($c.pageInfo.endCursor) { $l.After = [string]$c.pageInfo.endCursor }
        }
    }
    foreach ($l in $lists.Values) { if ($l.Nodes.Count -ne $l.Total) { return (& $no "only $($l.Nodes.Count) of $($l.Total) $($l.What) could be read") } }
    $runs = New-Object System.Collections.Generic.List[object]
    foreach ($s in $lists.runs.Nodes) {
        if ($null -eq $s) { return (& $no 'a check suite in the answer of GitHub is null') }
        if (-not $s.PSObject.Properties['app'] -or -not $s.PSObject.Properties['workflowRun']) { return (& $no "GitHub's answer does not say which check suites are runs") }
        if ($null -eq $s.workflowRun -and [string]$s.app.slug -cne 'github-actions') { continue }
        $runs.Add([pscustomobject]@{ SuiteId = $s.databaseId; Id = $s.workflowRun.databaseId; Name = [string]$s.workflowRun.workflow.name; Status = [string]$s.status; Conclusion = [string]$s.conclusion })
    }
    if ($null -ne $notGreen) {
        $s = Get-CoordCheckSummary $lists.checks.Nodes.ToArray()
        if (-not $s.Fail.Count -and -not $s.Pending.Count) { return (& $no "GitHub calls the checks '$notGreen', but none of those read is failing or pending") }
    }
    $first | Add-Member -NotePropertyName statusCheckRollup -NotePropertyValue $lists.checks.Nodes.ToArray() -Force
    return [pscustomobject]@{ Ok = $true; Pr = $first; Runs = $runs.ToArray(); Error = $null }
}

# Validates a `gh pr view` object. Returns $null when valid, else a reason.
# Required: state (OPEN, CLOSED, MERGED), 40-hex headRefOid, non-empty
# headRefName and baseRefName, and (with -Checks) a statusCheckRollup array
# (it may be empty); a MERGED PR needs a 40-hex mergeCommit.oid when
# -MergeCommit is given.
# -Fork: isCrossRepository must be present and a boolean (a missing field must
# never read as "not a fork" before a branch delete).
# -Draft: isDraft must be present and a boolean (a missing field must never
# read as "not a draft" before a READY).
function Test-CoordPrView {
    param($Pr, [switch]$Checks, [switch]$MergeCommit, [switch]$Fork, [switch]$Draft)
    if ($null -eq $Pr -or $Pr -is [array]) { return 'gh output is not one PR object' }
    $p = $Pr.PSObject.Properties
    if (-not $p['state'] -or @('OPEN', 'CLOSED', 'MERGED') -notcontains [string]$Pr.state) { return 'gh output has no valid state' }
    if (-not $p['headRefOid'] -or -not (Test-CoordSha40 ([string]$Pr.headRefOid))) { return 'gh output has no 40-hex headRefOid' }
    if (-not $p['headRefName'] -or -not [string]$Pr.headRefName) { return 'gh output has no headRefName' }
    if (-not $p['baseRefName'] -or -not [string]$Pr.baseRefName) { return 'gh output has no baseRefName' }
    if ($Checks) {
        if (-not $p['statusCheckRollup']) { return 'gh output has no statusCheckRollup' }
        if (-not ($Pr.statusCheckRollup -is [array])) { return 'gh output statusCheckRollup is not a list' }
    }
    if ($Fork -and (-not $p['isCrossRepository'] -or -not ($Pr.isCrossRepository -is [bool]))) { return 'gh output has no boolean isCrossRepository' }
    if ($Draft -and (-not $p['isDraft'] -or -not ($Pr.isDraft -is [bool]))) { return 'gh output has no boolean isDraft' }
    if ($MergeCommit -and [string]$Pr.state -eq 'MERGED') {
        if (-not $p['mergeCommit'] -or $null -eq $Pr.mergeCommit -or -not (Test-CoordSha40 ([string]$Pr.mergeCommit.oid))) { return 'gh output has no 40-hex mergeCommit.oid for a MERGED PR' }
    }
    return $null
}

# ---- writing the ledger
# The lock, read, section search and swap coord-log.ps1 appends with, as
# helpers so that every script that writes the ledger does it the same way.
# None of them exits or prints: each returns { Ok; Error; ... } and the caller
# words its refusal. The caller keeps the lock in a try/finally that disposes
# it, so a run that dies in process still releases it.

# Takes <Path>.coord-log.lock: a lock file next to the ledger, opened with no
# sharing and deleted on close, so two writers never both read the old ledger
# and the later swap never drops the earlier change. A lock held elsewhere is
# retried every 100 ms, 50 tries (about 5 s); a lock that cannot be created at
# all (access refused, no folder) fails at once. Returns { Ok; Lock (the open
# FileStream; dispose it to release); LockPath; Error }.
function Enter-CoordLedgerLock {
    param([string]$Path)
    $lockPath = $Path + '.coord-log.lock'
    for ($try = 1; ; $try++) {
        try {
            # ::new, not New-Object: a failed constructor call throws whatever
            # the caller's ErrorActionPreference, so the catch below sees it.
            $lock = [System.IO.FileStream]::new($lockPath, [System.IO.FileMode]::OpenOrCreate, [System.IO.FileAccess]::ReadWrite,
                [System.IO.FileShare]::None, 1, [System.IO.FileOptions]::DeleteOnClose)
            return [pscustomobject]@{ Ok = $true; Lock = $lock; LockPath = $lockPath; Error = $null }
        }
        catch {
            $e = $_.Exception
            while ($e.InnerException) { $e = $e.InnerException }
            if ($e -is [System.UnauthorizedAccessException] -or $e -is [System.IO.DirectoryNotFoundException]) {
                return [pscustomobject]@{ Ok = $false; Lock = $null; LockPath = $lockPath; Error = "cannot create ${lockPath}: $($e.Message)" }
            }
            if ($try -ge 50) { return [pscustomobject]@{ Ok = $false; Lock = $null; LockPath = $lockPath; Error = "cannot take $lockPath within 5 s: $($e.Message)" } }
            Start-Sleep -Milliseconds 100
        }
    }
}

# Reads the ledger once and decodes it: UTF-8, with a BOM kept as found
# (Bom), anything that is not valid UTF-8 refused; the line end is CRLF when
# the text holds any CRLF, else LF (Newline). Returns { Ok; Bytes (the file
# as read: the swap compares the ledger with them); Bom; Newline; Lines (a
# List[string], split on CRLF or LF); Error }. A ledger path that is a symbolic
# link or another reparse point is refused before the open (Test-CoordLeafIsLink).
function Read-CoordLedgerFile {
    param([string]$Path)
    $fail = { param($Why) [pscustomobject]@{ Ok = $false; Bytes = $null; Bom = $false; Newline = $null; Lines = $null; Error = $Why } }
    if (Test-CoordLeafIsLink $Path) { return (& $fail "the ledger $Path is a symbolic link or another reparse point") }
    try { $bytes = [System.IO.File]::ReadAllBytes($Path) } catch { return (& $fail "cannot read ${Path}: $($_.Exception.Message)") }
    $bom = ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF)
    $strict = New-Object System.Text.UTF8Encoding($bom, $true)
    try {
        $start = if ($bom) { 3 } else { 0 }
        $content = $strict.GetString($bytes, $start, $bytes.Length - $start)
    }
    catch { return (& $fail "$Path is not valid UTF-8") }
    $nl = if ($content.Contains("`r`n")) { "`r`n" } else { "`n" }
    $lines = [System.Collections.Generic.List[string]]::new([string[]]($content -split "`r?`n"))
    return [pscustomobject]@{ Ok = $true; Bytes = $bytes; Bom = $bom; Newline = $nl; Lines = $lines; Error = $null }
}

# The `## <Name>` section of $Lines: its header must appear exactly once
# (`##`, one or more spaces, the name; case-insensitive, trailing spaces
# ignored); the section runs to the next `#` or `##` header or the end. $Path
# only names the ledger in the error. Returns { Ok; Header (its line index);
# End (the index of the line that ends the section, or Lines.Count); Insert
# (the index after the section's last non-blank line, the header's when the
# section is blank: where an appended line goes); Error }.
function Find-CoordSectionEnd {
    param($Lines, [string]$Name, [string]$Path)
    $headers = @()
    for ($k = 0; $k -lt $Lines.Count; $k++) {
        if ($Lines[$k] -match '^##\s+(.+?)\s*$' -and [string]::Equals($Matches[1], $Name, [System.StringComparison]::OrdinalIgnoreCase)) { $headers += $k }
    }
    if ($headers.Count -ne 1) { return [pscustomobject]@{ Ok = $false; Header = -1; End = -1; Insert = -1; Error = "found $($headers.Count) '## $Name' headers in $Path, need exactly one" } }
    $h = $headers[0]
    $end = $Lines.Count
    for ($k = $h + 1; $k -lt $Lines.Count; $k++) { if ($Lines[$k] -match '^#{1,2}\s') { $end = $k; break } }
    $last = $h
    for ($k = $end - 1; $k -gt $h; $k--) { if ($Lines[$k].Trim()) { $last = $k; break } }
    return [pscustomobject]@{ Ok = $true; Header = $h; End = $end; Insert = $last + 1; Error = $null }
}

# The folder name a ledger Repo cell stands for: the last part of a path, or the bare name itself, without a note in
# brackets after it (so a folder really named "alpha (2)" reads as "alpha").
function Get-CoordRepoLeaf([string]$Repo) {
    $cell = $Repo.Trim() -replace '\s+\([^()]*\)$', ''
    return ($cell.TrimEnd('\', '/') -split '[\\/]')[-1]
}

# Whether a Merge slots line ($Text; $PullRequest is the slot's own number, 0 for none) says that its slot is over:
# MERGED, VOIDED (upper case) or "slot free", said of the slot itself. A line has parts, which end at ; , a full stop,
# " - " (any dash) or "->". A word counts when it starts its part, or stands behind a bracket or colon in it, after an
# optional time, "SLOT", "PR", the slot's own number and "@<sha>"; MERGED and VOIDED also anywhere in the part when a
# time or "as <sha>" follows. It does not count
#   - in a part that names another pull request, or says not, until, after and the like before it;
#   - right after another number and a comma;
#   - when "?", another number, a condition (when, once, if, until, after ...), "only" or "unknown" follows;
#   - for a VOIDED with a later "granted", "READY", "go asked", "SLOT sent", "SLOT #<n>" or "re-slotted": granted again.
# The aim: in doubt the slot is open, since an open one is seen and a hidden one is not. Known limits, both ways:
#   closes a slot that is open: "MERGED not yet", "NOT YET, MERGED 10:02", "MERGED alpha #64", "slot free at 14:00",
#     "slot free unless checks fail", a merge named without "#" ("T3 MERGED 09:00"), another number in brackets or in an earlier part;
#   keeps a slot that is over: a reason such as "VOIDED (no longer READY)" or "VOIDED (main moved when #64 landed)", and
#     "after #64, slot free" (write "; slot free").
function Test-CoordSlotClosed([string]$Text, [int]$PullRequest) {
    $own = if ($PullRequest) { "#$PullRequest(?![0-9])" } else { '#(?!)' }
    $partEnd = '[;,]|\.(?=\s)|\s[-\u2013\u2014]\s|->'
    foreach ($m in [regex]::Matches($Text, '(?<![\w-])(?:MERGED|VOIDED|slot free)(?![\w-])')) {
        $rest = $Text.Substring($m.Index + $m.Length)
        if ($rest -match ('^\s*\?|^\s+(?!' + $own + ')#\d')) { continue }
        if ([regex]::Split($rest, $partEnd)[0] -match '\b(?:when|once|if|until|till|as soon as|only|unknown)\b') { continue }
        if ($rest -match '^\s+after\b' -or ($m.Value -ceq 'slot free' -and $rest -match '^\s+in\b')) { continue }
        if ($m.Value -ceq 'VOIDED' -and $rest -cmatch '\bREADY\b|\bgo asked\b|\bgranted\b|\bSLOT (?:sent|#\d|@)|\bre-?slotted\b') { continue }
        # "until #64, MERGED 10:02": the word belongs to the number right before the comma
        $before = $Text.Substring(0, $m.Index)
        if ($before -match ('(?!' + $own + ')#\d+(?:\s*\([^()]*\))?\s*,\s*(?:\d\d:\d\d\s+)?$')) { continue }
        $part = [regex]::Split($before, $partEnd)[-1]
        $said = $part -replace '\([^()]*\)', ')'
        if (($said -replace $own, '') -match '#\d|\b(?:not|never|no|until|till|after|once|when|if|before|unless|wait\w*|needs?|for|be|to)\b|n''t\b') { continue }
        if ($said -match ('(?:^|[()\[:])[\s*_]*(?:\d\d:\d\d\s+)?(?:(?:SLOT|PR)\s+)?(?:' + $own + '\s*)?(?:@[0-9a-f]+\s+)?$')) { return $true }
        if ($m.Value -cne 'slot free' -and $rest -match '^\s+(?:\d\d:\d\d|as [0-9a-f]{6,40})\b') { return $true }
    }
    return $false
}

# Swaps $Text in as the ledger: written (UTF-8, with a BOM when -Bom) to
# <Path>.coord-log-<8 hex>.tmp next to it, then File.Replace, up to 10 tries
# 100 ms apart (a scanner or indexer briefly holding the ledger made one
# Replace in 300 fail). The lock keeps out other writers, not an editor:
# before EVERY try the ledger is compared with $Expected (the bytes read), and
# a change is refused rather than swapped away (the handle that fails a try is
# often an editor's write). Before every try the leaf is also refused when it is a link or
# another reparse point (Status failed, temp file removed, ledger untouched); that check is
# not atomic with the read that follows it. Separately, the comparison and the swap are not one step: a
# write landing between them is still lost. A ledger gone when the swap fails
# (moved away, or ReplaceFile failed half-way without a backup) is never
# recreated: the temp file, the only copy of the ledger as read plus the
# change, is kept and named. In every other failure the temp file is removed.
# -Added names what the temp file holds besides the ledger as read, for that
# message. Returns { Ok; Status (written, changed, gone, failed); Temp (the
# kept temp file when gone, else $null); Error }. On changed, Error is a
# default; the caller words its own refusal.
function Write-CoordLedgerSwap {
    param([string]$Path, [byte[]]$Expected, [string]$Text, [bool]$Bom, [string]$Added = 'the new line')
    $out = New-Object System.Text.UTF8Encoding($Bom)
    $tmp = $Path + '.coord-log-' + [Guid]::NewGuid().ToString('N').Substring(0, 8) + '.tmp'
    $base64 = [Convert]::ToBase64String($Expected)
    try {
        [System.IO.File]::WriteAllText($tmp, $Text, $out)
        for ($try = 1; ; $try++) {
            # Q19 (F5): a link swapped in after the checked first read is refused before it is read or replaced.
            if (Test-CoordLeafIsLink $Path) {
                Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue
                return [pscustomobject]@{ Ok = $false; Status = 'failed'; Temp = $null; Error = "cannot write ${Path}: the ledger is a symbolic link or another reparse point" }
            }
            if ([Convert]::ToBase64String([System.IO.File]::ReadAllBytes($Path)) -cne $base64) {
                Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue
                return [pscustomobject]@{ Ok = $false; Status = 'changed'; Temp = $null; Error = "$Path changed since it was read" }
            }
            try { [System.IO.File]::Replace($tmp, $Path, [NullString]::Value); break }
            catch { if ($try -ge 10) { throw }; Start-Sleep -Milliseconds 100 }
        }
    }
    catch {
        $why = $_.Exception.Message
        if (-not (Test-Path -LiteralPath $Path) -and (Test-Path -LiteralPath $tmp)) {
            return [pscustomobject]@{ Ok = $false; Status = 'gone'; Temp = $tmp; Error = "$Path is gone (moved away, or a failed swap); the ledger as read plus $Added is in $tmp ($why)" }
        }
        Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue
        return [pscustomobject]@{ Ok = $false; Status = 'failed'; Temp = $null; Error = "cannot write ${Path}: $why" }
    }
    return [pscustomobject]@{ Ok = $true; Status = 'written'; Temp = $null; Error = $null }
}

# The ledger coord-set.ps1, coord-log.ps1, coord-status.ps1 and coord-get.ps1 work on, from their -Ledger
# argument. Without it: today's ledger,
# <main checkout>/.claude/coordination/<yyyy-MM-dd>.md, and only when the
# current directory is in that repo's MAIN checkout (from a linked worktree or
# another repo the caller passes -Ledger: a probe in a worktree once wrote
# into the live ledger this way). A relative -Ledger is resolved against the
# PowerShell location (in process, `cd` moves that, not the process directory
# GetFullPath would use); only a FileSystem path is accepted (Env:\x or
# HKLM:\x would otherwise land under the process directory). Returns
# { Ok; Ledger (the full path); HasDir (its folder exists); Error }. The
# caller words its own refusal around Error and checks the file itself.
function Resolve-CoordLedgerArg {
    param([string]$Ledger)
    $fail = { param($Why) [pscustomobject]@{ Ok = $false; Ledger = $Ledger; HasDir = $false; Error = $Why } }
    if (-not $Ledger) {
        # Without -Ledger git finds the ledger: it must be at the floor (with -Ledger it is not asked).
        $floor = Test-CoordGitFloor
        if (-not $floor.Ok) { return (& $fail $floor.Error) }
        $here = (Get-Location).Path
        $Ledger = Get-CoordLedgerPath $here
        if (-not $Ledger) { return (& $fail "$here is not in a git repository; pass -Ledger") }
        $top = Invoke-CoordGit $here @('rev-parse', '--show-toplevel')
        $main = Get-CoordMainRoot $here
        if ($top.Code -ne 0 -or -not $top.Out.Count -or -not $main -or
            -not [string]::Equals((ConvertTo-CoordFullPath $top.Out[0].Trim()), (ConvertTo-CoordFullPath $main), (Get-CoordPathComparison))) {
            return (& $fail "$here is not the repo's main checkout; pass -Ledger (the default would be $Ledger)")
        }
    }
    try {
        $prov = $null
        $drive = $null
        $resolved = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Ledger, [ref]$prov, [ref]$drive)
        if ($prov.Name -ne 'FileSystem') { return (& $fail "-Ledger is not a file path (provider $($prov.Name)): $Ledger") }
        $full = [System.IO.Path]::GetFullPath($resolved)
        $hasDir = Test-Path -LiteralPath (Split-Path -Parent $full) -PathType Container
    }
    catch { return (& $fail "-Ledger is not a usable path: $($_.Exception.Message)") }
    return [pscustomobject]@{ Ok = $true; Ledger = $full; HasDir = [bool]$hasDir; Error = $null }
}
