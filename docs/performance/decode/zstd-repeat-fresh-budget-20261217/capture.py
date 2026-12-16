"""Capture the original 37 records without executing repro scripts or codecs."""
from pathlib import Path
import hashlib, io, json, tarfile

PACKAGE = Path(__file__).resolve().parent
ORIGINAL = Path('/tmp/vort-zstd-repeat-fresh-repro-20261217')

def sha(data):
    return hashlib.sha256(data).hexdigest()

def capture():
    checks = {}
    for line in (ORIGINAL / 'SHA256SUMS').read_text().splitlines():
        digest, name = line.split('  ', 1)
        assert name not in checks and not name.startswith('/') and '..' not in Path(name).parts
        checks[name] = digest
    assert len(checks) == 37
    files = {}
    payload = {}
    for name in sorted(checks | {n: '' for n in ('SHA256SUMS', 'checksum.stdout', 'checksum-terminal.json')}):
        data = (ORIGINAL / name).read_bytes()
        if name in checks:
            assert sha(data) == checks[name], name
        payload[name] = data
        files[name] = dict(member='payload/' + name, bytes=len(data), sha256=sha(data),
                           original_path=str(ORIGINAL / name),
                           role='original-record' if name in checks else 'original-checksum-receipt')
    provenance = json.loads(payload['provenance.json'])
    frozen_path = Path(provenance['frozen_source_state']['path'])
    frozen = frozen_path.read_bytes()
    assert sha(frozen) == provenance['frozen_source_state']['sha256']
    assert len(frozen) == provenance['frozen_source_state']['bytes']
    name = 'supplemental/frozen-source-state.json'
    payload[name] = frozen
    files[name] = dict(member='payload/' + name, bytes=len(frozen), sha256=sha(frozen),
                       original_path=str(frozen_path), role='supplemental-frozen-source-receipt')
    index = dict(schema='vort.repeat-fresh-artifact-index.v1', original_root=str(ORIGINAL),
                 original_records=37, checksum_records=3, supplemental_records=1, files=files)
    index_bytes = (json.dumps(index, indent=2, sort_keys=True) + '\n').encode()
    def add(archive, name, data):
        entry = tarfile.TarInfo(name)
        entry.size, entry.mode, entry.mtime, entry.uid, entry.gid = len(data), 0o644, 0, 0, 0
        entry.uname = entry.gname = ''
        archive.addfile(entry, io.BytesIO(data))
    archive_path = PACKAGE / 'raw.tar.xz'
    with tarfile.open(archive_path, 'w:xz', preset=6) as archive:
        add(archive, 'artifact-index.json', index_bytes)
        for name, data in sorted(payload.items()):
            add(archive, files[name]['member'], data)
    assert archive_path.stat().st_size < 64 * 1024 * 1024
    manifest = dict(schema='vort.repeat-fresh-package.v1', original_root=str(ORIGINAL),
                    original_records=37, checksum_records=3, supplemental_records=1,
                    payload_records=len(files), archive_members=len(files)+1,
                    archive=dict(path='raw.tar.xz', bytes=archive_path.stat().st_size,
                                 sha256=sha(archive_path.read_bytes())),
                    index=dict(member='artifact-index.json', bytes=len(index_bytes), sha256=sha(index_bytes)),
                    files=files, original_checksums=checks,
                    source_digest=provenance['source_digest'], candidate=provenance['candidate'],
                    reference=provenance['reference'], all_durations_eligible=False,
                    performance_claim=False, cache_hit_counts_observed=False,
                    omitted_binary_bytes=['candidate ELF', 'reference shared library'],
                    source_bytes_scope='Six selected source files; full 3333/Vail18 identity maps are archived receipts, not complete source byte snapshots.')
    (PACKAGE / 'manifest.json').write_text(json.dumps(manifest, indent=2, sort_keys=True) + '\n')
    for name, digest in checks.items():
        assert sha((ORIGINAL / name).read_bytes()) == digest, ('original changed', name)
    return manifest

if __name__ == '__main__':
    record = capture()
    print(json.dumps({k: record[k] for k in ('original_records', 'payload_records', 'archive_members', 'archive')}, indent=2))
