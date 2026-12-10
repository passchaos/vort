# Brotli allocating summary under a working-memory cap

On `cc3ce139`, the allocating summary retried context-history exhaustion
with the maximum allowed window. A valid standard stream could therefore
fail `WorkingMemoryLimitExceeded` even when the caller could supply more
heap than the stream's entire decoded size. The retry now starts with the
observed missing distance. Each subsequent pass can reserve geometric
growth within the available budget. The final block's declared end bounds
the largest ring that could be useful.

## Matched reference streams

The inputs were the first 1,048,576 bytes and all 5,345,280 bytes of Silesia
`xml`. libbrotli 1.2.0 (`558fc64`) encoded each with
`BrotliEncoderCompress(6, lgwin, GENERIC, ...)` and independently decoded
each wire back to the original bytes. Both Vort builds used Zig 0.16.0
ReleaseFast on x86-64 Linux. Each call to `br.summarizeStreamAllocWithOptions`
used a fresh profile, unlimited logical output and no dictionary. The table
reports peak codec-requested heap in bytes with no working-memory cap.
All calls released their heap before returning.

| Decoded bytes | lgwin | Wire bytes | Farthest LZ77 copy | Baseline peak | Updated peak |
| ---: | ---: | ---: | ---: | ---: | ---: |
| 1,048,576 | 22 | 134,106 | 987,136 | 4,194,368 | 1,048,656 |
| 1,048,576 | 24 | 134,106 | 987,136 | 16,777,280 | 1,048,656 |
| 5,345,280 | 22 | 506,129 | 4,193,998 | 4,194,368 | 4,194,368 |
| 5,345,280 | 24 | 506,182 | 5,152,992 | 16,777,280 | 5,345,360 |

At a 1,100,000-byte cap both updated 1 MiB rows succeeded and both baseline
rows failed. At a 5,500,000-byte cap the updated full-file lgwin 24 row
succeeded and the baseline failed. A 1,100,000-byte cap still refused both
full-file rows. The 80 bytes above the final plaintext size in the smaller
examples belong to the native operation ledger.

| Input | lgwin | Wire SHA-256 |
| --- | ---: | --- |
| 1 MiB | 22 | `8d1c3a19071f3778ad30ab49d135e1cce000e7bca38e9eede6031c3850ee04e3` |
| 1 MiB | 24 | `ff9b07ee99eb14d8c7c35e8f53f3de5d777348f4ac308b7c66442ca29ad199e3` |
| Full | 22 | `803c10dae9fb558b5c4bef96db9870110154a2f8d644ccf917c2056044786091` |
| Full | 24 | `e4131a9e46de2e57bee32460a74aa70ee88267f1f515465dd3a2b6dca95cbe7b` |

## Reproduce the budgeted differential

The upstream wide-stream runner takes the maximum distance measured with a
caller-owned history ring, allows another 1 KiB for bookkeeping, and compares
every field of the allocating summary with that oracle. For the lgwin 22
rows above it measured 988,160 bytes of requested heap for the 1 MiB prefix
and 4,194,368 bytes for the full file. Both fixed-history preflights reported
history exhaustion.

```sh
corpus_dir="$HOME/Work/corpora/silesia-20261025/files"
prefix=$(mktemp)
head -c 1048576 "$corpus_dir/xml" > "$prefix"
LD_LIBRARY_PATH="$HOME/Work/brotli/build-vort" \
  zig build -Doptimize=ReleaseFast run-codec-differential-fuzz -- \
  --real-brotli-wide --real-file="$prefix" --real-file="$corpus_dir/xml"
rm "$prefix"
```
