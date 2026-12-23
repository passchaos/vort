"""Materialize the pinned published images and fixtures using only package-relative inputs."""
import gzip
import hashlib
import io
import json
from pathlib import Path
import runpy
import subprocess
import sys
import tarfile

RING = 'push-owned-history-screen-20261222'
LOOP = 'push-sequence-loop-study-20261223'
BLOCK = 'push-block-loop-clock-20261223'
CLOCK = 'block-local-checksum-clock-20261223'
BUFFER = 'push-buffered-output-study-20261223'
GO = 'go-whole-frame-study-20261223'
SEALS = {
    RING: '08cc72b09a63cbf10d2632dc2f24a31a78f529cfc221b5f05e117f40770189ca',
    LOOP: '6aca28083e0334543367cc00ad1e0aab39fa29e89aa280eed8d6800c4f7f7053',
    BLOCK: '86e87fc94e26441d9ab6c9f7a59988c5c3e301da98d3805943d935db95a71a04',
    CLOCK: '4485cbd422ca5156e8b0e832fb6f8fa2c1bdb726cb949d14c3d897e2b6660952',
    BUFFER: 'a1ad9f29ea65d2424c591c10a0b373509eeade09901d73ed6922110fe9f9525c',
    GO: '459356d2b8c30cdbf08d93a7ec79ec6f260bcf87ff61d58459dc8108a2a94431',
}

def sha(blob):
    return hashlib.sha256(blob).hexdigest()

def checked(blob,digest):
    assert sha(blob)==digest, digest
    return blob

def sums(data):
    return {n:h for h,n in (line.split(maxsplit=1) for line in data.decode().splitlines())}

def original_gzip(data):
    # The producer recorded mtime zero, level 9, and OS 255.
    return bytes.fromhex('1f8b08000000000002ff')+gzip.compress(data,compresslevel=9,mtime=0)[10:]

def parts(blob,wanted=None):
    if blob[:4]==bytes.fromhex('28b52ffd'):
        blob=subprocess.check_output(['zstd','-qdc'],input=blob)
    out={}
    with tarfile.open(fileobj=io.BytesIO(blob),mode='r|*') as stream:
        for entry in stream:
            if wanted is None or entry.name in wanted:
                assert entry.isreg() and entry.name not in out and not Path(entry.name).is_absolute() and '..' not in Path(entry.name).parts
                out[entry.name]=stream.extractfile(entry).read()
    if wanted is not None:assert set(out)==set(wanted)
    return out

class Public:
    def __init__(self,root):
        self.root=root.resolve()
        self.sums={k:sums(checked((self.root/k/'SHA256SUMS').read_bytes(),dig)) for k,dig in SEALS.items()}

    def get(self,package,name):
        return checked((self.root/package/name).read_bytes(),self.sums[package][name])

    def metadata(self,package,name):
        return json.loads(self.get(package,name))

    def members(self,package,archive,*names):
        return parts(self.get(package,archive),names)

    def bspatch(self):
        self.get(BUFFER,'materialize.py')
        return runpy.run_path(str(self.root/BUFFER/'materialize.py'))['patch']

    def images(self,scratch):
        old=self.members(RING,'objects/push-images.tar.xz','base.so','libzstd.so.1.6.0')
        loop=self.metadata(LOOP,'storage.json')
        elf_id=loop['paths']['loop/base.so'];node=loop['objects'][elf_id]
        assert node['kind']=='delta'
        def delta(base,patch):
            basis=scratch/'basis.so';basis.write_bytes(base)
            return subprocess.check_output(['zstd','-qdc','--long=26','--patch-from='+str(basis)],input=patch)
        enc=node['payload'];blob=self.members(LOOP,'objects/images.tar.xz',enc)[enc]
        elf=checked(delta(checked(old['base.so'],node['base']),checked(blob,enc)),elf_id)
        for package,prior in ((BLOCK,'base_sha256'),(CLOCK,'prior_sha256')):
            spec=self.metadata(package,'index.json')['images']['candidate.so']
            name=spec['member']
            elf=checked(delta(checked(elf,spec[prior]),self.members(package,'observations.tar.zst',name)[name]),spec['sha256'])
        go=self.members(GO,'objects/whole-images.tar.xz','go-probe')['go-probe']
        return dict(vort=elf,libzstd=old['libzstd.so.1.6.0'],go_basis=go)

    def fixtures(self,scratch):
        for pkg,names in ((BUFFER,('materialize.py','inputs.json','dependency.json','objects/slice-wires.tar.xz')),
                          (RING,('wire-storage.json','objects/wires.tar.xz'))):
            for n in names:self.get(pkg,n)
        output=scratch/'fixtures'
        subprocess.run([sys.executable,'-B',self.root/BUFFER/'materialize.py','--group','inputs','--output',output,
                        '--ring-package',self.root/RING,'--scratch',scratch],check=True,stdout=subprocess.DEVNULL)
        return output
