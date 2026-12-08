# Rejected: inline repcode exchanges, 2026-12-09

The Zstd repcode path (`useRepeatedOffset`) used the non-inline
`std.mem.swap` helper. The `nci` 64 KiB L19 profile showed the outlined
`mem.swap__anon` symbol at 0.84% self time in the medium executor's sequence
loop, so two variants were measured.

## Variant A: inline exchanges everywhere

Replacing both swaps with explicit loads/stores in `useRepeatedOffset`:

- `nci` 64 KiB L19 cold: -7.9% and -9.9% Vort time (two paired rounds);
- `dickens` 1 MiB L19 cold: +6.7% and +8.1%;
- `mozilla` 1 MiB L3 cold: +1.7% and +4.3%.

The dense executor's loop is spill-bound, and the extra inline instructions
cost more than the outlined call there. Rejected.

## Variant B: split resolver (medium inline, dense outlined)

A comptime `RepSwap` variant let the compact medium executor use inline
exchanges while the dense executor kept the outlined form. A 216-row cold
campaign (`decode/zstd-medium-inline-reps-20261209`) measured, against the
December 8 baseline, Zstd 64 KiB 1.1836 -> 1.1716, 1 MiB 1.2322 -> 1.2125 and
full 1.2202 -> 1.2028; controls within 0.65%.

Compared with the preceding copy-unroll campaign, however, the only row that
moved was `nci` 64 KiB L19 (1.530 -> 1.416, -7.4%) while `nci` full L19 moved
+5.3% (1.157 -> 1.218) and every other row stayed within row noise. The
group-level effect versus the preceding campaign is about -0.2%, inside the
cross-campaign noise floor established in the block-state note. The extra
resolver variant and code size are not justified by one row. Reverted; the
simple outlined resolver stays.

## Conclusion

The outlined `std.mem.swap` is not a robust bottleneck. The medium executor's
`nci` 64 KiB L19 row is the only repeatable local win, and it does not
generalize across the same corpus at other sizes. The next Zstd attempt should
change the dense executor's live-value structure, not the repcode helper.
