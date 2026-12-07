# Performance evidence archives

On 2026-12-07 the repository was consolidated to keep clones small. Tracked
binary evidence archives of 1 MiB or more under `docs/performance/` were
removed from the tree. Their Markdown reports, CSV/JSON manifests, source
snapshots and smaller archives remain, so the recorded conclusions,
parameters, checksums and exact numbers stay searchable.

New raw samples should be stored outside the repository; commit a manifest
with checksums and a summary instead of the archive itself.
