# Brotli serialized contextual dictionary status

Date: 2026-10-20. Upstream marks `BROTLI_SHARED_DICTIONARY_SERIALIZED` as
experimental and “do not use”. Vort therefore keeps its strict parser and
borrowed attachment explicit rather than implying a stable wire contract.

## Implemented

`brParseSerializedSharedDictionary` returns a borrowed, zero-copy
`BrotliSerializedSharedDictionary` view. It validates:

- the `0x91 0x00` magic and bounded 32-bit prefix varint;
- the optional RAW prefix;
- zero through 64 word lists, including every 4...31-byte size bucket and its
  complete power-of-two word data;
- zero through 64 transform lists, prefix/suffix stringlets ending in a
  separate zero-length field, transform triplets and optional shift parameters;
- one through 64 word/transform combinations;
- the optional 64-entry contextual dictionary map; and
- exact input consumption with no accepted trailing bytes.

The view can select a dictionary from a caller-supplied RFC literal context
and replay a complete dictionary address. Address resolution follows the
decoder order: selected context dictionary first, then remaining dictionaries
in ID order. Word and transform choices may independently select custom or
RFC built-in tables. Custom replay covers identity, omit-first/last 1...9,
uppercase-first/all, SHIFT_FIRST, SHIFT_ALL, arbitrary prefix/suffix
stringlets, and byte-exact UTF-8 shift behavior.

`findLongestCustom` remains the compact custom-only oracle. `findLongest`
exhaustively covers independently mixed built-in/custom word and transform
tables and returns the same context-relative combined address consumed by
`resolve`.

The encoded bytes must remain alive and unchanged while the parsed view or any
nested word/transform slice is used.

`BrotliSerializedSharedDictionarySpec` is the borrowed construction model.
`brSerializedSharedDictionaryEncodedSize`,
`brSerializeSharedDictionaryInto`, `brSerializeSharedDictionaryAppend`, and
`brSerializeSharedDictionaryAlloc` validate the complete specification before
writing a canonical container. Word lists provide exact 4...31-byte bucket
bits and concatenated word bytes; transform lists provide the serialized
stringlet table, transform triplets, and optional SHIFT parameters. Dictionary
choices may independently select custom or RFC built-in word/transform tables.

```zig
const dictionary = try vort.brParseSerializedSharedDictionary(encoded);
const decode_options = vort.BrotliDecodeOptions{
    .shared_dictionary = .{ .serialized = &dictionary },
};
const dictionary_id = try dictionary.dictionaryForContext(context);
_ = dictionary_id;

var transformed: [576]u8 = undefined;
const word = try dictionary.resolveCustom(
    context,
    copy_len,
    dictionary_address,
    &transformed,
);

const rebuilt = try vort.brSerializeSharedDictionaryAlloc(allocator, .{
    .raw_prefix = raw_prefix,
    .word_lists = word_lists,
    .transform_lists = transform_lists,
    .dictionaries = dictionary_choices,
    .context_map = &context_map,
});
defer allocator.free(rebuilt);
```

## Attaching before stream input

Both progressive decoders accept `attachSerializedDictionary(&dictionary)`
with a parsed view before the current frame consumes input, including after an
empty poll or `nextFrame`. The view and all backing slices are borrowed for the
frame. Attaching does not reparse, allocate or discard retained workspace.

The default `dictionary_attachment_order = .serialized_last` binds one
serialized view per frame, including a constructor-supplied view. Its compound
history consists of configured RAW prefixes, staged RAW prefixes, and the
serialized RAW tail, in that order. A second or late serialized attachment
returns `InvalidStreamState`.

Set `dictionary_attachment_order = .call_order` in either progressive decoder's
options to follow the sequence of RAW and serialized attachment calls.
Configured chunks come first in their descriptor order. Each call appends
its nonempty RAW prefix, including a prefix from a serialized view. Multiple
prefix-only serialized views can participate, and one configured or staged
view can supply custom words and transforms. Later prefix-only attachments
preserve that custom table. A second custom table is refused before its
prefix is appended.

All nonempty staged prefixes share the normal byte and 15-slot limits. Failed
attachments preserve existing bindings. Reset and `nextFrame` discard staged
attachments and retain the options-based dictionary rules. Attachments take
parsed views produced by `brParseSerializedSharedDictionary`.

### Passing a complete order in one descriptor

Set `BrotliSharedDictionary.append_serialized_prefix = false` when
`raw_prefixes` already lists all desired compound chunks in order. Include
`dictionary.raw_prefix` explicitly at its desired position if the operation
uses those bytes. The `serialized` field still selects the custom words and
transforms. This also works for one-shot and reusable encode and decode
operations that take a shared dictionary descriptor.

## Validation

Unit coverage includes a two-dictionary context split, local/contextual/
cross-dictionary match addresses, all 23 transform kinds, ASCII and multi-byte
UTF-8 shift, the complete prefix/suffix stringlet ID domain, transforms whose
source word is longer than their output, every truncation of a valid contextual
fixture, invalid context IDs, bad magic, trailing bytes, and embedded RAW
prefix borrowing. Mixed custom/built-in word and transform combinations are
also replayed. Production decode tests cover one-shot allocation, caller-owned
output, atomic append, chunk joining, summary replay, caller-history
progressive decode, allocator-owned progressive decode, serialized RAW-prefix
distance shifting, and history-selected context maps. Encoder tests cover
one-shot, reusable, chunked, incremental, q0 cross-block context retention,
and complete address replay. An experimental libbrotli 1.2.0 build passes both
Vort-encode/libbrotli-decode and libbrotli-encode/Vort-decode cases. The
contextual differential dictionary is produced through the public builder, and
five additional bidirectional pairs use identity, case-transform,
omit-transform, learned-prefix/suffix, and non-contiguous-context-cluster
trainer results. Three more payloads exercise both directions of one clustered
multi-transform-list result, and one learned UTF-8 SHIFT_FIRST/ALL dictionary
adds the final pair (`serialized_cases=22`).
Builder tests cover deterministic parse/serialize round trips, built-in/custom
mixed choices, all output ownership forms, varint boundaries, invalid size
buckets/transforms/context IDs, atomic caller output, and allocation failure.
The parser allocates no memory.

The ordered-attachment differential uses libbrotli 1.2.0 with the experimental
dictionary support enabled at revision
`558fc647cdaf391228d614ca85f711e02e4e583b`. It compares one-byte input and output
steps for a serialized prefix followed by RAW or another serialized prefix,
using both standard WBITS and Large Window 25 (`ordered_attachment_cases=4`).
Vort also checks that a 24-bit cap rejects the 25-bit frame before output or
owned history allocation. In the reference build, attaching a prefix-only
serialized view after a custom table yielded the built-in word `first` for a
fixture that uses `hello` under the custom table. Vort keeps the custom table
in both attachment orders.

`brTrainSerializedSharedDictionaryAlloc` trains identity-transform word lists
from caller-supplied training samples. Each word length compares one bounded
heavy-hitter collection with an optional Vort-native COVER-class selection
whose full segment size equals the word length. COVER output is reordered from
history-tail priority to low Brotli word addresses. Each emitted bucket is the
largest legal power of two within the configured limits. The default bounded
grid evaluates `d={6,8}` and `hash_log={12,16}` through actual complete Brotli
wire cost; results report the winning pair and evaluated count. Up to eight
explicit word-range/bucket-cap subprofiles may enter the same matrix after the
base profile. Sparse profiles may instead list independent power-of-two caps
for selected lengths, with every omitted length disabled. When context training is enabled, it trains two word lists
on each side of caller-selected context cutoffs for LSB6, MSB6, UTF8, and
Signed. It also hashes the next minimum-length phrase into a fixed 64-bin
signature per context and uses normalized integer L1 agglomeration to learn
arbitrary non-contiguous maps, with 3/4 clusters by default. Public options
bound the RFC mode, cutoff, and cluster-count lists, per-context signature
positions, and training positions per group. Every cutoff/mode and cluster-count/mode candidate
competes with the global dictionary. Held-out samples are encoded both without
and with every candidate; the function returns null unless the best actual
complete Brotli frame total, plus the serialized dictionary by default, meets
`min_savings_bytes`.
The owned result reports frame totals, charged dictionary bytes, word/bucket
counts, total savings, context profile/cluster count, learned
stringlet/transform counts, and a stable content-derived `DictionaryId`. The
trainer reuses Vort's bounded deterministic
phrase collector, then indexes each candidate's trained words and learns
prefix-only, suffix-only, and observed prefix+suffix identity transforms from
deterministically sampled corpus matches. Ranked transforms are reserialized
independently with identity, case, omit-first/last, and combined case+omit base
families before the same complete-wire arbitration. A bounded shift learner
infers signed 16-bit parameters from equal-width source/held-out sequences,
verifies them through the byte-exact SHIFT_FIRST/ALL replay, and appends the
ranked transforms to every existing family before the same arbitration. For contextual
candidates, the richest enabled family acts as one held-out matcher oracle.
Actual winning transform kinds are attributed to their resolved dictionary;
each dictionary selects the smallest enabled capability profile covering that
demand, and equal profiles reuse one transform list. The resulting mixed
candidate is accepted only through the same complete-wire comparison.

## Remaining performance work

Production encode and decode are attached. Encoding currently uses the
complete exhaustive matcher as a correctness oracle and bounded fallback.
Ordinary descriptors use a reusable four-byte candidate index; combined
addresses are computed from the active context without duplicating index data
64 times. Context-varying descriptors generate independent command plans for
LSB6, MSB6, UTF8, and Signed, emit the matching mode in each candidate header,
and retain the smallest complete wire. Multi-block encoding carries the exact
two-byte prefix history into every mode search. Within each address-stable
mode, the encoder additionally arbitrates single-tree, suffix, bounded-16-tree,
and complete clustered literal-context candidates. A locked joint fixture
shrinks from 627 to 523 bytes while retaining custom dictionary copies. Vort
does not promise stability for upstream's experimental container format.
The trainer is deterministic and complete-wire validated, with bounded multi-
cutoff two-group maps, arbitrary non-contiguous context clustering, and bounded
prefix/suffix stringlet, SHIFT parameter, and per-dictionary transform-profile
learning. COVER-class fixed-word selection and actual-wire parameter grids are
available; FastCover-style acceleration, wider calibration, and broad corpus
evidence remain open. The builder also remains available for fully explicit
caller-owned specifications.
The repository-owned four-category trainer report currently records zero
charged winners and zero regressions (`16,170 -> 16,170` aggregate), making
real-corpus profitability an explicit tracked gap.
The out-of-band shadow finds two frame winners. Bounded iterative marginal
search reduces structured JSON lengths 8 and 9 to cap four, taking frames from
3,658 to 3,636 with a 1,992-byte dictionary and lowering amortization to roughly
2,898 frames. Source falls from 4,288 to 4,250 behind a 2,128-byte base-layout
dictionary; documentation and binary have no frame-only winner.
