#!/bin/sh
# Record a Pulse receipt from a finished switchboard job, using the router's own final status.
#
# Wire it into the switchboard policy:  "reliability": {"notify_cmd": ["/path/to/sb_notify_hook.sh", "{id}"]}
# The switchboard runs notify_cmd for every job that ends other than done, and for done jobs only when
# reliability.done_wake is on. Without done_wake, successes must be recorded another way (see the README).
#
# Item mapping: the job's label is the Pulse item name. Jobs without a label are ignored; a label that is not a
# declared item makes `pulse.py receipt` exit 2 and nothing is written.
#
# Environment: PULSE (path to pulse.py, default ./pulse.py), PULSE_CONFIG (default pulse.json), SB (default sb).
set -eu
id=${1:?usage: sb_notify_hook.sh JOB_ID}
meta=$("${SB:-sb}" status "$id")
fields=$(printf '%s' "$meta" | python3 -c 'import json, sys; m = json.load(sys.stdin)
print(m.get("status") or "", m.get("label") or "")')
status=${fields%% *}
item=${fields#* }
[ -n "$item" ] || exit 0
if [ "$status" = done ]; then
    exec python3 "${PULSE:-pulse.py}" receipt "$item" --config "${PULSE_CONFIG:-pulse.json}" --note "sb job $id: done"
fi
exec python3 "${PULSE:-pulse.py}" receipt "$item" --config "${PULSE_CONFIG:-pulse.json}" --fail --note "sb job $id: $status"
