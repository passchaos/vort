"""Independently validate recorded public-call semantics and archived wire headers."""
import copy

DIAGNOSTIC='8bd1daf10b57e387d20e477ad55b0744334ee5a6607af80814c10cc6c715cbb5'
SCOPE='One instrumented public decoder call: actual LargeFour Huffman calls and five named sequence executor acceptances; ordinals are Huffman-call ordinals, sequence_counts are accepted implementation calls; X2 internal reservoirs and other routes are outside scope; prepared priming is unrecorded'
VALIDATION_SCOPE='Full output byte equality, exact written count, both 64-byte guards and both original input byte snapshots after every decode'
PATHS=['medium','compact','dense','wide','generic']
FIXED7=['sao-full-L3-cold','sao-full-L3-prepared','dickens-1048576-L3-prepared','mozilla-full-L3-prepared','nci-65536-L19-cold','x-ray-65536-L3-prepared','xml-65536-L19-cold']
NULL_FIELDS=['reader_bits_initial','positions_initial','ends','reader_admitted','reservoir_offsets','initial_eight','initial_five','reader_bits_after_bulk','positions_after_bulk']


def integer(x):return type(x) is int and 0<=x<(1<<64)


def four(x):return isinstance(x,list) and len(x)==4 and all(integer(v) for v in x)


def validation(v,size,s):
    s.require(v['written']==size and v['decode_error'] is None,'full exact written count and no decode error')
    for key in ('written_exact','output_matches_expected','prefix_guard_unchanged','suffix_guard_unchanged','input_unchanged','encoded_input_unchanged'):s.require(v[key] is True,'full output/guards/input validation: '+key)


def report(q,t,argv,s,env):
    f=t['fixture'];s.require(q['schema_version']==1 and q['diagnostic']=='vort-zstd-decode-coverage' and q['scope']==SCOPE and q['performance_claim'] is False and q['performance_notice']=='Diagnostic instrumentation excludes timing, throughput and performance claims','diagnostic scope excludes X2 internal reservoirs and performance')
    for out,field in [('input_path','input_path'),('encoded_input_path','encoded_input_path'),('input_bytes','input_bytes'),('encoded_bytes','encoded_bytes'),('input_sha256','input_sha256'),('encoded_sha256','encoded_sha256')]:s.require(q[out]==f[field],'frozen fixture identity: '+out)
    s.require(q['decoded_sha256']==f['input_sha256'] and q['executable_sha256']==DIAGNOSTIC and q['executable_identity_available'] is True,'decoded full-output hash and diagnostic executable identity')
    s.require(q['complete'] is True and q['observer_complete'] is True and q['record_count']==len(q['records']) and q['record_count']<=4096 and q['record_capacity']==4096 and q['record_storage_bytes']==1703936 and all(q[k]==0 for k in ('dropped','orphan_events','unfinished_attempts')) and q['active_attempt'] is q['active_tail'] is None,'complete bounded observer without dropped/unfinished events')
    s.require(q['codec_threads']==1 and q['compile_single_threaded'] is True and q['input_limit_bytes']==268435456 and q['guard_bytes']==64 and q['validation_scope']==VALIDATION_SCOPE,'single-thread, bounded-input and guard scope')
    prepared=t['lifecycle']=='prepared';s.require(q['lifecycle']==t['lifecycle'] and q['priming_decode_count']==int(prepared) and q['recorded_decode_count']==1,'one recorded call; prepared priming excluded')
    validation(q['validation'],f['input_bytes'],s)
    if prepared:validation(q['priming_validation'],f['input_bytes'],s)
    else:s.require(q['priming_validation'] is None,'cold has no priming validation')
    s.require(q['sequence_path_order']==PATHS and all(integer(x) for x in q['sequence_counts']) and len(q['sequence_counts'])==5 and q['sequence_paths']==dict(zip(PATHS,q['sequence_counts'])),'five named accepted sequence executor counts')
    provenance=q['provenance'];expected={'provenance_version':1,'optimize':'ReleaseFast','zig_version':env['zig_version'],'target_arch':'x86_64','target_os':'linux','target_abi':'gnu','target_cpu':'skylake+pku+sgx','cpu_model':env['cpu_model'],'cpu_affinity':'0','affinity_cpu_count':1,'benchmark_threads':1,'codec_thread_policy':'single','executable_sha256':DIAGNOSTIC,'command':' '.join(argv[3:])}
    s.require(provenance==expected,'exact diagnostic command and current target provenance')
    base=None
    for i,r in enumerate(q['records']):
        h=r['header'];s.require(r['ordinal']==i and r['completed'] is True and r['route'] in ('x1','x2','wide_x2') and integer(r['source_offset']) and 0<=r['source_offset']<f['encoded_bytes'],'ordered completed Huffman calls in original backing input')
        s.require(integer(h['width']) and 1<=h['width']<=11 and integer(h['regenerated_size']) and h['regenerated_size']>0 and integer(h['compressed_size']) and integer(h['sequence_count']) and four(h['stream_addresses']) and four(h['stream_lengths']) and all(x>0 for x in h['stream_lengths']),'Huffman header width and four stream bounds')
        candidate_base=h['stream_addresses'][0]-r['source_offset'];base=candidate_base if base is None else base;s.require(base==candidate_base,'every observed stream shares the same encoded backing base')
        s.require(all(h['stream_addresses'][j]+h['stream_lengths'][j]==h['stream_addresses'][j+1] for j in range(3)) and r['source_offset']+sum(h['stream_lengths'])<=f['encoded_bytes'] and sum(h['stream_lengths'])<=h['compressed_size'],'four contiguous stream addresses and original input bounds')
        s.require(integer(r['eight_batches']) and integer(r['five_batches']) and four(r['tail_batches_five']),'actual batch counts are nonnegative integers')
        if r['route']!='x1':
            s.require(all(r[k] is None for k in NULL_FIELDS) and r['eight_batches']==r['five_batches']==0 and r['tail_batches_five']==[0]*4,'X2 reservoirs/guards remain null and unobserved batch counts zero');continue
        bits=r['reader_bits_initial'];positions=r['positions_initial'];ends=r['ends'];segment=(h['regenerated_size']+3)//4
        s.require(four(bits) and positions==[j*segment for j in range(4)] and ends==[segment,2*segment,3*segment,h['regenerated_size']],'X1 initial reader bits and ceil-regenerated four output segments')
        admitted=all(x>56 for x in bits);s.require(r['reader_admitted'] is admitted,'X1 admission from all four original readers')
        s.require(all(0<x<=n*8 for x,n in zip(bits,h['stream_lengths'])),'initial reader bits fit original stream')
        if not admitted:
            s.require(all(r[k] is None for k in ['reservoir_offsets','initial_eight','initial_five','reader_bits_after_bulk','positions_after_bulk']) and r['eight_batches']==r['five_batches']==0,'unadmitted X1 has no reservoir batches');after=positions
        else:
            offsets=[(x+7)//8-8 for x in bits];s.require(r['reservoir_offsets']==offsets,'exact reservoir offsets from initial reader bits')
            available=ends[3]-positions[3];eight=h['width']<=7 and available>=8 and all(x>=7 for x in offsets);five=available>=5 and all(x>=7 for x in offsets)
            s.require(r['initial_eight'] is eight and r['initial_five'] is five and (eight or r['eight_batches']==0) and (five or r['five_batches']==0),'eight/five original width/output/four-input admission guards')
            after=r['positions_after_bulk'];advance=8*r['eight_batches']+5*r['five_batches'];s.require(four(after) and four(r['reader_bits_after_bulk']) and all(a-z==advance for z,a in zip(positions,after)) and all(a<=e for a,e in zip(after,ends)),'four streams advance exactly eight/five times actual batches')
            s.require(all(0<=a<=z for a,z in zip(r['reader_bits_after_bulk'],bits)),'bulk readers consume within original bit bounds')
        s.require(all(5*n<=e-a for n,a,e in zip(r['tail_batches_five'],after,ends)),'tail five counts fit remaining output; single-symbol remainder is unrestricted')
    return {'key':f"{f['name']}-{f['size']}-L{f['level']}-{t['lifecycle']}",'lifecycle':t['lifecycle'],'record_count':q['record_count'],'eight_batches':sum(z['eight_batches'] for z in q['records']),'five_batches':sum(z['five_batches'] for z in q['records']),'sequence_paths':q['sequence_paths'],'widths':{str(w):sum(z['header']['width']==w for z in q['records']) for w in sorted({z['header']['width'] for z in q['records']})}}


def bind(headers,q,s):
    counts,offsets={},{}
    for r in q['records']:
        at=r['source_offset'];hits=[(i,b) for i,b in enumerate(headers['blocks']) if b['payload_start']<=at<b['payload_end']];s.require(len(hits)==1 and hits[0][1]['type']==2,'each recorded source offset belongs to one compressed block');key=str(hits[0][0]);counts[key]=counts.get(key,0)+1;offsets[str(at)]=offsets.get(str(at),0)+1
    s.require(all(n<=1 for n in counts.values()),'at most one observed Huffman materialization per compressed block')
    return {'block_huffman_calls':counts,'repeated_source_offsets':{k:n for k,n in offsets.items() if n>1}}


def headers(files,manifest,reports,s):
    witness=s.document(files,'wire-header-witnesses.json');s.require(witness['schema']=='vort.zstd-original-wire-header-witnesses.v1' and witness['live_full_wire_sha256_verified'] is True and witness['original_payload_bytes_archived'] is False,'live wire SHA receipt with explicit omitted-payload boundary')
    s.require(len(witness['wires'])==len(manifest['fixtures'])==72,'all original wire header witnesses');rows=[]
    for h,f in zip(witness['wires'],manifest['fixtures']):
        key=f"{f['name']}-{f['size']}-L{f['level']}";data=bytes.fromhex(h['frame_header_hex']);s.require(data[:4]==bytes.fromhex('28b52ffd') and h['key']==key and h['encoded_bytes']==f['encoded_bytes'] and h['encoded_sha256']==f['encoded_sha256'],'original wire descriptor identity')
        d=data[4];s.require(not d&0x18,'reserved frame bits');single=bool(d&32);checksum=bool(d&4);fc=d>>6;at=5+int(not single)+(0,1,2,4)[d&3]+((1 if single else 0),2,4,8)[fc];s.require(len(data)==at,'frame descriptor header extent')
        for i,b in enumerate(h['blocks']):
            code=bytes.fromhex(b['header_hex']);s.require(len(code)==3,'exact block header witness');word=int.from_bytes(code,'little');kind=(word>>1)&3;size=word>>3;last=bool(word&1);end=at+3+(1 if kind==1 else size);s.require(kind!=3 and b==dict(at=at,header_hex=code.hex(),type=kind,decoded_or_compressed_size=size,last=last,payload_start=at+3,payload_end=end) and last==(i==len(h['blocks'])-1),'reparse every header and block extent');at=end
        s.require(h['blocks'] and at+(4 if checksum else 0)==h['encoded_bytes'] and len(bytes.fromhex(h['trailer_hex']))==(4 if checksum else 0),'header witness frame/trailer closure')
        cold,prepared=reports[key+'-cold'],reports[key+'-prepared'];bound=bind(h,cold,s);s.require(bound==bind(h,prepared,s),'cold/prepared block bindings equal')
        rows.append(dict(wire=key,blocks=len(h['blocks']),compressed_blocks=sum(b['type']==2 for b in h['blocks']),huffman_calls=cold['record_count'],eight_batches=sum(r['eight_batches'] for r in cold['records']),**bound))
    old=s.document(files,'wire-block-audit.json');s.require(old['rows']==rows,'all original wire header bindings match declared block audit')
    return {'wires':72,'compressed_blocks':sum(r['compressed_blocks'] for r in rows),'recorded_huffman_calls':sum(r['huffman_calls'] for r in rows),'repeated_materializations':0,'original_payload_bytes_archived':False,'omitted_payloads_independently_authenticated':False,'scope':'Archived headers and recorded call offsets replayed; original full-wire SHA validation is a producer receipt, not offline authentication of omitted payloads'}


def analyze(files,s):
    manifest=s.document(files,'frozen-manifest.json');s.require(len(manifest['fixtures'])==72 and len(manifest['tasks'])==144 and s.sha(files['frozen-manifest.json'])=='9600fb0ae6861cd1e6d098a24084dabb83b0a70984a8a4577d160eea4685405d','same frozen 72 wires and 144 lifecycle tasks')
    rows=[];reports={};expected_watch={}
    for t in manifest['tasks']:
        f=t['fixture'];key=f"{f['name']}-{f['size']}-L{f['level']}-{t['lifecycle']}";prefix='reports/'+key+'/';argv=s.document(files,prefix+'command.json');exe='/dev/shm/vort-zstd-decode-coverage-cache-20261215/install/bin/vort-zstd-decode-coverage';s.require(argv==['taskset','-c','0',exe,'--input',f['input_path'],'--encoded-input',f['encoded_input_path'],'--lifecycle',t['lifecycle'],'--output','/tmp/vort-zstd-current-path-coverage-20261215/'+prefix+'report.json'] and files[prefix+'exit'].strip()==b'0' and files[prefix+'stdout']==files[prefix+'stderr']==b'','all diagnostic commands/exits and output surfaces')
        q=s.document(files,prefix+'report.json');rows.append(report(q,t,argv,s,manifest['environment']));reports[key]=q;expected_watch[f['input_path']]=f['input_sha256'];expected_watch[f['encoded_input_path']]=f['encoded_sha256']
    expected_watch[exe]=DIAGNOSTIC;s.require(s.document(files,'protected-inputs.json')==expected_watch and len(expected_watch)==109,'diagnostic probe and 108 original input/wire watch receipts')
    s.require({n for n in files if n.startswith('reports/')}=={f'reports/{key}/{name}' for key in reports for name in ('command.json','exit','stdout','stderr','report.json')},'all 144 complete diagnostic records without missing/extras')
    matrix={'schema':'vort.zstd-actual-path-matrix.v1','complete':True,'rows':rows,'executable_sha256':DIAGNOSTIC,'source_epoch':'8e9f46beab8d882ebae7aa49990653bcabe65f70','performance_claim':False};s.require(s.document(files,'matrix.json')==matrix and files['matrix.exit'].strip()==b'0','complete 144 report matrix recomputed')
    lookup={r['key']:r for r in rows}
    for f in manifest['fixtures']:
        key=f"{f['name']}-{f['size']}-L{f['level']}";a,b=copy.deepcopy(reports[key+'-cold']['records']),copy.deepcopy(reports[key+'-prepared']['records'])
        for r in a+b:r['header'].pop('stream_addresses')
        s.require(a==b and reports[key+'-cold']['sequence_paths']==reports[key+'-prepared']['sequence_paths'],'all cold/prepared execution counts and normalized call records equal')
    summary={'schema':'vort.zstd-current-path-coverage-summary.v1','reports':144,'complete':True,'eight_active_rows':sum(r['eight_batches']>0 for r in rows),'eight_active_wires':sum(lookup[f"{f['name']}-{f['size']}-L{f['level']}-cold"]['eight_batches']>0 for f in manifest['fixtures']),'all_eight_batches':sum(r['eight_batches'] for r in rows),'all_five_batches':sum(r['five_batches'] for r in rows),'fixed7':{key:lookup[key] for key in FIXED7},'cold_prepared_counts_equal':True,'performance_claim':False};s.require(s.document(files,'coverage-summary.json')==summary,'actual coverage and fixed7/cold-prepared summary replayed')
    return summary,headers(files,manifest,reports,s)
