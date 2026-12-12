# Matched three-codec decode baseline, December 12

The measured revision is `ed619614e9a305a6d4a9f34d0dbf661f0a26100c`. The
matrix reuses the 216 encoded fixtures and pinned reference binaries from the
[December 10 epoch](../current-baseline-20261210/README.md) after checking their
sizes and SHA-256 hashes. Both sides decode the same bytes in every lifecycle
condition. The probe checks the plaintext and guards after every timed batch.

## Results

Each row aggregates 72 corpus/size/producer conditions.

| Codec and lifecycle | Reference | Vort MiB/s | Reference MiB/s | Vort / reference | Vort / reference time |
| --- | --- | ---: | ---: | ---: | ---: |
| Raw Deflate cold | libdeflate 1.26 | 1,120.11 | 1,279.70 | **87.53%** | 1.14248x |
| Zstd cold | libzstd 1.6.0 | 1,167.42 | 1,394.08 | **83.74%** | 1.19415x |
| Brotli cold | libbrotli 1.2.0 | 402.60 | 477.99 | **84.23%** | 1.18724x |
| Zstd prepared | libzstd 1.6.0 | 1,200.81 | 1,401.60 | **85.67%** | 1.16722x |
| Deflate reference-only prepared | libdeflate 1.26 | 1,119.67 | 1,281.05 | 87.40% | 1.14413x |

The weakest cold conditions are Deflate `mr` 64 KiB L6 at 79.21%,
Zstd `nci` 64 KiB L19 at 65.61%, and full Brotli `samba` q11 at 64.84%.
[Aggregate estimates and intervals](aggregate.json)

## Measurement

The compiler is Zig 0.16.0 ReleaseFast targeting `x86_64-linux-gnu` with
`skylake+pku+sgx`. Each benchmark child runs one thread on logical CPU 15
of the i7-10700K, with the `powersave` governor and turbo enabled.
The 12 Silesia files are measured at 64 KiB, 1 MiB and full size, with two
producer levels per codec. The prior build groups are paused for measurement.
The isolation log records the process cohort and validates unchanged CPU
counters before measurement, after each row, and at completion. The runner
resumes those groups on exit.

The same ordered schedule uses two warmup and six measured AB/BA pairs per
child, with 100, 20 and one iteration at the three respective sizes.
Each of the 360 rows selects the child with the lowest combined measured
Vort and reference time out of three. Aggregate estimates give equal weight
to each row. Fixed-row paired confidence intervals describe timing variation
on this host and corpus after child selection.

Cold lifecycle timing includes the state creation and cleanup performed by
each API. Zstd's prepared row also measures a retained decoder on both sides.
The Deflate reference-only prepared comparison retains the libdeflate
decompressor while Vort uses its one-shot API. Whole-child RSS includes
both decoders, buffers, loaded libraries and validation.

## Replay

`raw.tar.xz` preserves every selected and unselected report, the RSS and
stderr sidecars, matrix manifest, host and reference identities, build log,
measurement command and isolation records. The manifest binds the original
fixture and probe bytes by SHA-256. Using `tools/decode` from the measured
revision, replay the reports and recompute the aggregate without running
either decoder.

```sh
epoch=docs/performance/decode/current-baseline-20261212
(cd "$epoch" && sha256sum -c SHA256SUMS)
PYTHONDONTWRITEBYTECODE=1 PYTHONPATH="$PWD/tools/decode" \
  python3 "$epoch/replay.py" "$epoch/raw.tar.xz" --check "$epoch/aggregate.json"
```

The benchmark covers the public caller-buffer one-shot paths and the listed
context lifecycles. Callback throughput needs its own matrix with matching
source and sink limits and explicit setup costs. The existing compatibility
drivers exercise raw Deflate via `inflateBack`, Zstd via
`ZSTD_decompressStream`, and Brotli via `BrotliDecoderTakeOutput`.
