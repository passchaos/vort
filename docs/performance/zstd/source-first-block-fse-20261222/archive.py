"""Store sealed producer files, sharing verified predecessor bytes and binary images."""
import argparse
import gzip
import hashlib
import io
import json
from pathlib import Path
import subprocess
import tarfile
import tempfile
import zlib


HERE = Path(__file__).resolve().parent
STAGES = {
    "contracts": "first-block-fse", "primary": "first-block-clock",
    "confirmation": "first-block-confirm", "previous-extended": "fse-extended",
    "extended": "first-block-extended", "cross": "first-block-cross",
    "extended-confirmation": "first-block-extended-confirm",
}
PRIOR = {
    "contracts": "fse-shape", "primary": "fse-clock", "confirmation": "fse-clock",
    "previous-extended": "fse-clock", "extended": "fse-clock", "cross": "fse-cross",
    "extended-confirmation": "fse-clock",
}
def dirname(tag):
    return "zstd-stream-" + tag + "-20261222"
def sha(data):
    return hashlib.sha256(data).hexdigest()
def load(path):
    return json.loads(path.read_bytes())
def relative(name):
    path = Path(name)
    assert path.parts and not path.is_absolute() and '..' not in path.parts
    return path
def check_sums(folder):
    for line in (folder / 'SHA256SUMS').read_text().splitlines():
        digest, name = line.split(maxsplit=1)
        assert sha((folder / relative(name)).read_bytes()) == digest, name
def deflate(raw, level):
    compressor = zlib.compressobj(level, zlib.DEFLATED, -15)
    return compressor.compress(raw) + compressor.flush()
def gzip_recipe(data, raw):
    assert data[:3] == b'\x1f\x8b\x08' and data[3] in (0, 8)
    end = data.index(0, 10) + 1 if data[3] else 10
    for level in (3, 6, 9, 1, 2, 4, 5, 7, 8):
        if deflate(raw, level) == data[end:-8]:
            return dict(level=level, head=data[:end].hex(), tail=data[-8:].hex())
    for level in (6, 3, 9, 1):
        packed = subprocess.check_output(["gzip", "-n", "-"+str(level), "-c"], input=raw)
        if packed[10:-8] == data[end:-8]:
            return dict(level=level, head=data[:end].hex(), tail=data[-8:].hex(), engine="gzip")
    raise ValueError("Cannot reproduce original gzip stream")
def gzip_bytes(raw, recipe):
    if recipe.get('engine') == 'gzip':
        packed = subprocess.check_output(['gzip', '-n', '-'+str(recipe['level']), '-c'], input=raw)[10:-8]
    else:
        packed = deflate(raw, recipe['level'])
    return bytes.fromhex(recipe['head']) + packed + bytes.fromhex(recipe['tail'])
def add(tar, name, data):
    item = tarfile.TarInfo(name)
    item.size = len(data)
    tar.addfile(item, io.BytesIO(data))
def delta(old, new, tmp):
    a, b, d = [tmp / key for key in ('anchor', 'image', 'delta')]
    a.write_bytes(old)
    b.write_bytes(new)
    subprocess.run(['zstd', '-q', '-f', '--single-thread', '--long=26', '-10',
                    '--patch-from='+str(a), str(b), '-o', str(d)], check=True)
    return d.read_bytes()
def reconstruct_delta(old, diff, tmp):
    a, d = tmp / 'anchor', tmp / 'delta'
    a.write_bytes(old)
    d.write_bytes(diff)
    return subprocess.check_output(['zstd', '-q', '-d', '--long=26', '--patch-from='+str(a), '-c', str(d)])
def composite(folder, filename):
    fixture = folder / 'member-contracts/fixtures'
    raw = filename.endswith('.plain')
    small = (fixture / ('ordinary.plain' if raw else 'ordinary.zst')).read_bytes()
    large = filename.startswith('multi-then-single')
    whole = (fixture / filename).read_bytes()
    separator = b'' if raw else bytes.fromhex('502a4d1803000000706164')
    prefix = whole[:len(whole)-len(small)-len(separator)] if large else small
    assert whole == prefix + separator + small
    return dict(first=sha(prefix), delimiter=separator.hex(), last=sha(small))
def prepare_record(stage, folder, prior, path, tar, tmp):
    rel = path.relative_to(folder).as_posix()
    data = path.read_bytes()
    record = dict(sha256=sha(data), bytes=len(data))
    anchor = prior / rel
    if anchor.is_file() and data == anchor.read_bytes():
        record['kind'] = 'prior'
    elif stage == 'contracts' and rel == 'frozen-fixtures.tar.gz':
        old = anchor.read_bytes()
        assert data[10:] == old[10:]
        record.update(kind='header', first=data[:10].hex())
    elif stage == 'contracts' and rel.startswith('member-contracts/fixtures/'):
        if path.stem in ('ordinary', 'raw-dictionary'):
            record['kind'] = 'body'
        else:
            record.update(kind='concatenation', **composite(folder, path.name))
    elif stage == 'cross' and rel == 'multiblock-fixtures.tar.gz':
        raw = gzip.decompress(data)
        segments, stop = [], 0
        with tarfile.open(fileobj=io.BytesIO(raw)) as fixture:
            for entry in fixture:
                if entry.isfile():
                    pos = entry.offset_data
                    segments.append([raw[stop:pos].hex(), sha(raw[pos:pos+entry.size])])
                    stop = pos + entry.size
        record.update(kind='fixture-tar', segments=segments, padding=raw[stop:].hex(),
                      **gzip_recipe(data, raw))
    elif rel.endswith('.gz') and len(data) > 1_000_000 and not rel.startswith('retry-results/'):
        raw = gzip.decompress(data)
        assert raw.startswith((b'\x7fELF', b'\0asm')), path
        name = 'public-contract-driver.gz' if rel == 'parent-geometry-driver.gz' else rel
        base = gzip.decompress((prior / name).read_bytes())
        difference = delta(base, raw, tmp)
        add(tar, 'delta/' + rel, difference)
        record.update(kind='image', anchor=name, old=sha(base), new=sha(raw),
                      **gzip_recipe(data, raw))
    else:
        record['kind'] = 'stored'
        add(tar, 'original/' + rel, data)
    return record

def pack(stage, data_root, dest):
    folder = data_root / dirname(STAGES[stage])
    prior = data_root / dirname(PRIOR[stage])
    if stage in ('contracts', 'cross'):
        check_sums(folder)
    else:
        end = load(folder / 'completed-phases.json')
        for name, key in [('summary.json', 'summary_sha256'), ('per-row.csv', 'per_row_sha256')]:
            assert sha((folder/name).read_bytes()) == end[key]
        assert load(folder/'summary.json')['incomplete'] == {}
    with tempfile.TemporaryDirectory() as tmp:
        tmp = Path(tmp)
        archive = tmp / 'observations.tar'
        physical = sorted(folder.rglob('*'))
        with tarfile.open(archive, 'w') as tar:
            index = {}
            for path in physical:
                if path.is_file() and '__pycache__' not in path.parts:
                    assert not path.is_symlink()
                    index[path.relative_to(folder).as_posix()] = prepare_record(stage, folder, prior, path, tar, tmp)
            add(tar, 'index.json', (json.dumps(index, sort_keys=True, separators=(',', ':'))+'\n').encode())
        subprocess.run(['zstd', '-q', '-f', '--single-thread', '--long=26', '-9', str(archive),
                        '-o', str(dest)], check=True)
        dest.chmod(0o644)
        print(stage, len(index), 'producer files;', dest.stat().st_size, 'archived bytes')

def restore(stage, archive, previous, output):
    folder = output / dirname(STAGES[stage])
    prior = previous / 'evidence' / dirname(PRIOR[stage])
    bodies = previous / 'bodies'
    folder.mkdir()
    with tempfile.TemporaryDirectory() as tmp:
        tmp = Path(tmp)
        unpacked = tmp / 'observations.tar'
        subprocess.run(['zstd', '-q', '-d', '--long=26', str(archive), '-o', str(unpacked)], check=True)
        with tarfile.open(unpacked) as tar:
            index = json.load(tar.extractfile('index.json'))
            for rel, entry in index.items():
                path = relative(rel)
                kind = entry['kind']
                if kind == 'prior':
                    data = (prior / path).read_bytes()
                elif kind == 'body':
                    data = (bodies / entry['sha256']).read_bytes()
                elif kind == 'concatenation':
                    data = ((bodies / entry['first']).read_bytes() + bytes.fromhex(entry['delimiter'])
                            + (bodies / entry['last']).read_bytes())
                elif kind == 'header':
                    data = bytes.fromhex(entry['first']) + (prior / path).read_bytes()[10:]
                elif kind == 'fixture-tar':
                    chunks = [bytes.fromhex(gap)+(bodies/body).read_bytes() for gap, body in entry['segments']]
                    data = gzip_bytes(b''.join(chunks)+bytes.fromhex(entry['padding']), entry)
                elif kind == 'image':
                    anchor = gzip.decompress((prior / relative(entry['anchor'])).read_bytes())
                    assert sha(anchor) == entry['old']
                    raw = reconstruct_delta(anchor, tar.extractfile('delta/'+rel).read(), tmp)
                    assert sha(raw) == entry['new']
                    data = gzip_bytes(raw, entry)
                else:
                    assert kind == 'stored'
                    data = tar.extractfile('original/'+rel).read()
                assert len(data) == entry['bytes'] and sha(data) == entry['sha256'], rel
                target = folder/path
                target.parent.mkdir(parents=True, exist_ok=True)
                target.write_bytes(data)
    if stage in ('contracts', 'cross'):
        check_sums(folder)
    return folder

if __name__ == '__main__':
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument('stage', choices=STAGES)
    cli.add_argument('--producers', required=True, type=Path)
    args = cli.parse_args()
    pack(args.stage, args.producers.resolve(), HERE / (args.stage+'.tar.zst'))
