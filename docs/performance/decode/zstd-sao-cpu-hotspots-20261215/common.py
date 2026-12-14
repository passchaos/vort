"""Fixed SAO raw-IP profile contracts and strict self-period parsing."""
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess

PROBE_SHA = 'f49ded7f1bac72493c86eb47368d47cc3f9dd62c6436b62fa535dec92415989c'
WIRE_SHA = 'ec78b8b8e9b0beb9c61083f508f10a193555e99fc77e87b137434892eb47d9f8'
ORDER = [(life, draw) for draw in range(3) for life in ('cold', 'prepared')]
MAX_TEXT = 32 * 1024**2


def require(value, message):
    if not value:
        raise ValueError(message)


def sha(data):
    return hashlib.sha256(data).hexdigest()


def read(path):
    return json.loads(Path(path).read_bytes())


def write(path, value):
    with Path(path).open('x') as output:json.dump(value, output, indent=2, sort_keys=True); output.write('\n')


def origin_path(value=None):
    return value.resolve(strict=True) if value else Path(Path('/tmp/vort-zstd-sao-cpu-diagnosis-current').read_text().strip())


def plan_check(plan, frozen):
    require(plan['schema'] == 'vort.zstd-sao-cpu-profile-plan.v1' and plan['codec_cpu'] == 11 and plan['observer_cpu'] == 0 and
            plan['iterations'] == 100 and plan['rounds'] == 6 and plan['warmup'] == 2 and plan['draws_per_lifecycle'] == 3 and
            [(x['lifecycle'], x['draw']) for x in plan['order']] == ORDER and plan['no_retries_or_best_draw_selection'] is True,
            'Fixed six-draw profiling plan changed')
    require(plan['event'] == 'cycles:u' and plan['frequency'] == 997 and plan['call_graph'] == 'lbr' and
            plan['raw_ip_decode'] == ['perf', 'script', '-G', '-F', 'period,ip,sym,dso'] and frozen['probe_sha256'] == PROBE_SHA,
            'Raw-IP profiling command or native identity changed')
    for life in ('cold', 'prepared'):
        fixture = plan['task_templates'][life]['fixture']
        require(fixture['key'] == 'zstd/sao/full/3' and fixture['input_bytes'] == 7251944 and
                fixture['encoded_bytes'] == 5527504 and fixture['encoded_sha256'] == WIRE_SHA, 'Current SAO wire differs')


def terminal(origin):
    state = read(origin / 'state.json')
    require(state['terminal'] is True and state['phase'] == 'complete' and
            (origin / 'run.exit').read_text().strip() == '0', 'Profile capture is not terminal zero')
    return state


def parse_raw(text):
    rows = []
    for line in text.splitlines():
        if not line.strip():continue
        match = re.fullmatch(r'\s*(\d+)\s+(?:0x)?([0-9a-fA-F]+)\s+(.*?)\s+\((.*)\)\s*', line)
        require(match is not None and int(match[1]) > 0, 'Invalid raw sample-IP row: ' + line)
        rows.append({'period': int(match[1]), 'ip': hex(int(match[2], 16)), 'symbol': match[3], 'dso': match[4]})
    require(bool(rows), 'No raw sample-IP rows')
    return rows


def recorded_samples(stderr):
    values = re.findall(r'([\d,]+) samples\)', stderr)
    require(len(values) == 1, 'perf stderr does not identify one exact captured sample count')
    return int(values[0].replace(',', ''))


def capture(argv, prefix):
    write(str(prefix) + '.command.json', argv)
    with Path(str(prefix) + '.stdout').open('xb') as stdout, Path(str(prefix) + '.stderr').open('xb') as stderr:
        process = subprocess.run(argv, stdout=stdout, stderr=stderr)
    with Path(str(prefix) + '.exit').open('x') as output:output.write(str(process.returncode) + '\n')
    require(process.returncode == 0, 'Static decode command failed: ' + str(prefix))
    require(Path(str(prefix) + '.stdout').stat().st_size <= MAX_TEXT, 'Static text output exceeds bound')
    return Path(str(prefix) + '.stdout').read_text()
