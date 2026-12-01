# Vendoring the upstream WDL

`tasks/wdl/` is the upstream PacificBiosciences/HiFi-human-WGS-WDL **v4.1.0** singleton release
zip, with container digests converted to tags and a small set of local modifications.

## Update procedure

```
wget https://github.com/PacificBiosciences/HiFi-human-WGS-WDL/releases/download/v4.1.0/hifi-human-wgs-singleton.zip
```

1. Replace the contents of the `wdl` folder with the unzipped release (remove files that upstream
   deleted) and commit that pristine drop on its own.
2. Convert the sha256 container references to tags (udocker pulls by tag) and commit:

   ```
   python wdl-container-converter.py --directory wdl --update
   ```

   The converter only rewrites `docker:` runtime lines. The reference data container map in
   `singleton.wdl` is converted by hand (the tag of a digest is listed at
   `https://quay.io/api/v1/repository/pacbio/<image>/tag/`).
3. Re-apply the local modifications below and commit them separately, so that
   `git diff <pristine commit> -- tasks/wdl` always shows exactly what differs from upstream.
4. Run `miniwdl check wdl/singleton.wdl` and update the task wrappers for changed inputs/outputs.
5. Update the reference bundle in `download_resources.task.yaml` and the bundle folder name in the
   task wrappers if upstream published a new one (see `docs/reference_data_containers.md` upstream).

## Local modifications (relative to upstream v4.1.0)

| File | Modification | Effect with default inputs |
| --- | --- | --- |
| all task files | `docker:` digests replaced by tags (step 2) | same images |
| `singleton.wdl` | reference data container map: digests replaced by the tag `4.0.0` | same images |
| `wdl-common/wdl/workflows/deepvariant/deepvariant.wdl` | `docker_image` is a workflow input (default unchanged) so the image can be overridden | none |
| `wdl-common/wdl/workflows/deepvariant/deepvariant.wdl` | `deepvariant_make_examples`: `mem_gb_per_task` is a `Float` (upstream `Int`, same default 4) with `ceil()` in the memory request, so that fractional values can be passed | none |
| `wdl-common/wdl/workflows/deepvariant/deepvariant.wdl` | `deepvariant_make_examples`, `deepvariant_call_variants_cpu`, `deepvariant_postprocess_variants`: new optional inputs `<tool>_bin` (path of the executable, default the upstream path), `extra_args` (appended to the command, default empty) and `dv_mode` (exported as `DV_MODE` when not empty, default empty) | none: the commands are byte-for-byte the upstream commands |
| `wdl-common/wdl/workflows/pbmm2/pbmm2.wdl` | `pbmm2_align_wgs`: new optional input `extra_args` (added after `--min-length`, default empty) | none: the command is byte-for-byte the upstream command |
| `wdl-common/wdl/workflows/pbmm2/pbmm2.wdl` | `pbmm2_align_wgs`: strip FASTQ extensions when deriving the movie name | none for BAM inputs; cleaner output names for FASTQ inputs |
| `wdl-common/wdl/tasks/mosdepth.wdl` | Output names without the reference name (`<sample>.mosdepth.*`) | output file names only |

The new inputs are set by the task wrappers as nested call inputs (for example
`deepvariant.deepvariant_call_variants_cpu.extra_args` or
`humanwgs_singleton.upstream.pbmm2.pbmm2_align_wgs.extra_args`), so no workflow passes them along
and `singleton.wdl`, `upstream.wdl` and `downstream.wdl` are otherwise untouched.
`utils/configuration.sh` is the only place that decides their values: nothing for the `stock`
configuration, and for `optimized` either the `dv_*` wrapper paths plus `DV_MODE` (mode interface
`wrappers`) or explicit flags in `extra_args` (mode interface `flags`), and `-r 500` for pbmm2.

Two modifications of earlier releases are gone: the DeepVariant and Sawfish output names are the
upstream ones again. `deepvariant.task.yaml` drops the reference name when it copies the outputs
(`<sample>.small_variants.vcf.gz`), and `sawfish.task.yaml` passes the output prefix
`<sample>.structural_variants`, which gives `<sample>.structural_variants.vcf.gz` directly.

### Checking that the defaults reproduce upstream

`miniwdl check` and the diff against the pristine commit cover the structure. That the commands
are unchanged can be checked by rendering them: load the pristine and the modified WDL with the
miniwdl Python API, evaluate `task.command` of `deepvariant_make_examples`,
`deepvariant_call_variants_cpu`, `deepvariant_call_variants_gpu`,
`deepvariant_postprocess_variants` and `pbmm2_align_wgs` (with and without chunking) for the same
inputs, leaving the new inputs at their defaults, and compare the resulting text. For v4.1.0 the
rendered commands are identical byte for byte.

## Reference data

The task wrappers read `<RESOURCES_PATH>/hifi-wdl-resources-v4.0.0-GRCh38/GRCh38/` (Zenodo record
21517827, file `hifi-wdl-resources-v4.0.0-GRCh38.tar`), downloaded by
`download_resources.task.yaml`. Upstream itself no longer takes these files as inputs: since
v4.0.0 `singleton.wdl` unpacks them from a reference data container
(`quay.io/pacbio/workflow-data-container-hifi-human-wgs-wdl-grch38:4.0.0`), whose manifest lists
the same files plus three settings that the wrappers leave at the defaults of the vendored tasks:
`max_norm_female_chrY_depth` 0.1, `paraphase_genome_build` 38 and `run_starphase` true. Only
`pacbio_wgs_singleton.task.yaml`, which runs `singleton.wdl` itself, uses the container.

## Wrapper status against v4.1.0

All wrappers call v4.1.0 task names and inputs: `pbmm2`, `merge_bams` (samtools on the agent, not
the upstream pbsamoa task), `deepvariant`, `mosdepth`, `sawfish`, `paraphase`, `mitorsaw`, `kivvi`
(new), `hiphase`, `trgt`, `cpg_and_methbat` (MethBat pileup and profile), `stats` (pbjam, bcftools
stats, SV stats), `pbstarphase`, `upload_pgx_results` and `pacbio_wgs_singleton` (whole-workflow
task).

Differences from the upstream workflow that remain in the staged workflow:

- BAMs are merged with `samtools merge` on the agent instead of `pbsamoa merge`.
- Output names carry no reference name where the wrappers pass their own prefix
  (`<sample>.haplotagged.bam`, `<sample>.trgt.*`, `<sample>.structural_variants.*`,
  `<sample>.mitorsaw.*`, `<sample>.mosdepth.*`, `<sample>.small_variants.*`).
- The consolidated statistics table and messages file of upstream (`consolidate_stats`) are not
  produced; each task writes its values as `<sample>.<task>.<name>` files instead.
- fibertools (optional upstream, off by default), GPU and Parabricks DeepVariant are not wired.
- Alignment chunking is off by default (it only helps when chunks run on several nodes).
- At most one failed-reads file per sample is supported (upstream merges several).
- Sex comes from the Sample Catalog, then from the mosdepth inference, instead of only from the
  mosdepth inference.
