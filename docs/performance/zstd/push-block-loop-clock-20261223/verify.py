"""Check the sealed combined push experiment and replay all estimates with its published sibling."""
import argparse
import hashlib
from pathlib import Path
import subprocess
import sys

HERE=Path(__file__).resolve().parent
def main():
    if not __debug__:raise SystemExit('Run with Python assertions enabled')
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument('--primary',type=Path,help='The published push-owned-history-screen-20261222 directory')
    p.add_argument('--extract-to',type=Path,help='An empty destination for all original evidence, inputs and ELF objects')
    args=p.parse_args()
    for line in (HERE/'SHA256SUMS').read_text().splitlines():
        h,n=line.split(maxsplit=1);path=HERE/n
        assert path.resolve().is_relative_to(HERE) and hashlib.sha256(path.read_bytes()).hexdigest()==h,n
    options=[args.primary] if args.primary else [HERE.parent/'push-owned-history-screen-20261222',HERE.parents[2]/'zstd/push-owned-history-screen-20261222']
    dep=next((f for f in options if (f/'SHA256SUMS').is_file()),None)
    if dep is None:raise SystemExit('Supply --primary pointing to the published push-owned-history-screen-20261222 package.')
    argv=[sys.executable,'-B',HERE/'package.py','verify',HERE,'--primary',dep.resolve(),'--replay']
    if args.extract_to:argv+=['--extract-to',args.extract_to.resolve()]
    subprocess.run(argv,cwd=HERE,check=True)
if __name__=='__main__':main()
