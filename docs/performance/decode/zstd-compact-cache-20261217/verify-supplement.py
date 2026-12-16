"""Replay the independent logical supplement using archived blobs only."""
import ast
import collections
import hashlib
import io
import json
import pathlib
import re
import sys
import types

MANIFEST_SHA = '3163398a8b94c440c90eb7619e57cac000b164ac3d4addd7a89464849c98b715'
RESULT_SHA = 'e7b0200d5cac14634cd29b5a335d3de733d98ed6b2eebef3ac8e51caab717308'


def require(ok, message):
    if not ok:
        raise ValueError(message)


def verify(package, original):
    root = package / 'supplement/compact-logical-relocation'
    checksum_bytes = (root / 'SHA256SUMS').read_bytes()
    require(hashlib.sha256(checksum_bytes).hexdigest() == MANIFEST_SHA, 'Logical supplement checksum manifest pin')
    lines = checksum_bytes.decode().splitlines()
    require(len(lines) == 37, 'Logical supplement original member count')
    names = set()
    for line in lines:
        digest, name = line.split(None, 1)
        name = name.lstrip('*')
        path = pathlib.PurePosixPath(name)
        require(not path.is_absolute() and '..' not in path.parts and name not in names, 'Supplement member safety')
        names.add(name)
        require(hashlib.sha256((root / name).read_bytes()).hexdigest() == digest, 'Supplement checksum: ' + name)
    require({str(path.relative_to(root)) for path in root.rglob('*') if path.is_file()} == names | {'SHA256SUMS'},
            'Supplement has extra or missing members')
    result_bytes = (root / 'result.json').read_bytes()
    require(hashlib.sha256(result_bytes).hexdigest() == RESULT_SHA, 'Independent logical result pin')

    class OfflinePath(pathlib.PosixPath):
        def read_bytes(self):
            path = str(self)
            if path.startswith(('/home/passchaos/project-z/', '/tmp/vort-')) and not (
                    path == str(root) or path.startswith(str(root) + '/')):
                return original(path).read_bytes()
            return super().read_bytes()

        def resolve(self, strict=False):
            require(self.is_absolute(), 'Supplement paths must be absolute')
            return self

    captured = io.StringIO()

    def capture(*values, sep=' ', end='\n', **kwargs):
        captured.write(sep.join(map(str, values)) + end)

    namespace = dict(ROOT=OfflinePath(root), pathlib=types.SimpleNamespace(Path=OfflinePath),
                     collections=collections, hashlib=hashlib, json=json, re=re, sys=sys, types=types, print=capture)
    audit_tree = ast.parse((root / 'audit.py').read_text())
    selected = [node for node in audit_tree.body if isinstance(node, ast.FunctionDef) or (
        isinstance(node, ast.Assign) and any(isinstance(target, ast.Name) and target.id == 'STAT_KEYS'
                                             for target in node.targets))]
    exec(compile(ast.fix_missing_locations(ast.Module(body=selected, type_ignores=[])), str(root / 'audit.py'), 'exec'), namespace)
    namespace['h'] = namespace['load_parser']('wire_headers')
    namespace['v'] = namespace['load_parser']('verify_widths')
    namespace['main']()
    require(captured.getvalue().encode() == result_bytes, 'Original logical model AST replay bytes differ')
    # Execute the original pure verification statements, stopping before its Python subprocess replay.
    check_namespace = dict(ROOT=OfflinePath(root), pathlib=types.SimpleNamespace(Path=OfflinePath),
                           hashlib=hashlib, json=json)
    verification_nodes = []
    for node in ast.parse((root / 'verify.py').read_text()).body:
        if isinstance(node, ast.Import):
            continue
        if isinstance(node, ast.Assign) and any(isinstance(target, ast.Name) and target.id == 'ROOT' for target in node.targets):
            continue
        if isinstance(node, ast.Assign) and any(isinstance(target, ast.Name) and target.id == 'replay' for target in node.targets):
            break
        verification_nodes.append(node)
    exec(compile(ast.fix_missing_locations(ast.Module(body=verification_nodes, type_ignores=[])),
                 str(root / 'verify.py'), 'exec'), check_namespace)
    require(check_namespace['agreements'] == 322, 'Original census prefix agreement count')
    result = json.loads(result_bytes)
    require(result['native_execution'] is False and result['timing_execution'] is False
            and result['performance_claim_eligible'] is False, 'Logical-only claim scope')
    params = json.loads((root / 'parameters.json').read_bytes())
    provenance = params['provenance']
    require(provenance['managed_scope_actual_returncode'] == 1 and provenance['managed_scope_complete'] is False
            and provenance['managed_scope_target_started'] is False and provenance['managed_scope_target_gm'] is None
            and provenance['managed_scope_target_ci95'] is None and provenance['managed_scope_two_window_complete_rows'] == 0,
            'Logical supplement changed original interrupted state')
    require(hashlib.sha256(original(provenance['original_manifest_path']).read_bytes()).hexdigest()
            == provenance['original_manifest_sha256'], 'Logical model manifest content pin')
    require(hashlib.sha256(original(provenance['managed_summary_path']).read_bytes()).hexdigest()
            == provenance['managed_summary_sha256'], 'Logical model original execution summary pin')
    require(hashlib.sha256(original(provenance['prepared_child_receipt_path']).read_bytes()).hexdigest()
            == provenance['prepared_child_receipt_sha256'], 'Logical model child lifecycle receipt pin')
    return dict(schema='vort.compact-logical-supplement-offline-verification.v1', verified=True,
                original_checksums_verified=37, distributed_files=38, checksum_manifest_sha256=MANIFEST_SHA,
                result_sha256=RESULT_SHA, original_model_ast_replay_bytes_equal=True,
                original_census_prefix_rows_exactly_agreed=322, independent_ring_terminal_receipts_checked=4,
                independent_ring_differential_receipts_checked=2, original_paths_read_live=False,
                native_execution=False, subprocess_execution=False, timing_execution=False, performance_claim=False,
                logical_model_decodes=161, actual_sao_prepared_decodes=9)
