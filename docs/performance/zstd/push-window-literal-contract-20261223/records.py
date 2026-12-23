"""Store the ordinary contract records and reproducibly restore their original encodings."""
import argparse
import collections
import hashlib
import io
import json
import lzma
from pathlib import Path, PurePosixPath
import struct
import tarfile
import zlib

HERE = Path(__file__).resolve().parent
PLACEMENT = 'push-window-literal-placement-20261223'
PLACEMENT_SUM = 'bfdca201ab96cda1f38b4a2f7df3f419f1d9b50e05c87035dd8dfad50536dc59'
ROOT_SUM = 'ab3f8d98c38b65e45769e4b62a50ac442f08ab3991958f41a564d028b410dd29'
MODULES = ('tail-public', 'tail-resources', 'tail-transitions', 'tail-cross')

def digest(data):
    return hashlib.sha256(data).hexdigest()

def require(test, why):
    if not test:
        raise ValueError(why)

def name(value):
    p = PurePosixPath(value)
    require(value and not p.is_absolute() and '..' not in p.parts and p.as_posix() == value, 'unexpected relative path: ' + value)
    return value

def manifest(data):
    result = {}
    for line in data.decode('utf-8').splitlines():
        h, n = line.split('  ', 1)
        name(n)
        require(len(h)==64 and all(c in '0123456789abcdef' for c in h) and n not in result, 'invalid checksum entry')
        result[n] = h
    return result

def original(root):
    head = (root/'TAIL-SHA256SUMS').read_bytes()
    require(digest(head) == ROOT_SUM, 'original root manifest')
    all_hashes = {'TAIL-SHA256SUMS': ROOT_SUM, **manifest(head)}
    for group in MODULES:
        n = group+'/SHA256SUMS'
        subs = (root/n).read_bytes()
        require(digest(subs)==all_hashes[n], n)
        for short,h in manifest(subs).items():
            target = group+'/'+short
            require(target not in all_hashes, target)
            all_hashes[target] = h
    require(len(all_hashes)==629, 'incomplete original closure')
    for n,h in all_hashes.items():
        require(digest((root/n).read_bytes())==h,n)
    return all_hashes

def ownership(n):
    if n.startswith('tail-public/'):
        return 'public'
    if n=='tail-cross/records/native-base.so.xz' or n in ('tail-transitions/executables/base.so.gz','tail-transitions/executables/tail.so.gz'):
        return 'native'
    if n.startswith('tail-cross/records/') and n.endswith('.image.gz'):
        return 'cross'
    return 'records'

def untar(path):
    blobs = {}
    with tarfile.open(path,'r:xz') as t:
        for item in t:
            n = name(item.name)
            require(item.isfile() and n not in blobs,n)
            blobs[n] = t.extractfile(item).read()
    return blobs

def tar_xz(path, blobs):
    raw = io.BytesIO()
    with tarfile.open(fileobj=raw,mode='w',format=tarfile.USTAR_FORMAT) as t:
        for n,b in blobs.items():
            item=tarfile.TarInfo(name(n))
            item.size=len(b); item.mode=0o644
            t.addfile(item,io.BytesIO(b))
    path.write_bytes(lzma.compress(raw.getvalue(),preset=6))

def deflate(data, level):
    encoder=zlib.compressobj(level,zlib.DEFLATED,-15)
    return encoder.compress(data)+encoder.flush()

def normalized(n,data):
    if not n.endswith('.gz') or data[:3]!=b'\x1f\x8b\x08' or data[3]!=0:
        return data,None
    body=zlib.decompress(data,31)
    for level in (4,5,6,7,8,9,1,2,3,0):
        if deflate(body,level)==data[10:-8]:
            require(data[-8:]==struct.pack('<II',zlib.crc32(body),len(body)&0xffffffff),n)
            return body,dict(header=data[:10].hex(),level=level)
    return data,None

def emit(path,data):
    path.parent.mkdir(parents=True,exist_ok=True)
    path.write_bytes(data)

def development(sibling):
    require(digest((sibling/'SHA256SUMS').read_bytes())==PLACEMENT_SUM,'placement study checksum manifest')
    reg=manifest((sibling/'SHA256SUMS').read_bytes())
    for n in ('index.json','records.tar.xz'):
        require(digest((sibling/n).read_bytes())==reg[n],n)
    index=json.loads((sibling/'index.json').read_bytes())
    require(index['images']['window-tail-release-screen']=='ee7875bf94a3b184447bdc7c5f7c6721e41babb835480de2d0025511a9468c69','final measured ELF')
    require(index['images']['base']=='6bea97e5bad2f7630f9fcea8ff76dfcf0d01d118add6c5f82017de345c0d0e99','measured baseline ELF')
    archive=untar(sibling/'records.tar.xz')
    require({n:digest(b) for n,b in archive.items()}==index['entries'],'placement records')
    return archive

def pack(source,sibling):
    saved=original(source)
    existing={digest(b):n for n,b in development(sibling).items()}
    public={h:n for n,h in saved.items() if ownership(n)=='public'}
    blobs={};objects={};recipes={}
    for n,h in sorted(saved.items()):
        if ownership(n)!='records':
            continue
        data=(source/n).read_bytes()
        if n=='tail-resources/stages.csv':
            (HERE/'stages.csv').write_bytes(data)
            recipes[n]={'as_published':'stages.csv'}
        elif h in existing:
            recipes[n]={'placement':existing[h]}
        elif h in public:
            recipes[n]={'from_public':public[h]}
        else:
            body,gz=normalized(n,data);bid=digest(body)
            if bid not in objects:
                objects[bid]=f'object-{len(objects):04d}'
                blobs[objects[bid]]=body
            recipes[n]={'object':objects[bid]}
            if gz:
                recipes[n]['gzip']=gz
    tar_xz(HERE/'objects/records.tar.xz',blobs)
    inventory={n:{'sha256':h,'bytes':(source/n).stat().st_size,'owner':ownership(n)} for n,h in sorted(saved.items())}
    raw=json.dumps(inventory,sort_keys=True,separators=(',',':')).encode()
    (HERE/'objects/inventory.json.xz').write_bytes(lzma.compress(raw))
    payload={'schema':1,'root_manifest':ROOT_SUM,'source_files':len(saved),'original_bytes':sum(v['bytes'] for v in inventory.values()),
             'counts':dict(collections.Counter(v['owner'] for v in inventory.values())),
             'placement_package':PLACEMENT,'placement_manifest':PLACEMENT_SUM,
             'objects':{n:digest(b) for n,b in blobs.items()},'files':recipes}
    (HERE/'records.json').write_text(json.dumps(payload,indent=2,sort_keys=True)+'\n')
    return payload

def restore(out,siblings):
    mapping=json.loads((HERE/'records.json').read_bytes())
    inv=json.loads(lzma.decompress((HERE/'objects/inventory.json.xz').read_bytes()))
    require(mapping['root_manifest']==ROOT_SUM and set(mapping['files'])=={n for n,v in inv.items() if v['owner']=='records'},'record set')
    blobs=untar(HERE/'objects/records.tar.xz')
    require({n:digest(v) for n,v in blobs.items()}==mapping['objects'],'ordinary restored object identities')
    prior=development(siblings/PLACEMENT)
    for n,spec in mapping['files'].items():
        name(n)
        if 'as_published' in spec:
            data=(HERE/name(spec['as_published'])).read_bytes()
        elif 'placement' in spec:
            data=prior[spec['placement']]
        elif 'from_public' in spec:
            data=(out/name(spec['from_public'])).read_bytes()
        else:
            data=blobs[spec['object']]
            if 'gzip' in spec:
                s=spec['gzip']
                data=bytes.fromhex(s['header'])+deflate(data,s['level'])+struct.pack('<II',zlib.crc32(data),len(data)&0xffffffff)
        require(len(data)==inv[n]['bytes'] and digest(data)==inv[n]['sha256'],n)
        emit(out/n,data)

if __name__=='__main__':
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--source',type=Path,required=True)
    parser.add_argument('--placement',type=Path,required=True)
    opt=parser.parse_args()
    values=pack(opt.source.resolve(),opt.placement.resolve())
    print(values['source_files'],values['original_bytes'],values['counts'])
