#!/usr/bin/env python3
"""Offline verification of the frozen aborted Short12 pilot.

All original absolute paths are metadata. The loader materializes pilot/,
managed/, worker/experiment/ and supplies shared SHA256 -> cached Path blobs.
Only the original window() with replay=True is evaluated. No native program,
live source path, collect(), paired-row aggregate, GM, CI, or full gate runs.
"""
import argparse
import ast
import hashlib
import json
import math
from pathlib import Path, PurePosixPath
import re
import statistics
import struct
from types import SimpleNamespace

PILOT = "/tmp/vort-zstd-dense-shortcopy-pilot-20261216"
MANAGED = "/tmp/vort-zstd-dense-shortcopy-managed-20261217"
WORKER = "/home/passchaos/project-z/vort-zstd-dense-shortcopy-20261216"
MEDIUM = "/tmp/vort-medium-adoption-20261216/current-matrix"
BOUNDARY = "/tmp/vort-zstd-dense-prepared-pilot-20261216"
RUN = "runs/20261216T162312.565065Z-1801467"
PARTIAL = "zstd_nci_1048576_19_cold/0/0/4"
ROLES = ("main", "boundary", "short")
CONTRASTS = {"short/main": ("short", "main"), "short/boundary": ("short", "boundary"), "boundary/main": ("boundary", "main")}
WORKER_DIGEST = "244e0f12117220a7217dce3c307f91176249921237f21d8969fd86abe5bb7718"
PATCH_SHA = "af041f01cc6b4e4c5dfb18de1ef02e711ba6f98470b2efd477520ce349682e92"
PLAN_SHA = "abd34142b38889cd48f5b3ffe1f8d51db5774e71823fc67da1be7a31d1566216"
PUBLIC_SHA = "1b449a8674d85f5f7d15bfab3c8de953f8dee23d868298a1d8b04a95eb8fca04"
WINDOW_AST_SHA = "5232a9c340596ef1c6b7123930c9ac4dbf7543c771fd316e97330624f2b653c5"
IMAGES = {"main": "826521879408888ba24e5fca1d328d1d19299c886b2ae739fa9376694a4370b0", "boundary": "bd609fbc2d152d9c7ede07c40f447a61edd196d662650a4a30f637f25581f477", "short": "f500a3b99c54e60266e46cfa283906dad82e949bdd6709fe15eb64ac1423212d"}
SOURCE_COUNTS = {"main": 3319, "boundary": 3322, "short": 3326}
SOURCE_DIGESTS = {"main": "0737bad39e6ed395b5dded1153c22c6952c86c5738cfdb03bc1b24bfb664c794", "boundary": "8c57d280643b34f7a7119a393179f16c985050b521db280d2e8674a6db529f19", "short": WORKER_DIGEST}
DELTA = [
    "src/zstd.zig",
    "src/zstd/sequence/dense_prepared.zig",
    "src/zstd/sequence/dense_shortcopy.zig",
    "src/zstd/sequence/dense_shortcopy_boundary_tests.zig",
    "src/zstd/sequence/dense_shortcopy_mature_tests.zig",
    "src/zstd/sequence/dense_shortcopy_no_short.zig"
]
NAMES = [
    "zstd.test_0",
    "zstd.test.Zstd prepared Dense real wire preserves backing state and capacity errors",
    "zstd.test.Zstd prepared Dense grouped ungrouped tail and repcode boundaries",
    "zstd.test.Zstd prepared Dense preparation declines preserve undefined state",
    "zstd.test.Zstd prepared Dense shortcopy periodic rounded window guards",
    "zstd.test.Zstd prepared Dense shortcopy chained initialized history",
    "zstd.test.Zstd prepared Dense shortcopy no-short boundary oracle",
    "zstd.decode.budget.test_0",
    "io.requested_heap_budget.test_0",
    "tests.zstd_stream_counter_contracts.test_0",
    "tests.zstd_large_history_contracts.test_0",
    "zstd.incremental.encoder.frame.test_0",
    "tests.zstd_hq_search_contracts.test_0",
    "zstd.match.hq_tree.test_0",
    "zstd.match.hq_parser.test_0",
    "zstd.match.lazy2.test_0",
    "zstd.match.hq_parser.tests.test_0",
    "zstd.match.hq_parser.frontier_parser.test_0"
]
SCRIPT_SHA = {
    "helpers/evidence.py": "99964c4902808177fc9bd8346aa98fc94767d3efb2fdc6aa9b5f8663b15e5458",
    "helpers/matrix.py": "6fe4d34d115f5dc38e98e8b72fd528d76e9da38c98552de89cdc0a99fab21ae9",
    "helpers/pmu_evidence.py": "94b4eb5dcaf25cf446e8c56faf823246aec5aaa841f34d6dc3aef2f8f140a9e0",
    "screen.py": "c9084002c5c04b6828469b90ab324b28095ee929a23464eb272b4f4a34218673",
    "sampling.py": "01f9a0d5e791722ab35814351dc7071e3d62e4c73824fa99251999e784c3899b",
    "scope.py": "5a7cf80e4feb70c59c4de79a099f652d1e8612f635a68ec9289f5768222d6996",
    "protocol-source.py.txt": "a8ebf1816dfa791dba22365eda001226b3972cdeeae7ef16edc3d2e533b6ec31"
}

def require(condition, message):
    if not condition:
        raise ValueError(message)

def digest(data):
    return hashlib.sha256(data).hexdigest()

def json_digest(value):
    return digest(json.dumps(value, sort_keys=True).encode())

def valid_sha(value):
    return isinstance(value, str) and re.fullmatch(r"[0-9a-f]{64}", value) is not None

def logical_name(value):
    require(isinstance(value, str) and value and not any(c in value for c in "\\\0\r\n"), "Invalid logical member")
    p = PurePosixPath(value)
    require(not p.is_absolute() and ".." not in p.parts and str(p) == value,
            "Unsafe or noncanonical logical member: " + value)
    return p

class MetadataPath(PurePosixPath):
    """Frozen absolute paths are canonical metadata, never filesystem queries."""

    def resolve(self, *args, **kwargs):
        require(self.is_absolute() and ".." not in self.parts, "Noncanonical captured path")
        return self

def forbidden(*args, **kwargs):
    raise ValueError("Offline verifier forbids live reads, native execution, and writes")

class Payload:
    def __init__(self, root, manifest, shared_blobs):
        self.root = Path(root).absolute()
        self.manifest = manifest
        self.shared = shared_blobs
        self.files = manifest["files"]
        self.originals = manifest["originals"]
        self.checked = set()
        require(isinstance(self.files, dict) and self.files, "Missing member inventory")
        require(isinstance(self.originals, dict), "Missing original-byte identities")
        require(not self.root.is_symlink(), "Payload root must not be a symlink")

    def blob_path(self, sha):
        if sha not in self.shared:
            return self.physical("blobs/" + sha)
        value = self.shared[sha]
        if isinstance(value, dict):
            value = value.get("path", value.get("cached_path"))
        require(isinstance(value, (str, Path)), "Invalid canonical provider cached blob path")
        return Path(value)

    def physical(self, name):
        p = self.root
        for part in logical_name(name).parts:
            p = p / part
            require(not p.is_symlink(), "Symlink in materialized payload: " + name)
        return p

    def read(self, name):
        require(name in self.files, "Unlisted payload member: " + name)
        record = self.files[name]
        require(type(record["bytes"]) is int and record["bytes"] >= 0, "Invalid byte count")
        require(valid_sha(record["sha256"]) and record["blob"] == record["sha256"],
                "Invalid content identity for " + name)
        data = self.physical(name).read_bytes()
        require(len(data) == record["bytes"] and digest(data) == record["sha256"],
                "Payload bytes changed: " + name)
        return data

    def json(self, name):
        return json.loads(self.read(name))

    def sha(self, name):
        return digest(self.read(name))

    def blob(self, sha):
        require(valid_sha(sha), "Invalid blob digest")
        if sha in self.checked:
            return
        p = self.blob_path(sha)
        require(not p.is_symlink() and p.is_file(), "Missing captured blob " + sha)
        require(digest(p.read_bytes()) == sha, "Captured blob bytes changed " + sha)
        self.checked.add(sha)

    def original(self, path, expected=None, size=None):
        require(path in self.originals, "Missing captured original bytes: " + path)
        record = self.originals[path]
        sha = record.get("sha256", record.get("sha"))
        require(valid_sha(sha) and (expected is None or sha == expected),
                "Original content identity mismatch: " + path)
        require(type(record["bytes"]) is int and record["bytes"] >= 0, "Invalid original size")
        require(size is None or record["bytes"] == size, "Original size mismatch: " + path)
        if record.get("member"):
            data = self.read(record["member"])
            require(digest(data) == sha, "Original member identity changed")
        else:
            self.blob(sha)
            data = self.blob_path(sha).read_bytes()
        require(len(data) == record["bytes"], "Captured original byte count mismatch")
        return data

    def original_sha(self, path, expected):
        return digest(self.original(path, expected))

    def by_original(self, path):
        record = self.originals.get(path, {})
        if record.get("member"):
            return self.read(record["member"])
        for prefix, logical in ((PILOT, "pilot"), (MANAGED, "managed"), (WORKER, "worker")):
            if path.startswith(prefix + "/"):
                member = logical + path[len(prefix):]
                if member in self.files:
                    return self.read(member)
        return self.original(path)

    def verify_inventory(self):
        for name in self.files:
            self.read(name)
        for top in ("pilot", "managed", "worker"):
            actual = {str(p.relative_to(self.root)) for p in self.physical(top).rglob("*") if p.is_file()}
            declared = {n for n in self.files if n.startswith(top + "/")}
            require(actual == declared, "Unlisted or missing materialized " + top + " members")
        for path in self.originals:
            self.original(path)

def functions(data, names, namespace):
    parsed = ast.parse(data)
    selected = [n for n in parsed.body if isinstance(n, ast.FunctionDef) and n.name in names]
    require({n.name for n in selected} == set(names), "Frozen function missing")
    module = ast.Module(body=selected, type_ignores=[])
    exec(compile(module, "<captured-offline-functions>", "exec"), namespace)
    return {n.name: ast.dump(n, include_attributes=False) for n in selected}

def terminal(payload, name, prefix, expected_argv, code=0, exit_name=None):
    record = payload.json(name)
    require(record["returncode"] == code and record["argv"] == expected_argv,
            "Actual terminal argv/returncode mismatch: " + name)
    for side in ("stdout", "stderr"):
        require(record[side + "_sha256"] == payload.sha(prefix + side), "Terminal output changed: " + name)
    if exit_name:
        require(payload.read(exit_name).decode().strip() == str(code), "Actual exit record mismatch")
    return record

def discovery_names(data):
    offset, found = 0, []
    while offset < len(data):
        require(len(data) - offset >= 8, "Truncated discovery header")
        tag, size = struct.unpack_from("<II", data, offset)
        offset += 8
        require(size <= len(data) - offset, "Truncated discovery body")
        body = data[offset:offset + size]
        offset += size
        if tag == 3:
            require(len(body) >= 8, "Truncated discovery metadata")
            string_len, count = struct.unpack_from("<II", body)
            require(count == 18 and 8 + count * 8 <= len(body), "Wrong discovery metadata extent")
            indices = struct.unpack_from("<" + "I" * count, body, 8)
            strings = body[8 + count * 8:]
            require(len(strings) == string_len, "Wrong discovery string extent")
            names = []
            for index in indices:
                require(index < len(strings) and b"\0" in strings[index:], "Invalid discovery string offset")
                names.append(strings[index:].split(b"\0", 1)[0].decode())
            found.append(names)
    require(len(found) == 1, "Missing or duplicate named discovery")
    return found[0]


def replay_namespace(payload, plan):
    for name, sha in SCRIPT_SHA.items():
        require(payload.sha("pilot/" + name) == sha, "Frozen offline replay script changed: " + name)
    ns = dict(json=json, hashlib=hashlib, math=math, statistics=statistics, Path=MetadataPath,
              SCOPE=plan["scope"], ROLES=ROLES, CONTRASTS=CONTRASTS, ROOT=payload.physical("pilot"),
              subprocess=SimpleNamespace(run=forbidden), write=forbidden, sha256=forbidden,
              activity=forbidden, environment=forbidden, sibling=forbidden,
              ensure_compilers_inactive=forbidden, bootstrap_log_mean=forbidden, gm=forbidden)

    def read(path):
        return payload.json(str(Path(path).relative_to(payload.root)))

    def sha_file(path):
        return payload.sha(str(Path(path).relative_to(payload.root)))

    ns.update(read=read, sha_file=sha_file)
    functions(payload.read("pilot/helpers/pmu_evidence.py"), ["require", "u64", "validate_pmu"], ns)
    functions(payload.read("pilot/helpers/evidence.py"),
              ["require", "positive_integer", "median", "reference_files", "validate_report"], ns)
    functions(payload.read("pilot/helpers/matrix.py"),
              ["arguments", "task_id", "child_total_ns", "least_delayed_child"], ns)
    functions(payload.read("pilot/screen.py"), ["configuration", "verified_child"], ns)
    functions(payload.read("pilot/scope.py"), ["rotations"], ns)
    original = functions(payload.read("pilot/protocol-source.py.txt"), ["window"], dict(ns))
    current = functions(payload.read("pilot/sampling.py"), ["window"], ns)
    require(current == original and digest(current["window"].encode()) == WINDOW_AST_SHA,
            "Original Huf three-role window AST changed")
    proof = payload.json("pilot/protocol-proof.json")
    require(proof["source_sha256"] == SCRIPT_SHA["protocol-source.py.txt"] and
            proof["window_ast_sha256"] == WINDOW_AST_SHA and proof["window_selection_ci_source_preserved"] is True,
            "Protocol AST preservation receipt changed")
    return ns


def verify_sources(payload, plan, frozen):
    states = plan["source_states"]
    require(set(states) == set(ROLES), "Three source roles missing or added")
    for role, state in states.items():
        hashes = state["sha256"]
        require(len(hashes) == SOURCE_COUNTS[role] and {"src/root.zig", "build.zig", "build.zig.zon"} <= set(hashes),
                "Complete source inventory count/scope changed: " + role)
        calculated = json_digest(hashes) if role == "short" else json_digest({k: v for k, v in state.items() if k != "digest"})
        require(state["digest"] == calculated == SOURCE_DIGESTS[role], "Canonical source digest changed: " + role)
        require(len(state["dependency"]["sha256"]) == 18 and state["dependency"] == states["short"]["dependency"],
                "Complete Vail inputs changed: " + role)
        for name, sha in hashes.items():
            logical_name(name)
            payload.original(str(MetadataPath(state["root"]) / name), sha)
        for name, sha in state["dependency"]["sha256"].items():
            logical_name(name)
            payload.original(str(MetadataPath(state["dependency"]["root"]) / name), sha)
    worker = payload.json("worker/experiment/candidate-source-state.json")
    require(worker["digest"] == WORKER_DIGEST == json_digest(worker["sha256"]) and worker["sha256"] == states["short"]["sha256"] and
            worker["vail_inputs"] == states["short"]["dependency"], "Original worker source content changed")
    expected_sources = states | dict(worker_candidate=dict(root=WORKER, revision=worker["base"], digest=WORKER_DIGEST,
                        sha256=worker["sha256"], dependency=worker["vail_inputs"], allowed_delta=DELTA))
    require(payload.manifest["sources"] == expected_sources, "Manifest complete three-role/original-worker inventories changed")
    snapshot = plan["input_snapshot"]
    expected_source_files = {str(MetadataPath(states["short"]["root"]) / n): sha for n, sha in worker["sha256"].items()}
    expected_source_files.update({str(MetadataPath(worker["vail_inputs"]["root"]) / n): sha
                                 for n, sha in worker["vail_inputs"]["sha256"].items()})
    require(snapshot["short_source_digest"] == WORKER_DIGEST and snapshot["source_files"] == expected_source_files and
            snapshot["probes"] == plan["probes"] and snapshot == payload.json("pilot/input-binding.json"),
            "Short complete source/ELF binding changed")
    assets = {}
    for fixture in frozen["fixtures"]:
        for pk, hk, sk in (("input_path", "input_sha256", "input_bytes"), ("encoded_input_path", "encoded_sha256", "encoded_bytes")):
            data = payload.original(fixture[pk], fixture[hk], fixture[sk])
            if pk == "input_path":
                require(data and data[0] == fixture["input_first_byte"], "Frozen fixture first byte changed")
            assets[fixture[pk]] = fixture[hk]
    require(len(assets) == 108, "Expected 108 distinct frozen fixture files")
    for reference in frozen["references"].values():
        for path, sha in reference["file_sha256"].items():
            payload.original(path, sha)
            assets[path] = sha
    require(snapshot["assets"] == assets and len(assets) == 109, "Frozen fixture/reference asset binding changed")
    for role, image in plan["probes"].items():
        require(image["sha256"] == IMAGES[role] and payload.original(image["path"], IMAGES[role])[:4] == b"\x7fELF",
                "Captured role ELF bytes changed: " + role)


def verify_worker(payload, plan):
    worker = payload.json("worker/experiment/candidate-source-state.json")
    require(worker["delta_from_frozen_boundary"] == DELTA and worker["base"] == "4097044eb6a18bf54d2b8d6682c46c0c6e9e9e0a",
            "Original Short worker base/delta changed")
    boundary = plan["source_states"]["boundary"]["sha256"]
    require(sorted(n for n in set(boundary) | set(worker["sha256"]) if boundary.get(n) != worker["sha256"].get(n)) == DELTA,
            "Short source has changes outside the six-file increment")
    require(payload.sha("worker/experiment/candidate.patch") == PATCH_SHA == plan["worker_patch_sha256"], "Short patch identity changed")
    patch = payload.read("worker/experiment/candidate.patch").decode()
    require(re.findall(r"^\+\+\+ b/(\S+)$", patch, re.M) == DELTA, "Short patch file scope changed")
    for name in DELTA:
        require(payload.sha("worker/experiment/final-source/" + name) == worker["sha256"][name], "Final source bytes changed")
    for directory, cpu in (("baseline-final", "x86_64"), ("skylake-final", "skylake+pku+sgx")):
        base = "worker/experiment/" + directory + "/"
        original = WORKER + "/experiment/" + directory
        argv = ["taskset", "-c", "0,8", "zig", "build", "-j2", "test-zstd", "-Dzstd-test-filter=Zstd prepared Dense",
                "-Dtarget=x86_64-linux-gnu", "-Dcpu=" + cpu, "-Doptimize=ReleaseSafe", "--cache-dir", original + "/cache",
                "--global-cache-dir", original + "/global", "--summary", "all"]
        terminal(payload, base + "terminal.json", base, argv, exit_name=base + "exit")
        require("Build Summary: 5/5 steps succeeded; 18/18 tests passed" in payload.read(base + "stderr").decode(),
                "Corrected functional 18/18 terminal summary missing")
        source = payload.json(base + "source-before.json")
        require(source["sha256"] == worker["sha256"] and source["digest"] == WORKER_DIGEST, "Functional source inventory changed")
        discovery = payload.json(base + "discovery.json")
        require(discovery["returncode"] == 0 and discovery["count"] == 18 and discovery["discovery_only"] is True and
                discovery["names"] == discovery_names(payload.read(base + "discovery.stdout")) == NAMES,
                "Exact final named18 discovery changed")
        for side in ("stdout", "stderr"):
            require(discovery[side + "_sha256"] == payload.sha(base + "discovery." + side), "Discovery terminal output changed")
        require(discovery["argv"] == ["taskset", "-c", "0,8", discovery["test_elf"]["path"], "--listen=-"], "Discovery argv changed")
        payload.original(discovery["test_elf"]["path"], discovery["test_elf"]["sha256"])
    release = "worker/experiment/release/"
    build = terminal(payload, release + "build-terminal.json", release + "build.", payload.json(release + "build.argv.json"),
                     exit_name=release + "build.exit")
    require("-Doptimize=ReleaseFast" in build["argv"] and "-Dcpu=skylake+pku+sgx" in build["argv"] and
            "Build Summary: 11/11 steps succeeded" in payload.read(release + "build.stderr").decode(), "ReleaseFast build11 terminal changed")
    before = payload.json(release + "source-before.json")
    require(before == payload.json(release + "source-after.json") == worker and
            build["source_before_sha256"] == payload.sha(release + "source-before.json"), "Worker build source/Vail before-after changed")
    identity = payload.json(release + "identity.json")
    require(identity["source_digest"] == WORKER_DIGEST and identity["candidate"]["sha256"] == IMAGES["short"] and
            identity["candidate_patch_sha256"] == PATCH_SHA and identity["source_before_after_equal"] is True and
            identity["vail_before_after_equal"] is True and identity["controls_rebuilt"] is False and
            identity["build_terminal_sha256"] == payload.sha(release + "build-terminal.json"), "Worker release identity changed")
    green = payload.json("worker/experiment/green-verification.json")
    require(green["baseline_actual_terminal"] == green["skylake_actual_terminal"] == 0 and green["tests_each"] == 18 and
            green["discovered_names"] == NAMES and green["source_digest"] == WORKER_DIGEST and green["patch_sha256"] == PATCH_SHA and
            green["delta_from_boundary"] == DELTA and green["controls_rebuilt"] is False, "Original functional increment receipt changed")
    for path, sha in plan["build_bindings"].items():
        require(digest(payload.by_original(path)) == sha, "Frozen worker build binding changed")


def replay_raw(payload, data, image, task, frozen, config, ns):
    receipt = json.loads(data)
    argv = ["taskset", "-c", str(config["cpu"]), *ns["arguments"](image["path"], task, frozen["references"], config)]
    require(receipt["argv"] == argv and receipt["returncode"] == 0 and
            digest(receipt["stdout"].encode()) == receipt["stdout_sha256"], "Captured raw argv/exit/stdout binding changed")
    return ns["validate_report"](json.loads(receipt["stdout"]), task,
                                 frozen | dict(config=config, probe_sha256=image["sha256"]), verify_files=False)


def verify_public(payload, plan, frozen, ns):
    receipt = payload.json("pilot/public.json")
    require(receipt["complete"] is True and receipt["candidate_fresh144"] == 144 and receipt["controls_readonly288"] == 288 and
            receipt["report_count"] == 432 and receipt["source_before_after_equal"] is True and receipt["durations_ineligible"] is True and
            receipt["timing_eligible"] is False and receipt["plan_sha256"] == PLAN_SHA and receipt["probes"] == plan["probes"] and
            receipt["manifest_sha256"] == payload.sha("pilot/native-frozen.json"), "Fresh Short144 and controls288 public contract changed")
    require(payload.json("pilot/public-replay.json") == receipt, "Public exact offline replay receipt changed")
    tasks = {ns["task_id"](t): t for t in frozen["tasks"]}
    require(len(tasks) == 144 and set(receipt["short_reports"]) == {"public/short/" + key + ".json" for key in tasks},
            "Short fresh public report inventory changed")
    config = ns["configuration"](frozen, 0, rounds=2, warmup=0)
    for label, task in tasks.items():
        member = "pilot/public/short/" + label + ".json"
        require(payload.sha(member) == receipt["short_reports"][member.removeprefix("pilot/")], "Short fresh raw checksum changed")
        replay_raw(payload, payload.read(member), plan["probes"]["short"], task | dict(iterations=1), frozen, config, ns)
    for role, prefix, old_role in (("main", MEDIUM, "current"), ("boundary", BOUNDARY, "combined")):
        old_plan = json.loads(payload.by_original(prefix + "/plan.json"))
        old_receipt = json.loads(payload.by_original(prefix + "/public.json"))
        old_terminal = json.loads(payload.by_original(prefix + "/public-terminal.json"))
        old_frozen = json.loads(payload.by_original(prefix + "/native-frozen.json"))
        require(old_plan["probes"][old_role] == old_receipt["probes"][old_role] == plan["probes"][role] and
                old_plan["source_states"][old_role] == plan["source_states"][role], "Readonly control image/source identity changed")
        require(old_terminal["returncode"] == 0 and old_terminal["argv"] ==
                ["/usr/bin/python3", "-B", prefix + "/matrix_confirm.py", "public"] and
                payload.by_original(prefix + "/public.exit").decode().strip() == "0", "Readonly control actual public terminal changed")
        for side in ("stdout", "stderr"):
            require(digest(payload.by_original(prefix + "/public." + side)) == old_terminal[side + "_sha256"], "Control public stdio changed")
        require(old_terminal["plan_sha256"] == digest(payload.by_original(prefix + "/plan.json")) and
                old_terminal["public_receipt_sha256"] == digest(payload.by_original(prefix + "/public.json")) and
                old_receipt["complete"] is True and old_receipt["count"] == 144, "Control public terminal receipt binding changed")
        for field in ("fixtures", "tasks", "references", "config"):
            require(old_frozen[field] == frozen[field], "Readonly control original corpus/schedule changed")
        folder = prefix + "/public/" + old_role + "/"
        require(set(receipt["controls"][role]) == {folder + label + ".json" for label in tasks}, "Control readonly144 raw inventory changed")
        for label, task in tasks.items():
            path = folder + label + ".json"
            data = payload.by_original(path)
            require(digest(data) == receipt["controls"][role][path] == old_receipt["reports"]["public/" + old_role + "/" + label + ".json"],
                    "Readonly control raw receipt checksum changed")
            replay_raw(payload, data, plan["probes"][role], task | dict(iterations=1), frozen, config, ns)
    require(set(n for n in payload.files if n.startswith("pilot/public/")) == {"pilot/" + n for n in receipt["short_reports"]},
            "Added or missing Short public raw reports")
    for mode in ("public", "replay-public"):
        record = terminal(payload, "pilot/" + mode + "-terminal.json", "pilot/" + mode + ".",
                          ["/usr/bin/python3", "-B", PILOT + "/runner.py", mode], exit_name="pilot/" + mode + ".exit")
        require(record["waited_terminal"] is True and record["input_before_after_unchanged"] is True and
                record["public_durations_ineligible"] is True and record["timing_eligible"] is False and record["plan_sha256"] == PLAN_SHA,
                "Short actual public/replay terminal contract changed")
        require(payload.json("pilot/input-before-" + mode + ".json") == payload.json("pilot/input-after-" + mode + ".json") == plan["input_snapshot"],
                "Public/replay complete source before-after binding changed")
    require(payload.json("pilot/public-terminal.json")["public_receipt_sha256"] == PUBLIC_SHA, "Actual Short public receipt changed")


def verify_windows(payload, plan, frozen, ns):
    files = {n for n in payload.files if n.startswith("pilot/timing/")}
    complete = sorted(n for n in files if n.endswith("/window.json"))
    expected_complete = {"pilot/timing/zstd_nci_1048576_19_cold/0/0/" + str(cpu) + "/window.json" for cpu in (11, 2, 13)}
    require(set(complete) == expected_complete, "Three complete Short12 attempts changed")
    tasks = {ns["task_id"](t): t for t in frozen["tasks"]}
    used, qualified = set(), [0, 0]
    for member in complete:
        label, pass_index, epoch, cpu = PurePosixPath(member).parts[2:6]
        parent = str(PurePosixPath(member).parent)
        expected = {parent + "/window.json", *(parent + "/" + role + "-" + str(draw) + ".json" for role in ROLES for draw in range(3))}
        require({n for n in files if str(PurePosixPath(n).parent) == parent} == expected, "Complete window10 file inventory changed")
        value, _ = ns["window"](payload.physical(parent), plan, frozen, tasks[label], int(cpu), int(pass_index), replay=True)
        require(value["sibling"] == (int(cpu) + 8) % 16, "Captured SMT sibling identity changed")
        qualified[int(pass_index)] += int(value["qualifies"])
        used.update(expected)
    require(qualified == [0, 0], "No qualified windows or paired rows may be inferred")
    partial = {"pilot/timing/" + PARTIAL + "/" + n for n in ("main-0.json", "boundary-0.json", "short-0.json", "boundary-1.json")}
    require(files - used == partial, "Partial four raw cards were altered, completed, or dropped")
    for member in partial:
        role = PurePosixPath(member).name.split("-")[0]
        replay_raw(payload, payload.read(member), plan["probes"][role], tasks[PARTIAL.split("/")[0]], frozen,
                   ns["configuration"](frozen, 4), ns)
    sealed = {n for n in payload.files if n.startswith("pilot/sealed-windows/")}
    require(sealed == {n.replace("pilot/timing/", "pilot/sealed-windows/", 1) for n in used}, "Sealed complete attempt inventory changed")
    for member in used:
        require(payload.read(member) == payload.read(member.replace("pilot/timing/", "pilot/sealed-windows/", 1)), "Sealed attempt bytes changed")
    require("pilot/result.json" not in payload.files and "pilot/timing/result.json" not in payload.files, "Aborted Short archive cannot contain a matrix result")
    return complete, partial, qualified


def verify_managed(payload, plan, partial, qualified):
    base = "managed/" + RUN + "/"
    supplement = payload.json(base + "supplement.json")
    require(supplement["coordinator_authorized"] is True and supplement["root_handle_not_read"] is True and
            supplement["no_root_or_gate_access"] is True and supplement["original_algorithm_unchanged"] is True and
            supplement["plan_sha256"] == PLAN_SHA and supplement["public_sha256"] == PUBLIC_SHA and supplement["scope"] == plan["scope"],
            "Managed Short12 coordinator supplemental authority changed")
    require(supplement["wrapper_sha256"] == payload.sha("managed/managed_short.py") and
            supplement["manager_sha256"] == digest(payload.by_original("/tmp/vort-medium-adoption-20261216/managed_sampling.py")) and
            supplement["huf_pure_guard_reference_sha256"] == digest(payload.by_original("/tmp/vort-zstd-huf-window-registers-20261216/managed_pilot_ready.py")),
            "Managed frozen manager/guard/wrapper identity changed")
    review = payload.json("pilot/runner-review.json")
    require(review["timing_authorized"] is False and review["timing_executed"] is False and review["public_actual_returncode"] ==
            review["public_replay_actual_returncode"] == 0 and review["plan_sha256"] == PLAN_SHA and review["public_receipt_sha256"] == PUBLIC_SHA,
            "Original unapproved runner review was overwritten")
    pins = payload.json(base + "immutable-pins.json")
    require(len(pins) == 188 and pins == payload.json("managed/preflight/immutable-pins.json"), "188 immutable pins changed")
    for path, sha in pins.items():
        require(digest(payload.by_original(path)) == sha, "Immutable captured pin content changed")
    require(payload.json(base + "source-before.json") == payload.json(base + "source-after.json") ==
            payload.json("managed/preflight/source-before.json") == plan["input_snapshot"], "Managed complete source before-after binding changed")
    snapshots = sorted(n for n in payload.files if n.startswith(base + "snapshots/"))
    require(snapshots == [base + "snapshots/" + f"{i:06d}.json" for i in range(1, 140)], "139 guard snapshots changed")
    previous = (0, 0)
    for member in snapshots:
        value = payload.json(member)
        counters = (value["native_attempts"], value["last_verified_native"])
        require(all(type(n) is int for n in counters) and 0 <= counters[1] <= counters[0] <= 31 and
                counters[0] >= previous[0] and counters[1] >= previous[1] and value["signals_sent"] == 0 and
                value["owned_mode"] == "none" and value["owned_processes"] == [], "Guard count/no-owned/no-signals contract changed")
        previous = counters
    last = payload.json(snapshots[-1])
    require(previous == (31, 30) and last["label"] == "child-after" and last["window"] == PARTIAL, "Partial child31 official verification boundary changed")
    events = [json.loads(line) for line in payload.read(base + "events.jsonl").splitlines()]
    require(all(e.get("foreign_signals_sent", e.get("signals_sent", 0)) == 0 for e in events), "Managed external signals detected")
    aborts = [e for e in events if e["event"] == "native-overlap-abort"]
    require(len(aborts) == 1 and events[-1] == aborts[0], "Expected one terminal foreign-overlap abort")
    abort = aborts[0]
    require(abort["native_attempts"] == 31 and abort["last_verified_native"] == 30 and abort["window"] == PARTIAL and
            abort["label"] == "child-after" and abort["owned_mode"] == "none" and abort["owned_processes"] == [] and last["foreign"] == abort["foreign"],
            "Foreign-after-child abort identity changed")
    require([(f["pid"], f["starttime"]) for f in abort["foreign"]] == [(1802068, 322935499), (1802080, 322935506)],
            "Captured foreign process lifetime changed")
    supervisor = payload.json(base + "supervisor.json")
    record = terminal(payload, base + "supervisor-terminal.json", base + "controller.", supervisor["argv"], code=1,
                      exit_name=base + "controller.exit")
    require(record["argv"] == record["actual_os_argv"] == payload.json(base + "controller-identity.json")["argv"] and
            record["argv"][-4:] == [MANAGED + "/managed_short.py", "controller", "--run-dir", MANAGED + "/" + RUN] and
            record["child_pid"] == 1801468 and record["waited_terminal"] is True and record["coordinator_authorized"] is True and
            record["result_sha256"] is None and record["external_signals_sent"] == 0 and record["owned_processes"] == [] and
            record["received_signals"] == [] and record["native_restarted"] is False and record["mode"] == "no-owned",
            "True held-controller argv/terminal/no-owned contract changed")
    for key in ("plan_sha256", "public_sha256", "wrapper_sha256", "manager_sha256"):
        require(record[key] == supplement[key], "Actual terminal binding changed")
    require(payload.json("pilot/timing-terminal.json") == record and payload.read("pilot/timing.stdout") == payload.read(base + "controller.stdout") and
            payload.read("pilot/timing.stderr") == payload.read(base + "controller.stderr") and payload.read("pilot/timing.exit").decode().strip() == "1",
            "Pilot true terminal capture changed")
    result = payload.json(base + "controller-result.json")
    require(result["returncode"] == 1 and result["native_attempts"] == 31 and result["last_verified_native"] == 30 and
            result["source_before_after_equal"] is True and result["native_restarted"] is False and result["cleanup_ok"] is True and
            result["external_signals_sent"] == 0 and result["owned_processes"] == [] and set(result["immutable_unchanged"]) == set(pins) and
            all(result["immutable_unchanged"].values()), "Managed aborted result receipt changed")
    require("Possible foreign overlap with new native raw" in result["error"] and
            "Possible foreign overlap with new native raw" in payload.read(base + "controller.stderr").decode(), "Actual abort reason missing")
    summary = payload.json("managed/execution-summary.json")
    require(summary["actual_returncode"] == 1 and summary["complete_windows"] == 3 and summary["native_attempts"] == 31 and
            summary["last_verified_native"] == 30 and summary["snapshots"] == 139 and summary["qualified_per_pass"] == qualified and
            summary["result_json_present"] is False and summary["source_before_after_equal"] is True and summary["immutable_all"] is True and
            summary["waited_terminal"] is True and summary["actual_argv_equal"] is True and summary["external_signals_sent"] == 0 and
            summary["owned_processes"] == [] and summary["native_restarted"] is False, "Execution summary contradicts captured raw evidence")
    require(len(summary["partial"]) == 1, "Partial summary count changed")
    item = summary["partial"][0]
    require(item["path"] == PILOT + "/timing/" + PARTIAL and set(item["files"]) == {PurePosixPath(n).name for n in partial} and
            item["sha256"] == {PurePosixPath(n).name: payload.sha(n) for n in partial}, "Partial four raw identities changed")
    for name in ("supervisor-recovery.json", "supervisor-recovery-ready.json"):
        value = payload.json(base + name)
        require(value["external_signals_sent"] == 0 and value["owned_processes"] == [] and value["restoration_required"] is False and
                value["mode"] == "no-owned", "Recovery no-owned/no-signal contract changed")


def verify_payload(root, manifest, shared_blobs):
    """Verify a materialized Short12 archive and return explicit partial facts."""
    payload = Payload(root, manifest, shared_blobs)
    payload.verify_inventory()
    plan, frozen = payload.json("pilot/plan.json"), payload.json("pilot/native-frozen.json")
    require(payload.sha("pilot/plan.json") == PLAN_SHA and payload.sha("pilot/public.json") == PUBLIC_SHA, "Frozen Short plan/public identity changed")
    scope = plan["scope"]
    require(scope["roles"] == list(ROLES) and len(scope["cases"]) == len(set(scope["cases"])) == 12 and
            len(scope["targets"]) == 2 and len(scope["controls"]) == 10 and scope["cases"] == scope["targets"] + scope["controls"] and
            scope["cpus"] == [11, 2, 13, 4, 6] and scope["children_per_window"] == 9 and scope["children_per_role"] == 3 and
            scope["max_sibling"] == 0.01 and scope["passes"] == 2 and scope["completion_epochs"] == [0, 1] and
            scope["direct_adoption"] is False and scope["leadership_claim"] is False and scope["cliff_threshold"] is None,
            "Predeclared Short12 sampling/claim scope changed")
    require(len(frozen["fixtures"]) == 72 and len(frozen["tasks"]) == 144 and frozen["config"]["iterations"] ==
            {"65536": 100, "1048576": 20, "full": 1} and frozen["references"]["zstd"]["version"] == "1.6.0",
            "Original frozen corpus/schedule/reference changed")
    borrowed = payload.json("pilot/borrowed-inputs.json")
    for field in ("fixtures", "tasks", "references", "config"):
        require(frozen[field] == borrowed[field], "Borrowed original matrix metadata changed")
    require(plan["manifest_sha256"] == payload.sha("pilot/native-frozen.json") and
            plan["borrowed_manifest_sha256"] == payload.sha("pilot/borrowed-inputs.json") and plan["worker_source_digest"] == WORKER_DIGEST,
            "Frozen original input/worker metadata identity changed")
    for member, sha in plan["scripts"].items():
        require(payload.sha("pilot/" + member) == sha, "Frozen pilot script/README changed")
    verify_sources(payload, plan, frozen)
    verify_worker(payload, plan)
    ns = replay_namespace(payload, plan)
    verify_public(payload, plan, frozen, ns)
    complete, partial, qualified = verify_windows(payload, plan, frozen, ns)
    verify_managed(payload, plan, partial, qualified)
    return dict(schema="vort.zstd-dense-shortcopy-offline-verification.v1", verified=True,
                source_digest=WORKER_DIGEST, source_inputs=3326, baseline_source_inputs=3319, boundary_source_inputs=3322,
                vail_inputs=18, source_files_with_dependency=3344, worker_patch_sha256=PATCH_SHA,
                named_tests_per_target=18, worker_release_build_steps=11,
                candidate_fresh_public_replayed=144, controls_readonly_public_replayed=288,
                public_actual_returncode=0, public_replay_actual_returncode=0, complete_windows=3,
                complete_window_raw_reports=27, complete_window_file_count=30, sealed_window_files=30,
                partial_windows=1, partial_raw_reports=4, partial_raw_validated=4, partial_path=PARTIAL,
                native_attempts=31, last_verified_native=30, guard_snapshots=139, immutable_pins=188,
                qualified_per_pass=qualified, paired_rows=0, actual_returncode=1,
                foreign_after_child=[dict(pid=1802068, starttime=322935499), dict(pid=1802080, starttime=322935506)],
                external_signals_sent=0, owned_processes=[], mode="no-owned", native_restarted=False,
                source_before_after_equal=True, original_runner_review_timing_authorized=False,
                coordinator_authorized_supplement=True, result_json_present=False, complete_matrix=False,
                adoption=False, aggregate_geomean_computed=False, target_ci_computed=False,
                full_matrix_claim=False, full_gate_executed=False, root_or_gate_handle_read=False,
                native_executed=False, timing_executed=False, live_reads=False,
                claim="verified aborted Short12 archive only; no paired rows, adoption or performance acceptance")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("root", type=Path, help="Materialized offline payload root")
    parser.add_argument("--manifest", type=Path, required=True)
    parser.add_argument("--shared-blobs", type=Path, help="JSON SHA256 to already materialized provider cached Path map")
    args = parser.parse_args()
    manifest = json.loads(args.manifest.read_bytes())
    shared = json.loads(args.shared_blobs.read_bytes()) if args.shared_blobs else {}
    print(json.dumps(verify_payload(args.root, manifest, shared), indent=2, sort_keys=True))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
