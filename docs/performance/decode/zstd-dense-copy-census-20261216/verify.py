"""Reconstruct and replay the Dense logical-copy census without a codec."""
import contextlib
import hashlib
import io
import json
from pathlib import Path, PurePosixPath
import runpy
import tarfile
import tempfile


def main():
    package = Path(__file__).resolve().parent
    manifest = json.loads((package / 'archive.json').read_text())
    archive = package / 'raw.tar.xz'
    assert archive.stat().st_size == manifest['bytes']
    assert hashlib.sha256(archive.read_bytes()).hexdigest() == manifest['archive_sha256']
    with tempfile.TemporaryDirectory(prefix='vort-dense-copy-census-') as directory:
        root = Path(directory)
        seen = set()
        with tarfile.open(archive, 'r:xz') as stream:
            for member in stream:
                name = member.name
                path = PurePosixPath(name)
                assert member.isfile() and not path.is_absolute() and '..' not in path.parts
                assert name in set(manifest['members']) | {'MEMBER_SHA256SUMS'} and name not in seen
                source = stream.extractfile(member)
                assert source is not None
                data = source.read()
                if name == 'MEMBER_SHA256SUMS':
                    rows = [line.split('  ', 1) for line in data.decode().splitlines()]
                    assert len(rows) == 71
                    assert {entry: checksum for checksum, entry in rows} == manifest['members']
                else:
                    assert hashlib.sha256(data).hexdigest() == manifest['members'][name]
                output = root.joinpath(*path.parts)
                output.parent.mkdir(parents=True, exist_ok=True)
                output.write_bytes(data)
                seen.add(name)
        assert seen == set(manifest['members']) | {'MEMBER_SHA256SUMS'} and len(seen) == 72
        assert (root / 'replay_census.py').read_bytes() == (package / 'replay_census.py').read_bytes()
        captured = io.StringIO()
        with contextlib.redirect_stdout(captured):
            runpy.run_path(str(root / 'replay_census.py'), run_name='__main__')
        result = json.loads(captured.getvalue())
        assert result['complete'] and result['conditions'] == 6
        assert result['per_cell_conservation'] and result['cold_prepared_equal']
        assert not result['performance_claim']
        saved = json.loads((package / 'coverage-result.json').read_text())
        assert result == saved
    print('Verified 71 payload members, their checksum index and all six logical-copy conditions; '
          'cold/prepared counters agree, no performance claim.')


if __name__ == '__main__':
    main()
