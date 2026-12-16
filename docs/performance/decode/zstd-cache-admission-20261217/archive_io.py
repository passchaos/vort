import hashlib, json, re, shutil, struct, tarfile
from pathlib import Path

def require(ok, message):
    if not ok:
        raise ValueError(message)


def safe(name):
    require(isinstance(name, str) and name and not name.startswith('/') and '\\' not in name and
            all(p not in ('', '.', '..') for p in name.split('/')) and '\x00' not in name, 'Unsafe member')
    return name


def pairs(items):
    result = {}
    for key, value in items:
        require(key not in result, 'Duplicate JSON key ' + key)
        result[key] = value
    return result


def parse(data):
    return json.loads(data, object_pairs_hook=pairs)


def read(path):
    return parse(Path(path).read_bytes())


def identity(path):
    require(path.is_file() and not path.is_symlink(), 'Nonregular payload ' + str(path))
    digest, size = hashlib.sha256(), 0
    with path.open('rb') as stream:
        for block in iter(lambda: stream.read(1 << 20), b''):
            digest.update(block)
            size += len(block)
    return dict(bytes=size, sha256=digest.hexdigest())


def checksums(package):
    names = set()
    for line in (package / 'SHA256SUMS').read_text().splitlines():
        digest, name = line.split('  ', 1)
        safe(name)
        require(name not in names and '/' not in name, 'Duplicate/nonlocal SHA entry')
        names.add(name)
        require(identity(package / name)['sha256'] == digest, 'Top-level SHA mismatch ' + name)
    require({'verify.py', 'pilot-dependency.py', 'archive.json', 'manifest.json'} <= names, 'Checksum scope')
    return len(names)


def unpack(package, destination, metadata):
    whole = destination / 'delta.tar.xz'
    with whole.open('xb') as output:
        for number, item in enumerate(metadata['distribution']['parts']):
            require(item['name'] == f'raw.tar.xz.part{number:03d}', 'Part order/name')
            require(item['bytes'] <= 64 << 20 and identity(package / safe(item['name'])) ==
                    {k: item[k] for k in ('bytes', 'sha256')}, 'Part SHA/size mismatch')
            with (package / item['name']).open('rb') as stream:
                shutil.copyfileobj(stream, output, 1 << 20)
    require(identity(whole) == metadata['archive'], 'Whole archive mismatch')
    root = destination / 'payload'
    root.mkdir()
    observed = {}
    with tarfile.open(whole, 'r:xz') as archive:
        for item in archive:
            safe(item.name)
            require(item.isfile() and not item.issparse() and item.name not in observed and
                    item.size <= 256 << 20, 'Unsafe/duplicate/sparse tar payload')
            path = root / item.name
            path.parent.mkdir(parents=True, exist_ok=True)
            with archive.extractfile(item) as stream, path.open('xb') as output:
                shutil.copyfileobj(stream, output, 1 << 20)
            observed[item.name] = identity(path)
    index = read(root / 'artifact-index.json')
    require(set(observed) == set(index) | {'artifact-index.json'} and len(index) == metadata['files'], 'Index membership')
    require(all(observed[n] == item for n, item in index.items()), 'Indexed payload SHA mismatch')
    require(identity(root / 'manifest.json')['sha256'] == metadata['manifest_sha256'] and
            (root / 'manifest.json').read_bytes() == (package / 'manifest.json').read_bytes(), 'Manifest binding')
    return root, read(root / 'manifest.json'), index


def protocol(raw):
    messages, offset = [], 0
    while offset < len(raw):
        require(len(raw) - offset >= 8, 'Truncated protocol header')
        tag, size = struct.unpack_from('<II', raw, offset)
        offset += 8
        require(size <= len(raw) - offset, 'Truncated protocol body')
        messages.append((tag, raw[offset:offset + size]))
        offset += size
    return messages
