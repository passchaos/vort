"""Bind existing uninstrumented samples to original ELF machine code and ranges."""
import argparse
from collections import Counter
import json
from pathlib import Path
import os

from mapping_kernel import Elf, disassembly, mappings, nm_symbols, require, resolve, samples, sha

FILES = {}
IDENTITIES = {'native': 'f49ded7f1bac72493c86eb47368d47cc3f9dd62c6436b62fa535dec92415989c',
              'libzstd': '8e36d14e2cae38855a61a5ffdbd645d3bf24ec5c6e29ea7216ec3e112c676e2b'}
NATIVE_FUNCTION = 'zstd.decodeFourStreamHuffmanReservoirNative'


def read(name):
    return json.loads(FILES[name])


def blob(name):
    require(name in FILES, 'missing archived profile file: '+name)
    return FILES[name]


def code_ranges(elves):
    result = []
    native = disassembly(blob('native-zstd.stdout'))
    ranges = [('eight_guards', 0x12b2700, 0x12b272c), ('eight_body_and_refill', 0x12b272c, 0x12b2bc5),
              ('five_guards', 0x12b2c40, 0x12b2c6c), ('five_body_and_refill', 0x12b2c6c, 0x12b2f45)]
    # Endpoints and conditional backwards edges come from the original binary.
    require('12b2700' in native[0x12b2bbf][1] and '12b2c40' in native[0x12b2f3f][1], 'Loop backedges changed')
    for name, start, end in ranges:
        require(start in native and end in native, 'Range is not at an instruction boundary')
        result.append(dict(role='native', name=name, start=start, end=end, function=NATIVE_FUNCTION,
                           code_sha256=sha(elves['native'].code(start, end))))
    for role, listing in [('native', native)]:
        for at, (code, _) in listing.items():
            require(elves[role].code(at, at + len(code)) == code, 'Disassembly differs from ELF bytes')
    for name in ['HUF_decompress4X1_usingDTable_internal_fast_asm_loop', 'HUF_decompress4X2_usingDTable_internal_fast_asm_loop']:
        listing = disassembly(blob('libzstd-' + name + '-disassembly.stdout'))
        require(listing, 'ASM disassembly missing')
        start = min(listing)
        returns = [at + len(code) for at, (code, ins) in listing.items() if ins.startswith('ret')]
        end = max(returns)
        nm_lines = blob('libzstd-symbols.stdout').decode().splitlines()
        aliases = [name, '_' + name]
        for alias in aliases:
            require(f'{start:016x} t {alias}' in nm_lines, 'Zero-sized ASM alias address differs')
        for at, (code, _) in listing.items():
            require(elves['libzstd'].code(at, at + len(code)) == code, 'ASM disassembly differs from ELF bytes')
        result.append(dict(role='libzstd', name=name, start=start, end=end, function=name, aliases=aliases,
                           code_sha256=sha(elves['libzstd'].code(start, end)), endpoint='last disassembled return, excludes alignment padding'))
    return result


def fractions(counter, denominator):
    return [dict(name=name, samples=count, period=period, fraction=period / denominator if denominator else None)
            for name, (count, period) in sorted(counter.items(), key=lambda v: (-v[1][1], v[0]))]


def accumulate(table, name, period):
    count, old = table.get(name, (0, 0))
    table[name] = (count + 1, old + period)


def analyze(files):
    global FILES
    FILES=files
    cache={}
    plan, selection = read('plan.json'), read('selection.json')
    paths = {'native': plan['profile_probe'], 'libzstd': plan['reference']['path']}
    elves = {}
    for role, path in paths.items():
        data = blob(role+'.elf')
        require(sha(data) == IDENTITIES[role], 'Original ELF identity changed')
        elves[role] = Elf(data)
        nm = nm_symbols(blob(role+'-symbols.stdout'))
        for symbol in elves[role].symbols:
            require(nm.get(symbol['name']) == (symbol['address'], symbol['size']), 'ELF function and original nm disagree')
    ranges = code_ranges(elves)
    result = {'schema': 'vort.zstd-current-path-profile-attribution.v1', 'identities': IDENTITIES,
              'machine_ranges': ranges, 'rows': {}, 'performance_claim': False,
              'scope': 'Self sample periods within each exact DSO; entire process includes startup, IO, validation and both codecs. Period weights are sampled events, not causal per-operation cycles, throughput or total runtime calls.'}
    all_linked = {}
    for row, selected in sorted(selection.items()):
        label = selected['first_qualified']
        require(label is not None, 'No qualified profile')
        receipt = json.loads(blob(label+'/receipt.json'))
        require(receipt['qualified'] and receipt['capture_exit'] == 0 and receipt['validated_full_output_and_guards'], 'Profile validation missing')
        require(sha(blob(label+'/perf.data')) == receipt['perf_data_sha256'], 'perf.data identity changed')
        sm = samples(blob(label+'/raw-samples.stdout'))
        mm = mappings(blob(label+'/raw-mmap-events.stdout'))
        dso, functions, loops, linked = {}, {'native': {}, 'libzstd': {}}, {'native': {}, 'libzstd': {}}, []
        no_function = {'native': 0, 'libzstd': 0}
        for s in sm:
            accumulate(dso, s['dso'], s['period'])
            roles = [role for role, path in paths.items() if s['dso'] == path]
            if not roles:
                continue
            role, = roles
            eligible=[m for m in mm if m['pid']==s['pid'] and m['dso']==s['dso'] and m['time']<=s['time'] and 'x' in m['flags'] and m['base']<=s['ip']<m['base']+m['length']]
            require(eligible,'sample has no preceding executable map')
            chosen=max(eligible,key=lambda m:(m['time'],m['ordinal']))
            key=(role,s['pid'],s['ip'],s['reported_symbol'],chosen['ordinal'],chosen['base'],chosen['offset'])
            if key not in cache:cache[key]=resolve(s,mm,elves[role])
            ip,bias,function=cache[key]
            regions = [r['name'] for r in ranges if r['role'] == role and r['start'] <= ip < r['end']]
            require(len(regions) <= 1, 'Overlapping machine ranges')
            # ASM functions have upstream zero-sized symbols; use verified disassembly endpoints.
            if function is None and regions:
                function = regions[0]
            if function is None:
                no_function[role] += 1
            else:
                aliases = [function]
                for r in ranges:
                    if r['role'] == role and r['function'] == function:
                        aliases.extend(r.get('aliases', []))
                require(any(s['reported_symbol'] == alias or s['reported_symbol'].startswith(alias + '+0x') for alias in aliases), f"Raw symbol disagrees at {role} {ip:x}: {s['reported_symbol']} versus {function}")
            accumulate(functions[role], function or '<no-sized-ELF-function>', s['period'])
            if regions:
                accumulate(loops[role], regions[0], s['period'])
            linked.append(s | dict(role=role, linked_ip=ip, load_bias=bias, exact_function=function, machine_range=regions[0] if regions else None))
        total_period = sum(s['period'] for s in sm)
        totals = {role: dso.get(path, (0, 0)) for role, path in paths.items()}
        for role, values in totals.items():
            require(sum(v[0] for v in functions[role].values()) == values[0] and
                    sum(v[1] for v in functions[role].values()) == values[1], 'Mapped target totals do not close')
        require(sum(v[0] for v in dso.values()) == len(sm) and sum(v[1] for v in dso.values()) == total_period, 'DSO totals do not close')
        row_result = dict(profile=label, samples=len(sm), period=total_period, dso=fractions(dso, total_period),
                          targets={role: dict(samples=values[0], period=values[1], no_sized_function_samples=no_function[role], functions=fractions(functions[role], values[1]),
                                              machine_ranges=fractions(loops[role], values[1])) for role, values in totals.items()},
                          mapped_target_samples=len(linked), unmapped_target_samples=0, sibling_busy=receipt['sibling_busy'])
        row_result['native_zstd_symbol_self_period'] = sum(v[1] for name, v in functions['native'].items() if name.startswith('zstd.'))
        result['rows'][row] = row_result
        all_linked[label] = linked
    return result, all_linked


