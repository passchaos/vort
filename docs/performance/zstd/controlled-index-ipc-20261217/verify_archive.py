"""Verify lightweight Vort evidence against its complete sibling Boltha archive."""
import argparse
import json
from pathlib import Path
import runpy
ROOT=Path(__file__).resolve().parent
BOLTHA=ROOT.parents[4]/"boltha/docs/performance/arrow-ipc-zstd-index-20261217"

def main():
    parser=argparse.ArgumentParser();parser.add_argument('--refresh-checksums',action='store_true');args=parser.parse_args()
    helpers=runpy.run_path(str(BOLTHA/'verify_archive.py'))
    result={'origins':helpers['origins'](ROOT),'structure':helpers['structural'](ROOT)}
    pairs=[('samples.csv','candidate-b/samples.csv'),('summary.json','candidate-b/summary.json'),('controls-summary.json','candidate-b/controls/summary.json'),('integrated-samples.csv','integration/samples.csv'),('integrated-summary.json','integration/summary.json'),('integration-terminal-receipts.json','integration/terminal-receipts.json'),('candidate.patch.gz','candidate-b/candidate.patch.gz'),('candidate-b-versus-a.patch.gz','candidate-b/candidate-b-versus-a.patch.gz')]
    for own,peer in pairs:assert helpers['raw'](ROOT/own)==helpers['raw'](BOLTHA/peer),(own,peer)
    result['vort_gate']=helpers['final_gate'](ROOT)
    result['canonical_copies_checked']=len(pairs);result['checksums']=helpers['checksums'](ROOT,args.refresh_checksums)
    print(json.dumps(result,indent=2))
if __name__=='__main__':main()
