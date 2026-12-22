"""Verify the sealed checksum experiment, restore all images and data and repeat the statistics."""
import argparse
import hashlib
from pathlib import Path
import subprocess
import sys

HERE=Path(__file__).resolve().parent
def main():
    if not __debug__:raise SystemExit('Python assertions must be enabled')
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--siblings',type=Path,help='Directory of published Zstd studies')
    parser.add_argument('--extract-to',type=Path,help='Retain the restored evidence in a new directory')
    args=parser.parse_args()
    for line in (HERE/'SHA256SUMS').read_text().splitlines():
        h,n=line.split(maxsplit=1);f=HERE/n
        assert f.resolve().is_relative_to(HERE) and f.is_file() and hashlib.sha256(f.read_bytes()).hexdigest()==h,n
    argv=[sys.executable,'-B',HERE/'package.py','verify',HERE]
    if args.siblings:argv+=['--siblings',args.siblings.resolve()]
    if args.extract_to:argv+=['--extract-to',args.extract_to.resolve()]
    subprocess.run(argv,cwd=HERE,check=True)
    subprocess.run([sys.executable,'-B',HERE/'control-intervals.py'],cwd=HERE,check=True)
if __name__=='__main__':main()
