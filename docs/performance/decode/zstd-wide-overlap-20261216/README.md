# Zstd Wide overlap contracts

The ReleaseSafe overlap suite passes **14/14** tests. Both public
in-place decoding and the internal Wide differential execute with
the constant-time parser proof enabled.

## Public in-place witness

The frozen SAO 64 KiB L3 frame has **53,272 compressed bytes**.
`inspectFrameInPlace` reports a minimum buffer of **118,798 bytes**.
The input starts at byte **65,526**, ten bytes inside the eventual
output prefix. Those ten bytes hold the already-consumed frame and
block headers. The compressed payload begins at byte 65,536.

The exact output equals the frozen plaintext and the remaining
compressed payload stays byte-identical. Both guards stay unchanged.
A test-only counter confirms one proven Wide invocation with wildcopy
disabled. A buffer one byte smaller returns `OutputTooSmall`, leaves
all backing bytes unchanged and adds zero executions.

The in-place entry protects an unread compressed payload by clipping
the writable output. [Public contract](../../../formats/zstd-in-place-decode.md)

## Internal borrowed sequence bytes

The second test points each Wide reader into its own output backing
and uses the same bounded synthetic start state in both roles. A
literal and match copy alter part of the sequence span before the
following reads. This targets the execution order of the checked
and proof-backed readers. Both paths match in complete backing
bytes, written progress, reader bits, FSE state, repeated offsets
and retained frame state for success and partial `OutputTooSmall`.

The production candidate snapshot is the verified constant-time
Wide source. The archive stores the source overlay, test-only diff,
fixture, exact ReleaseSafe binary and build receipt. This evidence
addresses correctness for these overlap cases. Throughput for the
unchanged ReleaseFast candidate is evaluated separately.

```sh
sha256sum -c SHA256SUMS
scratch=$(mktemp -d /tmp/vort-wide-overlap-replay.XXXXXXXX)
tar -C "$scratch" -xf raw.tar.xz
(cd "$scratch" && sha256sum -c SHA256SUMS)
taskset -c 0 "$scratch/vort-zstd-tests"
```
