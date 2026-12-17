import csv
import hashlib
import json
import math
import pathlib
import statistics
import subprocess

ROOT=pathlib.Path(__file__).resolve().parent
BINS={mode:ROOT/mode for mode in ("before","after")}
PATTERNS=("text","binary","repeat")
LEVELS=(1,2,8,19)
rows=[(pattern,level) for pattern in PATTERNS for level in LEVELS]
CPU="15"

def invoke(args,log):
    log.write("$ "+" ".join(map(str,args))+"\n"); log.flush()
    result=subprocess.run(list(map(str,args)),text=True,capture_output=True)
    log.write(result.stdout+result.stderr+f"exit_code={result.returncode}\n"); log.flush()
    result.check_returncode()
    return result.stdout

def parse(stdout):
    mode,pattern,level,size,count,elapsed=stdout.strip().splitlines()[-1].split(",")
    assert mode=="vort"
    return pattern,int(level),int(size),int(count),int(elapsed)

with (ROOT/"verification.log").open("w") as log:
    invoke(["zstd","--version"],log)
    for pattern,level in rows:
        raw=ROOT/f"{pattern}.l{level}.raw"
        invoke([BINS["before"],"input",pattern,level,raw],log)
        for mode,binary in BINS.items():
            path=ROOT/f"{mode}.{pattern}.l{level}.zst"
            invoke([binary,"emit",pattern,level,path],log)
            log.write(f"$ zstd --quiet --decompress --stdout {path}\n"); log.flush()
            result=subprocess.run(["zstd","--quiet","--decompress","--stdout",str(path)],capture_output=True)
            result.check_returncode()
            assert result.stdout==raw.read_bytes(),(mode,pattern,level)
            log.write(f"exit_code=0 decoded_bytes={len(result.stdout)} decoded_sha256={hashlib.sha256(result.stdout).hexdigest()}\n")
        invoke(["cmp",ROOT/f"before.{pattern}.l{level}.zst",ROOT/f"after.{pattern}.l{level}.zst"],log)

iterations={(pattern,level):json.loads((ROOT/"iteration-counts.json").read_text())[f"{pattern}.l{level}"] for pattern,level in rows}
samples={(pattern,level,mode):[] for pattern,level in rows for mode in BINS}
with (ROOT/"samples.csv").open("w",newline="") as table,(ROOT/"timing.log").open("w") as log:
    writer=csv.writer(table,lineterminator="\n")
    writer.writerow(["trial","ordinal","pattern","level","mode","bytes","iterations","elapsed_ns"])
    ordinal=0
    for trial in range(1,6):
        order=rows if trial%2 else rows[::-1]
        for pattern,level in order:
            modes=tuple(BINS) if (trial+rows.index((pattern,level)))%2 else tuple(BINS)[::-1]
            for mode in modes:
                count=iterations[pattern,level]
                stdout=invoke(["taskset","-c",CPU,BINS[mode],"bench",pattern,level,count],log)
                actual_pattern,actual_level,size,actual_count,elapsed=parse(stdout)
                assert (actual_pattern,actual_level,actual_count)==(pattern,level,count)
                assert size==(ROOT/f"{mode}.{pattern}.l{level}.zst").stat().st_size
                ordinal+=1
                writer.writerow([trial,ordinal,pattern,level,mode,size,count,elapsed]); table.flush()
                samples[pattern,level,mode].append(elapsed)
                print(f"{trial} {ordinal} {pattern} l{level} {mode} iterations={count} ns={elapsed}",flush=True)
summary={}
with (ROOT/"paired.csv").open("w",newline="") as table:
    writer=csv.writer(table,lineterminator="\n")
    writer.writerow(["pattern","level","trial","before_ns","after_ns","before_over_after"])
    for pattern,level in rows:
        before=samples[pattern,level,"before"]; after=samples[pattern,level,"after"]
        ratios=[b/a for b,a in zip(before,after)]
        for trial,(b,a,ratio) in enumerate(zip(before,after,ratios),1):
            writer.writerow([pattern,level,trial,b,a,ratio])
        logs=[math.log(r) for r in ratios]; mean=statistics.mean(logs)
        half=2.7764451051977987*statistics.stdev(logs)/math.sqrt(5)
        summary[f"{pattern}.l{level}"]={"pattern":pattern,"level":level,"bytes":(ROOT/f"after.{pattern}.l{level}.zst").stat().st_size,"iterations":iterations[pattern,level],"before_ns":before,"after_ns":after,"paired_ratios":ratios,"geomean_ratio":math.exp(mean),"median_time_ratio":statistics.median(before)/statistics.median(after),"paired_log_t_95_ci":[math.exp(mean-half),math.exp(mean+half)],"worst_pair":min(ratios)}
summary["decision"]="pass" if all(s["geomean_ratio"]>=0.98 for s in summary.values()) else "reject"
summary["scope"]="12 complete public Vort level encode rows, 3 patterns, 1/2/8/19 levels, CPU15, 5 fixed paired rounds; existing exact iteration counts reused; no recalibration"
(ROOT/"summary.json").write_text(json.dumps(summary,indent=2)+"\n")
print(json.dumps(summary,indent=2),flush=True)
