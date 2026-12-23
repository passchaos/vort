"""Recover exact shared public objects and ledger bytes without a compiler or Git."""
import gzip
import hashlib
import io
import json
from pathlib import Path
import runpy
import subprocess
import tarfile

RING = 'push-owned-history-screen-20261222'
LOOP = 'push-sequence-loop-study-20261223'
BLOCK = 'push-block-loop-clock-20261223'
CLOCK = 'block-local-checksum-clock-20261223'
LITERAL = 'push-buffered-output-study-20261223'

SEALS = {
    RING: '08cc72b09a63cbf10d2632dc2f24a31a78f529cfc221b5f05e117f40770189ca',
    LOOP: '6aca28083e0334543367cc00ad1e0aab39fa29e89aa280eed8d6800c4f7f7053',
    BLOCK: '86e87fc94e26441d9ab6c9f7a59988c5c3e301da98d3805943d935db95a71a04',
    CLOCK: '4485cbd422ca5156e8b0e832fb6f8fa2c1bdb726cb949d14c3d897e2b6660952',
    LITERAL: 'a1ad9f29ea65d2424c591c10a0b373509eeade09901d73ed6922110fe9f9525c',
}


def sha(blob):
    return hashlib.sha256(blob).hexdigest()


def checked(blob, digest):
    assert sha(blob) == digest, digest
    return blob


def members(blob, wanted=None):
    if blob[:4] == bytes.fromhex('28b52ffd'):
        blob = subprocess.check_output(['zstd', '-qdc'], input=blob)
    items = {}
    with tarfile.open(fileobj=io.BytesIO(blob), mode='r|*') as archive:
        for m in archive:
            if wanted is None or m.name in wanted:
                assert m.isreg() and m.name not in items, m.name
                items[m.name] = archive.extractfile(m).read()
    if wanted is not None:
        assert set(items) == set(wanted)
    return items


def zstd_delta(old, delta, tmp):
    basis = tmp/'basis'
    basis.write_bytes(old)
    return subprocess.check_output(['zstd', '-qdc', '--long=26', '--patch-from='+str(basis)], input=delta)


class Published:
    def __init__(self, root):
        self.root = root
        self.manifests = {}
        for name, seal in SEALS.items():
            data = checked((root/name/'SHA256SUMS').read_bytes(), seal)
            self.manifests[name] = {n:h for h,n in (line.split(maxsplit=1) for line in data.decode().splitlines())}

    def read(self, name, file):
        return checked((self.root/name/file).read_bytes(), self.manifests[name][file])

    def parts(self, name, file, *wanted):
        return members(self.read(name, file), wanted)

    def json(self, name, file):
        return json.loads(self.read(name, file))

    def bsdiff(self):
        self.read(LITERAL, 'materialize.py')
        return runpy.run_path(str(self.root/LITERAL/'materialize.py'))['patch']

    def recover(self, tmp):
        ring = self.parts(RING, 'objects/push-images.tar.xz', 'base.so', 'libzstd.so.1.6.0')
        layout = self.json(LOOP, 'storage.json')
        so_id, obj_id = [layout['paths']['loop/'+key] for key in ('base.so', 'base-huffman.o')]
        so, obj = [layout['objects'][h] for h in (so_id, obj_id)]
        assert so['kind'] == 'delta' and obj['kind'] == 'literal'
        pieces = self.parts(LOOP, 'objects/images.tar.xz', so['payload'], obj['payload'])
        elf = checked(zstd_delta(checked(ring['base.so'], so['base']), checked(pieces[so['payload']], so['payload']), tmp), so_id)
        capacity_huf = checked(pieces[obj['payload']], obj_id)
        huf = capacity_huf
        for pkg in (BLOCK, CLOCK):
            idx = self.json(pkg, 'index.json')['images']
            lib, h = [idx[n] for n in ('candidate.so', 'candidate-huffman.o')]
            field = 'base_sha256' if pkg == BLOCK else 'prior_sha256'
            delta = self.parts(pkg, 'observations.tar.zst', lib['member'], h['member'])
            elf = checked(zstd_delta(checked(elf, lib[field]), delta[lib['member']], tmp), lib['sha256'])
            huf = checked(zstd_delta(checked(huf, h[field]), delta[h['member']], tmp), h['sha256'])
        rec = self.parts(LITERAL, 'objects/literal-records.tar.xz', 'block-ledger.json.gz', 'trace-build.json', 'images.json')
        idx = self.json(LITERAL, 'image-storage.json')
        spec = idx['nodes']['lit-base.so']
        trace_delta = 'trace.so.delta'
        enc = self.parts(LITERAL, 'objects/images.tar.xz', spec['member'], 'literal/'+trace_delta)
        base = checked(self.bsdiff()(ring['base.so'], enc[spec['member']], spec['bytes']), spec['sha256'])
        trace = json.loads(rec['trace-build.json'])
        trace_elf = checked(zstd_delta(base, checked(enc['literal/'+trace_delta], idx['literal_members'][trace_delta]), tmp), trace['sha256'])
        assert json.loads(rec['images.json'])['sha256']['trace.so'] == sha(trace_elf)
        ids = self.json(CLOCK, 'identity.json')
        assert sha(elf) == ids['candidate_sha256'] and sha(huf) == ids['candidate_object_sha256']
        return {
            'base': elf, 'capacity_huf': capacity_huf, 'history_and_fallthrough_huf': huf,
            'upstream': ring['libzstd.so.1.6.0'], 'literal_observer': trace_elf,
        }, json.loads(gzip.decompress(rec['block-ledger.json.gz'])), trace
