"""Replay the original public decoder entry points without clocks, hardware events or producing new performance observations."""
import ctypes as C
import gzip
import hashlib
import os
from pathlib import Path
import subprocess
from materialize import checked,read,sha,write

S=C.c_size_t;V=C.c_void_p;U=C.c_uint64
class Counts(C.Structure):
    _fields_=[(k,S) for k in ("read","written","live","peak","fixed")]+[("shifted",U),("shift_calls",U)]

def link(path):
    lib=C.CDLL(str(path))
    def fn(name,params,ret):
        f=getattr(lib,name);f.argtypes=params;f.restype=ret;return f
    return (fn("pushCreate",[C.c_int,S,V,S,V,S,V,S],V),fn("pushReset",[V],None),
            fn("pushStep",[V,V,S,V,S,C.POINTER(Counts)],C.c_int),fn("pushFinish",[V],C.c_int),fn("pushFree",[V],None))

def public(api,r,wire,plain,mode,ic,oc,frames):
    create,reset,step,finish,release=api;guard=b"\xc5"*64
    source=C.create_string_buffer(guard+wire+guard);out=C.create_string_buffer(guard+b"\xa6"*len(plain)+guard)
    win=r["window"];history=C.create_string_buffer(guard+b"\xb4"*win+guard)
    src=C.addressof(source)+64;dst=C.addressof(out)+64
    ctx=create({"owned":0,"bound":1,"stable":2}[mode],win,C.addressof(history)+64,win,dst,len(plain),b"",0);assert ctx
    calls=0
    try:
        for frame in range(frames):
            reset(ctx);C.memset(dst,0xa6,len(plain));inp=produced=0
            while True:
                n=min(len(wire)-inp,ic-inp%ic)
                m=len(plain)-produced if mode=="stable" else min(len(plain)-produced,oc-produced%oc)
                c=Counts();status=step(ctx,src+inp,n,dst+produced,m,C.byref(c));calls+=1
                assert status>=0 and c.read<=n and c.written<=m
                inp+=c.read;produced+=c.written
                if status==1 and inp==len(wire):break
                assert c.read or c.written
            assert produced==len(plain) and finish(ctx)==0
            assert out.raw[:-1]==guard+plain+guard and source.raw[:-1]==guard+wire+guard
            assert history.raw[:64]==guard and history.raw[-65:-1]==guard
    finally:release(ctx)
    return calls

def run(groups,inputs,raw,encoded,work):
    l=groups["literal"];c=groups["checksum"];store=work/"native";store.mkdir()
    lspec=read(l/"images.json");files={"base.so":raw["lit-base.so"],"candidate.so.delta":encoded["literal/candidate.so.delta"]}
    write(store,files);candidate=store/"candidate.so"
    subprocess.run(["zstd","-qd","--long=26","--patch-from="+str(store/"base.so"),str(store/"candidate.so.delta"),"-o",str(candidate)],check=True)
    checked(candidate.read_bytes(),lspec["sha256"]["candidate.so"],"candidate.so")
    dst={("literal","base"):store/"base.so",("literal","candidate"):candidate}
    for role in ("base","candidate"):
        img=store/("checksum-"+role+".so");img.write_bytes(raw["ck-"+role+"-push.so"]);dst["checksum",role]=img
    m=read(c/"matrix-inputs.json")["rows"];rules={"literal":[(r["case"],r["mode"],r["ic"],r["oc"],"on",2 if r["life"]=="warm" else 1) for r in read(l/"conditions.json")],
          "checksum":[(case,mode,r["input_chunk"],r["output_chunk"],flag,2) for case,r in m.items() for flag in ("on","off") for mode in ("owned","bound","stable")]}
    data={k:{f:(inputs/(k+"."+f)).read_bytes() for f in ("raw","on","off")} for k in m}
    reports=[]
    for (group,role),image in dst.items():
        api=link(image);count=steps=0
        for k,mode,ic,oc,flag,n in rules[group]:
            steps+=public(api,m[k],data[k][flag],data[k]["raw"],mode,ic,oc,n);count+=n
        reports.append(dict(study=group,role=role,frames=count,steps=steps,image=sha(image.read_bytes())))
    zpath=store/"libzstd.so.1.6.0";zpath.write_bytes(raw["prior-reference"]);z=C.CDLL(str(zpath))
    z.ZSTD_decompress.argtypes=[V,S,V,S];z.ZSTD_decompress.restype=S
    for k,d in data.items():
        for flag in ("on","off"):
            buf=C.create_string_buffer(len(d["raw"]));assert z.ZSTD_decompress(buf,len(buf),d[flag],len(d[flag]))==len(buf) and buf.raw==d["raw"]
    tests={}
    for name,n in (("directed",65),("ignore-checksum-directed",27)):
        f=store/name;f.write_bytes(raw["ck-"+name]);f.chmod(0o700)
        p=subprocess.run([str(f)],cwd=store,capture_output=True,check=True)
        assert f"All {n} tests passed".encode() in p.stderr+p.stdout
        tests[name]=dict(tests=n,image=sha(f.read_bytes()))
    return dict(public=reports,reference_frames=16,directed=tests)
