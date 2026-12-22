"""Restore archive bytes and verify model predictions, contracts and all clock attempts offline."""
import argparse
import gzip
import importlib.util
import json
import os
from pathlib import Path
import shutil
import struct
import subprocess
import sys
import tarfile
import tempfile
import zlib

from shared import dependencies, restore_inputs, sha
from proof import source_proof
from decision import result as decision

HERE = Path(__file__).resolve().parent
SOURCE = "f48ce57ea4dc59a4d22bde23fb50b1183c8e4dc8"
PATCH = "513226c086f8eeebcfe90b098d1d73a3a5bbb448a413cda796700fa773e04027"


def load(path):
    return json.loads(path.read_bytes())


def relative(name):
    path = Path(name)
    if path.is_absolute() or ".." in path.parts:
        raise ValueError(name)
    return path


def gzip_bytes(raw, spec):
    z = zlib.compressobj(spec['level'], zlib.DEFLATED, -15)
    footer = struct.pack('<II', zlib.crc32(raw), len(raw) % (2**32))
    if 'trailer' in spec:
        assert footer == bytes.fromhex(spec['trailer'])
    return bytes.fromhex(spec['header']) + z.compress(raw) + z.flush() + footer


def prefix_retries(path, names):
    with tarfile.open(path, 'r|xz') as tar:
        for member in tar:
            if member.name == 'index.json':
                catalog = json.load(tar.extractfile(member))
                break
        else:
            raise ValueError("Prefix index absent")
    sources = {}
    for name in names:
        r = catalog['files'][name]
        assert r['form'] == 'gzip'
        obj = catalog['objects'][r['body']]
        assert obj['kind'] == 'literal'
        sources.setdefault(obj['payload'], []).append((name, r))
    recovered = {}
    with tarfile.open(path, 'r|xz') as tar:
        for member in tar:
            if member.name not in sources:
                continue
            raw = tar.extractfile(member).read()
            for name, desc in sources[member.name]:
                assert sha(raw) == desc['body']
                body = gzip_bytes(raw, desc)
                assert sha(body) == desc['sha256']
                recovered[name] = body
    assert recovered.keys() == set(names)
    return recovered


def unpack_payload(directory):
    path = directory/'pack.tar'
    subprocess.run(['zstd','-q','-d','--long=26',str(HERE/'observations.tar.zst'),'-o',str(path)],check=True)
    with tarfile.open(path) as tar:
        for member in tar:
            dest=directory/relative(member.name)
            if member.isdir():
                dest.mkdir(exist_ok=True,parents=True)
            else:
                assert member.isfile()
                dest.parent.mkdir(exist_ok=True,parents=True)
                with tar.extractfile(member) as src, dest.open('xb') as out:
                    shutil.copyfileobj(src,out)
    path.unlink()


def restore(tmp, archives, repo, tools):
    store = tmp/'store'; store.mkdir()
    unpack_payload(store)
    idx = load(store/'index.json')
    assert idx['schema']==1 and idx['source']==SOURCE
    bodies = tmp/'bodies'; bodies.mkdir()
    shared = {k for k,v in idx['objects'].items() if v['kind']=='shared'}
    locations = restore_inputs(archives, shared, bodies)
    assert locations == {k:idx['objects'][k]['path'] for k in shared}
    def materialize(key):
        obj = idx['objects'][key]; dest = bodies/key
        if dest.exists():
            return dest
        encoded = store/relative(obj['path'])
        if obj['kind']=='delta':
            assert sha(encoded.read_bytes()) == obj['delta_sha256']
            anchor = materialize(obj['base'])
            subprocess.run(['zstd','-q','-d','--long=26','--patch-from='+str(anchor),str(encoded),'-o',str(dest)],check=True)
        else:
            assert obj['kind']=='literal'
            os.link(encoded,dest)
        return dest
    for key,obj in idx['objects'].items():
        f=materialize(key)
        assert f.stat().st_size==obj['bytes'] and sha(f.read_bytes())==key
    retries=prefix_retries(archives['prefix'],[r['path'] for r in idx['files'].values() if r['form']=='prefix-file'])
    evidence=tmp/'evidence';evidence.mkdir()
    optional={}
    for name,r in idx['files'].items():
        form=r['form']; dest=evidence/relative(name);dest.parent.mkdir(parents=True,exist_ok=True)
        if form=='optional-tool':
            optional[name]=r['sha256']
            if tools is None:continue
            shutil.copyfile(tools/dest.name,dest)
        elif form=='source':
            if repo is None:
                optional[name]=r['sha256'];continue
            top=subprocess.check_output(['git','-C',str(repo),'rev-parse','--show-toplevel'],text=True).strip()
            raw=subprocess.check_output(['git','-C',top,'archive','--prefix=source/',SOURCE,'src','tools/wasi_test_gate.js'])
            with dest.open('xb') as f:
                subprocess.run(['gzip','-1','-n','-c'],input=raw,stdout=f,check=True)
        elif form=='prefix-file':
            dest.write_bytes(retries[r['path']])
        elif form=='original':
            # Separate inodes allow the original replay scripts to rewrite a
            # derived file without altering any hash-identical observation.
            shutil.copyfile(bodies/r['object'],dest)
        elif form=='gzip':
            dest.write_bytes(gzip_bytes((bodies/r['object']).read_bytes(),r))
        else:
            assert form=='shared-tar-gzip'
            pieces=[]
            for head,h in r['parts']:
                pieces.extend([bytes.fromhex(head),(bodies/h).read_bytes()])
            pieces.append(bytes.fromhex(r['tail']))
            raw=b''.join(pieces)
            assert sha(raw)==r['tar_sha']
            dest.write_bytes(gzip_bytes(raw,r))
        assert dest.stat().st_size==r['bytes'] and sha(dest.read_bytes())==r['sha256'],name
    for folder in idx['directories']:
        sub=evidence/relative(folder)
        manifest=sub/'SHA256SUMS'
        if manifest.exists():
            for line in manifest.read_text().splitlines():
                expected,name=line.split(maxsplit=1); key=str(Path(folder)/relative(name.lstrip('*')))
                if key in optional and not (evidence/key).exists():assert expected==optional[key]
                else:assert sha((evidence/key).read_bytes())==expected,key
    assert len(optional)==(3 if repo is None else 2)
    return evidence,bodies


def verify_cross(cross, have_tools, have_source):
    if have_tools and have_source:
        subprocess.run([sys.executable,'-B',str(cross/'verify.py')],check=True,cwd=cross)
        return
    # Preserve the producer's precise source, structure, image, log and
    # operation checks. Only tool-file replay moves to an explicit option.
    spec=importlib.util.spec_from_file_location('fse_cross_offline',cross/'verify.py')
    module=importlib.util.module_from_spec(spec);spec.loader.exec_module(module)
    def check_tool_identities():
        t=load(cross/'toolchain.json');r=t['runner_archive_members']
        for path,digest in [('bin/node',t['node']['sha256']),('bin/qemu-aarch64-static',t['qemu']['sha256'])]:
            assert r[path]['sha256']==digest
        assert t['zig']['version']=='0.16.0' and sha((cross/'tools/wasi_test_gate.js').read_bytes())==t['wasi_driver_sha256']
        sums={n:h for h,n in (l.split(maxsplit=1) for l in (cross/'SHA256SUMS').read_text().splitlines())}
        assert sums['tools/zig-x86_64-linux-0.16.0.tar.xz']==t['zig']['distribution_archive_sha256']
    if not have_tools:module.tools=check_tool_identities
    if not have_source:module.source=lambda:source_proof(HERE/'source-proof.tar.xz',cross)
    results=module.main()
    assert len(results)==6 and len(set(results.values()))==6
    print("Verified six actual cross-target images, archive receipts and linked objects. Optional tool archives checked by recorded identity.")


def run_python(path,*args):
    subprocess.run([sys.executable,'-B',str(path),*map(str,args)],cwd=path.parent,check=True)


def verify_main(tmp, archives, repo, tools=None):
    evidence,bodies=restore(tmp,archives,repo,tools)
    clock=evidence/'zstd-stream-fse-clock-20261222'
    shape=evidence/'zstd-stream-fse-shape-20261222'
    model=evidence/'zstd-stream-fse-model-20261222'
    cross=evidence/'zstd-stream-fse-cross-20261222'
    inputs=load(clock/'inputs.json')
    assert sha((shape/'candidate.patch').read_bytes())==PATCH==sha((clock/'candidate.patch').read_bytes())
    assert gzip.decompress((HERE/'candidate.patch.gz').read_bytes())==(shape/'candidate.patch').read_bytes()
    assert sha((model/'geometry.json').read_bytes())==load(clock/'registration.json')['model_json_sha256']
    assert load(model/'geometry.json')==load(shape/'model-inputs.json')['geometry']
    fixtures=tmp/'wires';fixtures.mkdir()
    for case in inputs['cases'].values():
        f=case['fixture']
        for label in ('input','encoded'):
            ident=f[label+'_sha256']
            dest=fixtures/Path(f['input_path' if label=='input' else 'encoded_input_path']).name
            if not dest.exists():os.link(bodies/ident,dest)
            assert sha(dest.read_bytes())==ident
    assert len(inputs['cases'])==78
    ref=next(iter(inputs['reference']['file_sha256'].values()))
    run_python(model/'model.py','--inputs',clock/'inputs.json','--lib',bodies/ref,'--fixtures',fixtures,'--check')
    run_python(shape/'verify.py')
    verify_cross(cross,tools is not None,repo is not None)
    phases=load(clock/'completed-phases.json')
    run_python(clock/'analyze.py',*phases['phases'])
    assert sha((clock/'summary.json').read_bytes())==phases['summary_sha256']
    assert sha((clock/'per-row.csv').read_bytes())==phases['per_row_sha256']
    assert (HERE/'rows.csv').read_bytes()==(clock/'per-row.csv').read_bytes()
    summary=load(clock/'summary.json')
    assert summary['sampled']==summary['planned']==320 and not summary['incomplete']
    assert set(summary['counts'])==set(phases['phases'])
    print("Recomputed 78 wires, 251 modeled blocks, all native contracts and 320/320 primary clock slots.")
    return evidence


def verify_confirmation(tmp, main_evidence):
    folder = tmp / 'long-batches'
    folder.mkdir()
    archive = folder/'bundle.tar'
    subprocess.run(['zstd','-q','-d',str(HERE/'confirmation.tar.zst'),'-o',str(archive)],check=True)
    with tarfile.open(archive) as source:
        for m in source:
            dest=folder/relative(m.name)
            if m.isdir():
                dest.mkdir(parents=True,exist_ok=True)
            else:
                assert m.isfile()
                dest.parent.mkdir(parents=True,exist_ok=True)
                with source.extractfile(m) as infile,dest.open('xb') as outfile:
                    shutil.copyfileobj(infile,outfile)
    archive.unlink()
    for line in (folder/'MANIFEST.sha256').read_text().splitlines():
        h,name=line.split(maxsplit=1)
        assert sha((folder/relative(name)).read_bytes())==h
    original=main_evidence/'zstd-stream-fse-clock-20261222'
    phase=folder/'primary'
    reg=load(phase/'registration.json')
    assert reg['selection_receipts'][original.name]==load(original/'completed-phases.json')
    assert set(reg['groups']['below-floor'])==set(load(original/'summary.json')['below_floor'])
    assert len(reg['groups']['fixed-anchors'])==8
    assert (phase/'candidate.patch').read_bytes()==(original/'candidate.patch').read_bytes()
    end=load(phase/'completed-phases.json')
    run_python(phase/'analyze.py',*end['phases'])
    for name,key in [('summary.json','summary_sha256'),('per-row.csv','per_row_sha256')]:
        assert sha((phase/name).read_bytes())==end[key]
    assert (HERE/'confirmation-rows.csv').read_bytes()==(phase/'per-row.csv').read_bytes()
    result=load(phase/'summary.json')
    assert result['sampled']==result['planned']==60 and not result['incomplete']
    assert set(result['below_floor'])=={'dickens.1048576.L19.cap65536-staging'}
    assert decision(original,phase)==load(HERE/'decision.json')
    assert not load(HERE/'decision.json')['meets_primary_and_confirmation_release_conditions']
    print('Verified 299 independent long-batch attempts, 60/60 accepted slots and one confirmed below-floor row.')


def main():
    if not __debug__:raise SystemExit("Run with Python assertions enabled.")
    cli=argparse.ArgumentParser(description=__doc__)
    cli.add_argument('--dependencies',type=Path,default=HERE.parent,help='Directory containing the sibling admission and prefix packages')
    cli.add_argument('--repo',type=Path,help='Optional Git repository to reconstruct the full source archive as well as the checked patch inputs')
    cli.add_argument('--tools',type=Path,help='Optional folder containing the two frozen QEMU/Node runtime and Zig distribution archives')
    cli.add_argument('--extract-to',type=Path,help='Retain the fully reconstructed evidence in a new directory')
    args=cli.parse_args()
    archives=dependencies(args.dependencies.resolve())
    def check(dest):
        tree=verify_main(dest,archives,args.repo.resolve() if args.repo else None,args.tools)
        verify_confirmation(dest,tree)
    if args.extract_to:
        dest=args.extract_to.resolve();dest.mkdir(parents=True,exist_ok=False)
        check(dest)
    else:
        with tempfile.TemporaryDirectory(dir=os.environ.get("TMPDIR"),prefix="vort-fse-offline-") as tmp:
            check(Path(tmp))


if __name__=='__main__':
    main()
