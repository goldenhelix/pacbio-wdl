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

3. Re-apply the local modifications below and commit them separately, so that
   `git diff <pristine commit> -- tasks/wdl` always shows exactly what differs from upstream.
4. Run `miniwdl check wdl/singleton.wdl` and update the task wrappers for changed inputs/outputs.

## Local modifications (relative to upstream v4.1.0)

| File | Modification |
| --- | --- |
| all task files | `docker:` digests replaced by tags (step 2) |
| `wdl-common/wdl/workflows/deepvariant/deepvariant.wdl` | Output names without the reference name (`<sample>.small_variants.vcf.gz`, `.g.vcf.gz`, call_variants tar) |
| `wdl-common/wdl/workflows/deepvariant/deepvariant.wdl` | `deepvariant_make_examples`: `Float mem_gb_per_task = 1.5` (upstream `Int ... = 4`) and `ceil()` in the memory request |
| `wdl-common/wdl/workflows/deepvariant/deepvariant.wdl` | `docker_image` is a workflow input (default unchanged) so the image can be overridden |
| `wdl-common/wdl/workflows/pbmm2/pbmm2.wdl` | `pbmm2_align_wgs`: strip FASTQ extensions when deriving the movie name |
| `wdl-common/wdl/tasks/mosdepth.wdl` | Output names without the reference name |
| `wdl-common/wdl/tasks/sawfish.wdl` | `sawfish_call` VCF written as `<out_prefix>.structural_variants.vcf.gz` |

The reference data bundle used by the task wrappers is still `hifi-wdl-resources-v3.1.0`
(see `download_resources.task.yaml`).

## Wrapper status against v4.1.0

Updated: `pbmm2`, `merge_bams` (no change needed), `deepvariant`, `mosdepth`, `sawfish`,
`paraphase`, `mitorsaw`, `pbstarphase`, `upload_pgx_results`.

Not yet updated (they still call v3.1.0 task names/inputs and fail against the vendored WDL):
`trgt`, `hiphase`, `cpg_and_methbat`, `stats`, `pacbio_wgs_singleton` (whole-workflow task).
Until they are, use `pacbio_align_call.workflow.yaml`; `pacbio_wgs_singleton.workflow.yaml` stops at
the TRGT stage.
