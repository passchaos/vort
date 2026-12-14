"""Preserve three independent local-table Huffman pipeline CG stops."""
import hashlib
import io
import json
from pathlib import Path
import subprocess
import tarfile

PACKAGE = Path(__file__).resolve().parent
ROOTS = {
    'plain': Path('/tmp/vort-zstd-huf-four-entry-_zx8o8ti'),
    'noalias': Path('/tmp/vort-zstd-huf-four-entry-noalias-dmdrldfx'),
    'fixed': Path('/tmp/vort-zstd-huf-five-fixed-e7l2nu9l'),
    'reference': Path('/tmp/vort-zstd-huf-four-entry-reference-20261215'),
    'source-audit': Path('/tmp/vort-huf-four-pipeline-20261215'),
    'fixed-source-audit': Path('/tmp/vort-huf-five-fixed-registers-20261215'),
}


def sha(data):
    return hashlib.sha256(data).hexdigest()


def main():
    for variant in ('plain', 'noalias', 'fixed'):
        root = ROOTS[variant]
        registry = json.loads((root / 'registry.json').read_bytes())
        source = Path(registry['source'])
        identity = json.loads((root / 'source-identity.json').read_bytes())
        assert registry['final_source_frozen']
        assert all(sha((source / name).read_bytes()) == expected
                   for name, expected in identity.items())
        verification = json.loads((root / 'final-verification.json').read_bytes())
        assert all(stage['exit'] == 0 for stage in verification['stages'].values())
        decision = json.loads((root / 'cg-decision.json').read_bytes())
        assert decision['decision'] == 'REJECT_NO_TIMING'
        assert decision['adopted'] is False and decision['advance_to_timing'] is False
        assert decision.get('timing_windows', 0) == 0
    assert (ROOTS['plain'] / 'candidate-0.code').read_bytes() == (
        ROOTS['noalias'] / 'candidate-0.code').read_bytes()
    assert subprocess.run(['git', 'diff', '--exit-code',
                           '8e9f46beab8d882ebae7aa49990653bcabe65f70',
                           '--', 'src', 'tools', 'build', 'build.zig', 'build.zig.zon'],
                          cwd=PACKAGE.parents[3], stdout=subprocess.PIPE).returncode == 0
    files = {}
    paths = {}
    for prefix, root in ROOTS.items():
        for path in sorted(root.rglob('*')):
            if path.is_file():
                name = prefix + '/' + str(path.relative_to(root))
                files[name] = path.read_bytes()
                paths[name] = path
    assert not any(name.endswith(('.so', '.o', 'vort-decode-compare')) for name in files)
    hashes = {name: sha(data) for name, data in files.items()}
    files['internal-SHA256SUMS.json'] = (json.dumps(hashes, indent=2) + '\n').encode()
    with tarfile.open(PACKAGE / 'raw.tar.xz', 'w:xz', preset=6) as archive:
        for name, data in files.items():
            info = tarfile.TarInfo(name)
            info.size, info.mode, info.mtime = len(data), 0o644, 0
            archive.addfile(info, io.BytesIO(data))
    assert all(sha(paths[name].read_bytes()) == expected for name, expected in hashes.items())
    result = {'schema': 'vort.zstd-huf-pipeline-preservation.v1',
              'archive_members': len(files), 'indexed_members': len(hashes),
              'uncompressed_bytes': sum(map(len, files.values())),
              'raw_sha256': sha((PACKAGE / 'raw.tar.xz').read_bytes()),
              'inputs_unchanged': True, 'input_sha256': hashes}
    (PACKAGE / 'preservation.json').write_text(json.dumps(result, indent=2) + '\n')
    print(json.dumps({k: v for k, v in result.items() if k != 'input_sha256'}, indent=2))


if __name__ == '__main__':
    main()
