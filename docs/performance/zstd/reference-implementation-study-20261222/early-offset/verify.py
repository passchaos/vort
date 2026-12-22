"""Restore early-offset files and replay PMU arithmetic, FSE exposure and ELF disassembly offline."""
import argparse
import gzip
import hashlib
import json
import math
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tarfile
import tempfile

from exposure_replay import check, digest, replay

HERE = Path(__file__).resolve().parent
SOURCE_SUMS = 'b82a62eefddb6ef6c0cd08ff1f62178449f3e3a285517fe2d5bcae72750f6e56'
ANCHOR = '95cc7c541c28261b610583efd1b181f5b28e09fac554c7ec6d49fb3613f7d582'


def load(path):
    return json.loads(path.read_bytes())


def inflate(args, out, limit):
    with subprocess.Popen(['zstd', '-dq', '--long=25', '-c', *args], stdout=subprocess.PIPE) as proc:
        try:
            total = 0
            while part := proc.stdout.read(1024*1024):
                total += len(part)
                check(total <= limit, 'Expansion exceeds recorded limit')
                out.write(part)
            check(proc.wait() == 0, 'zstd decode')
        except BaseException:
            proc.kill()
            raise


def unpack(dest):
    with tempfile.TemporaryFile() as data:
        inflate([HERE/'observations.tar.zst'], data, 24*1024**2)
        data.seek(0)
        with tarfile.open(fileobj=data, mode='r:') as archive:
            for member in archive:
                path = Path(member.name)
                check(member.type == tarfile.REGTYPE and len(path.parts)>1 and path.parts[0] in ('support','producer')
                      and path.as_posix() == member.name and '..' not in path.parts, member.name)
                target = dest / path
                target.parent.mkdir(parents=True, exist_ok=True)
                with archive.extractfile(member) as inp, target.open('xb') as out:
                    shutil.copyfileobj(inp, out)


def image_code(root, support, dest, anchor, plan, info):
    check(digest(anchor.read_bytes()) == ANCHOR, 'Wrong original X2 primary base ELF')
    sizes = {}
    for role, name in [('base', 'baseline-probe.gz'), ('candidate', 'probe.gz')]:
        meta = plan['roles'][role]
        receipt = info[role]
        patch = support/(role+'.delta.zst')
        check(digest(patch.read_bytes()) == receipt['delta_sha256'] and
              digest(anchor.read_bytes()) == receipt['anchor_sha256'], role)
        binary = dest/(role+'.elf')
        with binary.open('xb') as out:
            inflate(['--patch-from='+str(anchor), patch], out, receipt['bytes'])
        check(binary.stat().st_size == receipt['bytes'] and digest(binary.read_bytes()) == meta['sha256'], role)
        with (root/name).open('xb') as out:
            subprocess.run(['gzip', '-n', '-6', '-c', binary], stdout=out, check=True)
        symbols = subprocess.check_output(['nm','-nS',binary],text=True).splitlines()
        sizes[role] = {}
        def assembly(symbol, lines=False):
            return subprocess.check_output(['objdump','-d',*(['-l'] if lines else []),'--no-show-raw-insn',
                                            '-M','intel','--disassemble='+symbol,binary],text=True)
        def instructions(text):
            return [(int(addr,16), op.strip()) for addr,op in re.findall(r'^\s*([\da-f]+):\s+([^\n]+)',text,re.M)]
        for tag, (addr, size, symbol) in meta['hot'].items():
            entries = [x.split() for x in symbols if x.split()[-1] == symbol]
            check(len(entries) == 1 and entries[0][:2] == [addr,size], symbol)
            archived = instructions((root/f'{role}-{tag}.asm').read_text())
            check(archived and archived == instructions(assembly(symbol, True)), f'{role} {symbol} assembly')
            sizes[role][tag] = int(size,16)
        # Re-derive all four public-batch clock breakpoints from the actual ELF.
        marks = {}
        for symbol in (line.split()[-1] for line in symbols if 'zstd_source_sink_compare.State.measure__anon_' in line):
            asm = assembly(symbol)
            ins = instructions(asm)
            positions = [i for i,(_,op) in enumerate(ins) if op.startswith('call') and '+0x2c0]' in op]
            check(len(positions) == 2, symbol)
            side = 'vort' if 'esi,0xa5' in asm else 'reference'
            check(('esi,0x5a' in asm) == (side=='reference'), symbol)
            marks[side] = [ins[positions[0]+1][0], ins[positions[1]][0]]
        check(marks == meta['marks'], f'{role} PMU begin/end markers')
        anchor = binary
    return {tag: {'base': n, 'candidate':sizes['candidate'][tag],'difference':sizes['candidate'][tag]-n}
            for tag,n in sizes['base'].items()}


def counters(root, plan):
    check(plan['order'] == ['base','candidate','candidate','base'] and plan['cpu'] == 2, 'Dispatch')
    measured = warmups = processes = 0
    for name, fixture in plan['rows'].items():
        for slot, role in enumerate(plan['order']):
            stem = root/'raw'/f'{name}.{slot}.{role}'
            meta = load(stem.with_name(stem.name+'.json'))
            raw = gzip.decompress(stem.with_name(stem.name+'.log.gz').read_bytes())
            check(digest(raw) == meta['raw_sha256'], stem)
            report, = [json.loads(v) for v in raw.splitlines() if v.startswith(b'{"schema"')]
            readings, = [json.loads(v[10:]) for v in raw.splitlines() if v.startswith(b'BATCH_PMU=')]
            check((meta['case'],meta['slot'],meta['role'],meta['exit']) == (name,slot,role,0), stem)
            cfg = plan['roles'][role]
            count = 48 if fixture['plain_bytes']<=65536 else 12 if fixture['plain_bytes']<=1048576 else 2
            argv = [cfg['exe'], '--input',fixture['plain'],'--encoded-input',fixture['wire'],'--libzstd',plan['ref'],
                    '--read-size','65536','--write-size','65536','--iterations',str(count),'--rounds','6',
                    '--warmup','2','--block-input','0']
            check(meta['argv'][:8] == ['taskset','-c','2','gdb','-q','-nx','-batch','-ex'] and
                  meta['argv'][8].startswith('source ') and meta['argv'][8].endswith('/pmu.gdb.py') and
                  meta['argv'][9:] == ['--args',*argv], stem)
            prov = report['provenance']
            check(prov['command'] == ' '.join(argv) and prov['executable_sha256'] == cfg['sha256'] == meta['exe']
                  and (prov['cpu_affinity'],prov['benchmark_threads'],prov['optimize']) == ('2',1,'ReleaseFast'), stem)
            check(report['input_sha256']==fixture['plain_sha256'] and report['encoded_sha256']==fixture['wire_sha256']
                  and report['reference_version']=='1.6.0' and report['reference_path']==plan['ref']
                  and {p for p in report['loaded_shared_library_paths'] if Path(p).name.startswith('libzstd.so')}=={plan['ref']}, stem)
            check(report['callbacks'] == meta['callbacks'] and report['retained'] == meta['retained'] and
                  all(report['validation'].values()) and not any(report[k] for k in
                  ('block_input','resident_input','reference_resident','history_as_output')), stem)
            check((count,2,6) == (report['iterations'],report['warmup'],report['rounds']) and count==meta['iterations'], stem)
            check(readings == meta['values'] and len(readings)==16 and all(i>0 and c>0 and e==r>0 for _,i,c,e,r in readings), stem)
            pairs = report['warmup_pairs']+report['pairs']
            check(len(pairs)==8 and len(report['warmup_pairs'])==2, stem)
            for j, pair in enumerate(pairs):
                first = 'vort' if j%2==0 else 'reference'
                other = 'reference' if first=='vort' else 'vort'
                check(pair['pair_id']==j and pair['first']==first and [readings[2*j][0],readings[2*j+1][0]]==[first,other], stem)
            measured += 12
            warmups += 4
            processes += 1
    check(len(list((root/'raw').glob('*.json')))==len(list((root/'raw').glob('*.log.gz')))==processes, 'Extra PMU file')
    return {'conditions':len(plan['rows']), 'processes':processes,'measured_events':measured,'warmup_events':warmups}


def source_and_tests(root, support, work):
    ids = load(root/'sources.json')
    check(digest((root/'candidate.patch').read_bytes()) == ids['delta_sha256'], 'Cumulative patch')
    for name, (old, _) in ids['files'].items():
        src = support/name
        check(digest(src.read_bytes())==old, name)
        target = work/name
        target.parent.mkdir(parents=True,exist_ok=True)
        shutil.copyfile(src,target)
    subprocess.run(['patch','--quiet','--batch','--fuzz=0','-p1','-i',root/'candidate.patch'],cwd=work,check=True)
    for name, (_, new) in ids['files'].items():
        check(digest((work/name).read_bytes()) == new, name)
    source = (root/'differential.zig.txt').read_text()
    grid = [len(values.split(',')) for values in re.findall(r'for \(\[_\]\w+\{([^}]+)\}\)', source)]
    repetitions = next(line for line in source.splitlines() if 'const rep_sets' in line).count('.{')
    trials = math.prod(grid) * repetitions
    for name, passed in [('tests.log',14),('final-tests.log',17)]:
        log = (root/name).read_text()
        check(f'wholepage offset differential cases={trials}\n' in log and
              f'All {passed} tests passed.' in log and len(re.findall(r'^\d+/'+str(passed)+r' ', log,re.M))==passed,name)
    check(trials==12600,'Differential grid')
    return trials


def verify(work, images, wires, trace_root):
    unpack(work)
    root, support = work/'producer', work/'support'
    manifest = root/'SHA256SUMS'
    check(digest(manifest.read_bytes())==SOURCE_SUMS, 'Unrecognized producer manifest')
    hashes = {name:sha for sha,name in (line.split(maxsplit=1) for line in manifest.read_text().splitlines())}
    for name in ('exposure.py','analyze.py','plan.json','sources.json','candidate.patch'):
        check(digest((root/name).read_bytes())==hashes[name],name)
    meta = load(support/'mapping.json')
    plan = load(root/'plan.json')
    sizes = image_code(root,support,work,images/'base.elf',plan,meta['images'])
    trials = source_and_tests(root,support,work/'patched')
    sequences = replay(root,support,meta['rows'],wires,trace_root)
    tested = counters(root,plan)
    subprocess.run([sys.executable,'-IB',root/'analyze.py'],stdout=subprocess.DEVNULL,check=True)
    for name, sha in hashes.items():
        check(digest((root/name).read_bytes()) == sha, name)
    check((root/'exposure.json').read_bytes() == (HERE/'exposure.json').read_bytes(), 'exposure.json')
    check((root/'rows.csv').read_text().encode() == (HERE/'rows.csv').read_bytes(), 'rows.csv')
    exposures=load(root/'exposure.json')
    return {'producer_files':len(hashes),'pmu':tested,'hot_symbol_bytes':sizes,
            'native_differential_cases_in_recorded_run':trials,'trace_sequence_triples':sequences,
            'original_sequence_section_bytes':sum((support/'sections'/r).stat().st_size for r in exposures),
            'full_trace_gzip_files_rebuilt':sum('trace_headers' in r for r in meta['rows'].values()),
            'whole_wires_rechecked':len(exposures) if wires else 0,
            'original_trace_inputs_rechecked':len(exposures) if trace_root else 0}


if __name__ == '__main__':
    cli=argparse.ArgumentParser(description=__doc__)
    cli.add_argument('--images',required=True,type=Path,help='Restored X2 primary/images folder')
    cli.add_argument('--wires',type=Path,help='Optional folder with the eleven full wires by original basename or SHA-256')
    cli.add_argument('--trace-root',type=Path,help='Optional original producer root containing the eleven recorded trace inputs')
    cli.add_argument('--extract-to',type=Path,help='Keep byte-exact producer files, projected sequence sections and ELF images in a new directory')
    args=cli.parse_args()
    check(__debug__, 'Assertions required by original analysis')
    matched=0
    for line in (HERE.parent/'SHA256SUMS').read_text().splitlines():
        sha,name=line.split(maxsplit=1)
        if Path(name).parent==Path(HERE.name):
            check(digest((HERE.parent/name).read_bytes())==sha,name)
            matched+=1
    check(matched>=5,'Missing early-offset checksums in the parent study')
    destination=args.extract_to.resolve() if args.extract_to else None
    if destination:
        check(not destination.exists(),'Existing extraction destination')
        destination.parent.mkdir(parents=True,exist_ok=True)
    with tempfile.TemporaryDirectory(dir=destination.parent if destination else None) as d:
        work=Path(d)/'early-offset';work.mkdir()
        result=verify(work,args.images.resolve(), args.wires.resolve() if args.wires else None,
                      args.trace_root.resolve() if args.trace_root else None)
        if destination:
            work.rename(destination)
        print(json.dumps(result,sort_keys=True))
