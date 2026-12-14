"""Sum raw sample-IP self periods and conservative inline source contexts."""
import argparse
import collections
import os
from pathlib import Path
import subprocess

from common import ORDER, PROBE_SHA, origin_path, parse_raw, plan_check, read, recorded_samples, require, sha, terminal, write
from mapping import attribute, parse_addr2line


def mapping_load(folder):
    plan = read(folder / 'mapping-plan.json'); result = {}
    require(plan['probe_sha256'] == PROBE_SHA and plan['elf_type'] == 'ET_EXEC', 'Address map bound to wrong native binary')
    for chunk in plan['chunks']:
        prefix = folder / chunk['prefix']
        require(Path(str(prefix) + '.exit').read_text().strip() == '0', 'addr2line did not terminate successfully')
        mapped = parse_addr2line(Path(str(prefix) + '.stdout').read_text())
        require(set(mapped) == set(chunk['ips']) and not set(mapped) & set(result), 'Address-map chunk coverage differs')
        result.update(mapped)
    require(set(result) == set(plan['all_unique_native_sample_ips']), 'Address map omitted native sample PCs')
    return result, plan


def table(counter, denominator, key, percentage='pct_native_binary'):
    return [{key: name, 'periods': value[0], 'samples': value[1], percentage: 100 * value[0] / denominator}
            for name, value in sorted(counter.items(), key=lambda item: (-item[1][0], str(item[0])))]


def summarize(rows, label, frozen, mapping, rules):
    dsos = collections.defaultdict(lambda: [0, 0]); native = collections.defaultdict(lambda: [0, 0])
    library = collections.defaultdict(lambda: [0, 0]); pcs = collections.defaultdict(lambda: [0, 0])
    for row in rows:
        dsos[row['dso']][0] += row['period']; dsos[row['dso']][1] += 1
        if row['dso'] == frozen['probe']:
            native[row['symbol']][0] += row['period']; native[row['symbol']][1] += 1
            pcs[(row['ip'], row['symbol'])][0] += row['period']; pcs[(row['ip'], row['symbol'])][1] += 1
        elif row['dso'] == frozen['references']['zstd']['path']:
            library[row['symbol']][0] += row['period']; library[row['symbol']][1] += 1
    denominator, native_samples = dsos[frozen['probe']]; require(denominator > 0, 'No native self periods')
    groups = collections.defaultdict(lambda: [0, 0]); contexts = collections.defaultdict(lambda: [0, 0])
    ip_rows, decoder_periods, decoder_samples = [], 0, 0
    for (ip, symbol), (periods, samples) in sorted(pcs.items(), key=lambda item: (-item[1][0], item[0])):
        source = attribute(ip, symbol, mapping[ip], rules)
        groups[source['group']][0] += periods; groups[source['group']][1] += samples
        if source['decoder_only']:decoder_periods += periods; decoder_samples += samples
        for context in {x['id'] for x in source['source_context']}:
            contexts[context][0] += periods; contexts[context][1] += samples
        ip_rows.append({'ip': ip, 'symbol': symbol, 'periods': periods, 'samples': samples,
                        'pct_native_binary': 100 * periods / denominator, 'source': source})
    lib_groups = collections.defaultdict(lambda: [0, 0]); lib_total = dsos[frozen['references']['zstd']['path']][0]
    for symbol, value in library.items():
        group = next((name for name in ('HUF', 'FSE', 'ZSTD', 'XXH') if symbol.startswith(name)), 'other')
        lib_groups[group][0] += value[0]; lib_groups[group][1] += value[1]
    generic = [item for item in ip_rows if item['source']['native_symbol_flags'].get('GenericSplit')]
    return {'label': label, 'samples_all_dsos': len(rows), 'periods_all_dsos': sum(x[0] for x in dsos.values()),
        'native_binary_periods': denominator, 'native_binary_samples': native_samples,
        'libzstd_periods': lib_total, 'libzstd_samples': dsos[frozen['references']['zstd']['path']][1],
        'decoder_source_classified_periods': decoder_periods, 'decoder_source_classified_samples': decoder_samples,
        'dso_totals': [{'dso': name, 'periods': p, 'samples': n} for name, (p, n) in sorted(dsos.items(), key=lambda item: -item[1][0])],
        'native_symbols': table(native, denominator, 'symbol'), 'native_sample_ip_table': ip_rows,
        'source_groups': table(groups, denominator, 'group'), 'source_contexts': table(contexts, denominator, 'context'),
        'libzstd_symbols': table(library, lib_total or 1, 'symbol', 'pct_libzstd'),
        'libzstd_symbol_groups': table(lib_groups, lib_total or 1, 'group', 'pct_libzstd'),
        'GenericSplit_native_self_periods': sum(x['periods'] for x in generic),
        'GenericSplit_native_self_samples': sum(x['samples'] for x in generic),
        'denominator': 'native all-binary self periods including harness; decoder source subset separately labeled',
        'source_context_is_exact_component_cycles': False, 'inclusive_LBR_attribution': False,
        'static_eligible_blocks_are_runtime_hits': False, 'memcpy_caller_cost_inferred': False}


def source_bind(mapping, frozen, root, snapshots):
    bindings, observed = {}, {}
    snapshots.mkdir(parents=True, exist_ok=True)
    for frame in (frame for frames in mapping.values() for frame in frames):
        path = frame.get('path')
        if not path or path in bindings:continue
        relative = next((path[path.index(marker) + 1:] for marker in ('/src/', '/tools/') if marker in path), None)
        if relative is None and path.startswith(('src/', 'tools/')):relative = path
        if relative is not None:
            if relative not in observed:
                command = ['git', 'show', frozen['source']['revision'] + ':' + relative]
                baseline = subprocess.run(command, cwd=root, capture_output=True)
                if baseline.returncode == 0:
                    current = (root / relative).read_bytes()
                    require(current == baseline.stdout, 'Main mapped source differs from frozen native source: ' + relative)
                    output = snapshots / relative; output.parent.mkdir(parents=True, exist_ok=True)
                    if output.exists():require(output.read_bytes() == current, 'Immutable mapped source snapshot drifted')
                    else:
                        with output.open('xb') as file:file.write(current)
                    observed[relative] = {'relative_path': relative, 'sha256': sha(current),
                        'frozen_revision': frozen['source']['revision'], 'git_command': command, 'git_exit': 0,
                        'mode': 'frozen_git_source_match'}
                else:observed[relative] = {'mode': 'path_context_only', 'compiled_source_digest_unavailable': True}
            bindings[path] = observed[relative]
        else:
            bindings[path] = {'mode': 'path_context_only', 'compiled_source_digest_unavailable': True}
    return bindings


def main(args):
    os.sched_setaffinity(0, {0}); origin = origin_path(args.origin); terminal(origin)
    plan, frozen = read(origin / 'plan.json'), read(origin / 'frozen.json'); plan_check(plan, frozen)
    mapping, map_plan = mapping_load(args.symbolized); rules = read(args.rules)
    require(rules['source_basis']['probe_sha256'] == PROBE_SHA, 'Source rules bound to wrong binary')
    require((origin / 'source-equivalence.exit').read_text().strip() == '0' and
            (origin / 'source-equivalence.diff').read_bytes() == b'', 'Main source equivalence failed')
    bindings = source_bind(mapping, frozen, args.source_root, args.out.parent / 'source-snapshots')
    results, seen = [], set()
    for life, draw in ORDER:
        label = life + '-draw' + str(draw); text = (args.decoded / (label + '.stdout')).read_text()
        rows = parse_raw(text); require(len(rows) == recorded_samples((origin / (label + '.log')).read_text()), 'Raw sample count changed')
        seen.update(row['ip'] for row in rows if row['dso'] == frozen['probe'])
        results.append(summarize(rows, label, frozen, mapping, rules))
    require(seen == set(mapping), 'Native address map coverage differs from six draws')
    write(args.out, {'schema': 'vort.zstd.sao-self-profile-analysis.v1', 'draws': results,
        'probe_sha256': PROBE_SHA, 'inline_mapping': mapping, 'mapping_plan': map_plan, 'source_bindings': bindings,
        'source_rules': rules, 'all_six_draws_preserved': True, 'retry_or_draw_selection': False,
        'startup_validation_harness_included': True, 'throughput_adoption_claim': False, 'source_or_probe_executions': 0})
    print('complete analysis', len(results), 'draws', len(mapping), 'unique native PCs')


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--origin', type=Path)
    parser.add_argument('--decoded', type=Path, required=True)
    parser.add_argument('--symbolized', type=Path, required=True)
    parser.add_argument('--rules', type=Path, default=Path(__file__).resolve().parent / 'source-group-rules.json')
    parser.add_argument('--source-root', type=Path, required=True)
    parser.add_argument('--out', type=Path, required=True)
    main(parser.parse_args())
