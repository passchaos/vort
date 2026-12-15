# Emitted costs of the rejected staging pilot

All instruction addresses bind to candidate b61d11a9b915ee0c0d915535c392f7c3d75c5760205d04f94a185cb610959621;
packed denominator d6a3e2c8cae609014a1aec7c5a08c0c1cdb05245926435d54823438310ad5723.
Assembly is retained in raw.tar.xz codegen/0.asm and1.asm.

Native5505B includes old alias fallback0x12c1aaa..0x12c2408.
Disjoint batch starts0x12c2408; fill call is0x12c24c8.
Do not attribute all1263 instructions/268 stack references to batch execution.

Raw[8] occupies320B at caller rbp-0x2c8, stride40.
Fill0x12c3083/308c/3092/3096/309a stores fourQWORD and oneBYTE (33B).
Consumer0x12c253a/2542/254a/2552/255a loads the same fields.
Seven padding bytes are unwritten. One full batch therefore adds264B stores
and264B loads before Cursor and ordinary spills.

Fill0x12c3308..3329 publishes56B Cursor and8B ready_count each return.
Helper has six pushes/pops and0xb8 stack reservation. Caller reloads scalar
controls at0x12c24cd..24fc. The exact census establishes168 calls per NCI.

Producer0x12c30a1..30bd increments Raw/ready and compares capacity;
consumer0x12c2526..2530 increments index and compares ready count;
0x12c2b12..2b33 checks queued errors/re-enters. The original three FSE word
loads/grouped fields remain serial (packed0x12c1cde..1d75;
new fill0x12c30dc..3192). No eight-way unroll removes this recurrence.

Native stack reservation grows0x3158->0x6368 (+12816B), including separate
fallback/batch table-snapshot regions. This is static reservation, not stack
high-water or dynamic traffic. The observed lowering materializes Raw and
Cursor with ordinary scalar spills; it does not reproduce the earlier local
repcodes byte-fragment XMM anomaly. These costs motivate rejection analysis,
but they are not a per-component causal timing measurement.
