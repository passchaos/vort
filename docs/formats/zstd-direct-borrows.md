# Zstd caller-buffer decode borrows

The default caller-buffer frame decoders reject destructive overlap with
`InvalidBlockPlan` before writing output. This includes the complete supplied
output slice, even when its unused tail overlaps borrowed storage.

The checked borrows are:

- the complete encoded frame/stream input;
- raw dictionary content and complete standard dictionary bytes;
- the complete prepared dictionary state object;
- dictionary catalog descriptors and every configured catalog entry, including
  dictionaries that the current frame does not select.

Catalog byte-size overflow returns `IntegerOverflow` before the descriptor
array is read. Empty output/input spans do not overlap. These checks apply to
default raw/native/facade `Into`, dictionary/set, exact/limited variants and
the corresponding unconfigured reusable-decoder methods.

The explicit options-based `Into` methods retain their staging publication
contract. With an allocator, input or dictionary bytes may overlap the output:
the complete result is decoded separately before publication. Existing bytes
remain untouched on decode/allocation failure. The same applies to configured
reusable options-based `Into` calls.

Allocating append APIs preserve borrowed bytes before growing the output
allocation. If a frame, dictionary or catalog aliases the old allocation,
they first decode the complete result into temporary storage, then append it.
This protects both sources in `items` during reallocation and sources in spare
capacity that overlap the new output. A failed operation leaves the list's
length and existing prefix unchanged.

This protection lasts for the current append operation. If append moves the
allocation, earlier views into the old allocation become invalid under the
normal ArrayList ownership rules; callers must reacquire them before reuse.

Options-based append normally decodes directly into sufficient spare capacity.
When that target overlaps borrowed frame/dictionary/catalog storage, it uses
the existing complete staging path inside the same charged memory scope.
Non-overlapping spare-capacity calls retain the direct path. Staging is charged
to the operation's existing memory limits and may be refused without publication.

These contracts provide explicit safe rejection and allocator-backed alias
support. They do not promise an allocation-free decompression-margin mode for
arbitrary in-place layouts. Use the options-based publication APIs when the
caller deliberately shares compressed or dictionary storage with the output.

The [regression evidence](../performance/zstd/direct-borrows-20261202/README.md)
records a valid frame that previously returned length 4 with `EEEE` for an
overlapping dictionary, while independent output and libzstd produced `EFGH`.
