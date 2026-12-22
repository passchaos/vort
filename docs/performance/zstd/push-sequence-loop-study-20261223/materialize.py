"""Materialize the frozen byte objects without building or running a codec."""
from pathlib import Path,PurePosixPath
import gzip,hashlib,io,json,subprocess,tarfile
from tempfile import TemporaryDirectory
def sha(b):return hashlib.sha256(b).hexdigest()
def read_tar(data):
    files={}
    with tarfile.open(fileobj=io.BytesIO(data),mode='r:*') as t:
        for m in t:
            if not m.isfile() or PurePosixPath(m.name).is_absolute() or '..' in PurePosixPath(m.name).parts or m.name in files:raise ValueError(m.name)
            files[m.name]=t.extractfile(m).read()
    return files
class Assets:
    def __init__(self,here,siblings,tmp):
        self.m=json.loads((here/'storage.json').read_bytes());self.tmp=tmp;self.here=here
        choices=([siblings] if siblings else [here.parent,here.parent.parent/'zstd'])
        self.published=next((p for p in choices if p and (p/'push-owned-history-screen-20261222/objects').is_dir()),None)
        if not self.published:raise FileNotFoundError('Both published sibling packages are required; use --siblings /path/to/docs/performance/zstd')
        self.contents={};self.sources={};self.value={}
        for name,h in self.m['packs'].items():
            b=(here/'objects'/name).read_bytes();assert sha(b)==h
            self.contents[name.split('.')[0]]=read_tar(b)
        for path,h in self.m['published_archives'].items():
            data=(self.published/path).read_bytes();assert sha(data)==h,path
            self.sources[path]=read_tar(data) if path.endswith('.tar.xz') else data
    def delta(self,b,d):
        (self.tmp/'basis').write_bytes(b)
        return subprocess.check_output(['zstd','-qd','--long=26','--patch-from='+str(self.tmp/'basis'),'-c'],input=d)
    def get(self,h):
        if h in self.value:return self.value[h]
        obj=self.m['objects'][h];k=obj['kind']
        if k=='published':
            blob=self.sources[obj['path']]
            if 'member' in obj:blob=blob[obj['member']]
        else:
            blob=self.contents[obj['pack']][obj['payload']];assert sha(blob)==obj['payload']
            if k=='delta':blob=self.delta(self.get(obj['base']),blob)
            else:assert k=='literal'
        assert (len(blob),sha(blob))==(obj['bytes'],h),h
        self.value[h]=blob;return blob
    def __call__(self,n):return self.get(self.m['paths'][n])
    def json(self,n):return json.loads(self(n))
    def unpack(self,dst):
        for name in self.m['paths']:
            assert not PurePosixPath(name).is_absolute() and '..' not in PurePosixPath(name).parts
            f=dst/name;f.parent.mkdir(parents=True,exist_ok=True);f.write_bytes(self(name))
