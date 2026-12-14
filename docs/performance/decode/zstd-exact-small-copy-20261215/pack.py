import hashlib,io,json,tarfile
from pathlib import Path
PACKAGE=Path(__file__).resolve().parent
ROOTS={'nonoverlap':Path('/tmp/vort-zstd-exact-small-xmy1frt7'),'overlap':Path('/dev/shm/vort-zstd-exact-small-overlap-records-xbwur7y6'),'source-audit':Path('/tmp/vort-zstd-exact-small-copy-20261215'),'overlap-source-audit':Path('/dev/shm/vort-zstd-exact-small-overlap-20261215-kernel')}
def sha(b):return hashlib.sha256(b).hexdigest()
def main():
 for role in ('nonoverlap','overlap'):
  r=ROOTS[role];registry=json.loads((r/'registry.json').read_bytes());identity=json.loads((r/'source-identity.json').read_bytes());source=Path(registry['source']);assert all(sha((source/n).read_bytes())==d for n,d in identity.items());assert (r/'pilot.exit').read_text().strip()=='0';a=json.loads((r/'aggregate.json').read_bytes());assert a['complete'] and not a['screen_can_advance'] and not a['adopted'];assert all((r/(stage+'.exit')).read_text().strip()=='0' for stage in ('contracts','ring-control','source-control','real-control','inplace-control','probe-build'))
 files={};paths={}
 for prefix,root in ROOTS.items():
  for path in sorted(root.rglob('*')):
   if path.is_file():
    name=prefix+'/'+str(path.relative_to(root));files[name]=path.read_bytes();paths[name]=path
 assert not any(n.endswith(('.so','.o','vort-decode-compare')) for n in files);hashes={n:sha(b) for n,b in files.items()};files['internal-SHA256SUMS.json']=(json.dumps(hashes,indent=2)+'\n').encode()
 with tarfile.open(PACKAGE/'raw.tar.xz','w:xz',preset=6) as t:
  for n,b in files.items():
   info=tarfile.TarInfo(n);info.size=len(b);info.mode=0o644;info.mtime=0;t.addfile(info,io.BytesIO(b))
 assert all(sha(paths[n].read_bytes())==d for n,d in hashes.items());out={'schema':'vort.zstd-exact-small-preservation.v1','archive_members':len(files),'indexed_members':len(hashes),'raw_bytes':sum(map(len,files.values())),'raw_sha256':sha((PACKAGE/'raw.tar.xz').read_bytes()),'original_inputs_unchanged':True,'input_sha256':hashes};(PACKAGE/'preservation.json').write_text(json.dumps(out,indent=2)+'\n');print(json.dumps({k:v for k,v in out.items() if k!='input_sha256'},indent=2))
if __name__=='__main__':main()
