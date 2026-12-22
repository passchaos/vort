"""Build the archive from the frozen producer, genuine wires and independent sequence traces."""
import argparse
import gzip
import json
from pathlib import Path
import shutil
import subprocess
import tarfile
import tempfile

from exposure_replay import check, digest, external_triples, own_trace_recipe, project

HERE = Path(__file__).resolve().parent
SOURCE_SUMS = 'b82a62eefddb6ef6c0cd08ff1f62178449f3e3a285517fe2d5bcae72750f6e56'
ANCHOR = '95cc7c541c28261b610583efd1b181f5b28e09fac554c7ec6d49fb3613f7d582'


def trace_for(label, source):
    if label in ('dickens.1048576.L19', 'dickens.full.L19'):
        return source.parent / 'zstd-stream-continuation-cost-20261222' / ('geometry-'+label.split('.')[1]+'.trace.gz')
    if label in ('dickens.65536.L3', 'mozilla.1048576.L3', 'mozilla.1048576.L19'):
        return source.parent / 'zstd-source-sequence-output-diagnosis-20261222' / ('source-'+label+'.stderr.gz')
    return source / ('trace-'+label+'.gz')


def build(source, anchor, preimages):
    manifest = source / 'SHA256SUMS'
    check(digest(manifest.read_bytes()) == SOURCE_SUMS, 'Wrong producer')
    check(digest(anchor.read_bytes()) == ANCHOR, 'Wrong primary baseline')
    plan = json.loads((source / 'plan.json').read_bytes())
    counts = json.loads((source / 'exposure.json').read_bytes())
    ids = json.loads((source / 'sources.json').read_bytes())
    with tempfile.TemporaryDirectory() as directory:
        tmp = Path(directory)
        payload = tmp / 'payload'
        saved, support = payload / 'producer', payload / 'support'
        saved.mkdir(parents=True)
        (support / 'sections').mkdir(parents=True)
        for line in manifest.read_text().splitlines():
            sha, name = line.split(maxsplit=1)
            original = source / name
            check(digest(original.read_bytes()) == sha, name)
            if name in ('baseline-probe.gz', 'probe.gz') or name.startswith('trace-') and name.endswith('.gz'):
                continue
            dest = saved / name
            dest.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(original, dest)
        shutil.copyfile(manifest, saved/'SHA256SUMS')
        for name in [*ids['files'], 'src/zstd/sequence/predefined.zig']:
            dest = support / name
            dest.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(preimages/name, dest)
            if name in ids['files']:
                check(digest(dest.read_bytes()) == ids['files'][name][0], name)
        shutil.copyfile(source.parent/'zstd-stream-fse-model-20261222/model.py', support/'model.py')
        base = anchor
        images = {}
        for role, filename in [('base', 'baseline-probe.gz'), ('candidate', 'probe.gz')]:
            blob = (source / filename).read_bytes()
            raw = gzip.decompress(blob)
            check(digest(raw) == plan['roles'][role]['sha256'], role)
            encoded = subprocess.check_output(['gzip', '-n', '-6', '-c'], input=raw)
            check(blob == encoded, 'Expected reproducible gzip -n -6')
            target = tmp / (role+'.elf')
            target.write_bytes(raw)
            delta = support / (role+'.delta.zst')
            subprocess.run(['zstd','-q','--single-thread','--long=25','-12','--patch-from='+str(base),
                            str(target),'-o',str(delta)],check=True)
            images[role] = {'bytes':len(raw),'delta_sha256':digest(delta.read_bytes()),'anchor_sha256':digest(base.read_bytes())}
            base = target
        rows = {}
        for label, row in plan['rows'].items():
            wire = Path(row['wire']).read_bytes()
            check(len(wire) == row['wire_bytes'] and digest(wire) == row['wire_sha256'], label)
            mapping, sections = project(wire)
            (support/'sections'/label).write_bytes(sections)
            trace = trace_for(label, source)
            record = {'wire_sections': mapping, 'wire_sha256': row['wire_sha256'], 'wire_bytes': len(wire),
                      'trace_location': str(trace.relative_to(source.parent)), 'trace_sha256': digest(trace.read_bytes()),
                      'observed_triples_sha256': external_triples(trace, counts[label].get('total',0))}
            if trace.parent == source:
                record.update(trace_headers=own_trace_recipe(trace), trace_gzip_header=trace.read_bytes()[:10].hex())
            rows[label] = record
        (support/'mapping.json').write_text(json.dumps({'rows': rows, 'images': images}, indent=2)+'\n')
        archive = tmp / 'observations.tar'
        with tarfile.open(archive,'w',format=tarfile.USTAR_FORMAT) as ar:
            for path in sorted(payload.rglob('*')):
                if not path.is_file():
                    continue
                item = tarfile.TarInfo(path.relative_to(payload).as_posix())
                item.size = path.stat().st_size
                with path.open('rb') as src:
                    ar.addfile(item,src)
        subprocess.run(['zstd','-q','--single-thread','--long=25','-12',str(archive),'-o',str(HERE/'observations.tar.zst')],check=True)
        print('Uncompressed archive bytes:',archive.stat().st_size)


if __name__=='__main__':
    cli=argparse.ArgumentParser(description=__doc__)
    for key in ('producer','anchor','source'):
        cli.add_argument('--'+key,type=Path,required=True)
    options=cli.parse_args()
    build(options.producer.resolve(),options.anchor.resolve(),options.source.resolve())
