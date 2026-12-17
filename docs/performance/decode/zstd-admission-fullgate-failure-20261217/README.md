# Admission full native/WASI gate failure and kernel OOM proof

The original gate41176 actually returned1 on frozen admission source
`7f298cc686e10053bfefbf168c7de98f87600687188aec459c52cba1a0ffd0f6`.
The native `compile test vort-tests ReleaseSafe native` process2331474 was killed
by SIGKILL. Root tests were never executed. The final Build Summary is
569/573 steps succeeded, one failed, and259/259 tests passed. That test count
belongs only to completed child items. The failed command is the native Root
compile; the neighboring WASI Node stderr output does not identify this failure.

The two exact journal lines record global OOM at
2026-12-17T09:05:57+0800, victim zig/pid2331474/uid1000, total-vm25865324kB and
anon-rss20337944kB. Linux kernel kB here uses1024-byte units: the anonymous RSS
is20,826,054,656B, about19.4GiB. The saved journal command actually returned0.
Its evidence JSON binds the original gate terminal SHA and records no retry or
Root test execution. The cause is established by these journal records.

This separate small package preserves exactly eight original gate files:
argv, source-before, source-after, stdout, stderr, terminal, exit and monitor
summary. It also preserves original full_gate.py and source_state.py, the two
journal proof files and a historical base-package link. All bytes and per-member
SHA256 values remain exact. Source before/after metadata maps contain3333
source/build entries and18 Vail entries, are identical, and recompute to7f.
The original RF SHA
`e3197446612a1fefaca8297e15f9a6a9f84c1b742a93fe5effe15f243c806d5c`
remained unchanged. This package stores source/ELF identities and receipts,
without copying production source, ELF bytes, caches or global-cache trees.

The [base-only package](../zstd-cache-admission-20261217/README.md) retains its
historical pending/null declaration and unchanged27,763,508B base archive SHA
`8a72d8a70b2aa82ff16670a3acf18bc293672a8065b6c4caa203d79c4a22e1d7`.
This new failure supplement supersedes that pending status for the same original
gate; it never rewrites old records or the base verifier. Verification reads the
existing base source manifest only to bind its full3333-source map. It does not
rescan canonical Medium or execute native code.

Checkpoint53bc is historical and the later6ead rebase is a separate local,
unpublished source identity. Neither changes the original7f gate/timing identity.
A failed required gate does not authorize source publication. This package does
not retry the gate, run native tests, sample performance, attach to processes,
send signals, alter Git or modify existing source/scopes.

Run independent artifact verification beside the base package:

```sh
sha256sum -c SHA256SUMS
taskset -c 0 /usr/bin/python3 -B verify.py
```

--base-package supports an identical relocated base package. Every payload hash,
original source digest/map, recorder/argv/stdio/terminal, failed compile, child
counts, Root nonexecution and OOM numeric identity is checked. An artifact
verifier exit0 means this failure evidence is valid. The original fullgate exit
remains1; it is never converted into a successful gate.

Final archive:279,240B, SHA256
`71d9e780d466b702e9d5f7ff41102a24622e565b8a6a545b279a283389008c9d`.
It preserves13 indexed payload members plus its index. Fresh standalone artifact
verification actually returned0, with waited terminal and unchanged inputs.
The original gate remains failed1. verification.json lists all package files;
verify-terminal.json retains the independent verifier's actual argv and stdio.
