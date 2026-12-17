#!/bin/bash

# configuration.sh
# How pbmm2 align and DeepVariant are run. Sourced by pbmm2.task.yaml, deepvariant.task.yaml and
# pacbio_wgs_singleton.task.yaml. Both run exactly as upstream HiFi-human-WGS-WDL v4.1.0 runs
# them, on google/deepvariant:1.10.0. Two optional task parameters can change that:
# pbmm2_extra_args and deepvariant_image.
#
# The vendored WDL runs the upstream commands unless told otherwise through optional task inputs
# that default to upstream behaviour (see tasks/setup.md):
#   pbmm2_align_wgs.extra_args
#   deepvariant_make_examples.mem_gb_per_task
# The functions below translate the task parameters into values for those inputs. They read the
# task parameters from the environment, set the variables listed with each function, and exit the
# calling script with an error message when a parameter has an invalid value.

STOCK_DEEPVARIANT_IMAGE="google/deepvariant:1.10.0"

# Reads:  pbmm2_extra_args
# Sets:   PBMM2_EXTRA_ARGS (empty: upstream pbmm2 align command)
resolve_pbmm2_configuration() {
    PBMM2_EXTRA_ARGS="${pbmm2_extra_args:-}"
}

# Reads:  deepvariant_image, make_examples_mem_gb_per_task, AGENT_CPU_CORES, AGENT_MEMORY_GB
# Sets:   EFFECTIVE_DEEPVARIANT_IMAGE   image that will run (for logging and cache keys)
#         DEEPVARIANT_IMAGE             value for the docker_image input; empty: WDL default
#         ME_MEM_GB_PER_TASK            memory budget of one make_examples task
#         ME_TASKS_PER_CALL             make_examples tasks per WDL call (8, fixed by deepvariant.wdl)
#         ME_CONCURRENT_CALLS           make_examples WDL calls that fit the agent at a time
resolve_deepvariant_configuration() {
    DEEPVARIANT_IMAGE="${deepvariant_image:-}"
    EFFECTIVE_DEEPVARIANT_IMAGE="${DEEPVARIANT_IMAGE:-$STOCK_DEEPVARIANT_IMAGE}"
    local default_me_mem_gb_per_task="3.0"

    # make_examples parallelism. deepvariant.wdl splits make_examples into 64 tasks that run as
    # 8 WDL calls of 8 tasks each; the number of calls running at a time is limited to what the
    # cores and the memory of the agent allow. Measured at 30x: DeepVariant 1.10.0 peaks near
    # 33 GB with 16 tasks running (32 do not fit in 64 GB). With the default budget of 3.0 GB per
    # task a 32-core / 64 GB agent runs 2 calls (16 tasks).
    ME_MEM_GB_PER_TASK="${make_examples_mem_gb_per_task:-}"
    ME_MEM_GB_PER_TASK="${ME_MEM_GB_PER_TASK:-$default_me_mem_gb_per_task}"
    if ! [[ "$ME_MEM_GB_PER_TASK" =~ ^[0-9]+(\.[0-9]+)?$ ]] || ! awk -v t="$ME_MEM_GB_PER_TASK" 'BEGIN { exit !(t > 0) }'; then
        echo "Error: make_examples Memory per Task must be a positive number (got '$ME_MEM_GB_PER_TASK')"
        exit 1
    fi
    ME_TASKS_PER_CALL=8
    ME_CONCURRENT_CALLS=$(awk -v c="$AGENT_CPU_CORES" -v m="$AGENT_MEMORY_GB" -v t="$ME_MEM_GB_PER_TASK" -v n="$ME_TASKS_PER_CALL" \
        'BEGIN { by_cpu = int(c / n); by_mem = int(m / (n * t)); k = (by_cpu < by_mem) ? by_cpu : by_mem; if (k < 1) k = 1; if (k > 8) k = 8; print k }')
}

# Prints the DeepVariant settings resolved by resolve_deepvariant_configuration.
print_deepvariant_configuration() {
    echo "  - DeepVariant Container Image: $EFFECTIVE_DEEPVARIANT_IMAGE"
    echo "  - make_examples tasks at a time: $((ME_CONCURRENT_CALLS * ME_TASKS_PER_CALL)) of 64 ($ME_CONCURRENT_CALLS calls of $ME_TASKS_PER_CALL, ${ME_MEM_GB_PER_TASK} GB per task)"
}

# Prints a JSON object with the WDL inputs for the resolved DeepVariant settings.
# Usage: deepvariant_wdl_inputs <prefix of the deepvariant workflow>, for example "deepvariant."
# or "humanwgs_singleton.upstream.deepvariant.". Inputs that keep the upstream default are omitted.
deepvariant_wdl_inputs() {
    local prefix="$1"
    jq -n \
        --arg prefix "$prefix" \
        --arg docker_image "$DEEPVARIANT_IMAGE" \
        --argjson me_mem_gb_per_task "$ME_MEM_GB_PER_TASK" \
        '({"docker_image": $docker_image} | with_entries(select(.value != "")))
          + {"deepvariant_make_examples.mem_gb_per_task": $me_mem_gb_per_task}
          | with_entries(.key = $prefix + .key)'
}
