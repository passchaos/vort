import tarfile,types,sys,hashlib,json,pathlib,subprocess,collections
REV='4097044eb6a18bf54d2b8d6682c46c0c6e9e9e0a'
archive=pathlib.Path('/home/passchaos/project-z/vort/docs/performance/decode/zstd-normalized-width-20261216/raw.tar.xz')
with tarfile.open(archive) as t:
 codes={name:t.extractfile(next(m for m in t.getmembers() if m.name.lstrip('./')==name)).read() for name in ['wire_headers.py','verify_widths.py']}
for name in ['wire_headers.py','verify_widths.py']:
 module=types.ModuleType(name[:-3]);module.__file__=str(archive)+'/'+name;sys.modules[module.__name__]=module;exec(compile(codes[name],module.__file__,'exec'),module.__dict__)
h=sys.modules['wire_headers'];v=sys.modules['verify_widths']
source=subprocess.check_output(['git','show',REV+':src/zstd.zig'],cwd='/home/passchaos/project-z/vort');arrays=v.extra_arrays(source)
manifest=pathlib.Path('/tmp/vort-medium-adoption-20261216/current-matrix/native-frozen.json');f=json.loads(manifest.read_bytes())
def descriptor(block, start):
 mode=block[start];assert mode&3==0;at=start+1;modes=tuple((mode>>s)&3 for s in (6,4,2));channels=[]
 for i,((_,limit,_),local,widths) in enumerate(zip(v.TABLES,modes,arrays,strict=True)):
  field_start=at
  if local==2:cert,at=v.counts(block,at,limit,widths)
  elif local==1:assert at<len(block) and block[at]<len(widths);at+=1;cert=None
  else:cert=None
  raw=block[field_start:at]
  channels.append(dict(field=v.FIELDS[i],mode=local,start=field_start,end=at,sha256=v.sha(raw) if raw else None,length=len(raw),log=cert['log'] if cert else None))
 return mode,modes,channels,at
def simulate(rows, count_key):
 slots=[None]*4;next_slot=0;passes=[]
 for pass_index in range(2):
  stats=dict(pass_index=pass_index,queries=0,hits=0,misses=0,stores=0,evictions=0,ineligible_misses=0)
  for row in rows:
   stats['queries']+=1
   match=next((entry for entry in slots if entry is not None and (not count_key or entry['count']==row['count']) and len(entry['prefix'])<=len(row['_span']) and row['_span'][:len(entry['prefix'])]==entry['prefix']),None)
   if match is not None:
    assert len(match['prefix'])==row['length']
    stats['hits']+=1
    continue
   stats['misses']+=1
   if not row['store_eligible']:
    stats['ineligible_misses']+=1
    continue
   stats['evictions']+=int(slots[next_slot] is not None)
   slots[next_slot]=dict(prefix=row['_prefix'],count=row['count'])
   next_slot=(next_slot+1)%4
   stats['stores']+=1
  assert stats['queries']==stats['hits']+stats['misses'] and stats['misses']==stats['stores']+stats['ineligible_misses']
  passes.append(stats)
 return passes
wires=[]
for key in ['zstd/nci/1048576/19','zstd/dickens/1048576/3','zstd/sao/full/3']:
 fixture=next(x for x in f['fixtures'] if x['key']==key);data=pathlib.Path(fixture['encoded_input_path']).read_bytes();assert len(data)==fixture['encoded_bytes'] and v.sha(data)==fixture['encoded_sha256']
 headers=h.parse(data);rows=[];zero=0;compressed=0
 for ordinal,b in enumerate(headers['blocks']):
  if b['type']!=2:continue
  compressed+=1;block=data[b['payload_start']:b['payload_end']];literals,at=v.literal_payload(block);n,at=v.sequence_count(block,at)
  if not n:assert at==len(block);zero+=1;continue
  start=at;mode,modes,channels,at=descriptor(block,start);assert at<len(block)
  prefix=block[start:at]
  # Reuse the exact archived normalized-count reader on the isolated prefix;
  # prefix termination must also stay fixed with arbitrary following bytes.
  for suffix in (b'',b'\x00\x00',b'\xff\xff'):
   _,again,_,end=descriptor(prefix+suffix,0);assert again==modes and end==len(prefix)
  rows.append(dict(block_ordinal=ordinal,block_header_offset=b['at'],payload_start=b['payload_start'],description_start=b['payload_start']+start,description_end=b['payload_start']+at,length=len(prefix),sha256=v.sha(prefix),count=n,mode=hex(mode),wire_modes=list(modes),store_eligible=3 not in modes and 0<len(prefix)<=256,channels=channels,_prefix=prefix,_span=block[start:]))
 # The existing whole-frame parser supplies an independent endpoint through
 # its checked sequence initial-bit count, including resolved Repeat fields.
 parsed,tables=v.parse_blocks(data,arrays);by_payload={row['at']:row for row in parsed}
 assert len(parsed)==len(rows)
 for row in rows:
  old=by_payload[row['payload_start']];b=headers['blocks'][row['block_ordinal']];block=data[b['payload_start']:b['payload_end']]
  marker=block[-1].bit_length()-1
  consumed=old['initial_bits']+sum(table['log'] for table in old['tables'])-marker
  assert consumed%8==0
  recovered=len(block)-1-consumed//8
  assert row['payload_start']+recovered==row['description_end'] and old['sequences']==row['count']
 groups=collections.defaultdict(list)
 for row in rows:groups[row['sha256']].append(row)
 cross=[dict(sha256=s,length=rs[0]['length'],counts=sorted({r['count'] for r in rs}),blocks=[r['block_header_offset'] for r in rs]) for s,rs in groups.items() if len({r['count'] for r in rs})>1]
 channel_stats={}
 for field in v.FIELDS:
  cs=collections.defaultdict(list);occurrences=0;repeat=0
  for row in rows:
   channel=next(c for c in row['channels'] if c['field']==field)
   repeat+=int(channel['mode']==3)
   if channel['mode']==2:
    occurrences+=1;cs[channel['sha256']].append((channel,row))
  duplicates=[dict(sha256=s,length=rs[0][0]['length'],log=rs[0][0]['log'],occurrences=len(rs),distinct_positive_counts=len({r['count'] for c,r in rs}),counts=sorted({r['count'] for c,r in rs}),block_headers=[r['block_header_offset'] for c,r in rs]) for s,rs in cs.items() if len(rs)>1]
  channel_stats[field]=dict(fresh_compressed_descriptions=occurrences,repeat_fields=repeat,unique_exact_descriptions=len(cs),repeated_exact_description_groups=len(duplicates),duplicate_fresh_occurrences=sum(x['occurrences']-1 for x in duplicates),repeated_groups=duplicates)
 inventory=[{k:val for k,val in row.items() if not k.startswith('_')} for row in rows]
 inventory_bytes=json.dumps(inventory,sort_keys=True,separators=(',',':')).encode()
 summary=dict(total_blocks=len(headers['blocks']),compressed_blocks=compressed,positive_sequence_blocks=len(rows),zero_sequence_blocks=zero,mode_histogram=dict(collections.Counter(row['mode'] for row in rows)),store_eligible_blocks=sum(r['store_eligible'] for r in rows),unique_exact_prefixes=len(groups),eligible_unique_prefixes=len({r['sha256'] for r in rows if r['store_eligible']}),distinct_positive_counts=len({r['count'] for r in rows}),different_positive_count_same_description=cross,prefix_length_histogram=dict(collections.Counter(r['length'] for r in rows)),prefix_inventory_sha256=v.sha(inventory_bytes),prefix_termination_and_suffix_invariance_checked=len(rows),old_parser_endpoint_agreement_checked=len(rows))
 hypothetical=dict(admission='Only hypothetical: allow known FCS >512KiB; original production bypass stays unchanged',slots=4,max_description_bytes=256,hit_refreshes_fifo=False,count_key=simulate(rows,True),count_independent=simulate(rows,False))
 wires.append(dict(fixture=fixture,production=dict(content_size=fixture['input_bytes'],cache_enabled=False,reason='known FCS >512KiB; per-frame sequence_workspace stays null',passes=[dict(pass_index=i,queries=0,hits=0,misses=0,stores=0,evictions=0) for i in range(2)]),summary=summary,hypothetical=hypothetical,per_channel=channel_stats,prefix_inventory=inventory))
result=dict(schema='vort.metadata-only-fse-description-census.v1',cpu=0,source_revision=REV,source_zstd_sha256=v.sha(source),manifest_path=str(manifest),manifest_sha256=v.sha(manifest.read_bytes()),parser_archive=str(archive),parser_sha256={n:v.sha(c) for n,c in codes.items()},scope='Exact FSE forward-description metadata and original four-slot whole-Spec FIFO only; no codec or Huffman execution; per-channel duplicates are not cache hits',constraints=dict(slots=4,max_description_bytes=256,workspace_max_bytes=65536,oom_fallback='unchanged ordinary decoder'),wires=wires,native_execution=False,performance_claim=False,uncertainties=['Exact byte descriptions, not normalized semantic equivalence','Hypothetical large-frame allocation/build/copy costs are unmeasured'])
print(json.dumps(result,indent=2))
