"""Recover the exact d282 push runtime and checked/unchecked upstream Silesia pairs."""
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import types

BLOCK = 'push-block-loop-clock-20261223'
BUFFER = 'push-buffered-output-study-20261223'
RING = 'push-owned-history-screen-20261222'
SEALS = {
    BLOCK: '86e87fc94e26441d9ab6c9f7a59988c5c3e301da98d3805943d935db95a71a04',
    BUFFER: 'a1ad9f29ea65d2424c591c10a0b373509eeade09901d73ed6922110fe9f9525c',
}
BASE_COMMIT = 'd282c8fdd6fc8934c3e1a92be35df90a221726d7'
BASE_TREE = '7013c1f4294f6bea1f8d08a791b01a9d19b0a758'
BASE_IMAGE = '8f05c9c46fcd99a57b8be076fbb81eb32ac4a9977fd52a08d833a3857b618503'
BASE_OBJECT = '6467267402640e1055b3db1589f8717d7f589fc2e05bfd495659add8061d3e69'


def require(ok, message):
    if not ok:
        raise ValueError(str(message))


def sha(path):
    digest = hashlib.sha256()
    with Path(path).open('rb') as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b''):
            digest.update(chunk)
    return digest.hexdigest()


def read(path):
    return json.loads(path.read_bytes())


def find_siblings(here, specified):
    candidates = ([Path(specified).resolve()] if specified else
                  [here.parent, here.parents[1] / 'zstd', here.parents[2] / 'zstd', Path.cwd() / 'docs/performance/zstd'])
    for root in candidates:
        if root.name in (*SEALS, RING):
            root = root.parent
        if all((root / name / 'SHA256SUMS').is_file() for name in SEALS):
            return root
    raise FileNotFoundError('Supply --siblings pointing to the published docs/performance/zstd studies')


def check_study(root, name, required):
    folder = root / name
    manifest = folder / 'SHA256SUMS'
    require(sha(manifest) == SEALS[name], f'Incorrect study seal: {name}')
    members = {n: h for h, n in (line.split(maxsplit=1) for line in manifest.read_text().splitlines())}
    for n in required:
        require(sha(folder / n) == members[n], f'Incorrect shared object: {name}/{n}')
    return folder


def old_helpers(prior):
    path = prior / 'dependencies.py'
    module = types.ModuleType('block_loop_decoder_evidence')
    module.__file__ = str(path)
    exec(compile(path.read_bytes(), str(path), 'exec'), module.__dict__)
    return module


def baseline(root, scratch):
    """Use sealed published materializers. Neither path executes a benchmark or a compiler."""
    prior = check_study(root, BLOCK, ('index.json', 'observations.tar.zst', 'identity.json', 'dependencies.py', 'package.py'))
    buffered = check_study(root, BUFFER, ('inputs.json', 'dependency.json', 'objects/slice-wires.tar.xz', 'materialize.py'))
    dep = old_helpers(prior)
    dest = scratch / 'block-loop'
    subprocess.run([sys.executable, '-B', prior / 'package.py', 'verify', prior, '--primary', root / RING,
                    '--extract-to', dest], check=True, stdout=subprocess.DEVNULL)
    images = dest / 'assets/images'
    dep.exact(images / 'candidate.so', BASE_IMAGE)
    dep.exact(images / 'candidate-huffman.o', BASE_OBJECT)
    ids = read(dest / 'producer/identity.json')
    require(ids['candidate'] == BASE_COMMIT and ids['target_src_tree'] == BASE_TREE and
            ids['candidate_sha256'] == BASE_IMAGE and ids['candidate_object_sha256'] == BASE_OBJECT, 'Baseline runtime')
    # The block-loop materialization already includes each checked wire and
    # full plaintext. The older study recorded the exact unchecked sibling,
    # its generator, and the removed trailer for each of the eight cases.
    pairs = read(buffered / 'inputs.json')
    frames = scratch / 'buffered-inputs'
    frames.mkdir()
    subprocess.run([sys.executable,'-B',buffered / 'materialize.py','--group','inputs','--output',frames,
                    '--ring-package',root / RING],check=True,stdout=subprocess.DEVNULL)
    require(len(pairs) == 8, 'Published input count')
    for key, record in pairs.items():
        on, off, plain = (frames / f'{key}.{suffix}' for suffix in ('on', 'off', 'raw'))
        dep.exact(plain, record['raw_sha'])
        dep.exact(on, record['wire_sha'])
        dep.exact(off, record['unchecked_sha'])
        dep.exact(dest / 'assets/inputs/wire' / (key + '.zst'), record['wire_sha'])
        dep.exact(dest / 'assets/inputs' / (key + '.raw'), record['raw_sha'])
        body = on.read_bytes()
        require(len(body) == record['wire_bytes'] and plain.stat().st_size == record['size'] and
                body[4] & 4 and body[-4:].hex() == record['checked_footer'] and
                body[:4] + bytes([body[4] ^ 4]) + body[5:-4] == off.read_bytes(), key)
    raw_proof = scratch / 'previous-source.tar'
    dep.expand(dest / 'producer/source-proof.tar.zst', raw_proof)
    dep.untar(raw_proof, scratch / 'source-proof', keep={'candidate/src.ls-tree'})
    index = (scratch / 'source-proof/candidate/src.ls-tree').read_bytes()
    rows = []
    for line in filter(None, index.split(b'\0')):
        attrs, name = line.split(b'\t', 1)
        require(name.startswith(b'src/'), 'Baseline source index')
        rows.append(attrs + b'\t' + name[4:] + b'\0')
    old_leaf_index = scratch / 'source/base.src.ls-tree'
    old_leaf_index.parent.mkdir()
    old_leaf_index.write_bytes(b''.join(rows))
    require(dep.tree_id(dep.entries(old_leaf_index.read_bytes())) == BASE_TREE, 'Baseline source tree')
    return dep, images, pairs, frames, raw_proof


def link_file(source, dest):
    dest.parent.mkdir(parents=True, exist_ok=True)
    try:
        os.link(source, dest)
    except OSError:
        shutil.copyfile(source, dest)


def fixture_pairs(evidence, pairs, frames, target=None, live=False):
    registry = read(evidence / 'fixtures.json')
    all_names = {status + '-' + name for name in pairs for status in ('on','off')}
    require(set(registry['rows']) == all_names, 'The 16 registered on/off fixtures differ')
    catalog = {}
    binder = read(evidence / 'fixture-pairs.json')
    bindings = {r['pair']: r for r in binder['cases']}
    require(len(bindings) == len(binder['cases']) == len(pairs) and binder['library_sha256'] == registry['library_sha'],
            'Reference pair receipts')
    for label, row in sorted(registry['rows'].items()):
        flag, key = label.split('-', 1)
        record = pairs[key]
        checked = flag == 'on'
        h = record['wire_sha'] if checked else record['unchecked_sha']
        length = record['wire_bytes'] - (0 if checked else 4)
        require(row['raw_sha'] == record['raw_sha'] and row['size'] == record['size'] and
                row['wire_sha'] == h and row['wire_bytes'] == length, label)
        payload = (frames / (key+'.on')).read_bytes()[5:-4]
        ph = hashlib.sha256(payload).hexdigest()
        require(row['checksum'] is checked and row['pair'] == key and row['flag'] == flag and
                row['checked_wire_sha256'] == record['wire_sha'] and row['unchecked_wire_sha256'] == record['unchecked_sha']
                and row['footer_hex'] == record['checked_footer'] and row['payload_sha256'] == ph, label+' pair witness')
        observed = bindings[key]
        require((observed['on'],observed['off'],observed['plaintext'],observed['same_payload'],observed['footer'],
                 observed['upstream_full_byte_matches']) == (record['wire_sha'],record['unchecked_sha'],
                 record['raw_sha'],ph,record['checked_footer'],2), key)
        if live:
            paths = evidence / 'private/inputs'
            require(sha(paths / 'wire' / (label + '.zst')) == h and sha(paths / (label + '.raw')) == record['raw_sha'], label)
        if target is not None:
            link_file(frames / (key + '.' + flag), target / 'wire' / (label + '.zst'))
            link_file(frames / (key + '.raw'), target / (label + '.raw'))
        catalog[label] = {
            'wire_member': key + '.' + flag, 'wire_sha256': h, 'wire_bytes': length,
            'plain_member': key + '.raw', 'plain_sha256': record['raw_sha'], 'plain_bytes': record['size'],
        }
    return catalog
