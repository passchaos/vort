"""Read and verify the embedded immutable v2 package without live perf/binary/source files."""
import hashlib
import io
import json
from pathlib import PurePosixPath
import sys
import tarfile
import types


def require(value, message):
    if not value:raise ValueError(message)


def sha(data):
    return hashlib.sha256(data).hexdigest()


def unpack(data, index):
    files, total = {}, 0
    with tarfile.open(fileobj=io.BytesIO(data), mode='r:xz') as archive:
        for member in archive:
            require(member.isfile() and not PurePosixPath(member.name).is_absolute() and '..' not in PurePosixPath(member.name).parts and
                    member.name not in files and 0 <= member.size <= 128 * 1024**2, 'Invalid embedded parent member')
            total += member.size; require(total <= 512 * 1024**2, 'Parent raw memory bound exceeded')
            files[member.name] = archive.extractfile(member).read()
    require(set(files) == set(index['files']), 'Embedded parent raw scope changed')
    for name, item in index['files'].items():
        require(item == {'bytes': len(files[name]), 'sha256': sha(files[name])}, 'Embedded parent digest changed: ' + name)
    return files


def verify_parent(parent_files):
    loaded = {}
    for name in ('common', 'mapping', 'analyze', 'replay'):
        module = types.ModuleType(name); module.__file__ = '/archive/parent/' + name + '.py'; sys.modules[name] = module
        exec(compile(parent_files['tools/' + name + '.py'], module.__file__, 'exec'), module.__dict__); loaded[name] = module
    return loaded['replay'].verify(parent_files)
