"""Encode a sealed clock directory for publication, using only byte-checked sibling objects."""
import argparse
import gzip
import hashlib
import io
import json
from pathlib import Path
import subprocess
import tarfile
import tempfile

RING = 'push-owned-history-screen-20261222'
BUFFER = 'push-buffered-output-study-20261223'
LOOP = 'push-sequence-loop-study-20261223'
ORIGINAL_SUMS = '48f05e052d54c7626e3fc15e6ce8eb615cf30b2690b46aea23dc00163b721b57'


def sha(data):
    return hashlib.sha256(data).hexdigest()


def read(path):
    return json.loads(path.read_bytes())


def archive(path):
    with tarfile.open(path, 'r:xz') as tar:
        return {entry.name:tar.extractfile(entry).read() for entry in tar if entry.isfile()}


def write_tar(path, files):
    with tarfile.open(path, 'w:xz', preset=6) as tar:
        for name, data in sorted(files.items()):
            entry = tarfile.TarInfo(name)
            entry.size = len(data)
            tar.addfile(entry,io.BytesIO(data))


def write_json(path, data):
    path.write_text(json.dumps(data, indent=2) + '\n')


def package(source, siblings, output, work, bsdiff):
    objects = output/'objects'
    objects.mkdir(parents=True,exist_ok=True)
    original = source/'SHA256SUMS'
    assert sha(original.read_bytes()) == ORIGINAL_SUMS
    checks = {p:h for h,p in (line.split('  ',1) for line in original.read_text().splitlines())}
    assert len(checks) == 2475
    files = {n:(source/n).read_bytes() for n in checks}
    assert {n:sha(v) for n,v in files.items()} == checks
    files['SHA256SUMS'] = original.read_bytes()
    frozen = read(source/'frozen/manifest.json')
    dependencies = {}
    def dep(name):
        p=siblings/name
        dependencies[name]=sha(p.read_bytes())
        return p
    def prior(name):
        return archive(dep(RING+'/objects/'+name))
    previous = prior('push-images.tar.xz')
    past_heap = prior('push-memory-images.tar.xz')
    previous_records = prior('push-records.tar.xz')
    slice_wires = archive(dep(BUFFER+'/objects/slice-wires.tar.xz'))
    for n in (BUFFER+'/materialize.py',BUFFER+'/inputs.json',RING+'/materialize.py',RING+'/wire-storage.json',
              RING+'/objects/wires.tar.xz',LOOP+'/storage.json',LOOP+'/objects/images.tar.xz'):
        dep(n)
    published_inputs = read(siblings/BUFFER/'inputs.json')
    loop = read(siblings/LOOP/'storage.json')
    archive_names=('clock-images.tar.xz','audit-images.tar.xz','additional-inputs.tar.xz')
    raw = {}
    for name in archive_names:
        data=archive(source/'frozen'/name)
        assert {n:sha(b) for n,b in data.items()}==frozen[name]['members']
        raw.update(data)
    values={}
    deltas={}
    def node(name,b,**info):
        values[name]={'sha256':sha(b),'bytes':len(b),**info}
    for image, name in [('bin/base.so','cycle/base.so'),('bin/candidate.so','cycle/candidate.so'),
                         ('bin/runner.so','cycle/runner.so'),('lib/libzstd.so.1.6.0','cycle/libzstd.so')]:
        assert sha(raw[image]) == loop['paths'][name]
        node(image,raw[image],kind='loop',path=name)
    bases = {}
    def published(key, archive_name, member, contents):
        bases[key]=contents[member]
        node(key,bases[key],kind='archive',file=RING+'/objects/'+archive_name,member=member)
    published('previous/ring.so','push-images.tar.xz','candidate.so',previous)
    for name in ('heap-base.so','heap-candidate.so','heap-runner.so'):
        published('previous/'+name,'push-memory-images.tar.xz',name,past_heap)
    for target,base in [('bin/ring.so','previous/ring.so'),('heap-base.so','previous/heap-base.so'),
                        ('heap-ring.so','previous/heap-candidate.so'),('heap-candidate.so','heap-ring.so'),
                        ('heap-runner.so','previous/heap-runner.so'),('runner-initial-unresolved.so','bin/runner.so')]:
        old = bases[base] if base in bases else raw[base]
        new = raw[target]
        if old == new:
            node(target,new,kind='same',base=base)
            continue
        (work/'before').write_bytes(old)
        (work/'after').write_bytes(new)
        subprocess.run([bsdiff,str(work/'before'),str(work/'after'),str(work/'change')],check=True)
        delta = (work/'change').read_bytes()
        h = sha(delta)
        deltas[h] = delta
        node(target,new,kind='bsdiff',base=base,delta=h)
    fixtures=read(source/'fixtures.json')['rows']
    for case,fx in fixtures.items():
        shared=published_inputs[case]
        assert fx['wire_sha']==shared['wire_sha'] and fx['raw_sha']==shared['raw_sha']
        wire='wire/'+case+'.zst';data_name=case+'.raw'
        if case+'.on' in slice_wires:
            assert sha(slice_wires[case+'.on'])==fx['wire_sha']
            values[wire]=dict(kind='archive',file=BUFFER+'/objects/slice-wires.tar.xz',member=case+'.on',sha256=fx['wire_sha'],bytes=fx['wire_bytes'])
        else:
            values[wire]=dict(kind='ring-wire',member=case+'.zst',sha256=fx['wire_sha'],bytes=fx['wire_bytes'])
        values[data_name]=dict(kind='decompress',base=wire,sha256=fx['raw_sha'],bytes=fx['size'])
    summaries={'receipt.json':'results.json','per-row.csv':'rows.csv','memory/per-row.csv':'memory.csv',
               'frozen/prepared-source.patch.gz':'prepared-source.patch.gz'}
    crlf_sources=[]
    for name,pubname in summaries.items():
        data=files.pop(name)
        if pubname.endswith('.csv') and b'\r\n' in data:
            assert data.count(b'\r\n')==data.count(b'\r')==data.count(b'\n')
            data=data.replace(b'\r\n',b'\n')
            crlf_sources.append(name)
        (output/pubname).write_bytes(data)
    original_ring='frozen/ring-source.patch.gz'
    shared_ring=RING+'/candidate.patch.gz'
    assert files.pop(original_ring)==dep(shared_ring).read_bytes()
    for n in archive_names: del files['frozen/'+n]
    shared_files={}
    matches={sha(b):name for name,b in sorted(previous_records.items()) if len(b)>0}
    for n,b in list(files.items()):
        if sha(b) in matches:
            shared_files[n]=matches[sha(b)]
            del files[n]
    write_tar(objects/'records.tar.xz',files)
    write_tar(objects/'image-deltas.tar.xz',deltas)
    image_names=list(frozen['clock-images.tar.xz']['members'])+list(frozen['audit-images.tar.xz']['members'])
    inputs=[name for pair in ((k+'.raw','wire/'+k+'.zst') for k in fixtures) for name in pair]
    recipes={}
    for n in archive_names:
        archive_path=source/'frozen'/n
        with tarfile.open(archive_path,'r:xz') as tar:
            recipes[n]=dict(preset=(3 if n=='audit-images.tar.xz' else 1),sha256=sha(archive_path.read_bytes()),
                            members=[{'name':m.name,'mode':m.mode} for m in tar])
    spec=dict(format=1,original_manifest_sha256=ORIGINAL_SUMS,original_manifest_entries=2475,original_files=2476,
              published_dependencies=dependencies,objects=values,images=image_names,inputs=inputs,
              original_archives=recipes,public_files=summaries,public_crlf_sources=crlf_sources,ring_record_files=shared_files,
              published_files={original_ring:shared_ring},
              local_archives={n:sha((objects/n).read_bytes()) for n in ('records.tar.xz','image-deltas.tar.xz')})
    write_json(output/'storage.json',spec)


if __name__=='__main__':
    p=argparse.ArgumentParser()
    for n in ('source','siblings','output','scratch'):p.add_argument('--'+n,type=Path,required=True)
    p.add_argument('--bsdiff',default='bsdiff')
    a=p.parse_args()
    with tempfile.TemporaryDirectory(dir=a.scratch) as temp:
        package(a.source,a.siblings,a.output,Path(temp),a.bsdiff)
