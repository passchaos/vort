"""Preserve the simple CompleteEntry swap and its no-timing CG decision."""
import hashlib
import io
import json
from pathlib import Path
import subprocess
import tarfile

PACKAGE = Path(__file__).resolve().parent
ROOT = Path('/tmp/vort-zstd-huf-entry-layout-_804bx1r')


def digest(data):
    return hashlib.sha256(data).hexdigest()


def main():
    registry = json.loads((ROOT / 'registry.json').read_bytes())
    source = Path(registry['source'])
    identity = json.loads((ROOT / 'source-identity.json').read_bytes())
    assert all(digest((source / name).read_bytes()) == expected
               for name, expected in identity.items())
    assert registry['final_source_frozen']
    for stage in ('contracts', 'reservoir-control', 'real-control', 'probe-build'):
        assert (ROOT / (stage + '.exit')).read_text().strip() == '0'
        assert 'steps succeeded' in (ROOT / (stage + '.log')).read_text()
    decision = json.loads((ROOT / 'cg-decision.json').read_bytes())
    assert decision['decision'] == 'REJECT_NO_TIMING'
    assert decision['advance_to_timing'] is False and decision['adopted'] is False
    assert subprocess.check_output(['git', 'diff', '--name-only'], cwd=source,
                                   text=True).splitlines() == [
        'src/zstd.zig', 'src/zstd/literals/huffman_lookup.zig']
    files = {str(path.relative_to(ROOT)): path.read_bytes()
             for path in sorted(ROOT.rglob('*')) if path.is_file()}
    assert not any(name.endswith(('vort-decode-compare', '.so', '.o'))
                   for name in files)
    hashes = {name: digest(data) for name, data in files.items()}
    files['internal-SHA256SUMS.json'] = (json.dumps(hashes, indent=2) + '\n').encode()
    with tarfile.open(PACKAGE / 'raw.tar.xz', 'w:xz', preset=6) as archive:
        for name, data in files.items():
            info = tarfile.TarInfo(name)
            info.size, info.mode, info.mtime = len(data), 0o644, 0
            archive.addfile(info, io.BytesIO(data))
    assert all(digest((ROOT / name).read_bytes()) == expected
               for name, expected in hashes.items())
    output = {'schema': 'vort.zstd-huf-entry-layout-preservation.v1',
              'files': len(files), 'raw_bytes': sum(map(len, files.values())),
              'raw_sha256': digest((PACKAGE / 'raw.tar.xz').read_bytes()),
              'source_files': len(identity), 'original_inputs_unchanged': True,
              'source_identity_sha256': digest((ROOT / 'source-identity.json').read_bytes()),
              'input_sha256': hashes}
    (PACKAGE / 'preservation.json').write_text(json.dumps(output, indent=2) + '\n')
    print(json.dumps({k: v for k, v in output.items() if k != 'input_sha256'}, indent=2))


if __name__ == '__main__':
    main()
