# Archive organization and replay

This pass changes archive presentation and packaging only. Every original source snapshot, wire, input, sample value and raw JSON metadata remains intact. `archive-origin.json` records the initial parent-draft bytes and matches to original `/tmp` artifacts where available. Those source directories are unchanged.

Standard patches, perf/objdump output and log/section output with trailing whitespace or an extra final blank line are stored in deterministic gzip containers. Decompression restores the exact original bytes and SHA256, including patch context spaces. `candidate.review.diff` and `candidate-b-versus-a.review.diff` are separate zero-context review derivatives; their hashes do not replace the original patch hashes.

Markdown links use archived relative paths. Plain text uses LF and one final newline; raw `.arrow`, `.raw`, `.zst` fixtures retain their format bytes. No ELF executable, cache or complete source tree is included. Historical build, timing and finalization scripts retain the original lifecycle and external inputs as provenance; offline replay never calls them.

```sh
python3 verify_archive.py --refresh-checksums
python3 verify_archive.py
```

In the complete Boltha archive, `--read candidate-b/candidate.patch.gz` streams the original patch bytes. Optional `--arrow-reader /path/to/existing/reader --zstd-reader /path/to/existing/zstd` replays archived logical values without compiling or timing. These external executables are deliberately not bundled.

The five-pair candidate B screen uses fresh before and identical frozen Boltha de35 source. Cached f836 is only a wire reference. Current cfb826c +48768f4 integration has its own five pairs and three separate reference pairs; neither epoch overwrites the other. Candidate A remains REJECT. Every weak text/L1 sample, its median0.97713122 and worst0.95327986, remains visible.

The parent supplied recovered completion timestamps/session IDs/direct chunks in receipt manifests. Raw manifests are retained as supplied; no missing event payload or command mapping is invented. The full Boltha gate log is in the validation archive. The parent appended Vort gate65441's actual terminal result: 573/573 steps succeeded; 6535/6537 tests passed (2 skipped), exit 0.

The parent appended the direct terminal receipt and byte-preserving full log, updated the canonical gate state and README notes, and refreshed archive checksums. The earlier audit JSON files describe their original packaging epoch.
