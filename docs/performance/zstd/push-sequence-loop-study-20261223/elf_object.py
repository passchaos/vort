"""Compare ELF64 little-endian ET_REL loadable sections and the symbols behind all relocations."""
import hashlib,struct
def sha(b):return hashlib.sha256(b).hexdigest()
def elf(data):
    assert data[:6]==b'\x7fELF\x02\x01'
    head=struct.unpack_from('<HHIQQQIHHHHHH',data,16)
    typ,machine,_,_,_,so,_,_,_,_,ss,n,si=head
    assert (typ,machine,ss)==(1,62,64)
    tbl=[struct.unpack_from('<IIQQQQIIQQ',data,so+i*ss) for i in range(n)]
    def raw(h):return data[h[4]:h[4]+h[5]] if h[1]!=8 else b''
    def cstr(buf,p):return buf[p:buf.index(b'\0',p)].decode()
    names=[cstr(raw(tbl[si]),h[0]) for h in tbl]
    def section(i):return names[i] if 0<i<n else {0:'UND',0xfff1:'ABS',0xfff2:'COMMON'}.get(i,str(i))
    alloc={};rels={};allsecs={}
    for i,(name,h) in enumerate(zip(names,tbl)):
        body=raw(h)
        allsecs[name]=sha(body)
        if h[2]&2:
            alloc[name]=dict(type=h[1],flags=h[2],size=h[5],address=h[3],align=h[8],entsize=h[9],sha256=sha(body))
        if h[1] not in (4,9):continue
        assert h[9] in (16,24); symtab=tbl[h[6]];assert symtab[1]==2 and symtab[9]==24
        strs=raw(tbl[symtab[6]]);syms=raw(symtab);entries=[]
        for idx in range(0,len(body),h[9]):
            addr,info=struct.unpack_from('<QQ',body,idx);add=struct.unpack_from('<q',body,idx+16)[0] if h[1]==4 else None
            sn,st,vis,ndx,val,size=struct.unpack_from('<IBBHQQ',syms,(info>>32)*24)
            entries.append([addr,info&0xffffffff,add,cstr(strs,sn),st,vis,section(ndx),val,size])
        rels[name]=dict(target=section(h[7]),alloc_target=bool(tbl[h[7]][2]&2),entry_count=len(entries),raw_sha256=sha(body),entries=entries)
    defined=[]
    for h in tbl:
        if h[1]!=2:continue
        strings=raw(tbl[h[6]]);syms=raw(h)
        for pos in range(0,len(syms),24):
            sn,st,vis,ndx,val,sz=struct.unpack_from('<IBBHQQ',syms,pos)
            if 0<ndx<n and tbl[ndx][2]&2:
                defined.append([section(ndx),val,sz,st,vis,cstr(strings,sn)])
    return alloc,rels,allsecs,sorted(defined)
def compare(a,b):
    import json
    x,y=elf(a),elf(b)
    assert x[0]==y[0] and set(x[1])==set(y[1])
    reports={}
    for k in x[1]:
        u,v=x[1][k],y[1][k];canonical=lambda r:sha(json.dumps(r['entries'],separators=(',',':')).encode())
        assert (u['target'],u['alloc_target'])==(v['target'],v['alloc_target'])
        row=dict(target=u['target'],alloc_target=u['alloc_target'],counts=[u['entry_count'],v['entry_count']],raw=[u['raw_sha256'],v['raw_sha256']],resolved=[canonical(u),canonical(v)])
        if u['alloc_target']:
            assert row['raw'][0]==row['raw'][1] and u['entries']==v['entries']
            row['resolved_entries']=u['entries']
        reports[k]=row
    assert [v for v in x[3] if v[3]>>4]==[v for v in y[3] if v[3]>>4] and [v[:-1] for v in x[3]]==[v[:-1] for v in y[3]]
    return dict(object_sha256=[sha(a),sha(b)],alloc=x[0],defined_alloc_symbols_left=x[3],local_symbol_renames=[[u[-1],v[-1]] for u,v in zip(x[3],y[3]) if u[-1]!=v[-1]],relocations=reports,different_section_bytes=[k for k in sorted(set(x[2])|set(y[2])) if x[2].get(k)!=y[2].get(k)])
