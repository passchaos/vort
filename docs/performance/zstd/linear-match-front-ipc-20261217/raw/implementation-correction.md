# V2 declared-boundary implementation correction before timing

Initial all functional tests/wires passed, but generated-code check15860a exit1 observed matchAt -> matchAtBlock non-tail call. Initial source/patch/hash/binary/metadata and every raw log are preserved in pre-inline-fix/; initial raw logs also retain their original root filenames.

Parent explicitly authorized this same-V2 implementation correction before any timing. One keyword change: existing matchAtBlock becomes inline fn. No algorithms, fields, call-site split, budgets or guards change. Rebuild/retest logs use new inline-fixed names. Corrected candidate must pass generated-code no nested matcher call check and both modes full focused/Record/Profile/wire checks before READY; failure terminates SCOPE_FAILED.

Direct failed-generation terminal receipt is generation-attempt1-terminal.json (chunk15860a exit1). Corrected verification/generation chunk790915 exit0; no nested call or matchAtBlock symbol. Correction/new tests/build logs use inline-fixed names and initial logs remain unchanged.
