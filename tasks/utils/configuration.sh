#!/bin/bash

# configuration.sh
# The one place that defines what the "stock" and "optimized" configurations of the PacBio
# workflow mean. Sourced by pbmm2.task.yaml, deepvariant.task.yaml and
# pacbio_wgs_singleton.task.yaml.
#
#   stock      pbmm2 align and DeepVariant (google/deepvariant:1.10.0) exactly as upstream
#              HiFi-human-WGS-WDL v4.1.0 runs them.
#   optimized  pbmm2 align with "-r 500", the Golden Helix build of DeepVariant 1.10.0 in the
#              selected mode, and more make_examples tasks running at a time.
#
# The vendored WDL runs the upstream commands unless told otherwise through optional task inputs
# that default to upstream behaviour (see tasks/setup.md):
#   pbmm2_align_wgs.extra_args
#   deepvariant_make_examples.{make_examples_bin,extra_args,dv_mode,mem_gb_per_task}
#   deepvariant_call_variants_cpu.{call_variants_bin,extra_args,dv_mode}
#   deepvariant_postprocess_variants.{postprocess_variants_bin,extra_args,dv_mode}
# The functions below translate the task parameters into values for those inputs. They read the
# task parameters from the environment, set the variables listed with each function, and exit the
# calling script with an error message when a parameter has an unknown value.

STOCK_DEEPVARIANT_IMAGE="google/deepvariant:1.10.0"
OPTIMIZED_DEEPVARIANT_IMAGE="registry.goldenhelix.com/public/deepvariant-gh:1.10.0-gh4"
OPTIMIZED_PBMM2_EXTRA_ARGS="-r 500"

# Reads:  configuration, pbmm2_extra_args
# Sets:   CONFIGURATION, PBMM2_EXTRA_ARGS (empty: upstream pbmm2 align command)
resolve_pbmm2_configuration() {
    CONFIGURATION="${configuration:-optimized}"
    local default_extra_args
    case "$CONFIGURATION" in
        stock)     default_extra_args="" ;;
        optimized) default_extra_args="$OPTIMIZED_PBMM2_EXTRA_ARGS" ;;
        *) echo "Error: unknown Configuration '$CONFIGURATION' (expected stock or optimized)"; exit 1 ;;
    esac
    PBMM2_EXTRA_ARGS="${pbmm2_extra_args:-}"
    PBMM2_EXTRA_ARGS="${PBMM2_EXTRA_ARGS:-$default_extra_args}"
}

# Reads:  configuration, deepvariant_mode, deepvariant_mode_interface, deepvariant_image,
#         make_examples_mem_gb_per_task, AGENT_CPU_CORES, AGENT_MEMORY_GB
# Sets:   CONFIGURATION
#         EFFECTIVE_DEEPVARIANT_IMAGE   image that will run (for logging and cache keys)
#         DEEPVARIANT_IMAGE             value for the docker_image input; empty: WDL default
#         DV_MODE_NAME, DV_MODE_INTERFACE   as selected, or "(not used)" for stock
#         ME_BIN, CV_BIN, PP_BIN        executable paths; empty: upstream /opt/deepvariant/bin/<tool>
#         ME_ARGS, CV_ARGS, PP_ARGS     extra arguments; empty: upstream command line
#         DV_MODE_ENV                   value exported as DV_MODE; empty: not exported
#         ME_MEM_GB_PER_TASK            memory budget of one make_examples task
#         ME_TASKS_PER_CALL             make_examples tasks per WDL call (8, fixed by deepvariant.wdl)
#         ME_CONCURRENT_CALLS           make_examples WDL calls that fit the agent at a time
resolve_deepvariant_configuration() {
    CONFIGURATION="${configuration:-optimized}"
    DV_MODE_NAME="${deepvariant_mode:-fast}"
    DV_MODE_INTERFACE="${deepvariant_mode_interface:-wrappers}"
    DEEPVARIANT_IMAGE="${deepvariant_image:-}"

    ME_BIN=""; CV_BIN=""; PP_BIN=""
    ME_ARGS=""; CV_ARGS=""; PP_ARGS=""
    DV_MODE_ENV=""

    local default_me_mem_gb_per_task
    case "$CONFIGURATION" in
        stock)
            # Nothing but the image may be changed: the three steps run the upstream commands.
            EFFECTIVE_DEEPVARIANT_IMAGE="${DEEPVARIANT_IMAGE:-$STOCK_DEEPVARIANT_IMAGE}"
            default_me_mem_gb_per_task="3.0"
            DV_MODE_NAME="(not used)"
            DV_MODE_INTERFACE="(not used)"
            ;;
        optimized)
            EFFECTIVE_DEEPVARIANT_IMAGE="${DEEPVARIANT_IMAGE:-$OPTIMIZED_DEEPVARIANT_IMAGE}"
            DEEPVARIANT_IMAGE="$EFFECTIVE_DEEPVARIANT_IMAGE"
            default_me_mem_gb_per_task="1.5"
            case "$DV_MODE_NAME" in
                fast|fast_no_promotion|fast_high_sensitivity|exact) ;;
                *) echo "Error: unknown DeepVariant Mode '$DV_MODE_NAME'"; exit 1 ;;
            esac
            case "$DV_MODE_INTERFACE" in
                wrappers)
                    # deepvariant-gh >= 1.10.0-gh4: the dv_* wrappers add the flags of DV_MODE
                    ME_BIN="/opt/deepvariant/bin/dv_make_examples"
                    CV_BIN="/opt/deepvariant/bin/dv_call_variants"
                    PP_BIN="/opt/deepvariant/bin/dv_postprocess_variants"
                    DV_MODE_ENV="$DV_MODE_NAME"
                    ;;
                flags)
                    # Regular binaries with the flags of the mode spelled out (works with
                    # 1.10.0-gh3, which has no wrappers). The OpenVINO model cache is written to
                    # the working directory of call_variants.
                    local openvino_args="--inference_engine=openvino --openvino_cache_dir=openvino_cache --inference_precision=bf16"
                    case "$DV_MODE_NAME" in
                        fast)                  CV_ARGS="$openvino_args"; PP_ARGS="--promote_snp_max_pl=2 --promote_indel_max_pl=4" ;;
                        fast_no_promotion)     CV_ARGS="$openvino_args" ;;
                        fast_high_sensitivity) CV_ARGS="$openvino_args"; PP_ARGS="--promote_snp_max_pl=4 --promote_indel_max_pl=6" ;;
                        exact)                 ;;
                    esac
                    ;;
                *) echo "Error: unknown DeepVariant Mode Interface '$DV_MODE_INTERFACE'"; exit 1 ;;
            esac
            ;;
        *) echo "Error: unknown Configuration '$CONFIGURATION' (expected stock or optimized)"; exit 1 ;;
    esac

    # make_examples parallelism. deepvariant.wdl splits make_examples into 64 tasks that run as
    # 8 WDL calls of 8 tasks each; the number of calls running at a time is limited to what the
    # cores and the memory of the agent allow. Measured at 30x: upstream 1.10.0 peaks near 33 GB
    # with 16 tasks running (it does not fit 32 in 64 GB), the Golden Helix build near 37 GB with
    # 32 running. With the default budgets (3.0 GB per task for stock, 1.5 GB for optimized) a
    # 32-core / 64 GB agent runs 2 calls (16 tasks) for stock and 4 calls (32 tasks) for optimized.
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
    echo "  - Configuration: $CONFIGURATION"
    echo "  - DeepVariant Container Image: $EFFECTIVE_DEEPVARIANT_IMAGE"
    echo "  - DeepVariant Mode: $DV_MODE_NAME (interface: $DV_MODE_INTERFACE)"
    echo "  - make_examples: ${ME_BIN:-/opt/deepvariant/bin/make_examples} ${ME_ARGS}"
    echo "  - call_variants: ${CV_BIN:-/opt/deepvariant/bin/call_variants} ${CV_ARGS}"
    echo "  - postprocess_variants: ${PP_BIN:-/opt/deepvariant/bin/postprocess_variants} ${PP_ARGS}"
    echo "  - make_examples tasks at a time: $((ME_CONCURRENT_CALLS * ME_TASKS_PER_CALL)) of 64 ($ME_CONCURRENT_CALLS calls of $ME_TASKS_PER_CALL, ${ME_MEM_GB_PER_TASK} GB per task)"
}

# Prints a JSON object with the WDL inputs for the resolved DeepVariant configuration.
# Usage: deepvariant_wdl_inputs <prefix of the deepvariant workflow>, for example "deepvariant."
# or "humanwgs_singleton.upstream.deepvariant.". Inputs that keep the upstream default are omitted.
deepvariant_wdl_inputs() {
    local prefix="$1"
    jq -n \
        --arg prefix "$prefix" \
        --arg docker_image "$DEEPVARIANT_IMAGE" \
        --argjson me_mem_gb_per_task "$ME_MEM_GB_PER_TASK" \
        --arg me_bin "$ME_BIN" --arg cv_bin "$CV_BIN" --arg pp_bin "$PP_BIN" \
        --arg me_args "$ME_ARGS" --arg cv_args "$CV_ARGS" --arg pp_args "$PP_ARGS" \
        --arg dv_mode "$DV_MODE_ENV" \
        '({
            "docker_image": $docker_image,
            "deepvariant_make_examples.make_examples_bin": $me_bin,
            "deepvariant_make_examples.extra_args": $me_args,
            "deepvariant_make_examples.dv_mode": $dv_mode,
            "deepvariant_call_variants_cpu.call_variants_bin": $cv_bin,
            "deepvariant_call_variants_cpu.extra_args": $cv_args,
            "deepvariant_call_variants_cpu.dv_mode": $dv_mode,
            "deepvariant_postprocess_variants.postprocess_variants_bin": $pp_bin,
            "deepvariant_postprocess_variants.extra_args": $pp_args,
            "deepvariant_postprocess_variants.dv_mode": $dv_mode
          } | with_entries(select(.value != "")))
          + {"deepvariant_make_examples.mem_gb_per_task": $me_mem_gb_per_task}
          | with_entries(.key = $prefix + .key)'
}
