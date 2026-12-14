# pulse

> Built for my Grok Bot agent fleet, where I run it in production (author-reported; the fleet is private and not in
> this repo).

A heartbeat for declared schedules and promises. You write down what should happen (a sync every hour, a backup daily
at 02:00, a report every Monday, a deliverable due on a date). Whatever does the work appends a one-line receipt when
it finishes. Pulse runs on a timer, checks that every item has a *successful* receipt inside its current window, flags
the ones that are overdue or missing, relays each flag once per dedupe window (4 hours by default) through pluggable
notifiers, and can end with a status line saying whether anything is overdue or missing. One file, Python standard
library only, no AI in the loop.

Author: **LachieFREEDOM** · [cyberfreedom.org](https://cyberfreedom.org) · License: MIT (see [LICENSE](LICENSE))

This is a generic rewrite of the heartbeat I run over my own agent fleet. The private roster, routing and the hooks
into my own tools are not included; the shape of the check is the same.


![Pulse: a line of receipts, and the bell rings for the missing one](docs/img/img1-hero.png)

| Fleet cadence & queue health | Agent accountability |
|---|---|
| ![Queue and cadence overview](docs/images/umbrella-queue.jpg) | ![Agent heartbeat verification](docs/images/umbrella-agents.jpg) |

*Part of the CyberFreedom agent-ops stack alongside [switchboard](https://github.com/LachieFREEDOM/switchboard), [contracts](https://github.com/LachieFREEDOM/contracts), [capacity-governor](https://github.com/LachieFREEDOM/capacity-governor), [sprint](https://github.com/LachieFREEDOM/sprint), and [skills](https://github.com/LachieFREEDOM/skills).*

## Works with / tested on

- **Harness-agnostic:** anything that can append a line to a file or run a Python script can use it, for example a Grok Bot agent, OpenClaw, Claude Code, Codex, cron or a plain script.
- **Tested on:** Debian GNU/Linux 13 (Linux 6.12, x86_64) with Python 3.13.5 (pytest 9.2.0) and Python 3.9.25
  (pytest 8.3.5); 33 tests pass on both.
- **In use (author-reported):** behind a Grok Bot agent fleet, alongside the [switchboard](https://github.com/LachieFREEDOM/switchboard) router.

## Why

![Failed and missing are different alarms](docs/img/img2-failed-missing.png)

![A backup only counts when a restore test leaves a receipt](docs/img/img3-restore.png)


Cron tells you a job *started*. A log line tells you something *ran*. Neither tells you that the thing you were
promised arrived on time, and silence is indistinguishable from success. Pulse inverts that: the declaration is the
source of truth, and the absence of a successful receipt is the alert. Dedupe keeps a long outage from paging you every
run, and a resolved item forgets its dedupe entry so the next failure alerts immediately.

## Quickstart

Requires Python 3.10+ on Linux or macOS (uses `zoneinfo` and `fcntl` file locks). Nothing to install.

```sh
git clone https://github.com/LachieFREEDOM/pulse && cd pulse
cp pulse.example.json pulse.json
python3 pulse.py receipt hourly-sync                 # the thing that does the work appends this when it finishes
python3 pulse.py check --sb-status                   # exit 1: three items have no successful receipt yet
python3 pulse.py check --sb-status                   # exit 1 again, same flags within 4h: relayed=0, suppressed=3
printf 'did the backup\nSB-STATUS: COMPLETE — 3 volumes\n' > RESULT.md
python3 pulse.py receipt nightly-backup --from-result RESULT.md   # ok=true, note taken from the final footer
python3 pulse.py check --dry-run                     # evaluate only: flagged=2, no notifiers, no state or lock file
```

The two `check --sb-status` lines exit 1 on purpose, so don't paste the block into a `set -e` script. The counts
assume you run it outside 02:00 to 02:30 UTC, when `nightly-backup` is still within its grace period. `check --now ISO`
evaluates as of a fixed time.

Run `check` from cron or a systemd timer every few minutes. Exit codes: `0` nothing flagged, `1` items flagged,
`2` a notifier failed (those flags are retried on the next run instead of being swallowed by the dedupe window),
`3` skipped because another check holds the lock (with `--sb-status` it prints an `SB-STATUS: BLOCKED` line).

## Configuration

![Repeat alerts stay quiet for 4 hours by default](docs/img/img4-quiet.png)


`pulse.example.json` is the whole schema:

| key | meaning |
| --- | --- |
| `timezone` | IANA zone used for `daily`, `weekly` and naive `due` times (default `UTC`) |
| `receipts` | append-only JSON Lines file of receipts, relative to the config file |
| `state` | where the dedupe state lives; a `.lock` file next to it (for example `pulse_state.json.lock`) stops two checks running at once |
| `grace_minutes` | how late a receipt may be before the item is flagged (default 30, per-item override allowed) |
| `dedupe_hours` | relay each flag at most once per this many hours (default 4) |
| `items[]` | one of `every` (`15m`, `1h`, `1d`), `daily` (`HH:MM`), `weekly` (`mon 09:00`) or `due` (ISO time), plus `name` and optional `owner` |
| `notifiers[]` | `{"type": "stdout"}` and `{"type": "webhook", "url": ..., "timeout": 10}`; `"enabled": false` keeps an example in the file without using it |

A receipt is one JSON line: `{"item": "nightly-backup", "ts": "2026-12-10T02:04:11+00:00", "ok": true, "note": ""}`.
`pulse.py receipt` writes it under a file lock, so concurrent writers never interleave. Only `ok: true` counts.
Receipts with a timestamp after the time being checked are ignored, so a future-dated row can't satisfy a window.

How windows are judged, and which flags each schedule can raise:

| schedule | healthy when | flags |
| --- | --- | --- |
| `every` | a successful receipt within the last interval plus grace | `missing` (no successful receipt ever), `overdue` (the last one is too old). Failed receipts are not reported separately. |
| `daily`, `weekly` | a successful receipt since the most recent slot. While the current slot is still inside its grace period, the previous slot is judged instead, so a job that is simply not due yet is never flagged. | `failed` (only failed receipts since the slot), `missing` (no receipt since the slot) |
| `due` | any successful receipt, however late, or the due time plus grace has not passed yet | `overdue` |

So a `COMPLETE` check means nothing is overdue or missing. It does not mean every item already has a receipt: a
promise that is not yet due, or still inside its grace period, is healthy without one.

### Notifiers

A notifier is a factory that takes its config block and returns `send(title, flags) -> bool`. Register your own with
the decorator and refer to it by name in the config:

```python
import pulse

@pulse.notifier('chat')
def chat_notifier(spec):
    def send(title, flags):
        ...  # post to your chat tool; return True only when it was accepted
        return True
    return send
```

Every notifier is called even if an earlier one fails. A notifier that raises an exception counts as a failure, like
one that returns `False`. The dedupe entry is written only when all of them succeed, so after any failure the next run
sends those flags to *every* notifier again, including the ones that already accepted them. The webhook notifier posts `{"title": ..., "items": [flag, ...]}` and sends item metadata only, never receipt notes.

## With the switchboard's SB-STATUS contract

The [switchboard](https://github.com/LachieFREEDOM/switchboard) asks every job to end with one footer line,
`SB-STATUS: COMPLETE | PARTIAL | BLOCKED | FAILED — reason`, and its parser (`sb/completion.py`) treats anything but a
`COMPLETE` footer as not done. Pulse uses the same grammar in both directions:

- **Out.** `pulse.py check --sb-status` ends its output with a footer: `COMPLETE` when nothing is overdue or missing,
  `PARTIAL` with the count of flagged items, `FAILED` when a notifier could not deliver, `BLOCKED` when another check
  held the lock. Running the check directly through Switchboard's `script` adapter turns Pulse's exit 1 (`PARTIAL`)
  into a `failed` job with a worker-generated `FAILED` footer.
- **In, from a result file.** `pulse.py receipt ITEM --from-result RESULT.md` applies the switchboard's rules: the
  `SB-` prefix is required and the parser matches only the final nonblank line. A `COMPLETE` footer becomes
  `ok: true`. `PARTIAL`, `BLOCKED` and `FAILED` become `ok: false` with the label as the note. A plain `STATUS:` line,
  trailing text after the footer, or no footer at all become `ok: false` with the note `NO STATUS LINE`. This reads
  text only. It shows that the file ends with a `COMPLETE` footer, not that a job was verified, so point it only at
  result files you trust.
- **In, from the router.** To record what the switchboard decided, not what a file says, use the router's final job
  status. [`examples/sb_notify_hook.sh`](examples/sb_notify_hook.sh) takes a job ID, reads `sb status ID`, maps the
  job's label to a Pulse item, and writes `ok: true` only for status `done`, with the job ID in the note. Wire it in
  as `"reliability": {"notify_cmd": ["/path/to/sb_notify_hook.sh", "{id}"]}`. Failure notifications depend on
  `reliability.never_silent`. Notifications for `done` jobs depend on `reliability.done_wake`, which is enabled in
  Switchboard's `policy.example.json`.

To use Pulse's verdict as the job verdict, enable Switchboard's `reliability.completion_contract`. Save this wrapper
as `check-for-switchboard.sh` alongside `pulse.py` and `pulse.json`. It prints Pulse's output and exits zero only when
the exit code and final footer agree. Switchboard records `PARTIAL` as the footer label and `blocked` as the job status.

```sh
#!/bin/sh
cd "$(dirname "$0")" || exit 1
rc=0
output=$(python3 pulse.py check --sb-status) || rc=$?
printf '%s\n' "$output"
footer=$(printf '%s\n' "$output" | tail -n 1)
case "$rc:$footer" in
  '0:SB-STATUS: COMPLETE — '*|'1:SB-STATUS: PARTIAL — '*|\
  '2:SB-STATUS: FAILED — '*|'3:SB-STATUS: BLOCKED — '*) exit 0 ;;
esac
[ "$rc" -ne 0 ] || rc=1
exit "$rc"
```

```sh
sb submit --kind file --backend script --from pulse --prompt 'Run Pulse check' \
  --cmd 'sh /absolute/path/to/check-for-switchboard.sh'
```

The shared fixture [`tests/fixtures/status_contract.txt`](tests/fixtures/status_contract.txt) covers valid, missing
and malformed footers, including footers split across lines.

There is no separate loose mode. To record a run without a result file, use `pulse.py receipt ITEM` (success) or
`pulse.py receipt ITEM --fail`.

Each flag carries a stable key (`item:status`), the owner, the moment it became due and a one-line reason, so a
notifier can file it as a promise or a lesson with the [contracts kit](https://github.com/LachieFREEDOM/contracts) instead of
re-diagnosing it each run.

## Tests

```sh
python3 -m pip install -r requirements-dev.txt   # pytest, pinned
python3 -m pytest -q tests
```

Offline tests cover overdue and missing detection for every window type, receipt matching and time bounds, the
dedupe window, notifier calls and failures, the lock and exit codes, the shared status-contract fixture and the
switchboard hook example (run against a stand-in `sb`).

CI runs on every push in [`.github/workflows/ci.yml`](.github/workflows/ci.yml) (Python 3.10 and 3.13): [![CI](https://github.com/LachieFREEDOM/pulse/actions/workflows/ci.yml/badge.svg)](https://github.com/LachieFREEDOM/pulse/actions/workflows/ci.yml) The same commands pass locally on the versions listed above.

## What is not included

My roster of agents, the routing that decides who gets paged for what, the digest mode and the hooks into my own task
tracker. The config above is the complete public surface.
