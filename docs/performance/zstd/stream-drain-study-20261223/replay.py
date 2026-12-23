"""Clockless full-byte execution of both native APIs and the Go stream driver."""
import ctypes as C
import json
import lzma
import subprocess
from shared import checked

SIZE=C.c_size_t
PTR=C.c_void_p


class Counts(C.Structure):
    _fields_=[(k,SIZE) for k in ('read','written','live','peak','fixed','shifted','shift_calls')]


class Buffer(C.Structure):
    _fields_=[('address',PTR),('size',SIZE),('pos',SIZE)]


def bind(lib,name,args,result):
    fn=getattr(lib,name)
    fn.argtypes=args
    fn.restype=result
    return fn


class Push:
    def __init__(self,lib):
        self.create=bind(lib,'pushCreate',[C.c_int,SIZE,PTR,SIZE,PTR,SIZE,PTR,SIZE],PTR)
        self.reset=bind(lib,'pushReset',[PTR],None)
        self.finish=bind(lib,'pushFinish',[PTR],C.c_int)
        self.close=bind(lib,'pushFree',[PTR],None)
        self.decode=bind(lib,'pushStep',[PTR,PTR,SIZE,PTR,SIZE,C.POINTER(Counts)],C.c_int)

    def context(self,window,dest,n,wire):
        return self.create(0,window,dest,0,dest,n,wire,0)

    def step(self,ctx,address,ic,out,oc):
        counts=Counts()
        done=self.decode(ctx,address,ic,out,oc,C.byref(counts))
        return counts.read,counts.written,done


class Stream:
    def __init__(self,lib):
        self.create=bind(lib,'ZSTD_createDCtx',[],PTR)
        self.limit=bind(lib,'ZSTD_DCtx_setMaxWindowSize',[PTR,SIZE],SIZE)
        self.reset_session=bind(lib,'ZSTD_DCtx_reset',[PTR,C.c_int],SIZE)
        self.close=bind(lib,'ZSTD_freeDCtx',[PTR],SIZE)
        self.decode=bind(lib,'ZSTD_decompressStream',[PTR,C.POINTER(Buffer),C.POINTER(Buffer)],SIZE)
        self.error=bind(lib,'ZSTD_isError',[SIZE],C.c_uint)

    def context(self,window,dest,n,wire):
        ctx=self.create()
        assert ctx and not self.error(self.limit(ctx,window))
        return ctx

    def reset(self,ctx):
        assert not self.error(self.reset_session(ctx,1))

    def step(self,ctx,address,ic,out,oc):
        src=Buffer(address,ic,0);dst=Buffer(out,oc,0)
        r=self.decode(ctx,C.byref(dst),C.byref(src))
        assert not self.error(r)
        return src.pos,dst.pos,int(r==0)

    def finish(self,ctx):
        return 0


def guard(ptr,n):
    return C.string_at(ptr,n)==b'\xa5'*n


def replay_native(apis,inputs,spec,visit):
    case=spec['pair']
    wire=checked((inputs/(case+'.on')).read_bytes(),spec['wire_sha'])
    plain=checked((inputs/(case+'.raw')).read_bytes(),spec['raw_sha'])
    src=C.create_string_buffer(b'\xa5'*64+wire+b'\xa5'*64);sp=C.addressof(src)+64
    out=C.create_string_buffer(len(plain)+128);dp=C.addressof(out)+64
    api=apis[visit['role']]
    ctx=api.context(spec['window'],dp,len(plain),sp);assert ctx
    steps=[r[1:4] for r in visit['calls'] if r[0]==2]
    try:
        for _ in range(2):
            ip=op=0
            C.memset(dp-64,0xa5,len(plain)+128)
            api.reset(ctx)
            for expected in steps:
                ic=min(len(wire)-ip,spec['input_chunk']-ip%spec['input_chunk'])
                oc=min(len(plain)-op,spec['output_chunk']-op%spec['output_chunk'])
                used,made,done=api.step(ctx,sp+ip,ic,dp+op,oc)
                assert [used,made,done]==expected and used<=ic and made<=oc
                assert C.string_at(dp+op,made)==plain[op:op+made]
                ip+=used;op+=made
                assert guard(dp+op,64)
            assert done and api.finish(ctx)==0 and ip==len(wire) and op==len(plain)
            assert C.string_at(dp,len(plain))==plain and guard(dp-64,64) and guard(dp+len(plain),64)
            assert src.raw[:-1]==b'\xa5'*64+wire+b'\xa5'*64
    finally:
        api.close(ctx)
    return len(steps)


def go_progress(run):
    fields=('op','input_before','input_after','output_before','output_after','offered','eof','pulls_before','pulls_after')
    return [[event[k] for k in fields] for event in run['events']],run['pulls']


def replay_go(exe,go,inputs):
    catalog=json.loads((go/'fixtures.json').read_bytes())['rows']
    returns=pulls=0
    for key,fx in catalog.items():
        case=fx['pair']
        wire=inputs/(case+'.on');plain=inputs/(case+'.raw')
        checked(wire.read_bytes(),fx['wire_sha']);checked(plain.read_bytes(),fx['raw_sha'])
        lines=subprocess.check_output([exe,key,wire,plain,str(fx['input_chunk']),str(fx['output_chunk'])]).splitlines()
        assert len(lines)==3
        for repeat,line in enumerate(lines,1):
            now=json.loads(line)
            old=json.loads(lzma.decompress((go/'calls'/(key+'.'+str(repeat)+'.json.xz')).read_bytes()))
            assert all(now[k]==old[k] for k in ('case','repeat','input_chunk','output_chunk','wire_bytes','plain_bytes',
                                               'wire_sha256','plain_sha256','output_sha256','guard_verified'))
            assert now['guard_verified'] and now['output_sha256']==fx['raw_sha'] and now['cpu']==-1
            assert now['calibrations'] is None and all(e[k]==0 for e in now['events'] for k in ('instructions','enabled_ns','running_ns'))
            assert go_progress(now)==go_progress(old)
            returns+=len(now['events']);pulls+=len(now['pulls'])
    return dict(verified_frames=24,warmup_frames=24,public_returns=returns,underlying_reads=pulls)


def run(tmp,public,images,exe,go,registries):
    inputs=public.fixtures(tmp);apis={}
    for role,cls in [('vort',Push),('libzstd',Stream)]:
        image=tmp/(role+'.so');image.write_bytes(images[role])
        apis[role]=cls(C.CDLL(str(image)))
    counts=[]
    for ident,visits in registries:
        steps=sum(replay_native(apis,inputs,ident['cases'][v['case']],v) for v in visits)
        counts.append(dict(verified_frames=len(visits),warmup_frames=len(visits),public_steps=steps))
    return dict(native_registered=counts[0],native_fixed_input_sweep=counts[1],go=replay_go(exe,go,inputs),live_pmu_windows=0)
