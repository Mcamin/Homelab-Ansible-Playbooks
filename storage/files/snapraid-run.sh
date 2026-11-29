#!/usr/bin/env bash
# snapraid-run.sh: managed by Ansible (storage/snapraid.yaml), changes here are overwritten.
#
# Runs on the SnapRAID host as a transient systemd unit, so it does not depend on
# the machine that started it: sync -> scrub -> status, then ONE ntfy summary.
#
# Settings come from the environment (the playbook passes them to systemd-run):
#   SR_CONFIG           snapraid config file
#   SR_LOG              log file (appended)
#   SR_HOST             host name used in the summary
#   SR_SYNC             1 = run the sync first
#   SR_SCRUB            1 = run the scrub
#   SR_SCRUB_ARGS       scrub arguments, e.g. "-p 10 -o 10"
#   SR_SCRUB_MAX_HOURS  0 = no limit, otherwise stop the scrub with SIGINT after N hours
#   NTFY_SERVER / NTFY_TOPIC / NTFY_TOKEN   from the EnvironmentFile (optional)
#
# Exit codes: 0 ok, 1 sync or scrub failed, 2 SnapRAID reports errors in the array.
set -uo pipefail

: "${SR_CONFIG:?}" "${SR_LOG:?}"
SR_HOST=${SR_HOST:-$(hostname -s)}
SR_SYNC=${SR_SYNC:-1}
SR_SCRUB=${SR_SCRUB:-1}
SR_SCRUB_ARGS=${SR_SCRUB_ARGS:--p 10 -o 10}
SR_SCRUB_MAX_HOURS=${SR_SCRUB_MAX_HOURS:-0}

step() { printf '=== %s %s\n' "$*" "$(date '+%F %T')" >> "$SR_LOG"; }
dur()  { local s=$1; printf '%d:%02d:%02d' $((s / 3600)) $((s % 3600 / 60)) $((s % 60)); }

failed=0
sync_txt="off"
scrub_txt="off"

if [ "$SR_SYNC" = 1 ]; then
  step "snapraid sync"
  t=$SECONDS
  snapraid -c "$SR_CONFIG" sync >> "$SR_LOG" 2>&1
  rc=$?
  if [ "$rc" -eq 0 ]; then
    sync_txt="done in $(dur $((SECONDS - t)))"
  else
    sync_txt="❌ failed (rc $rc)"
    failed=1
  fi
fi

if [ "$SR_SCRUB" = 1 ]; then
  if [ "$failed" -eq 1 ]; then
    scrub_txt="skipped because the sync failed"
  else
    step "snapraid scrub $SR_SCRUB_ARGS"
    t=$SECONDS
    # SR_SCRUB_ARGS is built by the playbook from validated values; split on purpose.
    # shellcheck disable=SC2086
    if [ "$SR_SCRUB_MAX_HOURS" -gt 0 ]; then
      timeout -s INT "${SR_SCRUB_MAX_HOURS}h" snapraid -c "$SR_CONFIG" scrub $SR_SCRUB_ARGS >> "$SR_LOG" 2>&1
    else
      snapraid -c "$SR_CONFIG" scrub $SR_SCRUB_ARGS >> "$SR_LOG" 2>&1
    fi
    rc=$?
    case "$rc" in
      0)   scrub_txt="$SR_SCRUB_ARGS done in $(dur $((SECONDS - t)))" ;;
      124) scrub_txt="$SR_SCRUB_ARGS stopped at the ${SR_SCRUB_MAX_HOURS} h limit (progress kept)" ;;
      *)   scrub_txt="❌ failed (rc $rc)"; failed=1 ;;
    esac
  fi
fi

step "snapraid status"
status=$(snapraid -c "$SR_CONFIG" status 2>&1 | tr '\r' '\n')
printf '%s\n' "$status" >> "$SR_LOG"

unscrubbed=$(grep -oE '[0-9]+% of the array is not scrubbed' <<< "$status" | grep -oE '^[0-9]+' || true)
read -r oldest median < <(grep -oE 'oldest block was scrubbed [0-9]+ days ago, the median [0-9]+' <<< "$status" | grep -oE '[0-9]+' | paste -sd' ' || true)
array_errors=0
if grep -q 'No error detected' <<< "$status"; then
  err_txt="no errors"
else
  n=$(grep -oE '[0-9]+ errors' <<< "$status" | head -n 1 || true)
  err_txt="🚨 ${n:-error state unknown}, check snapraid status"
  array_errors=1
fi

if [ "$array_errors" -eq 1 ]; then icon="🚨"; prio=5
elif [ "$failed" -eq 1 ]; then icon="❌"; prio=4
else icon="✅"; prio=3
fi

msg="${icon} ${SR_HOST}
- sync: ${sync_txt}
- scrub: ${scrub_txt}
- array: ${unscrubbed:-?} % not scrubbed, oldest ${oldest:-?} d, median ${median:-?} d, ${err_txt}
- log: ${SR_LOG}"
printf '%s\n' "$msg" >> "$SR_LOG"

if [ -n "${NTFY_SERVER:-}" ]; then
  auth=()
  [ -n "${NTFY_TOKEN:-}" ] && auth=(-H "Authorization: Bearer ${NTFY_TOKEN}")
  # ntfy may be restarting; retry for about 3 minutes.
  if ! curl -fsS -o /dev/null --retry 12 --retry-delay 15 --retry-all-errors \
      -H "Title: SnapRAID" -H "Priority: ${prio}" -H "Tags: floppy_disk" "${auth[@]}" \
      --data-binary "$msg" "${NTFY_SERVER%/}/${NTFY_TOPIC:-ansible}"; then
    step "WARNING: could not publish the summary to ntfy"
  fi
else
  step "NTFY_SERVER not set, summary only in this log"
fi

[ "$array_errors" -eq 1 ] && exit 2
exit "$failed"
