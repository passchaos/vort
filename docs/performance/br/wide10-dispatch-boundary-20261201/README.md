# Wide10 shared dispatch boundary

Status: no-cache architecture control; full isolation and performance release
remain unproved. This follows the [caller/object closure](../wide10-closure-20261201/README.md).

The opaque request previously lived in the shared wide10 setup. It changed
that function from 2,395 to 2,879 bytes even after local written/ring state
restored the public decoder's frame. The new bridge keeps one out-of-line
prepared executor with the same runtime argument shape as the scalar native
executor: output length remains present, while lookup length comes from the
prepared header. Native alignment remains 64; WASI uses the portable entry.

Reader, written count and distance ring are local copies inside the bridge and
are published on success and every codec error. Output and header retain their
original addresses. Layout and C-object state admission remain checked. The
slice-based test/convenience bridge additionally rejects fewer lookups than the
header requires before mutation. The prepared entry requires one lookup for
every validated literal tree, as the shared setup already prepares.

The independent control build passes 13/13 steps. Both shared setup bodies are
exactly 2,395 bytes and 442 instructions. All canonical instructions match
except the declared scalar-to-adapter CALL at offset 2,273; even that CALL's
actual bytes are identical (`e8 7a 00 00 00`). Original bytes, reference contents,
callee observations and LLVM inputs are retained. This is a narrow observation
about shared setup code, not whole-program equivalence.

Actual Native and WASI checks each pass 23/23 (24/24 combined build with public
smoke). The 55 reference/object/adapter scenarios preserve full reader/header,
written/ring and backing-buffer progress, including codec errors. Nineteen
invalid request geometries, 33 error mappings and one shortened lookup-slice
rejection are covered. All 72 frozen public Brotli streams pass complete
plaintext/guard/fixture-immutability checks without timing.

No cache is added and no throughput samples are authorized. The next proof must
bind the approved CALL handoff without omitting the shared setup, then account
for the remaining RELRO, error-name and mutable startup references. The other
root/reference decoder paths remain in the comparison scope.
