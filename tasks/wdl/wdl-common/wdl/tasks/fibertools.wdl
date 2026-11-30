version 1.0

import "../structs.wdl"

task fibertools_add_nucleosomes {
  meta {
    description: "Add nucleosome calls to a BAM with m6A predictions using fibertools."
    outputs: {
      nucleosome_bam: {
        description: "BAM with nucleosome calls added"
      },
      nucleosome_bam_index: {
        description: "Index for the BAM with nucleosome calls added; only created if the input BAM is aligned"
      }
    }
  }

  parameter_meta {
    m6a_bam: {
      description: "BAM with m6A predictions"
    }
    out_prefix: {
      description: "Output prefix"
    }
    nucleosome_length: {
      description: "Minimum nucleosome length"
    }
    combined_nucleosome_length: {
      description: "Minimum nucleosome length when combining over a single m6A call"
    }
    min_distance_added: {
      description: "Minimum distance needed to add to an already existing nucleosome by crossing an m6A call"
    }
    distance_from_end: {
      description: "Minimum distance from the end of a fiber to call a nucleosome or MSP"
    }
    filter_bit_flag: {
      description: "BAM bit flags to filter on, equivalent to samtools view -F"
    }
    filter_expression: {
      description: "Filtering expression to use for filtering records",
      help: "Supports len() and qual() functions over msp, nuc, m6a, cpg, e.g. \"len(nuc)>150\""
    }
    min_ml_score: {
      description: "Minimum score in the ML tag to use or include in the output"
    }
    uncompressed: {
      description: "Output an uncompressed BAM"
    }
    threads: {
      description: "Number of threads to use"
    }
    mem_gb: {
      description: "Memory to use in GiB"
    }
    runtime_attributes: {
      description: "Runtime attribute structure"
    }
  }

  input {
    File m6a_bam
    String out_prefix
    Int nucleosome_length = 75
    Int combined_nucleosome_length = 100
    Int min_distance_added = 25
    Int distance_from_end = 45
    Int? filter_bit_flag
    String? filter_expression
    Int min_ml_score = 125
    Boolean uncompressed = false
    Int threads = 8
    Int mem_gb = 16
    RuntimeAttributes runtime_attributes
  }

  Int disk_size = ceil(size(m6a_bam, "GB") * 2 + 20)

  command <<<
    set -euo pipefail

    ln --symbolic --verbose "~{m6a_bam}" .

    ft --version

    ft add-nucleosomes \
      --threads ~{threads} \
      --nucleosome-length ~{nucleosome_length} \
      --combined-nucleosome-length ~{combined_nucleosome_length} \
      --min-distance-added ~{min_distance_added} \
      --distance-from-end ~{distance_from_end} \
      ~{if (defined(filter_bit_flag)) then "--filter '" + filter_bit_flag + "'" else ""} \
      ~{if (defined(filter_expression)) then "--ftx '" + filter_expression + "'" else ""} \
      --ml ~{min_ml_score} \
      ~{true="--uncompressed" false="" uncompressed} \
      "~{basename(m6a_bam)}" \
      "~{out_prefix}.nucleosomes.bam"

    sq_count=$(samtools view -H "~{out_prefix}.nucleosomes.bam" | grep -c '^@SQ' || true)
    if [ "${sq_count}" -gt 0 ]; then
      # shellcheck disable=SC2086
      samtools index \
        ~{if threads > 1 then "--threads '" + (threads - 1) + "'" else ""} \
        "~{out_prefix}.nucleosomes.bam"
    fi
  >>>

  output {
    File nucleosome_bam = "~{out_prefix}.nucleosomes.bam"
    File? nucleosome_bam_index = "~{out_prefix}.nucleosomes.bam.bai"
  }

  runtime {
    docker: "~{runtime_attributes.container_registry}/fibertools@sha256:bc721a08a447625400efbb152b6be4f0f36cd7b983429f178771fe326fcd3180"  # 0.13.0
    cpu: threads
    memory: "~{mem_gb} GiB"
    disk: "~{disk_size} GB"
    disks: "local-disk ~{disk_size} SSD"
    preemptible: runtime_attributes.preemptible_tries
    maxRetries: runtime_attributes.max_retries
    zones: runtime_attributes.zones
    cpuPlatform: runtime_attributes.cpuPlatform
  }
}

task fibertools_pileup {
  meta {
    description: "Make a pileup track of Fiber-seq features from a FIRE BAM using fibertools."
    outputs: {
      pileup_bed: {
        description: "Pileup track of Fiber-seq features"
      }
    }
  }

  parameter_meta {
    fire_bam: {
      description: "BAM with Fiber-seq feature calls"
    }
    fire_bam_index: {
      description: "Index for the BAM with Fiber-seq feature calls"
    }
    out_prefix: {
      description: "Output prefix"
    }
    regions: {
      description: "Regions to make a pileup of, e.g. chr1:1-1000",
      help: "If not provided, makes a pileup of the whole genome"
    }
    regions_bed: {
      description: "Regions BED to query"
    }
    include_m6a: {
      description: "Include m6A calls in the pileup"
    }
    include_cpg: {
      description: "Include 5mC (CpG) calls in the pileup"
    }
    haps: {
      description: "Add haplotype-1 and haplotype-2 specific columns for each output column"
    }
    keep_zeros: {
      description: "Keep zero-coverage regions"
    }
    per_base: {
      description: "Write output one base at a time even if the values do not change"
    }
    fiber_coverage: {
      description: "Calculate coverage from the first to the last MSP/NUC position instead of the complete read alignment span"
    }
    no_msp: {
      description: "Exclude MSP columns"
    }
    no_nuc: {
      description: "Exclude NUC columns"
    }
    filter_bit_flag: {
      description: "BAM bit flags to filter on, equivalent to samtools view -F"
    }
    filter_expression: {
      description: "Filtering expression to use for filtering records",
      help: "Supports len() and qual() functions over msp, nuc, m6a, cpg, e.g. \"len(nuc)>150\""
    }
    min_ml_score: {
      description: "Minimum score in the ML tag to use or include in the output"
    }
    fire_filter: {
      description: "Apply the FIRE peak-calling pipeline's fiber-level filters",
      help: "Convenience for skip_no_m6a, min_msp of 10, and min_ave_msp_size of 10; the individual filter inputs still override when both are set"
    }
    skip_no_m6a: {
      description: "Drop fibers with no m6A calls"
    }
    min_msp: {
      description: "Drop fibers with fewer than this many MSP calls"
    }
    min_ave_msp_size: {
      description: "Drop fibers whose average MSP size is below this value"
    }
    threads: {
      description: "Number of threads to use"
    }
    mem_gb: {
      description: "Memory to use in GiB"
    }
    runtime_attributes: {
      description: "Runtime attribute structure"
    }
  }

  input {
    File fire_bam
    File fire_bam_index
    String out_prefix
    Array[String]? regions
    File? regions_bed
    Boolean include_m6a = false
    Boolean include_cpg = false
    Boolean haps = false
    Boolean keep_zeros = false
    Boolean per_base = false
    Boolean fiber_coverage = false
    Boolean no_msp = false
    Boolean no_nuc = false
    Int? filter_bit_flag
    String? filter_expression
    Int min_ml_score = 125
    Boolean fire_filter = false
    Boolean skip_no_m6a = false
    Int? min_msp
    Int? min_ave_msp_size
    Int threads = 8
    Int mem_gb = 16
    RuntimeAttributes runtime_attributes
  }

  Int disk_size = ceil(size(fire_bam, "GB") + size(regions_bed, "GB") + 20)
  Array[String] rgn_list = if defined(regions)
    then select_first([regions])
    else []

  command <<<
    set -euo pipefail

    ln --symbolic --verbose "~{fire_bam}" "~{fire_bam_index}" .
    ~{if (defined(regions_bed)) then "ln --symbolic --verbose '" + regions_bed + "' ." else ""}

    ft --version

    # shellcheck disable=SC2086
    ft pileup \
      --threads ~{threads} \
      ~{sep=" " if (length(rgn_list) > 0)
        then prefix("--rgn ", rgn_list)
        else [""]} \
      ~{if (defined(regions_bed))
        then "--bed '" + basename(select_first([regions_bed])) + "'"
        else ""} \
      ~{true="--m6a" false="" include_m6a} \
      ~{true="--cpg" false="" include_cpg} \
      ~{true="--haps" false="" haps} \
      ~{true="--keep-zeros" false="" keep_zeros} \
      ~{true="--per-base" false="" per_base} \
      ~{true="--fiber-coverage" false="" fiber_coverage} \
      ~{true="--no-msp" false="" no_msp} \
      ~{true="--no-nuc" false="" no_nuc} \
      ~{if (defined(filter_bit_flag)) then "--filter '" + filter_bit_flag + "'" else ""} \
      ~{if (defined(filter_expression)) then "--ftx '" + filter_expression + "'" else ""} \
      --ml ~{min_ml_score} \
      ~{true="--fire-filter" false="" fire_filter} \
      ~{true="--skip-no-m6a" false="" skip_no_m6a} \
      ~{if (defined(min_msp)) then "--min-msp '" + min_msp + "'" else ""} \
      ~{if (defined(min_ave_msp_size)) then "--min-ave-msp-size '" + min_ave_msp_size + "'" else ""} \
      --out "~{out_prefix}.pileup.bed" \
      "~{basename(fire_bam)}"
  >>>

  output {
    File pileup_bed = "~{out_prefix}.pileup.bed"
  }

  runtime {
    docker: "~{runtime_attributes.container_registry}/fibertools@sha256:bc721a08a447625400efbb152b6be4f0f36cd7b983429f178771fe326fcd3180"  # 0.13.0
    cpu: threads
    memory: "~{mem_gb} GiB"
    disk: "~{disk_size} GB"
    disks: "local-disk ~{disk_size} SSD"
    preemptible: runtime_attributes.preemptible_tries
    maxRetries: runtime_attributes.max_retries
    zones: runtime_attributes.zones
    cpuPlatform: runtime_attributes.cpuPlatform
  }
}

