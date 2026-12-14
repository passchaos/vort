# Count-low Huffman decoding: completed native matrix, below adoption gates

The completed 144-row native matrix improves the selected-median geometric
mean by **1.234262%** over the frozen baseline (`1.0123426217662728x`).
Candidate throughput is `0.8533978707766796x` the pinned libzstd 1.6.0
throughput on these matched rows. The candidate remains **unadopted**:
the whole-matrix gain is below 3%, and both predeclared SAO cliff rows remain
below 1.20x. This package quantifies this slice; it does not establish broad
Zstd parity or industry leadership.

| Matched public lifecycle | Rows | Candidate / baseline | Candidate / libzstd |
| --- | ---: | ---: | ---: |
| All selected rows | 144 | 1.0123426217662728 | 0.8533978707766796 |
| Cold: `decodeFrameInto` / `ZSTD_decompress` | 72 | 1.0121668647774253 | 0.8426890450592344 |
| Prepared: `NativeFrameDecoder.decodeIntoSlice` / retained `ZSTD_decompressDCtx` | 72 | 1.0125184092743162 | 0.8642427834041411 |

The selected-median point estimate differs from the all-row paired-log
bootstrap center (`1.0116991360571785x`). Its conditional 95% throughput
interval is `1.0108584665804432..1.0125441778656687x`. Bootstrap resampling
preserves internal order and weights all 144 fixed rows equally, including
rows with eight-round retimes. It conditions on selected child draws and
does not include corpus or ASLR-selection uncertainty. These are
development-host observations, not a dedicated-host acceptance result.

## Initial failure and precise completion remain separate

The first wrapper, PID 185642, was observed through an identity-checked pidfd
until termination. Its original `run.exit=2`, `queue.exit=2`, `summary.json`,
`progress.json`, queue state/log/command, invocation receipts and every raw
window are preserved under `first-run/` in [raw.tar.xz](raw.tar.xz).
The first summary has all 144 initial rows but only two of three required
independent retimes. Its `complete=false` and strict `verify.py` exit 1
are retained. This was an SMT-qualification failure, not a decoder,
probe-JSON or benchmark-child failure.

The main agent resumed only the missing Samba retime using the same frozen
producer. Final `run.exit=0`, `summary.complete=true`, 144 initial rows and
all three required retimes are retained under `producer/`. The original
144 initial observations and both previously qualified retimes are byte-for-
byte unchanged. The producer's `first-pass/` copies and SHA256 receipt also
preserve the original failed summary/exit. The old queue remains a failed
first-epoch receipt; the new invocation records its separate successful exit.

| Initially low row | Initial candidate / baseline | Final independent retime | Final CPU |
| --- | ---: | ---: | ---: |
| Samba 1 MiB L19 cold | 0.9777489588673712 | 0.9945308442146417 | 2 |
| XML 64 KiB L3 cold | 0.9762754881139134 | 0.9815797258551233 | 13 |
| XML 64 KiB L19 cold | 0.978998756759082 | 0.9914956014933360 | 13 |

The initial all-row estimate is `1.0120957476033237x`; the incomplete first
selection with two retimes is `1.0122229884706588x`. Neither is substituted
for the completed estimate above. Final `low_after_retime=[]`; the weakest
selected row is XML 64 KiB L3 cold at `0.9815797258551233x`.

All six first-epoch Samba retime windows were rejected on distinct physical
cores. Their exact samples, output checks and SMT receipts remain available:

| Window CPU | Candidate / baseline | SMT sibling busy | Selection |
| ---: | ---: | ---: | --- |
| 2 | 0.9863270771906170 | 1.458789% | Rejected |
| 13 | 0.9999675426696942 | 2.458424% | Rejected |
| 4 | 0.9966884313451851 | 1.241782% | Rejected |
| 15 | 0.9910304541064752 | 1.085384% | Rejected |
| 6 | 1.0005449007257077 | 1.234568% | Rejected |
| 1 | 0.9964119159318222 | 1.093294% | Rejected |
| 2, resumed window | 0.9945308442146417 | 0.369004% | Qualified |

The resumed launcher PID 223854 was identified with its command and start
ticks while live. It exited before the attempted pidfd open; that
`ProcessLookupError` is recorded explicitly, without claiming a completed
pidfd wait. Its absent PID, unique invocation
`invocation-1797253730269262635.json` exit 0, final run exit 0 and strict
verification exit 0 establish the saved terminal outcome.

## Original targets and acceptance gates

| Predeclared target/control | Candidate / baseline | Candidate / libzstd |
| --- | ---: | ---: |
| SAO full L3 cold | 1.0282841152828640 | 0.6980537405813574 |
| SAO full L3 prepared | 1.0401742180542723 | 0.6956210458701777 |
| Dickens 1 MiB L3 prepared | 1.0060904979495020 | 0.8677548770068116 |
| Mozilla full L3 prepared | 1.0056063238211368 | 0.8062144546689868 |
| NCI 64 KiB L19 cold control | 0.9944419109236503 | 0.6507561336277795 |
| X-ray 64 KiB L3 prepared control | 1.1114406922375955 | 1.1848557936165394 |
| XML 64 KiB L19 cold control | 0.9914956014933360 | 0.7997751571094196 |

The four-target geometric mean is `1.0199316382169539x` and the three-control
mean is `1.030984576221145x`. Neither replaces the 144-row aggregate. Original
targets and thresholds were retained unchanged after the seven-row pilot:

| Gate | Final result |
| --- | --- |
| Complete 144 rows and all initial-low independent retimes | Pass |
| Whole-matrix geometric mean at least 1.03 | Fail: 1.0123426217662728 |
| Conditional CI excludes parity | Pass within its stated sampling scope |
| Every selected row at least 0.98 | Pass: minimum 0.9815797258551233 |
| Both known SAO cliff rows at least 1.20 | Fail: 1.0282841153 / 1.0401742181 |
| Full library/portability acceptance | Not supplied by this package |

`quantitative_gate_pass=false` and `adopted=false`. The weakest reference
rows still include NCI 64 KiB L19 cold (`0.6507561336x` libzstd), SAO full
L3 (`0.6956210459..0.6980537406x`) and Mozilla 1 MiB L3
(`0.7195604086..0.7196031569x`). Whole Zstd functionality and performance
leadership remains the product goal; further work must address those gaps.

## Sampling, safety evidence and identity

The matrix uses all 12 Silesia files, 64 KiB/1 MiB/full sizes and levels 3/19:
72 identical frozen wires with two matched public lifecycles. Initial
windows use two outer paired rounds in AB then BA order, three independent
children per side and round. Retimes use eight rounds on a different physical
core. Each child runs two warmup and six measured internal pairs, with
100/20/1 decodes per batch. Selection minimizes combined Vort+reference
measured duration and retains every child draw.

Observer CPU 0 is separate from chosen probe cores `11,2,13,4,15,6,1`; its
physical core, including SMT sibling CPU 8, is excluded from sampling.
Each saved window includes before/after `/proc/stat` ticks. Replay derives
busy and total ticks and checks the 1% sibling qualification. The active
producer sends no process/group signals and creates no decoder threads.
Original grouped/medium isolation tools are provenance copies only.

First-epoch evidence contains 223 windows and 3,072 raw children. The final
cumulative matrix contains **224 windows and 3,120 raw children**: 212 initial
windows and 12 independent windows, with 77 SMT rejections (68 initial,
nine independent). Completion adds one 48-child Samba window. Every saved
child/window terminates with exit 0 and validates output counts, full output,
64-byte guards and unchanged inputs. The duplicate first-epoch raw copies in
the archive are not added to the final cumulative count.

Both probes use Zig 0.16.0 ReleaseFast, `x86_64-linux-gnu`,
`skylake+pku+sgx`, with one codec thread on an i7-10700K. The frozen manifest
records a development host, `intel_pstate`, `powersave` and enabled turbo.
These timings do not measure allocation counts, decoder heap or peak memory.

- Baseline revision: `8e9f46beab8d882ebae7aa49990653bcabe65f70`.
- Baseline probe SHA256: `f49ded7f1bac72493c86eb47368d47cc3f9dd62c6436b62fa535dec92415989c`.
- Candidate base: `e3675c84be80c47b160daaff8cefd9b56c00abd8`, with the exact dirty patch SHA256 `c99f397f909f35e9a2f4fe32333aa56066f84a873dbdae39f2e1ab70640012e6`.
- Candidate probe SHA256: `3a940e0745557f88c7dd0f6b1c1f9e1b9a54fbd0a6ddf8767562dd25922bbb73`.
- Complete 3,318-file source digest: `6ffa57ab5b64045af7f609b3f0fe007e83d81ef766619d519e50acf2d260dcaa`.
- Immutable producer digest: `7214559d95700d0001ee4e775078e62b38486ff95e283ce0195825e6b99b6d39`.
- Pinned libzstd 1.6.0 revision: `01b7154f1172432f8abe9b3bb9909e14a1176b7d`, GCC 11.4.0, `-O3 -DNDEBUG -march=skylake`, library SHA256 `ff67de9643e7cc0ce88265af3a6f4503c09ef107c094186980484751914ac9c8`.

The original candidate build identity has 2,472 files. The complete identity
also covers all tracked/untracked src/tools/build inputs, including the new
production module, tests and two fixtures. Exact changed-source snapshots,
baseline preimages, original dirty patch and current tracked diff are retained.
Packing verifies live source/probe/reference/fixture hashes and source
equivalence between the candidate base and frozen baseline. Pure replay applies
the exact dirty patch to archived preimages and compares every changed file.

Focused receipts show 15/15 ReleaseSafe tests and 11/11 ReleaseFast probe-build
steps, both terminal exit 0. Final strict producer verification has exit 0
after checking every raw child and both initial/retime selections. Full
repository, i386/WASM portability, streaming/source APIs and memory gates are
outside this evidence package.

The original seven-row pilot remains under `pilot/`, with all 336 raw children,
its own selected windows, terminal receipts and target/control means
`1.0204353859916009x` / `1.0310658122521600x`. Replay visits its children
separately. Synthetic offline self-check reports and copied pilot samples under
the original producer are retained with their original scope; they contribute
no matrix rows.

## Standalone evidence replay

[raw.tar.xz](raw.tar.xz) contains 27,649 files and a 27,648-file SHA256
inventory, including both complete raw epochs, every rejected window, all
terminal failures and success receipts, original tools, source snapshots,
identity manifests and the separate pilot. Binaries, libraries, objects,
caches, plaintext and compressed wires are omitted. The archive is 6,418,028
bytes; SHA256 is `2f93226efbab8630deafcc99044e7f9753eaa87253bfb77fc0899be249a23a58`.

[replay.py](replay.py) uses exact archived validation/aggregation modules with
virtual archive file reads, recorded topology and the historical Python
pathname. It recomputes both epochs, every raw child selection, conditional
intervals and final groups; it checks that old raw records and initial rows
remain unchanged. No historical library, corpus, ELF or source checkout is
required, and replay never invokes a codec.

```sh
cd docs/performance/decode/zstd-native-count-low-full-20261214
taskset -c 0 sha256sum -c SHA256SUMS
taskset -c 0 python3 -I replay.py raw.tar.xz --check aggregate.json
```

[pack.py](pack.py) preserves source bytes and writes only its supplied
destination. It requires the original frozen producer/source/library inputs.
The first capture and pilot can be restored from the verified raw archive
before reproducing packaging with a new destination:

```sh
mkdir -p capture/producer capture/pilot
tar -xJf raw.tar.xz -C capture/producer --strip-components=1 --wildcards 'first-run/*'
tar -xJf raw.tar.xz -C capture/pilot --strip-components=1 --wildcards 'pilot/*'
taskset -c 0 python3 -B pack.py \
  /tmp/vort-zstd-count-low-full.gj8t81f4 raw-repacked.tar.xz \
  --first capture/producer
```

The first capture is a packaging input from this session and is omitted from
the final checkout after its bytes are inventoried and sealed in the archive.
Standalone replay uses only the published files.
