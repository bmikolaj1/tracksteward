# tracksteward: notes for Claude Code sessions

## Verification: daytime vs night

In the daytime, run only the suites for the files a change touches:
`tests\run.ps1 -Filter <wildcard>` (for example `-Filter coord-log*` or
`-Filter scripts\*`). The full run, every suite under `tests\` (about half an
hour locally), belongs to the night: `night-jobs.json` at the repo root lists it as
the job `full-tests`, and the maintainer's night runner runs it one job at a
time on the fetched `main`, in a throwaway worktree. Its morning report gives
the full run's result, or SKIPPED when `main` has not changed since the last
green run. A job is GREEN only when `tests\run.ps1` exits 0 and its last line
is `RUN: <n> suites, <n> passed, 0 failed, <u> unchecked`. UNCHECKED rows
(checks this machine cannot run, for example the scrub denylist rows when the
private denylist is not set, or the scrub history row) do not make the night
red, unless `-Strict` or `TRACKSTEWARD_SCRUB_STRICT=1` turns them into
failures. The job file names no private path; keep it that way, since this
repo is public.
