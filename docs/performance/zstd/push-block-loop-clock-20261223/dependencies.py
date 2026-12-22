"""Restore the already published push inputs, baseline library and source identities."""
import hashlib
import json
from pathlib import Path, PurePosixPath
import shutil
import subprocess
import tarfile

PRIOR_SEAL = '08cc72b09a63cbf10d2632dc2f24a31a78f529cfc221b5f05e117f40770189ca'
PRIOR_NAME = 'push-owned-history-screen-20261222'
PRIOR_SOURCE = '241bd493b54fc6569820b19b596417d0230bb8d0'


def expect(condition, detail):
    if not condition:
        raise ValueError(str(detail))


def sha(path):
    value = hashlib.sha256()
    with Path(path).open('rb') as data:
        for block in iter(lambda: data.read(1024*1024), b''):
            value.update(block)
    return value.hexdigest()


def digest(data):
    return hashlib.sha256(data).hexdigest()


def load(path):
    return json.loads(Path(path).read_bytes())


def relative(name):
    clean = PurePosixPath(name)
    expect(clean.parts and not clean.is_absolute() and '..' not in clean.parts and
           str(clean) == name and '\\' not in name and '\0' not in name, f'Invalid member {name!r}')
    return Path(*clean.parts)


def exact(path, expected):
    expect(path.is_file() and sha(path) == expected, f'Changed or absent asset: {path}')
    return path


def original(folder):
    folder = Path(folder).resolve()
    if not (folder / 'wire-storage.json').exists():
        folder = folder / PRIOR_NAME
    seals = exact(folder / 'SHA256SUMS', PRIOR_SEAL)
    sums = {name: value for value, name in (line.split(maxsplit=1) for line in seals.read_text().splitlines())}
    for name in ('wire-storage.json','objects/wires.tar.xz','objects/push-images.tar.xz','objects/source.tar.xz'):
        exact(folder / name, sums[name])
    return folder


def untar(archive, directory, keep=None, indexed=None):
    """Extract only regular files into a fresh private directory."""
    directory.mkdir(parents=True, exist_ok=True)
    with tarfile.open(archive, 'r|*') as stream:
        for member in stream:
            name = relative(member.name)
            expect(member.type in (tarfile.REGTYPE,tarfile.AREGTYPE) and not member.sparse and not member.pax_headers, member.name)
            if indexed is not None:
                expect(member.name in indexed and member.size == indexed[member.name]['bytes'] and
                       member.offset_data == member.offset + 512, member.name)
            if keep is not None and member.name not in keep:
                continue
            target = directory / name
            target.parent.mkdir(parents=True, exist_ok=True)
            with stream.extractfile(member) as source, target.open('xb') as output:
                shutil.copyfileobj(source, output)


def expand(source, target, base=None, expected_bytes=None):
    options = ['--long=26','--patch-from='+str(base)] if base else []
    with subprocess.Popen(['zstd','-dq','-c',*options,str(source)], stdout=subprocess.PIPE) as child:
        try:
            with target.open('xb') as output:
                total = 0
                for block in iter(lambda:child.stdout.read(1024*1024), b''):
                    total += len(block)
                    expect(total <= (expected_bytes if expected_bytes is not None else 128*1024**2), 'Expansion budget')
                    output.write(block)
            expect(child.wait() == 0 and (expected_bytes is None or total == expected_bytes), 'Expanded size')
        except BaseException:
            child.kill()
            raise


def previous_assets(primary, cache):
    """Materialize verified members directly, without regenerating the large tar of originals."""
    folder = original(primary)
    batches = load(folder/'wire-storage.json')
    images = cache/'images'
    untar(folder/'objects/push-images.tar.xz', images)
    untar(folder/'objects/source.tar.xz', cache/'source')
    wire = cache/'wire'
    untar(folder/'objects/wires.tar.xz', wire)
    plain = cache/'raw'
    plain.mkdir()
    for corpus in ('dickens','ooffice'):
        filename = corpus+'-full.zst'
        expect(sha(wire/filename) == batches['original_members']['wire/'+filename], corpus)
        expand(wire/filename, plain/corpus)
        exact(plain/corpus, batches['original_members']['raw/'+corpus])
    for filename, recipe in batches['deltas'].items():
        expand(wire/recipe['delta'], wire/filename, wire/recipe['against'])
    for name, expected in batches['original_members'].items():
        exact(cache / relative(name), expected)
    return {sha(p): p for p in images.iterdir()}


def original_pair(fixture, cache):
    name = fixture['case']
    raw = cache/'raw'/relative(fixture['corpus'])
    wire = cache/'wire'/(name+'.zst')
    if not wire.is_file() or not raw.is_file():
        return None
    exact(raw, fixture['original'])
    with raw.open('rb') as source:
        source.seek(fixture['offset'])
        original = source.read(fixture['size'])
    expect(len(original)==fixture['size'] and digest(original)==fixture['raw_sha'], name)
    exact(wire,fixture['wire_sha'])
    return original, wire


def oid(kind, body):
    return hashlib.sha1(kind + b' ' + str(len(body)).encode() + b'\0' + body).digest()


def entries(data):
    leaves = {}
    for line in data.rstrip(b'\0').split(b'\0'):
        fields, name = line.split(b'\t',1)
        mode, kind, ident = fields.split()
        expect(kind==b'blob' and name not in leaves, 'Leaf index')
        leaves[name] = mode, bytes.fromhex(ident.decode())
    return leaves


def tree_id(leaves):
    root = {}
    for path, value in leaves.items():
        directory = root
        *dirs, leaf = path.split(b'/')
        for key in dirs:
            directory = directory.setdefault(key,{})
        expect(leaf not in directory, path)
        directory[leaf] = value
    def walk(tree):
        records = []
        for name, value in tree.items():
            if isinstance(value,dict):
                records.append((name+b'/',b'40000 '+name+b'\0'+walk(value)))
            else:
                mode, ident = value
                records.append((name,mode+b' '+name+b'\0'+ident))
        return oid(b'tree', b''.join(v for _,v in sorted(records)))
    return walk(root).hex()


def source_in_root(body):
    offset = 0
    while offset < len(body):
        end = body.index(b'\0', offset)
        mode, name = body[offset:end].split(b' ', 1)
        raw = body[end+1:end+21]
        expect(len(raw)==20, 'Invalid Git tree')
        if (mode, name)==(b'40000', b'src'):
            return raw.hex()
        offset = end+21
    raise ValueError('Missing src tree')


def verify_source(evidence, previous, stage):
    """Authenticate the two commit and root-tree objects and apply the exact cumulative patch."""
    import gzip
    ids = load(evidence/'identity.json')
    proof = exact(evidence/'source-proof.tar.zst', ids['src_proof_sha256'])
    stage.mkdir(parents=True)
    unpacked = stage/'proof.tar'
    expand(proof, unpacked)
    untar(unpacked, stage/'proof')
    stored = stage/'proof'
    trees = {}
    for role, commit_id, tree_id_field in [('base', 'baseline', 'baseline_src_tree'), ('candidate', 'candidate', 'target_src_tree')]:
        rec = load(evidence/'builds'/(role+'.json'))
        commit = (stored/role/'commit').read_bytes()
        root_object = (stored/role/'root.tree').read_bytes()
        expect(oid(b'commit', commit).hex() == ids[commit_id] == rec['revision'], role+' commit')
        expect(commit.splitlines()[0] == b'tree '+oid(b'tree',root_object).hex().encode(), role+' root')
        files = entries((stored/role/'src.ls-tree').read_bytes())
        expect(all(k.startswith(b'src/') for k in files) and len(files)==rec['files'], role+' files')
        trees[role] = {k[4:]:v for k,v in files.items()}
        expect(tree_id(trees[role]) == source_in_root(root_object) == ids[tree_id_field] == rec['src_tree'], role+' src tree')
        expect(rec['exit_code']==0 and rec['bridge_sha256']==ids['bridge_sha256'] and
               rec['sha256']==ids[role+'_sha256'] and rec['object_sha256']==ids[('baseline' if role=='base' else role)+'_object_sha256'],
               role+' build receipt')
    expect(trees['base']==entries((previous/'source/base.src.ls-tree').read_bytes()), 'Wrong primary source baseline')
    exact(evidence/'bridge.zig',ids['bridge_sha256'])
    exact(evidence/'runner.c',ids['runner_source_sha256'])
    patch = gzip.decompress((evidence/'candidate.patch.gz').read_bytes())
    expect(digest(patch)==ids['patch_sha256'], 'Cumulative source patch')
    a, b = trees['base'], trees['candidate']
    changed = [k for k in sorted(a.keys()|b.keys()) if a.get(k)!=b.get(k)]
    expect([('src/'+k.decode()) for k in changed] == sorted(ids['changed_source_files']), 'Changed source paths')
    work = stage/'patched';work.mkdir()
    for key in changed:
        name = 'src/'+key.decode()
        target = work/relative(name)
        target.parent.mkdir(parents=True,exist_ok=True)
        if key in a:
            raw = (stored/'preimages'/name).read_bytes()
            expect(a[key]==(b'100644',oid(b'blob',raw)), name)
            target.write_bytes(raw)
    subprocess.run(['patch','-p1','--batch','--fuzz=0','--quiet'], input=patch,cwd=work,check=True)
    for key in changed:
        target = work/'src'/key.decode()
        if key in b:
            expect(b[key]==(b'100644',oid(b'blob',target.read_bytes())), key)
        else:
            expect(not target.exists(), key)
    return ids


PREPARED_NAME = 'push-ring-prepared-study-20261223'
PREPARED_SEAL = '09d3ebfecf55bf5487545c74b3e5c8fa5872092b06a54ced9d801782820049db'
LOOP_STUDY = 'push-sequence-loop-study-20261223'


class PreparedAssets:
    """Export only measured byte objects described by the sealed prepared-table study."""
    def __init__(self, directory, siblings, scratch):
        import types
        seal = exact(directory / 'SHA256SUMS', PREPARED_SEAL)
        sums = {name: value for value, name in (line.split(maxsplit=1) for line in seal.read_text().splitlines())}
        script = exact(directory / 'materialize.py', sums['materialize.py'])
        exact(directory / 'storage.json', sums['storage.json'])
        module = types.ModuleType('push_prepared_materializer')
        module.__file__ = str(script)
        exec(compile(script.read_bytes(), str(script), 'exec'), module.__dict__)
        scratch.mkdir(parents=True)
        self.reader = module.Assets(module.siblings_at(siblings), scratch)
        self.objects = self.reader.spec['objects']
        self.inputs = frozenset(self.reader.spec['inputs'])
        self.images = frozenset(self.reader.spec['images'])
        self.loop = json.loads(self.reader.dependency(LOOP_STUDY + '/storage.json'))
        self.receipt = {'package': PREPARED_NAME, 'sha256sums': PREPARED_SEAL}

    def member(self, name, expected):
        expect(name in self.inputs or name in self.images, name)
        expect(self.objects[name]['sha256'] == expected, name)
        body = self.reader.get(name)
        expect(digest(body) == expected, name)
        return body

    def image_recipe(self, expected):
        for name in sorted(self.images):
            if self.objects[name]['sha256'] == expected:
                return {'kind': 'prepared-image', 'member': name}
        # The prepared package already authenticates the loop study's storage
        # map and image archive. Its baseline Huffman .o is a literal member.
        spec = self.loop['objects'].get(expected, {})
        if spec.get('kind') == 'literal' and spec['pack'] == 'images':
            name = next((n for n,h in self.loop['paths'].items() if n.endswith('.o') and h == expected), None)
            if name:
                return {'kind': 'prepared-loop-object', 'member': name}
        return None

    def image(self, recipe, expected):
        if recipe['kind'] == 'prepared-image':
            expect(recipe['member'] in self.images, recipe['member'])
            return self.member(recipe['member'], expected)
        expect(recipe['kind'] == 'prepared-loop-object', 'Unexpected prepared image recipe')
        name = recipe['member']
        expect(name.endswith('.o') and self.loop['paths'][name] == expected, name)
        spec = self.loop['objects'][expected]
        expect(spec['kind'] == 'literal' and spec['pack'] == 'images' and spec['payload'] == expected, name)
        archive = self.reader.archive(LOOP_STUDY + '/objects/images.tar.xz')
        body = archive[spec['payload']]
        expect(len(body) == spec['bytes'] and digest(body) == expected, name)
        return body


def prepared_assets(primary, explicit, scratch, required=False):
    root = Path(primary).resolve()
    if (root / 'wire-storage.json').is_file():
        root = root.parent
    if explicit is None:
        folder = root / PREPARED_NAME
    else:
        folder = Path(explicit).resolve()
        if not (folder / 'storage.json').is_file() and (folder / PREPARED_NAME).is_dir():
            folder = folder / PREPARED_NAME
    seal = folder / 'SHA256SUMS'
    if not seal.is_file() and explicit is None and not required:
        return None
    exact(seal, PREPARED_SEAL)
    needed = (PRIOR_NAME, 'push-buffered-output-study-20261223', LOOP_STUDY)
    for siblings in (root, folder.parent):
        if all((siblings / name / 'SHA256SUMS').is_file() for name in needed):
            return PreparedAssets(folder, siblings, scratch)
    if required or explicit is not None:
        raise ValueError('The prepared study needs all three published Zstd sibling directories')
    return None
