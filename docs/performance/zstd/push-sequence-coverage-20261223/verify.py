"""Verify the published siblings, restore machine identities and replay the declared diagnostics."""
import argparse
import json
from pathlib import Path
import struct
import sys
import tempfile

from assets import BLOCK, CLOCK, LITERAL, Published, SEALS, checked, members, sha
from recompute import counters, plan_capacity, pmu
from replay import native

HERE = Path(__file__).resolve().parent
REPLACED = {'capacity/observer.tar.xz', 'capacity/huffman-object.o.gz', 'history/observer.so.gz',
            'fallthrough/candidate-image.zst', 'fallthrough/runner.so.gz'}


def verify(siblings, tmp, live):
    public = Published(siblings)
    blobs, ledger, trace = public.recover(tmp)
    identity = json.loads((HERE/'identity.json').read_bytes())
    assert identity['public'] == {k:sha(v) for k,v in blobs.items()}
    records = members((HERE/'records.tar.xz').read_bytes())
    listed = {'capacity/archive/bridge.zig', 'capacity/archive/count-only.c'}
    for group, provenance in identity['studies'].items():
        key = group+'/SHA256SUMS'
        listed.add(key)
        manifest = checked(records[key], provenance['manifest_sha256'])
        for line in manifest.decode().splitlines():
            digest, name = line.split(maxsplit=1)
            key = group+'/'+name
            if key not in REPLACED:
                checked(records[key], digest)
                listed.add(key)
    assert set(records) == listed
    payload = members((HERE/'images.tar.xz').read_bytes())
    assert set(payload) == {spec['member'] for spec in identity['images'].values()}
    patch = public.bsdiff()
    for name, node in identity['images'].items():
        data = payload[node['member']]
        if 'basis' in node:
            data = patch(blobs[node['basis']], data, node['bytes'])
        assert len(data) == node['bytes']
        blobs[name] = checked(data, node['sha256'])
    for name, data in blobs.items():
        assert data[:6] == b'\x7fELF\x02\x01' and struct.unpack_from('<HH', data, 16) == (1 if 'huf' in name else 3, 62)
    image_sha = {k:sha(v) for k,v in blobs.items()}
    cap = json.loads(records['capacity/plan.json'])
    history = json.loads(records['history/identity.json'])
    order = json.loads(records['fallthrough/source.json'])
    pmu_plan = json.loads(records['fallthrough/plan.json'])
    archived = json.loads(records['capacity/observations.json'])
    build = json.loads(public.parts(CLOCK,'observations.tar.zst','producer/builds/candidate.json')['producer/builds/candidate.json'])
    assert build['sha256'] == archived['original_elf'] == order['base'] == image_sha['base']
    assert build['zstd_zig_sha256'] == order['original_source'] == history['base_file']
    assert cap['revision'] == order['parent'] and cap['tree'] == order['parent_src']
    assert cap['elf'] == archived['observer_elf'] == image_sha['capacity']
    assert sha(records['capacity/archive/bridge.zig']) == cap['bridge_sha']
    assert history['image'] == image_sha['history']
    assert pmu_plan['roles'] == {k:image_sha['fallthrough' if k=='candidate' else 'base'] for k in ('base','candidate')}
    assert order['candidate'] == image_sha['fallthrough'] and order['patch'] == sha(records['fallthrough/candidate.patch'])
    assert order['huffman'] == history['object'] == build['object_sha256'] == image_sha['history_and_fallthrough_huf']
    assert pmu_plan['driver'] == image_sha['pmu_runner'] and archived['driver'] == image_sha['counter_runner']
    assert trace['sha256'] == image_sha['literal_observer']
    assert all('-mcpu=skylake+pku+sgx' in argv and '-OReleaseFast' in argv for argv in (cap['build'],history['argv'],order['flags']))
    plan = public.json(CLOCK,'plan.json')
    fixture_catalog = public.json(CLOCK,'index.json')['fixtures']
    pairs = public.json(CLOCK,'fixture-pairs.json')
    assert pairs['library_sha256'] == image_sha['upstream'] and pairs['reference'] == '1.6.0'
    assert len(pairs['cases']) == 8 and len(fixture_catalog) == 16
    raw, blocks, coverage = counters(records, plan['rows'], fixture_catalog)
    estimates = plan_capacity(records, ledger, trace['sha256'])
    result = dict(coverage=coverage, plan_storage=estimates, pmu=pmu(records, raw),
                  source=dict(public_comparison=dict(build_revision=build['revision'],tree=build['src_tree'],zig=build['zig']),
                              capacity_and_fallthrough=dict(revision=cap['revision'],tree=cap['tree']),
                              history=dict(tree=history['tree']),literal_storage=dict(revision=trace['base'],tree=trace['base_src'])),
                  x86_64_original_images=image_sha)
    replay = native(public, tmp, blobs, records, raw, blocks) if live else None
    return result, replay


def main():
    if not __debug__:
        raise ValueError('Run Python with assertions enabled')
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--siblings', type=Path, help='Published docs/performance/zstd directory')
    parser.add_argument('--scratch', type=Path, help='Parent filesystem for the private temporary directory')
    parser.add_argument('--records-only', action='store_true', help='Verify all archived observations and images without native execution')
    args = parser.parse_args()
    siblings = args.siblings or next((p for p in (HERE.parent, HERE.parent.parent/'zstd') if (p/CLOCK).is_dir()), None)
    if siblings is None:
        parser.error('Supply --siblings /path/to/docs/performance/zstd')
    for line in (HERE/'SHA256SUMS').read_text().splitlines():
        digest, name = line.split(maxsplit=1)
        checked((HERE/name).read_bytes(), digest)
    with tempfile.TemporaryDirectory(dir=args.scratch) as directory:
        recovered, replay = verify(siblings.resolve(), Path(directory), not args.records_only)
    assert recovered == json.loads((HERE/'summary.json').read_bytes())
    print(json.dumps(dict(status='ok', public_packages=len(SEALS), schedules=recovered['coverage']['schedules'],
                          block_records=recovered['coverage']['block_records'], storage_estimates=3*len(recovered['plan_storage']),
                          visits=recovered['pmu']['visits'], historical_frames=recovered['pmu']['frames'],
                          original_elf_objects=len(recovered['x86_64_original_images']), native=replay), sort_keys=True))


if __name__ == '__main__':
    main()
