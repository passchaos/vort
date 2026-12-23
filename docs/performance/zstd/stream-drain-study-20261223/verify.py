"""Verify the original stream-drain recordings or additionally replay full plaintext without counters."""
import argparse
import difflib
import gzip
import json
import lzma
import os
from pathlib import Path
import re
import struct
import subprocess
import sys
import tempfile
from go_replay_source import clockless
from recompute import native, go_summary
from replay import run as live_replay
from shared import CLOCK, Public, checked, original_gzip, parts, sha, sums

HERE=Path(__file__).resolve().parent
GO_SEAL='822ba9bc64e862fb5846668a542d9f42ed7360518af9a030b79f01e643be39bf'


def symbols(binary,names):
    head=struct.unpack_from('<HHIQQQIHHHHHH',binary,16)
    assert binary[:6]==b'\x7fELF\x02\x01' and head[1]==62
    base=head[5];entry,n=head[-3:-1]
    sections=[struct.unpack_from('<IIQQQQIIQQ',binary,base+i*entry) for i in range(n)]
    selected={}
    for s in sections:
        if s[1]!=2:continue
        st=sections[s[6]];strings=binary[st[4]:st[4]+st[5]]
        for offset in range(s[4],s[4]+s[5],s[9]):
            key,_,_,idx,va,size=struct.unpack_from('<IBBHQQ',binary,offset)
            name=strings[key:strings.index(b'\0',key)].decode(errors='replace')
            if name in names:
                section=sections[idx];start=section[4]+va-section[3]
                selected[name]=binary[start:start+size]
    assert set(selected)==set(names)
    return selected


def restore(tmp,public):
    index=json.loads((HERE/'storage.json').read_bytes());archive=parts((HERE/'observations.tar.xz').read_bytes())
    seal=checked(archive.pop('go/SHA256SUMS'),GO_SEAL)
    assert sha(seal)==index['go_original_manifest_sha256']
    original=sums(seal)
    assert len(original)==48
    images=public.images(tmp)
    assert index['public_images']=={k:sha(b) for k,b in images.items()}
    patch=public.bspatch()
    frozen=images['go_basis'];clockless_image=None
    for name in ('go-measured','go-clockless'):
        node=index['go_deltas'][name]
        base=images['go_basis'] if name=='go-measured' else frozen
        img=checked(patch(checked(base,node['base_sha256']),archive.pop(node['member']),node['bytes']),node['sha256'])
        if name=='go-measured':frozen=img
        else:clockless_image=img
    for group,manifest in (('go',original),('native',index['native_originals'])):
        for name,dig in manifest.items():
            full=group+'/'+name;dest=tmp/full
            assert not Path(name).is_absolute() and '..' not in Path(name).parts
            dest.parent.mkdir(parents=True,exist_ok=True)
            if full=='go/probe.elf.xz':
                blob=lzma.compress(frozen,preset=6)
            elif full in index['compression']:
                data=archive.pop(full[:-3])
                if index['compression'][full]=='xz3':
                    blob=lzma.compress(data,preset=3)
                else:
                    assert index['compression'][full]=='gzip'
                    blob=original_gzip(data)
            else:
                blob=archive.pop(full)
            dest.write_bytes(checked(blob,dig))
    assert not archive
    (tmp/'go/SHA256SUMS').write_bytes(seal)
    # The measured driver's original verifier runs offline; historical acquisition paths are receipt data only.
    env=dict(os.environ,TMPDIR=str(tmp))
    subprocess.run([sys.executable,'-I','-B',tmp/'go/verify.py'],env=env,check=True,stdout=subprocess.DEVNULL)
    meta=json.loads((HERE/'go-replay-build.json').read_bytes())
    src=(tmp/'go/probe.go').read_text();new=clockless(src)
    assert sha(src.encode())==meta['probe_source_sha256'] and sha(new.encode())==meta['clockless_source_sha256']
    diff=''.join(difflib.unified_diff(src.splitlines(True),new.splitlines(True),fromfile='a/probe.go',tofile='b/probe.go'))
    assert gzip.decompress((HERE/'go-replay.patch.gz').read_bytes()).decode()==diff and meta['compiled_packages']==['main']
    commands=(HERE/'go-replay-build.log').read_text()
    paths=dict(re.findall(r'^packagefile (\S+)=<private>/build-cache/(\S+)$',commands,re.M))
    deps={name:Path(path).name.removesuffix('-d') for name,path in paths.items()}
    assert len(deps)==meta['existing_cache_packages_compared'] and deps['github.com/klauspost/compress/zstd']==meta['zstd_package_archive_sha256']
    assert sha(json.dumps(deps,sort_keys=True,separators=(',',':')).encode())==meta['cache_package_hashes_sha256']
    compiler=[line for line in commands.splitlines() if '/compile ' in line]
    assert len(compiler)==1 and ' -p main ' in compiler[0]
    assert sha(frozen)==meta['frozen_probe_sha256'] and sha(clockless_image)==meta['replay_elf_sha256']
    names=json.loads((tmp/'go/source/source.json').read_bytes())['linked_symbols']
    baseline,replayed=symbols(frozen,names),symbols(clockless_image,names)
    match=[name for name in names if baseline[name]==replayed[name]]
    assert all(len(replayed[name])==len(baseline[name]) for name in names)
    exe=tmp/'go-replay';exe.write_bytes(clockless_image);exe.chmod(0o500)
    return images,exe,dict(original_go_sealed_files=len(original),native_original_files=len(index['native_originals']),
                           replay_symbols_checked=len(names),byte_identical_replay_symbols=match)


def evaluate(siblings,tmp,replay):
    public=Public(siblings)
    images,exe,identity=restore(tmp,public)
    metrics,raw=native(tmp/'native',public,images)
    metrics['go_pooled']=go_summary(json.loads((tmp/'go/results.json').read_bytes()))
    go_rows=json.loads((tmp/'go/fixtures.json').read_bytes())['rows']
    assert {v['case']:v for v in raw[0][0]['cases'].values()}==go_rows
    result=dict(metrics=metrics,identity=identity)
    actual=live_replay(tmp,public,images,exe,tmp/'go',raw) if replay else None
    return result,actual


def main():
    if not __debug__:raise ValueError('Use Python without assertion optimization')
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument('--replay',action='store_true',help='Also exercise the two native libraries and the clockless Go pull driver on all recorded conditions')
    p.add_argument('--siblings',type=Path,help='Published docs/performance/zstd package directory')
    p.add_argument('--scratch',type=Path,help='Parent for a fresh temporary directory, executable for --replay')
    args=p.parse_args()
    for name,digest in sums((HERE/'SHA256SUMS').read_bytes()).items():
        checked((HERE/name).read_bytes(),digest)
    parent=args.siblings or next((d for d in (HERE.parent,HERE.parent.parent/'zstd') if (d/CLOCK).is_dir()),None)
    if parent is None:p.error('Supply --siblings /path/to/docs/performance/zstd')
    with tempfile.TemporaryDirectory(dir=args.scratch) as tmp:
        result,replay=evaluate(parent,Path(tmp),args.replay)
    assert result==json.loads((HERE/'summary.json').read_bytes())
    print(json.dumps(dict(status='ok',native_conditions=[8,20],native_visits=[32,80],native_empty_windows=7168,
                          original_go_files=48,go_repetitions=24,go_empty_windows=1536,replay=replay),sort_keys=True))


if __name__=='__main__':main()
