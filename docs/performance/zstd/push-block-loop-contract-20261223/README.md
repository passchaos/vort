# Public incremental Zstd sequence-loop contracts

The native baseline uses the production source shared by commits 273cc7a4 and 41cfef6c. The isolated loop changes the source file to SHA-256 e84a3ef19e8973cf91ebd94148086745fa0105f9ee38e9093c8ef93200fdd85d. The final combined candidate is d282c8fdd6fc8934c3e1a92be35df90a221726d7 with Git source tree 7013c1f4294f6bea1f8d08a791b01a9d19b0a758. Its three changes are a circular owned history window, reusing the initial sequence decoding state from block validation, and running sequence output in one block-local loop per caller slice.

Both candidates matched the archived baseline traces on 86 allocator and public API scenarios. Each comparison covers 37,086 calls to step and 1,740 allocator events. The fixed native decoder structure is 21,336 bytes on the baseline and on the isolated loop and 21,344 bytes on the combined source.

A separate set of 27 public operations covers owned and caller-bound history, stable output, moving the decoder object between calls and invalidating its original storage, changed output addresses, exhausted output limits, and late checksum errors across concatenated frames. The three-frame operation offered 6,183 input bytes and received 8,415 output bytes across six sequence-bearing compressed blocks in one public call. All 2,673 event records match byte for byte on the native baseline, isolated loop, native combination, x86 Linux 32-bit, AArch64 Linux under QEMU and wasm32-wasi under Node. The additional native Huffman cases compare 210 events, including a fourth stream with unused trailing bits. Each of the two directed Huffman executables passed all 14 tests.

Guard-page stack observations use the uninstrumented public ReleaseFast clock libraries. On the three real 1 MiB inputs, the baseline reached 264,760 bytes, the isolated loop 265,736 and the combined candidate 238,352. On the single-call three-frame input, the respective values were 259,832, 260,808 and 233,752 bytes. The sampled warmed operations issued zero malloc/free calls. These tests measure requested Vort allocations and the active decoding stack over the stated operations.

## Complete-operation instruction counts

The instruction runner compared the unmodified decoder, the ring with one block setup pass, and that pair with the block-local sequence loop. All 16 registered push conditions used their original compressed input, chunk schedule and context lifecycle. The 96 implementation visits include 288 frame measurements on CPU 3. The C runner recorded user-mode instructions inside the public operation with the clock disabled. The Python bridge in the first diagnostic attempt omitted the fixed-context-size field from its C structure. The process exited before saving any observation. The corrected runner checked the 112-byte ABI and restarted from the first row.

Relative to the ring and single-setup version, the final loop used fewer instructions in all 16 conditions. Its equal-weight geometric mean was 0.90450 times the earlier count. The independent throughput campaign uses the measured libraries on its registered physical core. [Per-condition counts](instructions.csv)

## Verification

Run the following commands inside this directory in a repository containing the published sibling package push-owned-history-screen-20261222. The default verifier restores the fourteen exact executables, applies the five-file production patch to the baseline Git tree in an isolated index, recomputes the instruction ratios, and recomputes the trace comparisons against its original allocator reports and checks the preserved run logs and binary identities. Replay additionally executes six native or cross-target test images and two focused Huffman images. It needs an executable scratch directory on Linux, x86-32 support, qemu-aarch64-static, and Node with WASI preview1.

```sh
python3 -B verify.py
python3 -B verify.py --replay --scratch /dev/shm
```

The recorded failing cross-target template attempt preceded the successful target builds. Build-time fixture and tool paths in the individual receipts describe the measurement host. The portability traces, stack observations and allocation checks have independent scopes. Throughput and full-repository build results are recorded with their own gates.
