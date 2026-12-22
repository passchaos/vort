"""Restore archived observations and repeat scientific and source checks offline."""
import argparse
import gzip
import json
from pathlib import Path
import subprocess
import sys
import tempfile

from archive import HERE, STAGES, check_sums, dirname, load, restore, sha
from contracts import check as check_contracts
from cross_verify import verify_cross
from measurements import run, summaries
from adjudication import verify_performance
from throughput import table


FSE_SUMS = 'efd77f0e2fbeb87cf31f1a21a5edf4e2d8ae48e8cabc74012fb771c0c3c52037'
def predecessor(dependencies):
    for name in ('source-segment-fse-20261222','zstd-fse-handoff-20261222'):
        candidate = dependencies/name
        if candidate.is_dir():
            assert sha((candidate/'SHA256SUMS').read_bytes()) == FSE_SUMS
            check_sums(candidate)
            return candidate
    raise FileNotFoundError('The FSE sibling evidence package is required')

def prepare(tmp, dependencies, repo=None, tools=None):
    fse = predecessor(dependencies)
    previous = tmp/'previous'
    args = [sys.executable, '-B', str(fse/'verify.py'), '--dependencies', str(dependencies),
            '--extract-to', str(previous)]
    if repo:
        args.extend(('--repo',str(repo)))
    if tools:
        args.extend(('--tools',str(tools)))
    subprocess.run(args,check=True)
    restored = tmp/'evidence'
    restored.mkdir()
    for stage in STAGES:
        if stage == 'extended-confirmation' and not (HERE/(stage+'.tar.zst')).is_file():
            continue
        restore(stage,HERE/(stage+'.tar.zst'),previous,restored)
    return fse,previous,restored

def verify_results(fse, previous, restored):
    native = restored/dirname(STAGES['contracts'])
    run(native/'verify.py')
    run(native/'block-report.py')
    old = previous/'evidence'
    check_contracts(native,old/dirname('fse-shape'))
    cross = verify_cross(restored/dirname('first-block-cross'),old/dirname('fse-cross'),fse)
    cached = load(HERE/'cross-targets.json')
    for field in cached:
        assert cross[field] == cached[field],field
    print('Verified the corrected source tree and all six images; optional archives checked by identity:',
          cross['identity_only_optional_archives'], flush=True)
    assert load(native/'identities.json') == load(HERE/'candidate-identity.json')
    assert (native/'candidate.patch').read_bytes() == gzip.decompress((HERE/'candidate.patch.gz').read_bytes())
    assert (native/'per-block.csv').read_text().encode() == (HERE/'per-block.csv').read_bytes()
    oldext, newext = [restored/dirname(STAGES[k]) for k in ('previous-extended','extended')]
    run(HERE/'corpus.py','--inputs',oldext/'inputs.json',newext/'inputs.json')
    corpus_check = load(HERE/'corpus-verification.json')
    for fname, field in [('corpus.json','manifest_sha256'),('corpus.py','verifier_sha256')]:
        assert corpus_check[field] == sha((HERE/fname).read_bytes())
    derived = summaries(restored, previous)
    stages = [(k,restored/dirname(STAGES[k])) for k in ('primary','confirmation','previous-extended','extended')]
    if (restored/dirname(STAGES['extended-confirmation'])).is_dir():
        stages.append(('extended-confirmation',restored/dirname(STAGES['extended-confirmation'])))
    derived['throughput.csv'] = table(stages)
    verify_performance(restored, HERE/'publication-review')
    for path, body in derived.items():
        assert (HERE/path).read_bytes() == body, path
    print('Reproduced public contracts, 3,324 fault sequences, phase ledgers, all row estimates and absolute throughput.',flush=True)

def main():
    if not __debug__:
        raise SystemExit('Run without Python -O to enable assertions.')
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument('--dependencies',type=Path,default=HERE.parent)
    cli.add_argument('--extract-to',type=Path,help='Retain restored predecessor, original files and reports in a new directory')
    cli.add_argument('--repo',type=Path,help='Materialize the original f48 source tar from its Git objects')
    cli.add_argument('--tools',type=Path,help='Directory containing the frozen Zig and runtime distribution archives')
    args = cli.parse_args()
    check_sums(HERE)
    def verify(tmp):
        fse, previous, restored = prepare(tmp,args.dependencies.resolve(),args.repo,args.tools)
        verify_results(fse,previous,restored)
    if args.extract_to:
        tmp = args.extract_to.resolve()
        tmp.mkdir(parents=True,exist_ok=False)
        verify(tmp)
    else:
        with tempfile.TemporaryDirectory(prefix='vort-first-block-') as t:
            verify(Path(t))

if __name__ == '__main__':
    main()
