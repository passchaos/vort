# Fresh Generic Spec/State boundary hypothesis

This bounded read-only audit is a routing hypothesis, not an accepted change
or throughput prediction. Current Zstd production still equals8e9f46beab8d882ebae7aa49990653bcabe65f70.

Reviewed known-allFSE/grouped variants in
../../zstd/generic-split-all-fse-20261112/README.md and parser-proven in
../zstd-parser-proven-fse-20261215/README.md with their referenced source.
They keep State-pointer access through state.spec and directly write reader
fields at each boundary. Parser-proven explicitly preserves Spec/State ABI
and adds no noalias. The explicit immutable Spec/mutable State object boundary
with local cursor and defer publication was not present in these records.
This does not establish exhaustive absence across all prior experiments.

A bounded prototype would keep Generic wrapper eligibility and128KiB Huffman
staging/copies unchanged. Its synchronous private sequence kernel would take
explicit immutable Spec and independent mutable State objects, access tables
only through Spec, and hold reader/FSE/remaining/reps locally. Generic mode,
index checks, ordinary sequential reads and checked additions remain intact.
No raw-sequence arrays, grouping, known-allFSE or parser-proof selector changes.

Generic state must publish on every return, unlike the Medium success-only
rule: extra-read failure retains prior reads; length overflow retains just-read
bits; resolver may mutate reps before failing; remaining decrements after
resolution; LL/ML/OF transitions publish in order, while final expectEnd occurs
after reps. Output/copy/end errors expose this partial state. Frame publication
remains success+continuation; current Generic previous-table assignment ignores
retain_sequence_tables, and the prototype must preserve that behavior.
Noalias concerns only proven object storage, not borrowed buffer disjointness.

Archived LBR links7755 readMode samples to GenericSplit. Six preserved draws
sum physical Generic+readMode self periods to18.011529–18.452257% of native
all-binary samples, or20.214510–20.677947% of the separately classified decoder
source denominator. These scopes do not identify removable causal cycles.
Parser-proven has129 static stack refs vs baseline Generic/reader62/55;
local-variable lifetimes may increase spills. Per-failure full State/Frame/
backing comparison, actual codegen, and matched E2E evidence remain required.
