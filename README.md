# PacBio HiFi WGS Analysis

This repository contains workflows for PacBio HiFi (High-Fidelity) whole genome sequencing analysis based on the [PacificBiosciences/HiFi-human-WGS-WDL](https://github.com/PacificBiosciences/HiFi-human-WGS-WDL) pipeline, release **v4.1.0**, for the **GRCh38** reference. This comprehensive pipeline provides end-to-end analysis of PacBio HiFi reads, including alignment, variant calling, structural variant detection, and pharmacogenomic analysis.

## Prerequisite

**IMPORTANT**: Before running any workflows, you must first run the **Download PacBio Reference Data Resources** task to download and prepare the required reference data bundle. This task downloads the GRCh38 reference genome and associated files from Zenodo.

Before downloading, use [Workspace Settings](./manage/settings) to specify the target location with the `RESOURCES_PATH` variable.

See [Server Prerequisites](#server-prerequisites) for the exact files and for the container images that must be available.

## Overview

This repository provides a comprehensive PacBio HiFi analysis workflow that runs the tools of the upstream workflow in the upstream order:

1. **Alignment**: PacBio HiFi read alignment using pbmm2, then one merged BAM per sample
2. **Coverage Analysis**: Mosdepth for depth of coverage calculations and sex inference
3. **Variant Calling**: DeepVariant for high-accuracy small variant detection
4. **Structural Variant Detection**: Sawfish for structural variant and copy number discovery
5. **Gene Haplotyping, Mitochondria, Repeats**: Paraphase, Mitorsaw and Kivvi (LPA KIV-2 and D4Z4) on the aligned BAM
6. **Haplotype Phasing**: HiPhase jointly phases the small and structural variants and haplotags the BAM
7. **Tandem Repeat Analysis**: TRGT genotypes tandem repeats from the haplotagged BAM (plus baited fail reads, when provided)
8. **Methylation**: MethBat for 5mC / 5hmC pileups and methylation profiles
9. **Pharmacogenomic Analysis**: PBStarPhase for pharmacogenomic diplotype calling
10. **Statistics Generation**: read, small variant and structural variant statistics
11. **VarSeq Integration**: Optional VarSeq project creation

Since v4.1.0 of this repository TRGT runs **after** HiPhase, as upstream does since v4.0.0: TRGT reads the haplotags from the BAM, so its VCF (`<sample>.trgt.sorted.vcf.gz`) is no longer phased by HiPhase, and failed reads are passed to TRGT as a separate BAM instead of being merged into the aligned BAM.

## Stock and Optimized Configurations

Both workflows have a **Configuration** parameter (on the pbmm2 Alignment stage) with two values. Everything not listed here is identical between the two, so the same manifest can be run once with each value, into two different output folders, to compare them.

| | `stock` | `optimized` (default) |
| --- | --- | --- |
| pbmm2 align | upstream command | upstream command with `-r 500` (chaining/alignment bandwidth 500; about 1.4x faster alignment, small variant and Sawfish accuracy unchanged in our measurements) |
| DeepVariant image | `google/deepvariant:1.10.0` | `registry.goldenhelix.com/public/deepvariant-gh:1.10.0-gh4` (Golden Helix build of DeepVariant 1.10.0) |
| DeepVariant commands | upstream commands | selected by **DeepVariant Mode**, see below |
| make_examples tasks running at a time on a 32-core / 64 GB agent | 16 of 64 (upstream 1.10.0 peaks near 33 GB with 16 and does not fit 32) | 32 of 64 (peaks near 37 GB at 30x) |

`optimized` is the default. Its fast DeepVariant modes need a CPU with `avx512_bf16` or `amx_bf16`; on other CPUs use DeepVariant Mode `exact` or the `stock` configuration.

With `stock` the pbmm2 and DeepVariant commands that run are byte-for-byte the commands of upstream v4.1.0 (see `tasks/setup.md` for how this is checked). The failed-reads alignment always uses the stock pbmm2 command.

### DeepVariant Mode

The **DeepVariant Mode** parameter (DeepVariant stage) is only used by the `optimized` configuration:

| Mode | Inference | Promotion of near-miss sites to calls |
| --- | --- | --- |
| `fast` (default) | reduced-precision OpenVINO inference | yes, margins 2 (SNPs) / 4 (indels) |
| `fast_no_promotion` | reduced-precision OpenVINO inference | no |
| `fast_high_sensitivity` | reduced-precision OpenVINO inference | yes, margins 4 / 6 |
| `exact` | as upstream | no; output identical to upstream DeepVariant 1.10.0 |

Advanced parameters of the DeepVariant stage:

- **DeepVariant Container Image**: overrides the image of the configuration. With `stock` only the image changes; the upstream commands are kept.
- **DeepVariant Mode Interface**: how the mode reaches the tools.
  - `wrappers` (default): the `dv_make_examples`, `dv_call_variants` and `dv_postprocess_variants` wrappers of the image are run with `DV_MODE` set to the mode. Needs `deepvariant-gh:1.10.0-gh4` or later.
  - `flags`: the regular binaries are run and the flags of the mode are passed explicitly (`--inference_engine=openvino --openvino_cache_dir=openvino_cache --inference_precision=bf16` for call_variants in the fast modes, `--promote_snp_max_pl=N --promote_indel_max_pl=M` for postprocess_variants). Use this with `deepvariant-gh:1.10.0-gh3`, which has the same binaries but no wrappers: set the image to `registry.goldenhelix.com/public/deepvariant-gh:1.10.0-gh3` and the interface to `flags`.
- **make_examples Memory per Task (GB)** (task parameter): the memory budget that decides how many make_examples tasks run at a time; 3.0 for `stock`, 1.5 for `optimized`.

The pbmm2 task has an advanced **Extra pbmm2 align Arguments** parameter that overrides the extra arguments of the configuration (none for `stock`, `-r 500` for `optimized`).

The two configurations are defined in one place, `tasks/utils/configuration.sh`.

## Workflows

### PacBio WGS Singleton

`pacbio_wgs_singleton.workflow.yaml` runs the complete analysis as one stage per tool:

```
Prepare Directories -> pbmm2 Alignment -> Merge BAMs
  -> mosdepth, DeepVariant, Paraphase, Kivvi
  -> Sawfish (after DeepVariant and mosdepth), Mitorsaw (after mosdepth)
  -> HiPhase
  -> TRGT, CpG and MethBat Analysis, Secondary Analysis Stats, PBStarPhase -> Upload PGx Results
  -> (optional) Generate VSBatch File -> Create VarSeq Project
```

HiPhase replaces the aligned BAM and the unphased VCFs in the output folder with the haplotagged BAM and the phased VCFs, so it starts only after every stage that reads the aligned BAM has finished.

### Align and Call Workflow

`pacbio_align_call.workflow.yaml` (**PacBio Align and Call**) runs only the first four stages of the
singleton workflow, reusing the same tasks: Prepare Directories, pbmm2 Alignment, Merge BAMs and
DeepVariant. For each sample in the manifest it produces `<sample>.aligned.bam` (+ `.bai`),
`<sample>.small_variants.vcf.gz` (+ `.tbi`) and `<sample>.small_variants.g.vcf.gz` (+ `.tbi`) in the
output folder. It takes the same Batch TSV File, Folder Name, Base Output Folder, Configuration and
DeepVariant parameters as the singleton workflow.

### Whole Workflow as One Task

`tasks/pacbio_wgs_singleton.task.yaml` (**PacBio HiFi WGS Pipeline**) runs the vendored upstream entry point `tasks/wdl/singleton.wdl` in a single miniwdl run on one agent, for one uBAM (and optionally one fail reads uBAM). It has the same Configuration and DeepVariant parameters. Outputs keep the upstream names (`<sample>.GRCh38.*`); there is no VarSeq or Sample Catalog integration. It does not use the downloaded reference bundle but the upstream reference data container (see below).

### Workflow Parameters

- **Batch TSV File**: A TSV file containing a sample manifest with alignment files and their associated samples
- **Folder Name**: Optional name for the output folder. If left blank, the name of the folder containing the batch TSV file will be used
- **Base Output Folder**: The base output folder where the output directory will be created
- **Configuration**: `stock` or `optimized`, see above
- **DeepVariant Mode**, **DeepVariant Container Image**, **DeepVariant Mode Interface**: see above
- **Cache Udocker Image**: Option to cache Docker images for faster subsequent runs

### Input Requirements

The workflow expects a TSV (tab-separated values) sample manifest file that maps PacBio HiFi unaligned BAM (uBAM) or FASTQ files to sample identifiers. This format is required because the PacBio sequencer output directory structure does not correspond to sample names, and there are separate directories for `hifi_reads` and `failed_reads` that may be related to the same sample.

The TSV file must contain the following columns:
- **alignment_file**: Path to the alignment file (uBAM or FASTQ)
- **sample_id**: Sample identifier
- **failed_target**: Boolean value (`true` or `false`) indicating whether this is a failed target read file

The format supports one or more HiFi reads uBAM or FASTQ files to be associated with a sample. Files with `failed_target=false` will be processed in parallel and then merged. Files with `failed_target=true` are failed reads: the reads from the regions flagged in the TRGT catalog are aligned to `<sample>.GRCh38.baited_fail_reads.bam` and added to TRGT genotyping. Use at most one `failed_target=true` file per sample.

**Example TSV manifest file:**

```
alignment_file	sample_id	failed_target
CloudStorage/RevioOutput/1_A01/hifi_reads/m84039_241001_220042_s2.hifi_reads.bc2018.bam	HG002	false
CloudStorage/RevioOutput/1_A01/hifi_reads/m84039_241001_220042_s2.hifi_reads.bc2019.bam	HG002	false
CloudStorage/RevioOutput/1_A01/fail_reads/m84039_241001_220042_s2.fail_reads.bc2018.bam	HG002	true
CloudStorage/RevioOutput/1_B01/hifi_reads/m84039_241001_220043_s3.hifi_reads.bc2020.bam	HG003	false
CloudStorage/RevioOutput/1_B01/hifi_reads/m84039_241001_220043_s3.hifi_reads.bc2021.bam	HG003	false
CloudStorage/RevioOutput/1_B01/fail_reads/m84039_241001_220043_s3.fail_reads.bc2020.bam	HG003	true
```

A directory will be created in the `base_output_folder` with the name specified by `folder_name` (or derived from the parent folder of the input TSV if left blank).

### Output Structure

The singleton workflow writes all files of a sample into the output folder:

| Files | From |
| --- | --- |
| `<sample>.haplotagged.bam` (+ `.bai`) | HiPhase (replaces `<sample>.aligned.bam`) |
| `<sample>.small_variants.phased.vcf.gz` (+ `.tbi`), `<sample>.small_variants.g.vcf.gz` (+ `.tbi`) | DeepVariant, phased by HiPhase |
| `<sample>.structural_variants.phased.vcf.gz` (+ `.tbi`), `<sample>.structural_variants.copynum.bedgraph`, `.depth.bw`, `.gc_bias_corrected_depth.bw`, `.copynum.summary.json`, `.supporting_reads.json.gz` | Sawfish, phased by HiPhase |
| `<sample>.GRCh38.hiphase.stats.tsv`, `.blocks.tsv`, `.haplotags.tsv.gz` | HiPhase |
| `<sample>.trgt.sorted.vcf.gz` (+ `.tbi`), `<sample>.trgt.spanning.sorted.bam` (+ `.bai`), `<sample>.trgt.dropouts.txt` | TRGT |
| `<sample>.GRCh38.5mC.bed.gz`, `<sample>.GRCh38.5hmC.bed.gz` (+ `.tbi`), `<sample>.GRCh38.methbat.profile.tsv` | MethBat |
| `<sample>.mosdepth.summary.txt`, `.regions.bed.gz` (+ `.csi`), `.depth_distribution.png` | Mosdepth |
| `<sample>.paraphase.json`, `.paraphase.bam` (+ `.bai`), `<sample>.paraphase_vcfs.tar.gz` | Paraphase |
| `<sample>.mitorsaw.vcf.gz` (+ `.tbi`), `<sample>.mitorsaw.json` | Mitorsaw |
| `<sample>.GRCh38.kivvi.kiv2.*`, `<sample>.GRCh38.kivvi.d4z4.*` (VCF, JSON, BAM, SVG; only when genotyping succeeds) | Kivvi |
| `<sample>.pbstarphase.json`, `<sample>.pbstarphase.tsv` | PBStarPhase |
| read length / quality / MAPQ / identity plots, `<sample>.GRCh38.small_variants.vcf.stats.txt`, `.bcftools_roh.*`, `.sv_stats.png`, distribution plots | Secondary Analysis Stats |
| `<sample>.<task>.<name>` | single values reported by a task (counts, mean depth, inferred sex, messages) |

## Individual Tasks

The repository also provides individual tasks that can be run independently:

### Core Analysis Tasks
- **pbmm2.task.yaml**: PacBio HiFi read alignment (Configuration parameter)
- **deepvariant.task.yaml**: High-accuracy variant calling (Configuration, DeepVariant Mode, optional container image)
- **sawfish.task.yaml**: Structural variant detection
- **hiphase.task.yaml**: Variant phasing and haplotagging
- **trgt.task.yaml**: Tandem repeat genotyping (after HiPhase)

### Specialized Analysis Tasks
- **mitorsaw.task.yaml**: Mitochondrial variant analysis
- **paraphase.task.yaml**: Gene haplotype analysis
- **kivvi.task.yaml**: LPA KIV-2 and D4Z4 repeat genotyping
- **mosdepth.task.yaml**: Coverage analysis
- **cpg_and_methbat.task.yaml**: Methylation pileups and profiles
- **pbstarphase.task.yaml**: Pharmacogenomic analysis

### Utility Tasks
- **stats.task.yaml**: Statistics generation
- **vspipeline.task.yaml**: VarSeq project creation
- **upload_pgx_results.task.yaml**: Results upload to Sample Catalog
- **pacbio_wgs_singleton.task.yaml**: the whole upstream workflow as one task

## Resource Requirements

The default requirements configuration of both workflows is `32 Cores 64 GB`: every stage fits a 32-core / 64 GB agent. The other configurations (`Nominal Genomes`, `High Depth Genomes`) give pbmm2, DeepVariant and Sawfish more.

| Stage | Agent (32 Cores 64 GB) | What the upstream v4.1.0 task requests |
| --- | --- | --- |
| pbmm2 Alignment | 32 cores / 64 GB | index 8 threads / 32 GiB, align 32 threads / 64 GiB |
| Merge BAMs | 8 / 16 | upstream merges with pbsamoa (32 threads / 32 GiB); this repository uses samtools |
| DeepVariant | 32 / 64 | make_examples 8 calls of 8 threads / 32 GiB each, call_variants **64 threads** / 28 GiB, postprocess 8 threads / 48 GiB |
| mosdepth | 8 / 8 | 4 threads / 8 GiB |
| Sawfish | 32 / 64 | 32 threads / 32 GiB (discover and call) |
| Paraphase | 16 / 32 | 8 threads / 16 GiB |
| Mitorsaw | 32 / 64 | 4 threads / 32 GiB |
| Kivvi | 4 / 16 | 2 threads / 8 GiB (each of the two tasks) |
| HiPhase | 16 / 64 | 16 threads / **96 GiB** |
| TRGT | 16 / 32 | 16 threads / 32 GiB |
| CpG and MethBat Analysis | 8 / 16 | pileup 8 threads / 16 GiB |
| Secondary Analysis Stats | 8 / 16 | pbjam 8 threads / 8 GiB |
| PBStarPhase | 16 / 32 | 2 threads / 8 GiB |

Two upstream requests are larger than a 32-core / 64 GB agent. Both are capped to the agent by the task wrappers:

- **HiPhase** asks for 96 GiB. It runs with the 64 GB of the agent; if it runs out of memory on a deep genome, run the HiPhase stage on a larger agent.
- **DeepVariant call_variants** asks for up to 64 threads; it gets the cores of the agent.

DeepVariant make_examples is sized by this repository rather than by the upstream request (32 GiB per call): see [Stock and Optimized Configurations](#stock-and-optimized-configurations).

Scratch storage: allow about 200 GB for a 30x genome (HiPhase holds the aligned and the haplotagged BAM at the same time).

## Server Prerequisites

### Reference Data

All staged tasks read the reference data from

```
<workspace>/<RESOURCES_PATH>/hifi-wdl-resources-v4.0.0-GRCh38/GRCh38/
```

which is where the **Download PacBio Reference Data Resources** task puts it. The bundle is the GRCh38 file of [Zenodo record 21517827](https://zenodo.org/records/21517827) ("Reference data bundle for PacificBiosciences/HiFi-human-WGS-WDL", version 4.0.0; the raw files behind the upstream reference data container):

```
https://zenodo.org/records/21517827/files/hifi-wdl-resources-v4.0.0-GRCh38.tar
3,163,955,200 bytes, md5 78b32ceec4bf1cc0aaeb7221a949d53d, uncompressed tar
```

Unpacked in `<workspace>/<RESOURCES_PATH>` it provides the files the tasks use:

| File below `hifi-wdl-resources-v4.0.0-GRCh38/GRCh38/` | Size | Used by |
| --- | --- | --- |
| `human_GRCh38_no_alt_analysis_set.fasta` | 3.1 GB | all tasks that need the reference |
| `human_GRCh38_no_alt_analysis_set.fasta.fai` | 8 KB | all tasks that need the reference |
| `trgt/adotto_strchive_20250827.hg38.bed.gz` | 18.6 MB | TRGT, pbmm2 (failed reads) |
| `sawfish/annotation_and_common_cnv.hg38.bed.gz` (+ `.tbi`) | 38 KB | Sawfish |
| `sawfish/expected_cn.hg38.XX.bed`, `sawfish/expected_cn.hg38.XY.bed` | < 1 KB | Sawfish, TRGT |
| `methbat/cpgIslandExt.sorted.hg38.tsv` | 1.1 MB | MethBat |

The bundle of the previous release (`hifi-wdl-resources-v3.1.0`) is no longer read and can be removed once no v3 workflow uses it. The other static settings of the upstream reference container are the defaults of the vendored tasks (`max_norm_female_chrY_depth` 0.1, Paraphase genome build 38, StarPhase enabled).

The upstream reference `GRCh38_GIABv3` (the second file of the Zenodo record) is not supported by the task wrappers.

### Container Images

The tasks run their tools in containers that miniwdl pulls with udocker on the agent. The registries (`quay.io`, Docker Hub, `registry.goldenhelix.com`) must be reachable from the agents, or the images must already be in the udocker cache (`<RESOURCES_PATH>/udocker_cache`, filled by the first run when **Cache Udocker Image** is on).

Singleton workflow, `stock`:

```
quay.io/pacbio/pbmm2:26.2.99_build1
quay.io/pacbio/pbtk:3.5.0_build2
quay.io/pacbio/pb_wdl_base:build4
quay.io/pacbio/mosdepth:0.3.14_build1
google/deepvariant:1.10.0
quay.io/pacbio/sawfish:2.3.1_build1
quay.io/pacbio/paraphase:4.1.0_build1
quay.io/pacbio/mitorsaw:0.2.13_build1
quay.io/pacbio/kivvi:1.1.0_build1
quay.io/pacbio/hiphase:1.7.0_build2
quay.io/pacbio/trgt:5.1.0_build2
quay.io/pacbio/methbat:1.1.0_build2
quay.io/pacbio/pbjam:0.4.1_build2
quay.io/pacbio/pbstarphase:2.2.0_build1
```

Singleton workflow, `optimized`: the same list with `google/deepvariant:1.10.0` replaced by

```
registry.goldenhelix.com/public/deepvariant-gh:1.10.0-gh4
```

(or `registry.goldenhelix.com/public/deepvariant-gh:1.10.0-gh3` with the `flags` mode interface).

The Align and Call workflow needs `pbmm2`, `pbtk`, `pb_wdl_base` (failed reads only) and the DeepVariant image of the configuration.

The HiPhase catalog step, Upload PGx Results and the VarSeq stages use the image configured as `VSPIPELINE_DOCKER_IMAGE` on the server. Merge BAMs uses the samtools of the agent.

The whole-workflow task (`pacbio_wgs_singleton.task.yaml`) additionally needs

```
quay.io/pacbio/workflow-data-container-hifi-human-wgs-wdl-grch38:4.0.0     (about 930 MB, the reference data)
quay.io/pacbio/pbsamoa:20260811_build1                                      (only when several BAMs are merged)
```

### Other

- miniwdl 1.9.0 or later with udocker on the agents (the vendored WDL was checked with miniwdl 1.16.0).
- `jq`, `samtools`, `bgzip` and `tabix` on the agents, as before.

## Getting Started

1. **Set up resources**: Configure `RESOURCES_PATH` in Workspace Settings
2. **Download reference data**: Run the "Download PacBio Reference Data Resources" task
3. **Prepare input data**: Create a TSV sample manifest file with columns `alignment_file`, `sample_id`, and `failed_target` mapping your PacBio HiFi uBAM or FASTQ files to sample identifiers
4. **Run the workflow**: Execute the PacBio WGS Singleton workflow with the batch TSV file, base output folder, and optional folder name. To compare the configurations, run it twice with the same manifest, once with Configuration `stock` and once with `optimized`, using two different folder names

## Notes

- The workflow calls the individual WDL steps from the PacBio WDL workflow, based on the singleton workflow
- `tasks/setup.md` describes how the upstream WDL is vendored and lists every local modification
