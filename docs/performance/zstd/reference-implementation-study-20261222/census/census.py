"""Read original Huffman segments and count greedy 11-bit double-symbol opportunities."""
import ctypes as C
import hashlib
import json
from pathlib import Path
import subprocess

here = Path(__file__).resolve().parent
inputs = json.loads((here.parent/"zstd-stream-first-block-clock-20261222/inputs.json").read_bytes())
observed = json.loads((here.parent/"zstd-stream-first-block-fse-20261222/observed.json").read_bytes())
reference = inputs["reference"]
lib_path = Path(reference["path"])
assert hashlib.sha256(lib_path.read_bytes()).hexdigest() == reference["file_sha256"][str(lib_path)]
lib = C.CDLL(str(lib_path))
required = {"HUF_readStats", "HUF_selectDecoder", "ZSTD_versionNumber"}
symbols = {}
for line in subprocess.check_output(["nm","-an",lib_path],text=True).splitlines():
    fields = line.split()
    if len(fields)==3 and fields[2] in required:
        symbols[fields[2]]=int(fields[0],16)
assert symbols.keys()==required
base = C.cast(lib.ZSTD_versionNumber,C.c_void_p).value-symbols["ZSTD_versionNumber"]
u32p = C.POINTER(C.c_uint32)
stats = C.CFUNCTYPE(C.c_size_t,C.POINTER(C.c_uint8),C.c_size_t,u32p,u32p,u32p,C.c_char_p,C.c_size_t)(
    base+symbols["HUF_readStats"])
select_decoder = C.CFUNCTYPE(C.c_uint32,C.c_size_t,C.c_size_t)(base+symbols["HUF_selectDecoder"])

def table(payload):
    weights=(C.c_uint8*256)()
    ranks=(C.c_uint32*16)()
    symbols=C.c_uint32()
    log=C.c_uint32()
    length=stats(weights,256,ranks,C.byref(symbols),C.byref(log),payload,len(payload))
    assert 0<length<=len(payload) and 0<log.value<=11
    widths=[log.value+1-w if w else 0 for w in weights[:symbols.value]]
    counts=[widths.count(n) for n in range(12)]
    code=0
    next_code={}
    for w in range(log.value,0,-1):
        next_code[w]=code
        code=(code+counts[w])>>1
    assert code==1
    look=[None]*2048
    for symbol,w in enumerate(widths):
        if w:
            start=next_code[w]<<(11-w)
            next_code[w]+=1
            end=start+(1<<(11-w))
            assert all(item is None for item in look[start:end])
            look[start:end]=[(w,symbol)]*(end-start)
    assert all(look)
    return length,look,min(w for w in widths if w)

def count_pairs(segment,n,look):
    assert segment and segment[-1]
    position=8*(len(segment)-1)+segment[-1].bit_length()-1
    before=position
    widths=bytearray()
    literals=bytearray()
    for _ in range(n):
        low=position-11
        if low>=0:
            raw=int.from_bytes(segment[low//8:low//8+3],"little")
            prefix=(raw>>(low%8))&2047
        else:
            prefix=(int.from_bytes(segment[:2],"little") & ((1<<position)-1))<<(-low)
        width,symbol=look[prefix]
        assert width<=position
        position-=width
        widths.append(width)
        literals.append(symbol)
    assert position==0
    i=pairs=0
    while i+1<n:
        if widths[i]+widths[i+1]<=11:
            pairs+=1
            i+=2
        else:
            i+=1
    return dict(compressed_bytes=len(segment),literals=n,payload_bits=before,ideal_pairs=pairs,
                literal_sha256=hashlib.sha256(literals).hexdigest())

def blocks(fx,selected):
    wire=Path(fx["encoded_input_path"]).read_bytes()
    assert hashlib.sha256(wire).hexdigest()==fx["encoded_sha256"]
    assert wire[:4]==bytes.fromhex("28b52ffd")
    desc=wire[4]; single=int(bool(desc&32))
    pos=5+(1-single)+(0,1,2,4)[desc&3]+(single,2,4,8)[desc>>6]
    look=None
    rows=[]
    while True:
        header=int.from_bytes(wire[pos:pos+3],"little")
        pos+=3
        kind=(header>>1)&3;n=header>>3
        assert kind<3
        start=pos
        pos+=1 if kind==1 else n
        block=wire[start:pos]
        if kind==2 and block[0]&3>=2:
            fmt=(block[0]>>2)&3
            hlen=(3,3,4,5)[fmt];bits=(10,10,14,18)[fmt]
            vals=int.from_bytes(block[:hlen],"little")>>4
            literal_count=vals&((1<<bits)-1)
            csize=(vals>>bits)&((1<<bits)-1)
            payload=block[hlen:hlen+csize];assert len(payload)==csize
            tree_len=0
            if block[0]&3==2:
                tree_len,look,min_width=table(payload)
            assert look is not None
            p=tree_len
            if fmt==0:
                streams=[payload[p:]]
                counts=[literal_count]
            else:
                lens=[int.from_bytes(payload[p+j:p+j+2],"little") for j in (0,2,4)]
                p+=6
                lens.append(len(payload)-p-sum(lens))
                width=(literal_count+3)//4
                counts=[width]*3+[literal_count-3*width]
                streams=[]
                for length in lens:
                    assert length>0
                    streams.append(payload[p:p+length]);p+=length
                assert p==len(payload)
            packed=sum(map(len,streams))
            fit=all(len(s)+k+8192+3<=65536 for s,k in zip(streams,counts))
            gate=start in selected and literal_count>=8192 and 4*packed<=3*literal_count and min_width<=5 and fit
            row=dict(offset=start,prior_kernel=start in selected,regenerated=literal_count,stream_bytes=packed,
                     min_width=min_width,new_tree=tree_len>0,new_tree_reference_selector=int(select_decoder(literal_count,csize)) if tree_len else None,
                     conservative_aligned_space=fit,gate=gate)
            if gate:
                row["segments"]=[count_pairs(s,k,look) for s,k in zip(streams,counts)]
            rows.append(row)
        if header&1:
            break
    assert pos+4*bool(desc&4)==len(wire)
    assert set(selected)=={r["offset"] for r in rows if r["prior_kernel"]}
    return rows

results={}
for key,item in inputs["cases"].items():
    rows=blocks(item["fixture"],observed[key]["selected_offsets"])
    selected=[r for r in rows if r["gate"]]
    literal_count=sum(r["regenerated"] for r in selected)
    pairs=sum(s["ideal_pairs"] for r in selected for s in r["segments"])
    results[key]=dict(wire_sha256=item["fixture"]["encoded_sha256"],blocks=rows,eligible=len(selected),pairs=pairs,literals=literal_count)
    if literal_count:
        print(key,len(selected),literal_count,pairs,round(100*pairs/literal_count,1))
(here/"census.json").write_text(json.dumps(results,indent=2)+"\n")
