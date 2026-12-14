"""Preserve direct Source alignment records without altering original inputs."""
import hashlib
import io
import json
import os
from pathlib import Path
import tarfile

ROOT = Path(__file__).resolve().parent
ORIGINAL = Path('/tmp/vort-zstd-source-default-align-ab.jkhwbgi2')
REPO = ROOT.parents[3]
HELPERS = ('evidence.py', 'matrix.py', 'fixtures.py', 'zstd_source_sink_matrix.py')


def digest(data):
    return hashlib.sha256(data).hexdigest()


def read(path):
    return json.loads(path.read_bytes())


def write(name, value):
    (ROOT / name).write_text(json.dumps(value, indent=2, sort_keys=True) + '\n')


def main():
    os.sched_setaffinity(0, {0})
    assert not (ROOT / 'raw.tar.xz').exists()
    assert (ORIGINAL / 'direct.exit').read_text().strip() == '0'
    assert (ORIGINAL / 'queue.exit').read_text().strip() == '0'
    assert read(ORIGINAL / 'aggregate.json')['complete']
    files, original, directories, links = {}, {}, [], []
    def add(path, name):
        assert name not in files and path.is_file() and not path.is_symlink()
        data = path.read_bytes()
        assert data[:4] != b'\x7fELF', path
        files[name] = data
        original[str(path)] = digest(data)
    def tree(path, prefix):
        directories.append(prefix)
        for child in sorted(path.iterdir()):
            target = prefix + '/' + child.name
            if child.is_symlink():
                links.append({'path': target, 'target': os.readlink(child), 'reason': 'original launcher symlink; ELF not packed'})
            elif child.is_dir():
                assert child.name not in ('cache', 'install', 'bin', '__pycache__', '.zig-cache'), child
                tree(child, target)
            elif child.is_file():
                assert child.suffix not in ('.o', '.pyc', '.wasm', '.plain', '.wire'), child
                add(child, target)
    tree(ORIGINAL, 'original')
    for name in HELPERS:
        add(REPO / 'tools/decode' / name, 'helpers/' + name)
    baseline, candidate = read(ORIGINAL / 'baseline-build.json'), read(ORIGINAL / 'candidate-build.json')
    assert len(baseline['source']['sha256']) == len(candidate['source']['sha256']) == 2504
    changed = [n for n, h in baseline['source']['sha256'].items() if candidate['source']['sha256'].get(n) != h]
    assert changed == ['src/zstd/source/compressed_block/fused_wrap.zig']
    checkout = Path(read(ORIGINAL / 'identities/freeze.json')['worktree'])
    for name, expected in candidate['source']['sha256'].items():
        assert digest((checkout / name).read_bytes()) == expected, name
    source = changed[0]
    add(checkout / source, 'source-snapshots/default-align/' + source)
    assert digest(files['original/identities/original-fused_wrap.zig']) == baseline['source']['sha256'][source]
    assert files['original/identities/original-fused_wrap.zig'].replace(b' align(32)', b'', 1) == files['source-snapshots/default-align/' + source]
    for record in (baseline, candidate):
        assert digest(Path(record['executable']).read_bytes()) == record['executable_sha256']
    for name in ('evidence.py', 'matrix.py', 'fixtures.py', 'zstd_source_sink_matrix.py'):
        assert digest(files['helpers/' + name]) == candidate['source']['sha256']['tools/decode/' + name]
    for filename in ('SHA256SUMS', 'RAW-SHA256SUMS'):
        verified = 0
        for line in (ORIGINAL / filename).read_text().splitlines():
            expected, name = line.split(None, 1)
            name = name.lstrip(' *')
            path = ORIGINAL / name
            assert digest(path.read_bytes()) == expected, name
            verified += 1
        write(filename.lower() + '-verification.json', {'original_manifest': filename, 'verified_entries': verified})
    index = {'schema': 'vort.zstd.source-default-align-archive.v1',
             'files': {name: {'bytes': len(data), 'sha256': digest(data)} for name, data in sorted(files.items())},
             'directories': directories, 'virtual_links': {}, 'omitted_launcher_symlinks': links,
             'original_root': str(ORIGINAL), 'source_checkout': str(checkout),
             'scope': 'Eight direct rows, 384 children and original focused validation/queue/CG receipts only',
             'binary_library_corpus_cache_payloads_required_for_replay': False,
             'adopted': False, 'fresh_acceptance_started': False, 'full_root_gate_completed': False}
    write('archive-index.json', index)
    with tarfile.open(ROOT / 'raw.tar.xz', 'w:xz', preset=1) as archive:
        for name, data in sorted(files.items()):
            member = tarfile.TarInfo(name)
            member.size, member.mode, member.uid, member.gid, member.mtime = len(data), 0o644, 0, 0, 0
            archive.addfile(member, io.BytesIO(data))
    assert all(digest(Path(name).read_bytes()) == expected for name, expected in original.items())
    write('preservation.json', {'all_original_files_unchanged': True, 'verified_original_files': len(original),
          'original_file_sha256': original})
    print(json.dumps({'archive_files': len(files), 'archive_bytes': (ROOT / 'raw.tar.xz').stat().st_size,
                      'archive_sha256': digest((ROOT / 'raw.tar.xz').read_bytes()),
                      'original_files_unchanged': len(original)}))


if __name__ == '__main__':
    main()
