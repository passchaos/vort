"""Recover exact clock evidence and export individual measured objects from published siblings."""
import argparse
import hashlib
import importlib.util
import io
import json
import os
from pathlib import Path, PurePosixPath
import subprocess
import tarfile
import tempfile

HERE = Path(__file__).resolve().parent
RING = 'push-owned-history-screen-20261222'
BUFFER = 'push-buffered-output-study-20261223'
LOOP = 'push-sequence-loop-study-20261223'


def checked(data, expected, name):
    if hashlib.sha256(data).hexdigest() != expected:
        raise ValueError(f'SHA-256 mismatch for {name}')
    return data


def safe(name):
    p = PurePosixPath(name)
    if not name or p.is_absolute() or any(k in ('', '.', '..') for k in name.split('/')):
        raise ValueError(f'Invalid file name {name!r}')
    return Path(*p.parts)


def write(root, name, data):
    dest = root / safe(name)
    dest.parent.mkdir(parents=True, exist_ok=True)
    dest.write_bytes(data)


def contents(data):
    result = {}
    with tarfile.open(fileobj=io.BytesIO(data), mode='r|xz') as archive:
        for member in archive:
            safe(member.name)
            if not member.isfile() or member.name in result:
                raise ValueError(f'Invalid or duplicate archive member {member.name}')
            result[member.name] = archive.extractfile(member).read()
    return result


def module(path):
    spec = importlib.util.spec_from_file_location('clock_dependency_' + path.parent.name.replace('-', '_'), path)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


def siblings_at(path):
    choices = [path] if path else [HERE.parent, HERE.parent.parent/'zstd']
    for root in choices:
        if root and all((root/n/'SHA256SUMS').is_file() for n in (RING, BUFFER, LOOP)):
            return root.resolve()
    raise FileNotFoundError('Use --siblings to supply the directory holding the three published Zstd studies.')


class Assets:
    def __init__(self, siblings, scratch):
        self.spec = json.loads((HERE/'storage.json').read_bytes())
        self.siblings = siblings
        self.scratch = scratch
        self.cached_archives = {}
        self.blobs = {}
        self.loop_blobs = {}

    def dependency(self, name):
        path = self.siblings / safe(name)
        data = path.read_bytes()
        return checked(data, self.spec['published_dependencies'][name], name)

    def archive(self, name, local=False):
        key = (local, name)
        if key not in self.cached_archives:
            if local:
                checksum = self.spec['local_archives'][name]
                data = checked((HERE/'objects'/safe(name)).read_bytes(), checksum, name)
            else:
                data = self.dependency(name)
            self.cached_archives[key] = contents(data)
        return self.cached_archives[key]

    def zstd_patch(self, basis, delta):
        with tempfile.NamedTemporaryFile(dir=self.scratch) as base:
            base.write(basis)
            base.flush()
            return subprocess.check_output(['zstd','-qd','--long=26','--patch-from='+base.name,'-c'],input=delta)

    def loop(self, digest, mapping):
        if digest not in self.loop_blobs:
            spec = mapping['objects'][digest]
            if spec['kind'] == 'published':
                value = self.archive(spec['path'])[spec['member']]
            elif spec['kind'] == 'delta' and spec['pack'] == 'images':
                delta = self.archive(LOOP+'/objects/images.tar.xz')[spec['payload']]
                checked(delta,spec['payload'],'loop image delta')
                value = self.zstd_patch(self.loop(spec['base'],mapping),delta)
            else:
                raise ValueError('Unexpected published loop object recipe for '+digest)
            assert len(value) == spec['bytes']
            self.loop_blobs[digest] = checked(value,digest,'loop image '+digest)
        return self.loop_blobs[digest]

    def get(self, name):
        if name in self.blobs:
            return self.blobs[name]
        spec = self.spec['objects'][name]
        kind = spec['kind']
        if kind == 'loop':
            layout=json.loads(self.dependency(LOOP+'/storage.json'))
            data=self.loop(layout['paths'][spec['path']],layout)
        elif kind == 'archive':
            data=self.archive(spec['file'])[spec['member']]
        elif kind == 'ring-wire':
            wires=self.archive(RING+'/objects/wires.tar.xz')
            member=spec['member']
            if member in wires:
                data=wires[member]
            else:
                layout=json.loads(self.dependency(RING+'/wire-storage.json'))['deltas'][member]
                data=self.zstd_patch(wires[layout['against']],wires[layout['delta']])
        elif kind == 'decompress':
            data=subprocess.check_output(['zstd','-qd','-c'],input=self.get(spec['base']))
        elif kind == 'same':
            data=self.get(spec['base'])
        elif kind == 'bsdiff':
            self.dependency(BUFFER+'/materialize.py')
            codec=module(self.siblings/BUFFER/'materialize.py')
            delta=self.archive('image-deltas.tar.xz',local=True)[spec['delta']]
            data=codec.patch(self.get(spec['base']),checked(delta,spec['delta'],name+' delta'),spec['bytes'])
        else:
            raise ValueError(kind)
        if len(data) != spec['bytes']:
            raise ValueError('Size mismatch for '+name)
        self.blobs[name]=checked(data,spec['sha256'],name)
        return self.blobs[name]

    def write_original_archive(self, folder, name):
        recipe=self.spec['original_archives'][name]
        dest=folder/safe(name)
        with tarfile.open(dest,'w:xz',preset=recipe['preset']) as out:
            for item in recipe['members']:
                data=self.get(item['name'])
                info=tarfile.TarInfo(item['name'])
                info.size=len(data)
                info.mode=item['mode']
                out.addfile(info,io.BytesIO(data))
        checked(dest.read_bytes(),recipe['sha256'],name)

    def original(self, out):
        for name,data in self.archive('records.tar.xz',local=True).items():
            write(out,name,data)
        for name, source in self.spec['public_files'].items():
            content=(HERE/safe(source)).read_bytes()
            if name in self.spec.get('public_crlf_sources', []):
                assert b'\r' not in content
                content=content.replace(b'\n',b'\r\n')
            write(out,name,content)
        for name, source in self.spec['published_files'].items():
            write(out,name,self.dependency(source))
        shared=self.archive(RING+'/objects/push-records.tar.xz')
        for name,member in self.spec['ring_record_files'].items():
            write(out,name,shared[member])
        for name in self.spec['original_archives']:
            self.write_original_archive(out/'frozen',name)
        checksum=checked((out/'SHA256SUMS').read_bytes(),self.spec['original_manifest_sha256'],'original SHA256SUMS')
        listed=set()
        for line in checksum.decode().splitlines():
            expected,name=line.split('  ',1)
            assert name not in listed
            listed.add(name)
            checked((out/safe(name)).read_bytes(),expected,name)
        actual={p.relative_to(out).as_posix() for p in out.rglob('*') if p.is_file()}
        assert len(listed)==self.spec['original_manifest_entries'] and actual==listed|{'SHA256SUMS'}
        return len(listed)

    def prior_inputs(self, out):
        self.dependency(RING+'/materialize.py')
        self.dependency(RING+'/objects/wires.tar.xz')
        self.dependency(RING+'/wire-storage.json')
        with tempfile.TemporaryDirectory(dir=self.scratch) as temp:
            module(self.siblings/RING/'materialize.py').restore_inputs(out,Path(temp))

    def export(self, group, out):
        out.mkdir(parents=True,exist_ok=True)
        if any(out.iterdir()):
            raise ValueError(f'Output directory must be empty: {out}')
        if group=='original':
            return self.original(out)
        for name in self.spec[group]:
            write(out,name,self.get(name))
        return len(self.spec[group])


if __name__=='__main__':
    parser=argparse.ArgumentParser()
    choice=parser.add_mutually_exclusive_group(required=True)
    choice.add_argument('--group',choices=['images','inputs','original'])
    choice.add_argument('--object',help='one name in the public images or inputs list in storage.json')
    parser.add_argument('--output',required=True,type=Path)
    parser.add_argument('--siblings',type=Path)
    parser.add_argument('--scratch',type=Path)
    args=parser.parse_args()
    with tempfile.TemporaryDirectory(dir=args.scratch) as temp:
        assets=Assets(siblings_at(args.siblings),Path(temp))
        if args.object:
            if args.object not in assets.spec['images']+assets.spec['inputs']:
                parser.error('The requested name is outside the public object interface.')
            data=assets.get(args.object)
            args.output.parent.mkdir(parents=True,exist_ok=True)
            with args.output.open('xb') as dest:
                dest.write(data)
            print(args.object,hashlib.sha256(data).hexdigest())
        else:
            count=assets.export(args.group,args.output)
            print(args.group,count,'verified')
