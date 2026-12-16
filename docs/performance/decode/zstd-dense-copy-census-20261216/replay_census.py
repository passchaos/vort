from pathlib import Path
import hashlib,json,sys
root=Path(__file__).resolve().parent;capture=root/'capture'
sha=lambda p:hashlib.sha256(Path(p).read_bytes()).hexdigest()
summary=json.loads((capture/'summary.json').read_text());fixtures=json.loads((root/'fixtures.json').read_text())
records={};derived={}
for fixture in fixtures['fixtures']:
 for lifecycle in ['cold','prepared']:
  key=fixture['key'].replace('/','_')+'_'+lifecycle;p=capture/(key+'.json');receipt=json.loads(p.read_text())
  assert receipt['returncode']==0 and hashlib.sha256(receipt['stdout'].encode()).hexdigest()==receipt['stdout_sha256']
  report=json.loads(receipt['stdout']);assert report['complete'] and report['recorded_decode_count']==1 and report['priming_decode_count']==(1 if lifecycle=='prepared' else 0)
  for field in ['input_sha256','encoded_sha256','input_bytes','encoded_bytes']:assert report[field]==fixture[field]
  assert report['decoded_sha256']==fixture['input_sha256'] and all(report['validation'].values())
  sums=[{'declared_sequences':0,'resolved':{'counts':[[0]*4 for _ in range(4)],'bytes':[[0]*4 for _ in range(4)],'exact_small_counts':[[0]*15 for _ in range(4)],'exact_small_bytes':[[0]*15 for _ in range(4)]},'admitted':{'counts':[[0]*4 for _ in range(4)],'bytes':[[0]*4 for _ in range(4)],'exact_small_counts':[[0]*15 for _ in range(4)],'exact_small_bytes':[[0]*15 for _ in range(4)]},'fallback':{'counts':[[0]*4 for _ in range(4)],'bytes':[[0]*4 for _ in range(4)],'exact_small_counts':[[0]*15 for _ in range(4)],'exact_small_bytes':[[0]*15 for _ in range(4)]},'literal_zero_of_no_extra':0,'literal_one_of_no_extra':0} for _ in range(3)]
  owners=['native_dense','original_false','original_other']
  for index,block in enumerate(report['blocks']):
   assert block['ordinal']==index and block['completed'];c=block['counts'];assert c['declared_sequences']==block['begin']['sequences'];target=sums[owners.index(block['begin']['owner'])]
   for scalar in ['declared_sequences','literal_zero_of_no_extra','literal_one_of_no_extra']:target[scalar]+=c[scalar]
   for l in range(4):
    for o in range(4):
     assert c['resolved']['counts'][l][o]==c['admitted']['counts'][l][o]+c['fallback']['counts'][l][o]
     assert c['resolved']['bytes'][l][o]==c['admitted']['bytes'][l][o]+c['fallback']['bytes'][l][o]
    for o in range(15):
     assert c['resolved']['exact_small_counts'][l][o]==c['admitted']['exact_small_counts'][l][o]+c['fallback']['exact_small_counts'][l][o]
     assert c['resolved']['exact_small_bytes'][l][o]==c['admitted']['exact_small_bytes'][l][o]+c['fallback']['exact_small_bytes'][l][o]
    for stage in ['resolved','admitted','fallback']:
     assert sum(c[stage]['exact_small_counts'][l])==c[stage]['counts'][l][0]
     assert sum(c[stage]['exact_small_bytes'][l])==c[stage]['bytes'][l][0]
   assert sum(map(sum,c['resolved']['counts']))==c['declared_sequences']
   assert c['literal_zero_of_no_extra']+c['literal_one_of_no_extra']<=c['declared_sequences']
   for stage in ['resolved','admitted','fallback']:
    for field in ['counts','bytes','exact_small_counts','exact_small_bytes']:
     for l,row in enumerate(c[stage][field]):
      for o,value in enumerate(row):target[stage][field][l][o]+=value
  assert sums==report['owner_joint_counts'] and report['block_count']==len(report['blocks'])
  for c in sums:assert all(row[0]==0 for row in c['admitted']['counts'])
  native=sums[0];m=native['admitted'];eligible17=sum(m['counts'][1][1:]);eligible33=sum(m['counts'][2][1:]);eligible_bytes=sum(m['bytes'][1][1:])+sum(m['bytes'][2][1:]);total=sum(map(sum,native['resolved']['counts']));matchbytes=sum(map(sum,native['resolved']['bytes']))
  assert eligible17==report['owners']['native_dense']['eligible_17_32'] and eligible33==report['owners']['native_dense']['eligible_33_48']
  derived[key]={'dense_blocks':report['block_count'],'dense_resolved':total,'dense_admitted':sum(map(sum,m['counts'])),'dense_fallback':sum(map(sum,native['fallback']['counts'])),'eligible_17_32':eligible17,'eligible_33_48':eligible33,'eligible_total':eligible17+eligible33,'eligible_bytes':eligible_bytes,'eligible_sequence_percent':(eligible17+eligible33)/total*100,'eligible_match_byte_percent':eligible_bytes/matchbytes*100,'exact_small_total':sum(map(sum,native['resolved']['exact_small_counts'])),'exact_offsets':{str(o):[native['resolved']['exact_small_counts'][l][o-1] for l in range(4)] for o in [1,2,4,8,15]},'literal_zero_of_no_extra':native['literal_zero_of_no_extra'],'literal_one_of_no_extra':native['literal_one_of_no_extra']}
  records[key]=report
for fixture in fixtures['fixtures']:
 stem=fixture['key'].replace('/','_');a,b=records[stem+'_cold'],records[stem+'_prepared'];assert a['blocks']==b['blocks'] and a['owner_joint_counts']==b['owner_joint_counts'] and derived[stem+'_cold']==derived[stem+'_prepared']
assert json.loads((capture/'source-before.json').read_text())==json.loads((capture/'source-after.json').read_text())
assert json.loads((capture/'watches-before.json').read_text())==json.loads((capture/'watches-after.json').read_text())
build=json.loads((root/'diagnostic-rich/source-before.json').read_text());assert build['sha256']==json.loads((capture/'source-before.json').read_text())['sha256']
result={'complete':True,'conditions':6,'per_cell_conservation':True,'cold_prepared_equal':True,'derived':derived,'performance_claim':False}
if '--write' in sys.argv:(capture/'coverage-result.json').write_text(json.dumps(result,indent=2,sort_keys=True)+'\n')
print(json.dumps(result,sort_keys=True))
