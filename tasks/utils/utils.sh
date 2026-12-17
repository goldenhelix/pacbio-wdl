#!/bin/bash

# Common utility functions for PacBio WDL tasks
# This file contains shared functions used across multiple task files

# Function to format file sizes using shell arithmetic
# Usage: format_file_size <file_path> [unit]
# If unit is provided, it will format in that specific unit (KB, MB, GB)
# If unit is not provided, it will auto-select the appropriate unit
format_file_size() {
    local file_path="$1"
    local unit="${2:-}"  # Optional: "KB", "MB", or "GB" - use empty string if not provided
    local file_size=$(stat -c%s "$file_path" 2>/dev/null || echo "0")
    
    # If specific unit is requested, format in that unit
    if [ -n "$unit" ]; then
        case "$unit" in
            "KB")
                local size_kb=$((file_size / 1024))
                local remainder_bytes=$((file_size % 1024))
                local decimal_part=$((remainder_bytes * 100 / 1024))
                echo "${size_kb}.${decimal_part}"
                ;;
            "MB")
                local size_mb=$((file_size / 1024 / 1024))
                local remainder_kb=$(((file_size % (1024 * 1024)) / 1024))
                local decimal_part=$((remainder_kb * 100 / 1024))
                echo "${size_mb}.${decimal_part}"
                ;;
            "GB")
                local size_gb=$((file_size / 1024 / 1024 / 1024))
                local remainder_mb=$(((file_size % (1024 * 1024 * 1024)) / 1024 / 1024))
                local decimal_part=$((remainder_mb * 100 / 1024))
                echo "${size_gb}.${decimal_part}"
                ;;
            *)
                echo "0.0"
                ;;
        esac
    else
        # Auto-select appropriate unit
        if [ $file_size -ge 1073741824 ]; then
            # >= 1GB, show in GB
            local size_gb=$((file_size / 1024 / 1024 / 1024))
            local remainder_mb=$(((file_size % (1024 * 1024 * 1024)) / 1024 / 1024))
            local decimal_part=$((remainder_mb * 100 / 1024))
            echo "${size_gb}.${decimal_part} GB"
        elif [ $file_size -ge 1048576 ]; then
            # >= 1MB, show in MB
            local size_mb=$((file_size / 1024 / 1024))
            local remainder_kb=$(((file_size % (1024 * 1024)) / 1024))
            local decimal_part=$((remainder_kb * 100 / 1024))
            echo "${size_mb}.${decimal_part} MB"
        elif [ $file_size -ge 1024 ]; then
            # >= 1KB, show in KB
            local size_kb=$((file_size / 1024))
            local remainder_bytes=$((file_size % 1024))
            local decimal_part=$((remainder_bytes * 100 / 1024))
            echo "${size_kb}.${decimal_part} KB"
        else
            # < 1KB, show in bytes
            echo "${file_size} bytes"
        fi
    fi
}

# Function to handle miniwdl failure
# Usage: handle_miniwdl_failure <exit_code>
handle_miniwdl_failure() {
    local exit_code=$1
    echo "MiniWDL run failed with exit code $exit_code"
    echo "Capturing debug information..."
    bash "$TASK_DIR/utils/miniwdl-debug-capture.sh" /scratch/_LAST "$output_folder" "$TASK_NAME"
    exit $exit_code
}

# Function to copy files with progress bar, size reporting, and disk space monitoring
# Usage: copy_with_progress <dest_dir> <file1> [file2] [file3] ...
# Helper function to format numeric byte values
format_bytes() {
    local bytes="$1"
    local unit="${2:-}"  # Optional: "KB", "MB", or "GB" - use empty string if not provided
    
    # If specific unit is requested, format in that unit
    if [ -n "$unit" ]; then
        case "$unit" in
            "KB")
                local size_kb=$((bytes / 1024))
                local remainder_bytes=$((bytes % 1024))
                local decimal_part=$((remainder_bytes * 100 / 1024))
                echo "${size_kb}.${decimal_part}"
                ;;
            "MB")
                local size_mb=$((bytes / 1024 / 1024))
                local remainder_kb=$(((bytes % (1024 * 1024)) / 1024))
                local decimal_part=$((remainder_kb * 100 / 1024))
                echo "${size_mb}.${decimal_part}"
                ;;
            "GB")
                local size_gb=$((bytes / 1024 / 1024 / 1024))
                local remainder_mb=$(((bytes % (1024 * 1024 * 1024)) / 1024 / 1024))
                local decimal_part=$((remainder_mb * 100 / 1024))
                echo "${size_gb}.${decimal_part}"
                ;;
            *)
                echo "0.0"
                ;;
        esac
    else
        # Auto-select appropriate unit
        if [ $bytes -ge 1073741824 ]; then
            # >= 1GB, show in GB
            local size_gb=$((bytes / 1024 / 1024 / 1024))
            local remainder_mb=$(((bytes % (1024 * 1024 * 1024)) / 1024 / 1024))
            local decimal_part=$((remainder_mb * 100 / 1024))
            echo "${size_gb}.${decimal_part} GB"
        elif [ $bytes -ge 1048576 ]; then
            # >= 1MB, show in MB
            local size_mb=$((bytes / 1024 / 1024))
            local remainder_kb=$(((bytes % (1024 * 1024)) / 1024))
            local decimal_part=$((remainder_kb * 100 / 1024))
            echo "${size_mb}.${decimal_part} MB"
        elif [ $bytes -ge 1024 ]; then
            # >= 1KB, show in KB
            local size_kb=$((bytes / 1024))
            local remainder_bytes=$((bytes % 1024))
            local decimal_part=$((remainder_bytes * 100 / 1024))
            echo "${size_kb}.${decimal_part} KB"
        else
            # < 1KB, show in bytes
            echo "${bytes} bytes"
        fi
    fi
}

copy_with_progress() {
    local dest_dir="$1"
    shift
    local files=("$@")
    local total_files=${#files[@]}
    local current_file=0
    local total_size_copied=0
    
    # Calculate total input size before copying
    local total_input_size=0
    for file in "${files[@]}"; do
        total_input_size=$((total_input_size + $(stat -c%s "$file" 2>/dev/null || echo "0")))
    done
    
    echo "Copying $total_files files ($(format_bytes "$total_input_size")) to $dest_dir..."
    echo "================================================"
    
    for file in "${files[@]}"; do
        current_file=$((current_file + 1))
        local filename=$(basename "$file")
        local dest_path="$dest_dir/$filename"
        
        echo "[$current_file/$total_files] Copying: $filename ($(format_file_size "$file"))"
        
        # Copy with progress bar using pv
        if command -v pv >/dev/null 2>&1; then
            pv "$file" > "$dest_path"
        else
            # Fallback to cp if pv is not available
            cp "$file" "$dest_path"
        fi
        
        # Verify copy and get actual copied size
        local copied_size=$(stat -c%s "$dest_path" 2>/dev/null || echo "0")
        total_size_copied=$((total_size_copied + copied_size))
        
        echo "✓ Copied: $filename ($(format_file_size "$dest_path"))"
        echo "----------------------------------------"
    done
    
    echo "================================================"
    echo "✓ All files copied successfully!"
    echo "Total size copied: $(format_bytes "$total_size_copied")"
    
    # Show remaining disk space
    if command -v df >/dev/null 2>&1; then
        local dest_mount=$(df "$dest_dir" | tail -1 | awk '{print $1}')
        local available_space=$(df -h "$dest_dir" | tail -1 | awk '{print $4}')
        local used_percent=$(df "$dest_dir" | tail -1 | awk '{print $5}')
        echo "Remaining disk space on $dest_mount: $available_space ($used_percent used)"
    fi
    echo "================================================"
}

# Resolve the sex of a sample as MALE or FEMALE (the values the upstream WDL tasks expect).
# Usage: sex=$(resolve_sample_sex <sample_id> <folder_with_mosdepth_outputs>)
# Order: the Sex field of the Sample Catalog (compared case-insensitively, so both "Male" and the
# "MALE" written by the mosdepth task match), then the sex inferred by the mosdepth task
# (<sample_id>.mosdepth.inferred_sex in the output folder), then FEMALE, which is what the
# upstream tasks assume when no sex is given. Diagnostics go to stderr; never fails.
# Sex of a sample as the Sample Catalog records it: prints "male" or "female", or nothing when
# there is no record, no usable value, or the catalog cannot be read. Never fails.
catalog_sample_sex() {
    local sample="$1"
    local record="" value=""
    record=$(gautil client catalog-export SampleCatalog Sample:eq:"$sample" --fields="Sex" --output=json 2>/dev/null || true)
    value=$(jq -r '[.[].Sex | select(. != null and . != "")][0] // empty' <<< "$record" 2>/dev/null | tr -d '\r\n\t ' || true)
    case "${value,,}" in
        male|female) echo "${value,,}" ;;
    esac
    return 0
}

resolve_sample_sex() {
    local sample="$1"
    local folder="${2:-}"
    local catalog_sex="" inferred_sex=""
    catalog_sex=$(catalog_sample_sex "$sample")
    if [ -n "$folder" ] && [ -f "$folder/${sample}.mosdepth.inferred_sex" ]; then
        inferred_sex=$(tr -d '\r\n\t ' < "$folder/${sample}.mosdepth.inferred_sex" || true)
        inferred_sex="${inferred_sex,,}"
        case "$inferred_sex" in
            male|female) ;;
            *) inferred_sex="" ;;
        esac
    fi
    if [ -n "$catalog_sex" ]; then
        if [ -n "$inferred_sex" ] && [ "$inferred_sex" != "$catalog_sex" ]; then
            echo "WARNING: the Sample Catalog lists $sample as ${catalog_sex^^}, but mosdepth inferred ${inferred_sex^^} from the data. Using the Sample Catalog value; correct the catalog record if it is wrong." >&2
        fi
        echo "Sex of $sample from the Sample Catalog: ${catalog_sex^^}" >&2
        echo "${catalog_sex^^}"
        return 0
    fi
    if [ -n "$inferred_sex" ]; then
        echo "Sex of $sample inferred by mosdepth: ${inferred_sex^^}" >&2
        echo "${inferred_sex^^}"
        return 0
    fi
    echo "Warning: could not determine the sex of $sample from the Sample Catalog or mosdepth; defaulting to FEMALE" >&2
    echo "FEMALE"
}


# Alignment hand-off to Merge BAMs. Each alignment task records the BAMs it wrote for a sample in
# a file of its own, <output_folder>/alignment_outputs/<sample_id>.lists/<input file name>.list
# (one BAM file name per line), and makes sure <output_folder>/alignment_outputs/<sample_id>.txt
# exists: the workflow starts one Merge BAMs task per <sample_id>.txt. Merge BAMs takes the files
# of a sample from these lists, so a sample ID can contain periods and can be the prefix of
# another sample ID, and no other BAM in the output folder is ever taken for an alignment.
# One list per task: the tasks of a sample run at the same time on different agents, and lines
# appended to one shared file from several machines can be lost.
# Usage: record_alignment_outputs <output_folder> <sample_id> <input_file> <bam> [<bam> ...]
record_alignment_outputs() {
    local output_folder="$1"
    local sample_id="$2"
    local input_file="$3"
    shift 3
    local list_root="$output_folder/alignment_outputs"
    local list_dir="$list_root/${sample_id}.lists"
    local list_file
    local bam
    list_file="$list_dir/$(basename "$input_file").list"
    if [ "$#" -eq 0 ]; then
        echo "Error: the alignment of $(basename "$input_file") wrote no BAM file for $sample_id" >&2
        return 1
    fi
    mkdir -p "$list_dir"
    for bam in "$@"; do
        basename "$bam"
    done > "$list_file"
    if [ ! -e "$list_root/${sample_id}.txt" ]; then
        echo "The BAM files aligned for $sample_id are listed in ${sample_id}.lists/, one list per input file." > "$list_root/${sample_id}.txt"
    fi
}

# Print the BAM file names the alignment tasks recorded for a sample, sorted, one per line.
# Returns 1 when the folder holds no list for the sample: it was aligned by an older version of
# the workflow, or by other means.
# Usage: recorded_alignment_outputs <output_folder> <sample_id>
recorded_alignment_outputs() {
    local list_dir="$1/alignment_outputs/$2.lists"
    local lists=()
    local names=""
    [ -d "$list_dir" ] || return 1
    mapfile -t lists < <(find "$list_dir" -maxdepth 1 -type f -name '*.list' | sort)
    [ "${#lists[@]}" -gt 0 ] || return 1
    names=$(cat "${lists[@]}" | sed '/^[[:space:]]*$/d' | sort -u)
    [ -n "$names" ] || return 1
    printf '%s\n' "$names"
}

# Record the sex mosdepth inferred for a sample in the Sample Catalog. Never writes the Sex field,
# which is set by people or by an import and is what Sawfish and TRGT use (resolve_sample_sex).
#   - The catalog has an InferredSex field: InferredSex is set to the inferred sex on every run
#     (the record is created if there is none).
#   - The catalog has no InferredSex field: nothing is written; the log says how to add it (a text
#     field with the symbol InferredSex, in the catalog's schema editor or with
#     "gautil client catalog-schema-update").
#   - Sex is set and differs from the inferred sex: a warning; Sex is kept.
# Never fails its task: the catalog is bookkeeping, not an input of this task.
# Usage: record_inferred_sex <sample_id> <inferred sex, MALE or FEMALE; empty: not inferred>
record_inferred_sex() {
    local sample="$1"
    local inferred="${2,,}"
    local catalog="SampleCatalog"
    local schema="" record="" sex=""
    inferred=$(tr -d '\r\n\t ' <<< "$inferred")
    case "$inferred" in
        male|female) ;;
        *) echo "WARNING: mosdepth could not infer the sex of $sample; the Sample Catalog is not updated"; return 0 ;;
    esac
    echo "Sex of $sample inferred by mosdepth: ${inferred^^}"
    record=$(gautil client catalog-export "$catalog" Sample:eq:"$sample" --fields="Sex" --output=json 2>/dev/null || true)
    sex=$(jq -r '[.[].Sex | select(. != null and . != "")][0] // empty' <<< "$record" 2>/dev/null | tr -d '\r\n\t ' || true)
    if [ -n "$sex" ] && [ "${sex,,}" != "$inferred" ]; then
        echo "WARNING: the Sample Catalog lists $sample as $sex, but mosdepth inferred ${inferred^^}. Sawfish and TRGT use the catalog value; correct the record if it is wrong."
    fi
    if ! schema=$(gautil client catalog-schema "$catalog" --output=json 2>/dev/null); then
        echo "WARNING: could not read the schema of the $catalog catalog; the inferred sex is not recorded"
        return 0
    fi
    if ! jq -e '.fields[] | select(.symbol == "InferredSex")' <<< "$schema" > /dev/null 2>&1; then
        echo "The $catalog catalog has no InferredSex field, so the inferred sex is not recorded there."
        echo "To record it, add a text field with the symbol InferredSex to the catalog."
        return 0
    fi
    if gautil client catalog-upsert "$catalog" Sample="$sample" InferredSex="${inferred^}" > /dev/null; then
        echo "InferredSex of $sample in the $catalog catalog set to ${inferred^}"
    else
        echo "WARNING: could not write InferredSex of $sample to the $catalog catalog"
    fi
    return 0
}

# udocker image cache. The images a task pulled are kept as one tar file per cache key,
# <resources>/udocker_cache/<key>.tar, holding the layers/ and repos/ folders of the udocker
# repository. One archive and not the folders themselves, because the repository holds symbolic
# links and file names with colons, which not every workspace storage can hold (CIFS shares,
# object storage mounts). Neither function ever fails its task: without a usable cache udocker
# pulls the images from their registries.

# Usage: restore_udocker_cache <cache_file>
restore_udocker_cache() {
    local cache_file="$1"
    local udocker_dir="${UDOCKER_DIR:-/scratch/.udocker}"
    [ -f "$cache_file" ] || return 0
    echo "Restoring the udocker images from $(basename "$cache_file")..."
    if ! mkdir -p "$udocker_dir" || ! tar -xf "$cache_file" --no-same-owner -C "$udocker_dir"; then
        echo "Could not restore the udocker image cache; the images are pulled from their registries instead"
        # Nothing half restored may stay behind for udocker to trip over
        rm -rf "$udocker_dir/layers" "$udocker_dir/repos"
    fi
    return 0
}

# Usage: save_udocker_cache <cache_file>
# Does nothing when the cache file exists: a cache is written once per key.
save_udocker_cache() {
    local cache_file="$1"
    local udocker_dir="${UDOCKER_DIR:-/scratch/.udocker}"
    local tmp=""
    [ ! -e "$cache_file" ] || return 0
    if [ ! -d "$udocker_dir/layers" ] || [ ! -d "$udocker_dir/repos" ]; then
        return 0
    fi
    echo "Saving the udocker images to $(basename "$cache_file") in the resources folder..."
    if ! mkdir -p "$(dirname "$cache_file")" || ! tmp=$(mktemp "${cache_file}.XXXXXX") || \
       ! tar -cf "$tmp" -C "$udocker_dir" layers repos; then
        echo "Could not save the udocker image cache; later runs pull the images again"
        [ -z "$tmp" ] || rm -f "$tmp"
        return 0
    fi
    # Written under a temporary name and renamed, so that no other task reads a partial file
    if ! mv -f "$tmp" "$cache_file" 2>/dev/null; then
        # Storage that cannot rename (some object storage mounts): copy instead
        if ! cp "$tmp" "$cache_file"; then
            echo "Could not save the udocker image cache; later runs pull the images again"
            rm -f "$cache_file"
        fi
        rm -f "$tmp"
    fi
    return 0
}
