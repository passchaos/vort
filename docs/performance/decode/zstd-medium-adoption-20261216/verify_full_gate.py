"""Verify the later terminal of the original frozen Medium full build gate."""
import hashlib
import json
from pathlib import Path


def main():
    package = Path(__file__).resolve().parent
    terminal = json.loads((package / 'full-gate-terminal.json').read_text())
    result = json.loads((package / 'result.json').read_text())
    capture = json.loads((package / 'archive.json').read_text())
    assert terminal['schema'] == 'vort.zstd-medium-full-gate-terminal.v1'
    assert terminal['tool'] == 'write_stdin' and terminal['session_id'] == 13147
    assert terminal['actual_returncode'] == 0 and terminal['terminal_verified']
    assert terminal['revision'] == '4097044eb6a18bf54d2b8d6682c46c0c6e9e9e0a'
    assert terminal['source_digest'] == result['source_digests']['combined']
    assert terminal['source_inputs'] == 3322
    assert terminal['source_fixture_reference_identity_revalidated']
    assert terminal['raw_archive_capture_gate_exit_code'] is None
    assert capture['full_gate_exit_code'] is None
    assert not terminal['performance_pass'] and not terminal['adopted']
    assert not result['performance_pass']
    assert terminal['stdout']['file'] == 'full-gate.stdout'
    output = (package / 'full-gate.stdout').read_bytes()
    assert len(output) == terminal['stdout']['bytes']
    assert hashlib.sha256(output).hexdigest() == terminal['stdout']['sha256']
    summaries = [line for line in output.decode().splitlines()
                 if line.startswith('Build Summary:')]
    assert summaries == [terminal['build_summary']]
    assert summaries[0] == (
        'Build Summary: 573/573 steps succeeded; '
        '6539/6541 tests passed (2 skipped)')
    assert terminal['steps_succeeded'] == terminal['steps_total'] == 573
    assert terminal['tests_passed'] == 6539 and terminal['tests_skipped'] == 2
    assert terminal['tests_passed'] + terminal['tests_skipped'] == terminal['tests_total'] == 6541
    assert terminal['root_tests_passed'] == 6280 and terminal['root_tests_skipped'] == 2
    assert terminal['root_tests_passed'] + terminal['root_tests_skipped'] == terminal['root_tests_total'] == 6282
    print('Original Medium full gate: actual exit 0, 573/573 steps, '
          '6539 passed and 2 skipped; matrix remains rejected.')


if __name__ == '__main__':
    main()
