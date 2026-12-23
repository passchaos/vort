"""Replay the observed push images with the clockless runner and sealed fixture pairs."""
import ctypes as C
import json
import os
from pathlib import Path
import subprocess
import sys

from assets import checked, LITERAL, RING, sha


class Sample(C.Structure):
    _fields_ = [(n, C.c_uint64) for n in ('ns','cpu_ns','read','written','steps','live','peak','fixed','shifted','shift_calls')] + [('result', C.c_int)]


def structure(name, fields):
    return type(name, (C.Structure,), {'_fields_': [(key,C.c_uint64) for key in fields]})


def values(r):
    return {name: getattr(r, name) for name, _ in r._fields_}


def native(public, tmp, blobs, records, raw, blocks):
    public.read(LITERAL, 'materialize.py')
    for package, files in ((LITERAL, ('dependency.json','inputs.json','objects/slice-wires.tar.xz')),
                           (RING, ('wire-storage.json','objects/wires.tar.xz'))):
        for file in files:
            public.read(package, file)
    fixtures = tmp/'inputs'
    subprocess.run([sys.executable, '-B', public.root/LITERAL/'materialize.py', '--group','inputs','--output', fixtures,
                    '--ring-package',public.root/RING,'--scratch',tmp], check=True, stdout=subprocess.DEVNULL)
    paths = {}
    for name in ('base','capacity','history','fallthrough','counter_runner','upstream'):
        path = tmp/(name+'.so')
        path.write_bytes(blobs[name])
        paths[name] = path
    upstream = C.CDLL(str(paths['upstream']), mode=C.RTLD_GLOBAL)
    assert upstream.ZSTD_versionNumber() == 10600
    runner = C.CDLL(str(paths['counter_runner']))
    runner.linked_zstd.restype = C.c_char_p
    checked(Path(os.fsdecode(runner.linked_zstd())).read_bytes(), sha(blobs['upstream']))
    ptr, size = C.c_void_p, C.c_size_t
    runner.run.argtypes = [C.c_char_p,C.c_int,C.c_int,C.c_int,size,ptr,size,ptr,size,ptr,size,size,size,C.POINTER(Sample)]
    runner.run.restype = C.c_int
    Stats = structure('Stats', json.loads(records['capacity/plan.json'])['fields'])
    Block = structure('Block', json.loads(records['history/identity.json'])['fields'])
    cap, hist = [C.CDLL(str(paths[k])) for k in ('capacity','history')]
    cap.studyRead.argtypes = [C.POINTER(Stats)]
    cap.studyRead.restype = None
    hist.studyBlocks.argtypes = [C.POINTER(Block), size]
    hist.studyBlocks.restype = size
    catalog = public.json(LITERAL, 'inputs.json')
    for rec, ledger in zip(raw, blocks):
        op = rec['condition']
        check, case = op['case'].split('-',1)
        data = checked((fixtures/(case+'.'+check)).read_bytes(), rec['wire_sha'])
        plain = checked((fixtures/(case+'.raw')).read_bytes(), rec['plain_sha'])
        guard = b'\x86'*64
        wire = C.create_string_buffer(guard+data+guard)
        for name in ('base','capacity','history','fallthrough'):
            sample = Sample()
            rc = runner.run(os.fsencode(paths[name]), {'owned':0,'bound':1,'stable':2}[op['mode']], int(op['life']=='warm'), 1,
                            catalog[case]['window'], C.addressof(wire)+64, len(data), plain, len(plain), b'', 0,
                            op['ic'], op['oc'], C.byref(sample))
            assert rc == 0 and wire.raw[:-1] == guard+data+guard and values(sample) == rec['public_result']
            if name == 'capacity':
                stats = Stats()
                cap.studyRead(C.byref(stats))
                assert values(stats) == rec['counts']
            elif name == 'history':
                entries = (Block*512)()
                n = hist.studyBlocks(entries, len(entries))
                assert n == len(ledger['blocks']) and [values(x) for x in entries[:n]] == ledger['blocks']
    return dict(schedules=len(raw), clockless_public_comparisons=4*len(raw), live_pmu_visits=0)
