"""Pack the sealed Go acquisition, native observations and clockless replay executables."""
import argparse
import gzip
import io
import json
import lzma
from pathlib import Path
import subprocess
import tarfile
from shared import Public, checked, original_gzip, sha, sums


def archive(out,files):
    with out.open('xb') as f, tarfile.open(fileobj=f,mode='w:xz',preset=5) as t:
        for name,blob in sorted(files.items()):
            h=tarfile.TarInfo(name);h.size=len(blob)
            t.addfile(h,io.BytesIO(blob))


def main():
    p=argparse.ArgumentParser(description=__doc__)
    for arg in ('source','siblings','out','scratch','go-replay','bsdiff'):
        p.add_argument('--'+arg,required=True,type=Path)
    a=p.parse_args();src=a.source.resolve();out=a.out.resolve();w=a.scratch.resolve()
    public=Public(a.siblings);blobs=public.images(w);files={};recipes={}
    seal=(src/'go/SHA256SUMS').read_bytes()
    go=sums(seal)
    native={x.name:sha(x.read_bytes()) for x in sorted((src/'native').iterdir()) if x.is_file()}
    assert len(go)==48 and set(native)=={'calls.c','calls.so','calls.json.gz','sweep-calls.json.gz',
                                          'results.json','sweep-results.json','study.py','identity.json','sweep-identity.json'}
    files['go/SHA256SUMS']=seal
    for group,manifest in (('go',go),('native',native)):
        for name,digest in manifest.items():
            full=group+'/'+name
            blob=checked((src/full).read_bytes(),digest)
            if full=='go/probe.elf.xz':
                measured=lzma.decompress(blob);assert lzma.compress(measured,preset=6)==blob
            elif name.endswith('.json.xz'):
                raw=lzma.decompress(blob);assert lzma.compress(raw,preset=3)==blob
                files[full[:-3]]=raw;recipes[full]='xz3'
            elif name.endswith('.json.gz'):
                raw=gzip.decompress(blob);assert original_gzip(raw)==blob
                files[full[:-3]]=raw;recipes[full]='gzip'
            else:files[full]=blob
    replay=a.go_replay.read_bytes();meta=json.loads((out/'go-replay-build.json').read_bytes())
    assert sha(replay)==meta['replay_elf_sha256'] and sha(measured)==meta['frozen_probe_sha256']
    deltas={}
    for name,base,target in [('go-measured',blobs['go_basis'],measured),('go-clockless',measured,replay)]:
        (w/'old').write_bytes(base);(w/'new').write_bytes(target)
        dest=w/(name+'.bsdiff')
        subprocess.run([a.bsdiff,w/'old',w/'new',dest],check=True)
        files[dest.name]=dest.read_bytes()
        deltas[name]=dict(member=dest.name,bytes=len(target),sha256=sha(target),base_sha256=sha(base))
    archive(out/'observations.tar.xz',files)
    index=dict(go_original_manifest_sha256=sha(seal),native_originals=native,compression=recipes,
               go_deltas=deltas,public_images={k:sha(v) for k,v in blobs.items()})
    (out/'storage.json').write_text(json.dumps(index,indent=2)+'\n')


if __name__=='__main__':main()
