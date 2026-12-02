# Zstd direct decode and append borrow contracts, 2026-12-02

Status: verified functional fix. Native/x86/actual WASI, frozen-corpus and
complete codec regression are successful.
No performance-leadership claim.

## Confirmed silent corruption

The valid standard wire `28b52ffd00003d000000015400020107` requests four
dictionary bytes. With dictionary `ABCDEFGH` in backing `ABCDEFGHxx` and
output `backing[5..9]`, independent output and pinned libzstd1.6.0 return
`EFGH`. The original Vort default/direct, reusable/direct and options append
spare path all returned length4 with **`EEEE`**. The first output byte
overwrote a dictionary byte needed by the next match read. The no-checksum
wire allowed the corrupt result to be returned as success.

The original expected-output regression exits1; its complete log and reference
identity remain in the capture. The explicitly staged options Into control
already produced `EFGH`, confirming a missing borrow boundary in direct paths.

## Resulting behavior

Shared admission rejects overlap of the complete supplied output span with
input, raw/standard dictionary bytes, prepared state objects, catalog descriptors
or any catalog entry. Direct default/raw/native/reusable Into methods return
`InvalidBlockPlan` before output mutation; limited/exact variants check before
clipping the provided span. Catalog byte-size overflow returns `IntegerOverflow`
before descriptor dereference. Empty slices do not overlap.

Options-based Into retains full staging and correct alias-safe publication.
Options append still uses direct spare capacity when borrows are independent;
conflicting spare storage now follows the existing complete staging path within
the same charged operation. A budget/OOM failure does not publish output.

Default allocating append also protects frame/dictionary/catalog borrows before
capacity growth. A conflict with the old allocation decodes into temporary
storage first, then appends; a moved allocation cannot invalidate unread source
bytes. Non-overlapping pre-reserved calls keep the direct allocation-free path.
The source-backed dictionary/catalog admission delegates to the same module,
preserving its earlier ordering and refusal rules.

The [public contract](../../../formats/zstd-direct-borrows.md) documents this
behavior. Allocation-free arbitrary in-place/decompression-margin layouts are
not promised by the default direct methods; callers deliberately sharing
storage can use the explicit allocator-backed options publication APIs.

## Validation scope

Native,32-bit x86 and actual wasm32-WASI each pass21 focused tests. Public
cases record171 before-write refusals,47 direct controls,12 staged controls,
74 append successes,80 publication failures and73 no-allocation-attempt controls.
They cover content/full/prepared dictionary storage, selected/unselected catalogs,
descriptor aliases, unused output tails, malformed+alias error precedence,
spare source/dictionary aliases, old-items source with forced relocation,
stage/growth OOM, checksum and memory-budget publication failures.

The witness uses independent fresh backing for every call. Failure checks
preserve list length, defined prefix and guards; they do not impose unchanged
unused bytes on ordinary codec errors. FailingAllocator controls prove that
borrow refusal and non-overlapping pre-reserved calls do not attempt allocation.

All72 frozen Zstd frames/288 full decode calls pass full plaintext hashes and
guards against pinned libzstd1.6.0. The original compressed wires are unchanged.
Complete ReleaseSafe Zstd passes **1499/1499 tests, exit0**; the named
public package export smoke also passes. Results are in `terminal-receipt.json`.

```sh
zig build -j2 test-zstd-direct-borrows test-zstd-direct-borrows-x86 \
  test-zstd-direct-borrows-wasm -Doptimize=ReleaseSafe --summary all
zig build -j2 test-zstd -Doptimize=ReleaseSafe --summary all
sha256sum -c SHA256SUMS
```

The evidence archive retains the failing baseline observation, exact wire and
dictionary geometry, pinned reference binary hash, successful focused and full
test logs, actual WASI receipt, source bindings and all frozen-frame replay
reports. Codec functionality/performance leadership remains an active broader
goal; this increment closes the confirmed borrowed-buffer defects.
