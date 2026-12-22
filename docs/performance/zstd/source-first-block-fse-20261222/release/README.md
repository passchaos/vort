# Release verification

The independent full ReleaseSafe build started with empty local and global Zig caches. The actual root test executable contained both FSE shape tests and the earlier Huffman boundary tests. The complete compiler and execution log is retained in release.log.gz.

- Measured production revision `ef95dd5b7703d336fb29acec20d7b7208927bcf3`, source tree `846c1a7164cae5cae38838daed778db4d693c43a`.
- Root test ELF SHA-256 `e1b1e3961f9a1ebf4144512748855c75d2c3d189d10fc40dd3aa27ba03750878`.
- Full gate `Build Summary: 573/573 steps succeeded; 6569/6571 tests passed (2 skipped)`.
- Combined source tree `241bd493b54fc6569820b19b596417d0230bb8d0`, also including upstream Deflate commit `06070415a52732df89507e5ceb1505e04f3834c9`.
- Combined full gate `Build Summary: 573/573 steps succeeded; 6572/6574 tests passed (2 skipped)`. The newly compiled and executed root ELF was `6c8a7e93522b5d490d752bc484c09d71812842f05e177a86bd54abd307b79702`.
- Post-rebase shape and ordinary-source gates `Build Summary: 5/5 steps succeeded; 14/14 tests passed` and `Build Summary: 5/5 steps succeeded; 98/98 tests passed`.

The merged build reused the same source-isolated private caches and compiled a distinct root binary containing the upstream Deflate tests. Its verbose log is retained in merged-gate.log.gz. The rebased decoder images match the measured executables' entry points, allocatable section contents and addresses. The complete ELF files have different debug and file-offset metadata.

The threshold decision in performance.json covers the original 80-condition and extended 72-condition clocks and the independent long-batch control results. The top-level experiment package records their sampling limitations.
