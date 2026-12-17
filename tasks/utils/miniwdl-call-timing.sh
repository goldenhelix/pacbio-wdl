#!/bin/bash

# miniwdl-call-timing.sh
# Print the wall time of every WDL call in a finished miniwdl run directory, so the
# individual steps of a multi-call workflow (e.g. DeepVariant make_examples /
# call_variants / postprocess_variants) are visible in the task log.
# Usage: ./miniwdl-call-timing.sh [miniwdl_run_directory]
#
# The time of a call is taken from the first and last timestamp in its task.log, so it
# includes container pull and input/output staging for that call. Scattered calls
# (e.g. the make_examples shards) run concurrently; their times overlap and do not add
# up to the elapsed time. This script never fails the calling task.

RUN_DIR="${1:-/scratch/_LAST}"

if [ ! -d "$RUN_DIR" ]; then
    echo "Call timing: run directory not found at $RUN_DIR"
    exit 0
fi

echo "================================================"
echo "⏱️  WDL call timing ($(readlink -f "$RUN_DIR" 2>/dev/null || echo "$RUN_DIR"))"
echo "================================================"

found=0
while IFS= read -r task_log; do
    call_name=$(basename "$(dirname "$task_log")")
    first_ts=$(grep -m 1 -oE '^[0-9]{4}-[0-9]{2}-[0-9]{2} [0-9]{2}:[0-9]{2}:[0-9]{2}' "$task_log" 2>/dev/null || true)
    last_ts=$(grep -oE '^[0-9]{4}-[0-9]{2}-[0-9]{2} [0-9]{2}:[0-9]{2}:[0-9]{2}' "$task_log" 2>/dev/null | tail -n 1 || true)
    if [ -z "$first_ts" ] || [ -z "$last_ts" ]; then
        continue
    fi
    start_s=$(date -d "$first_ts" +%s 2>/dev/null || true)
    end_s=$(date -d "$last_ts" +%s 2>/dev/null || true)
    if [ -z "$start_s" ] || [ -z "$end_s" ]; then
        continue
    fi
    duration=$((end_s - start_s))
    printf '  - %-50s %dh %dm %ds  (start %s)\n' "$call_name" \
        $((duration / 3600)) $(((duration % 3600) / 60)) $((duration % 60)) "$first_ts"
    found=1
done < <(find -L "$RUN_DIR" -maxdepth 3 -name task.log -path '*call-*' 2>/dev/null | sort)

if [ "$found" -eq 0 ]; then
    echo "  (no call logs with timestamps found)"
fi
echo "================================================"
exit 0
