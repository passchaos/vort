# Zstd incremental literal-tail contract and resource measurements

**The production candidate reached 238,384 B of synchronous stack on all six warmed 4 KiB whole-frame push schedules**, leaving 23,760 B to the 256 KiB target. On checked and unchecked OpenOffice 1 MiB the preceding contiguous-history candidate had reached 367,296 B. This package restores the exact original contract evidence for ELF `ee7875bf94a3b184447bdc7c5f7c6721e41babb835480de2d0025511a9468c69`, measured against `6bea97e5bad2f7630f9fcea8ff76dfcf0d01d118add6c5f82017de345c0d0e99`. Its two-file patch is `1a33df2888d887fc8e2fbc1330e6ab1d7cd98acaa39d78c2b6aa98e1e61617cf` on parent source tree `e6a71c9a983df95758c3f84058f6b8e3c2f30e93`. [Verified totals](summary.json) / [Development study and measured images](../push-window-literal-placement-20261223/README.md)

| Native retained caller operation | Baseline | Final candidate |
| --- | ---: | ---: |
| Complete warmed Dickens / OpenOffice / Dickens with dictionary, 4 KiB, each with the checksum on and off | 238,352 B | 238,384 B |
| OpenOffice block prepared with 126,970 or 131,032 bytes of previous history, single step | 238,080 B | 238,112 B |
| Following output-only 4 KiB step | 210,552 B | 210,200 B |

Exact production-image breakpoints observed 144 successful partial publications, 20 borrowing previous history. They included 76 new and 52 reused four-stream Huffman tables, two new and two reused one-stream tables, 10 raw-literal blocks and two RLE-literal blocks. In 18 cold/warm conditions the two images had matching requested and glibc usable heap records on 25,620 steps per role. Two different stack paint bytes were used on 11,400 actual steps per role per color. Later 256-byte drains were sampled. Touched stack on these inputs, step heap requests, and total process memory have different scopes. No RSS or worst-case stack bound is derived here. [Per-stage high-water marks and counts](stages.csv)

## Public decoder behavior

- **234 paired scenarios**, including the 216 inherited scenarios rerun on the exact final candidate, compared 15,813 public steps and 4,091 allocator operations per role. Cases cover decoder movement, replacing caller input/output slices, binding refusal, dictionaries, quota edges, reset, finish, late checksum errors, allocation refusal and recovery. Twelve of the 18 added scenarios stopped in the candidate's owned output window at the nominated point. The six long-Huffman-tail scenarios exercise the fallback control. The existing corrupt-Huffman-tail regression was separately run against both sources. [Public results and outcomes](summary.json)
- **58 directed cases** compared 23,920 public events per role. A validated prefix, decoded literal tail and unread suffix were checked across exact moves and repeating match copies. In a ten-block libzstd-generated fixture the candidate performed 18 overlapping literal moves, nine same-address trailing moves and forward match expansions at distances 1, 2, 3, 4, 7, 8, 15 and 16. Seven active pure-match blocks had an empty literal tail and a nonempty history prefix. Diagnostic hooks forced 62 retries just after literal preparation, 50 after a literal move and 70 after match emission. The normal fallback produced the same subsequent bytes and repeat-offset-dependent blocks. The hooks and forced returns run in separate diagnostic images. [Directed case counts](summary.json)
- **WASM32-WASI on Node, native i386 and AArch64 on QEMU** each matched 8,740 public operations on 27 ordinary scenarios. Each target additionally executed 15 tail-literal scenarios and 6,877 public operations with 103 RLE, 103 fresh-Huffman and 3,573 treeless pending-stage returns. The frozen x86-64 control independently matched the 12 extra scenarios its ABI supports (5,504 public operations). The three additional ignore-checksum cases use the cross-ISA match and the libzstd-verified plaintext. The original existing WASI checksum consumers are preserved. [Cross-target counts and public digests](summary.json)

## Verification and reconstruction

From a checkout with the sibling `push-owned-history-screen-20261222` and `push-window-literal-placement-20261223` packages, use the following commands.

```sh
python3 -B verify.py
python3 -B verify.py --restore /tmp/vort-window-literal-contract
python3 -B verify.py --replay
```

The default verifier works offline with Python 3.10+, the zstd CLI and libzstd. It restores **all 629 original files (17,494,261 bytes)**, recomputes every original SHA-256 and size, executes the original four read-only verifiers, and recomputes this package's summary and stage table. No saved diagnostic executable is run by default. `--restore` leaves the exact original tree in an empty directory, including all raw per-role traces, near-boundary fixtures, compiler/source identities, image containers and the original READMEs. Its top-level `TAIL-SHA256SUMS` has SHA-256 `ab3f8d98c38b65e45769e4b62a50ac442f08ab3991958f41a564d028b410dd29`. `--siblings DIRECTORY` selects the published sibling packages explicitly. [Materializer](materialize.py) / [Original path, size and SHA-256 inventory](objects/inventory.json.xz)

`--replay` also executes the two reconstructed native transition diagnostic libraries on compatible x86-64 Linux with CPUs 4/12 available. `--replay-cross` adds the original native, WASI and emulated consumers. It requires the i386-compatible Linux kernel, Node WASI, qemu-aarch64-static, taskset and suitable executable scratch storage. Use `--scratch DIRECTORY` to select the temporary storage location. No throughput campaign or codec build is needed.

The published development archive supplies the original build record, production patch and shared guard-page driver source. Older published image and wire objects provide bytes for reversible deltas. Three native diagnostic images use standard BSDIFF40 deltas with a Python-standard-library reader. Eleven compressed cross images use zstd deltas, and exact reconstruction includes the original gzip headers, deflate data and trailers. Duplicate public traces share one stored byte stream and are regenerated as each of the 468 original gzip files. An original checksum binds every such reconstruction. [Public file recipes](public-files.json) / [Native image recipes](native-images.json) / [Cross-target image recipes](cross-images.json) / [Remaining original records](records.json) / [Clean-layout verification](validation.json) / [Package checksums](SHA256SUMS)
