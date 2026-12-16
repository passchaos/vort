#!/usr/bin/env python3
"""Verify materialized Dense evidence using captured bytes only.

The archive loader supplies ``shared_blobs`` as SHA256 -> cached Path. No
original absolute path is opened. Frozen functions are loaded individually,
without importing their modules, and run_window is called only in replay mode.
No collect(), aggregate geometric mean, CI, native child, or full gate runs.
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


DENSE = "/tmp/vort-zstd-dense-prepared-pilot-20261216"
MANAGED = "/tmp/vort-zstd-dense-prepared-managed-20261216"
WORKER = "/home/passchaos/project-z/vort-zstd-dense-prepared-20261216"
ORIGINAL = "/tmp/vort-medium-adoption-20261216/current-matrix"
RUN = "runs/20261216T143212.632556Z-1599321"
PARTIAL = "zstd_nci_1048576_19_prepared/1/0/11"
WORKER_DIGEST = "e37415630ff4d2d7c86ca01e0b7597c7a3c836830f85d85b49812f8b88961bd3"
FROZEN_DIGEST = "8c57d280643b34f7a7119a393179f16c985050b521db280d2e8674a6db529f19"
CANDIDATE = "bd609fbc2d152d9c7ede07c40f447a61edd196d662650a4a30f637f25581f477"
BASELINE = "826521879408888ba24e5fca1d328d1d19299c886b2ae739fa9376694a4370b0"
PATCH = "209e7b642f454b3ccbfb2e8f8ea9648f5088ebe8b45b3d404925381a4fbaa962"
PLAN_SHA = "552b26754197e7d249f825b4ddd426b586831b0beafeb3ab6b743e91bf047768"
PUBLIC_SHA = "e9652090cab1a0f1029c430b1e86556ecee7520a4fc4c1d4f5709383766171be"
DELTA = ["src/zstd.zig", "src/zstd/sequence/dense_prepared.zig",
         "src/zstd/sequence/dense_prepared_test_support.zig",
         "src/zstd/sequence/dense_prepared_tests.zig"]
NAMES = ["zstd.test_0",
         "zstd.test.Zstd prepared Dense real wire preserves backing state and capacity errors",
         "zstd.test.Zstd prepared Dense grouped ungrouped tail and repcode boundaries",
         "zstd.test.Zstd prepared Dense preparation declines preserve undefined state",
         "zstd.decode.budget.test_0", "io.requested_heap_budget.test_0",
         "tests.zstd_stream_counter_contracts.test_0", "tests.zstd_large_history_contracts.test_0",
         "zstd.incremental.encoder.frame.test_0", "tests.zstd_hq_search_contracts.test_0",
         "zstd.match.hq_tree.test_0", "zstd.match.hq_parser.test_0", "zstd.match.lazy2.test_0",
         "zstd.match.hq_parser.tests.test_0", "zstd.match.hq_parser.frontier_parser.test_0"]
SCRIPT_SHA = {
    "helpers/evidence.py": "99964c4902808177fc9bd8346aa98fc94767d3efb2fdc6aa9b5f8663b15e5458",
    "helpers/matrix.py": "6fe4d34d115f5dc38e98e8b72fd528d76e9da38c98552de89cdc0a99fab21ae9",
    "helpers/pmu_evidence.py": "94b4eb5dcaf25cf446e8c56faf823246aec5aaa841f34d6dc3aef2f8f140a9e0",
    "screen.py": "ef0cc6c6a6830b1035561fe176cddfc4d23c4e10abe91dc6119521eaa270489e",
    "original/screen.py": "8ad39781b36e60aab317cc67f9b857b6e90e187f7cdd3549fc13efb14219410d",
    "matrix_confirm.py": "9dc8ae0dc58d87e905b3be1be320cf6a389296a4dad78526e56162c4af8ca6a9",
    "original/matrix_confirm.py": "a294457e4917bf5833ccfec46fc8f4372feb932f59312efec8d7ca8037e84020",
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
        references = {
            "/tmp/vort-medium-adoption-20261216/managed_sampling.py": "managed/static-reference/owned-manager.py",
            "/tmp/vort-zstd-huf-window-registers-20261216/managed_pilot_ready.py": "managed/static-reference/huf-managed-pilot-ready.py",
        }
        if path in references:
            return self.read(references[path])
        record = self.originals.get(path, {})
        if record.get("member"):
            return self.read(record["member"])
        for prefix, logical in ((DENSE, "dense"), (MANAGED, "managed"), (WORKER, "worker")):
            if path.startswith(prefix + "/"):
                member = logical + path[len(prefix):]
                if member in self.files:
                    return self.read(member)
        return self.original(path)

    def verify_inventory(self):
        for name in self.files:
            self.read(name)
        for top in ("dense", "managed", "worker"):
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


def replay_namespace(payload, plan):
    for name, sha in SCRIPT_SHA.items():
        require(payload.sha("dense/" + name) == sha, "Frozen replay script changed: " + name)
    ns = dict(json=json, hashlib=hashlib, math=math, statistics=statistics,
              Path=MetadataPath, SCOPE=plan["scope"], ROLES=("current", "combined"),
              ROOT=payload.physical("dense"), subprocess=SimpleNamespace(run=forbidden),
              write=forbidden, activity=forbidden, environment=forbidden,
              sibling=forbidden, ensure_compilers_inactive=forbidden, sha256=forbidden)

    def read(path):
        return payload.json(str(Path(path).relative_to(payload.root)))

    ns["read"] = read
    functions(payload.read("dense/helpers/pmu_evidence.py"), ["require", "u64", "validate_pmu"], ns)
    functions(payload.read("dense/helpers/evidence.py"),
              ["require", "positive_integer", "median", "reference_files", "validate_report"], ns)
    functions(payload.read("dense/helpers/matrix.py"),
              ["arguments", "task_id", "child_total_ns", "least_delayed_child"], ns)
    current = functions(payload.read("dense/screen.py"), ["configuration", "verified_child"], ns)
    original = functions(payload.read("dense/original/screen.py"), ["configuration", "verified_child"], dict(ns))
    require(current == original, "Original child validator AST changed")
    current = functions(payload.read("dense/matrix_confirm.py"), ["run_window"], dict(ns))
    original = functions(payload.read("dense/original/matrix_confirm.py"), ["run_window"], ns)
    require(current == original, "Original run_window AST changed")
    return ns


def source_state(payload, state, expected=None, worker=False, count=3322):
    hashes = state["sha256"]
    require(len(hashes) == count, "Complete source inventory count changed")
    require({"build.zig", "build.zig.zon", "src/root.zig"} <= set(hashes), "Incomplete source scope")
    for name, sha in hashes.items():
        logical_name(name)
        payload.blob(sha)
    if worker:
        calculated = json_digest(hashes)
        dependency = state.get("vail_inputs")
    else:
        calculated = json_digest({k: v for k, v in state.items() if k != "digest"})
        dependency = state["dependency"]
    require(state["digest"] == calculated and (expected is None or calculated == expected),
            "Canonical source digest mismatch")
    if dependency is not None:
        require(len(dependency["sha256"]) == 18, "Complete Vail inventory must have 18 inputs")
        for name, sha in dependency["sha256"].items():
            logical_name(name)
            payload.blob(sha)
    return hashes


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
            require(count == 15 and 8 + count * 8 <= len(body), "Wrong discovery metadata extent")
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


def verify_worker(payload, plan):
    state = payload.json("worker/experiment/candidate-source-state.json")
    hashes = source_state(payload, state, WORKER_DIGEST, worker=True)
    require(hashes == plan["source_states"]["combined"]["sha256"] and
            state["vail_inputs"] == plan["source_states"]["combined"]["dependency"] ==
            plan["source_states"]["current"]["dependency"], "Worker/frozen source or Vail content changed")
    current = plan["source_states"]["current"]["sha256"]
    require(sorted(n for n in set(current) | set(hashes) if current.get(n) != hashes.get(n)) == sorted(DELTA),
            "Frozen candidate has changes outside the four-file Dense delta")
    require(state["delta"] == DELTA and state["revision"] == "4097044eb6a18bf54d2b8d6682c46c0c6e9e9e0a",
            "Worker source base or delta changed")
    require(payload.sha("worker/experiment/candidate.patch") == PATCH, "Worker patch changed")
    patch = payload.read("worker/experiment/candidate.patch").decode()
    patch_names = re.findall(r"^\+\+\+ b/(\S+)$", patch, re.M)
    require(patch_names == DELTA and re.findall(r"^--- (\S+)$", patch, re.M) ==
            ["a/src/zstd.zig", "/dev/null", "/dev/null", "/dev/null"], "Unexpected patch file scope")
    for name in DELTA:
        require(payload.sha("worker/experiment/final-source/" + name) == hashes[name], "Final source bytes drifted")
    for role in ("baseline-final", "skylake-final"):
        base = "worker/experiment/" + role + "/"
        old = WORKER + "/experiment/" + role
        cpu = "x86_64" if role == "baseline-final" else "skylake+pku+sgx"
        argv = ["taskset", "-c", "0,8", "zig", "build", "-j2", "test-zstd",
                "-Dzstd-test-filter=Zstd prepared Dense", "-Dtarget=x86_64-linux-gnu",
                "-Dcpu=" + cpu, "-Doptimize=ReleaseSafe", "--cache-dir", old + "/cache",
                "--global-cache-dir", old + "/global", "--summary", "all"]
        terminal(payload, base + "terminal.json", base, argv, exit_name=base + "exit")
        require("Build Summary: 5/5 steps succeeded; 15/15 tests passed" in payload.read(base + "stderr").decode(),
                "Missing complete named test build summary")
        test_state = payload.json(base + "source-before.json")
        require(test_state["sha256"] == hashes and test_state["digest"] == WORKER_DIGEST,
                "Corrected tests used a different source inventory")
        record = payload.json(base + "discovery.json")
        require(record["returncode"] == 0 and record["discovery_only"] is True and record["count"] == 15,
                "Named discovery terminal mismatch")
        require(record["names"] == discovery_names(payload.read(base + "discovery.stdout")) == NAMES,
                "Named discovery changed")
        require(record["argv"] == ["taskset", "-c", "0,8", record["test_elf"]["path"], "--listen=-"],
                "Named discovery argv changed")
        for side in ("stdout", "stderr"):
            require(record[side + "_sha256"] == payload.sha(base + "discovery." + side), "Discovery output changed")
        payload.original(record["test_elf"]["path"], record["test_elf"]["sha256"])
    release = "worker/experiment/release/"
    build = terminal(payload, release + "build-terminal.json", release + "build.",
                     payload.json(release + "build.argv.json"), exit_name=release + "build.exit")
    require("-Doptimize=ReleaseFast" in build["argv"] and "-Dcpu=skylake+pku+sgx" in build["argv"],
            "Wrong ReleaseFast build lifecycle")
    require("Build Summary: 11/11 steps succeeded" in payload.read(release + "build.stderr").decode(),
            "Incomplete ReleaseFast build summary")
    require(payload.json(release + "source-before.json") == payload.json(release + "source-after.json") == state,
            "Worker build source/Vail before-after changed")
    require(build["source_before_sha256"] == payload.sha(release + "source-before.json"), "Build source receipt mismatch")
    identity = payload.json(release + "identity.json")
    require(identity["source_digest"] == WORKER_DIGEST and identity["candidate"]["sha256"] == CANDIDATE,
            "Worker candidate identity mismatch")
    payload.original(identity["candidate"]["path"], CANDIDATE)
    require(payload.json("dense/worker-identity.json") == identity and
            payload.json("dense/worker-build-terminal.json") == build, "Frozen worker receipt changed")
    require(payload.json("dense/build-before.json") == payload.json("dense/build-after.json") == state,
            "Frozen worker build identities changed")
    frozen_build = terminal(payload, "dense/build-terminal.json", "dense/build.", build["argv"])
    require(frozen_build["terminal"] is True and frozen_build["copied_worker_receipt_sha256"] == payload.sha(release + "build-terminal.json")
            and frozen_build["candidate_sha256"] == CANDIDATE, "Copied actual worker build receipt mismatch")
    for path, sha in payload.json("dense/scope.json")["frozen_worker_metadata"].items():
        require(digest(payload.by_original(path)) == sha, "Frozen worker metadata changed")
    require(plan["allowed_delta"] == plan["candidate_delta"] == DELTA, "Dense source delta changed")


def verify_public(payload, plan, frozen, ns):
    old_plan = payload.json("dense/original/plan.json")
    old_receipt = payload.json("dense/original/public.json")
    old_terminal = payload.json("dense/original/public-terminal.json")
    for name in ("plan.json", "public.json", "public-terminal.json", "public.exit"):
        require(digest(payload.original(ORIGINAL + "/" + name)) == payload.sha("dense/original/" + name),
                "Original baseline public metadata changed")
    require(old_terminal["returncode"] == 0 and old_terminal["argv"] ==
            ["/usr/bin/python3", "-B", ORIGINAL + "/matrix_confirm.py", "public"], "Original public terminal mismatch")
    require(payload.read("dense/original/public.exit").decode().strip() == "0", "Original actual public exit mismatch")
    for side in ("stdout", "stderr"):
        payload.original(ORIGINAL + "/public." + side, old_terminal[side + "_sha256"])
    require(old_terminal["plan_sha256"] == payload.sha("dense/original/plan.json") and
            old_terminal["public_receipt_sha256"] == payload.sha("dense/original/public.json"), "Original public terminal binding mismatch")
    require(old_receipt["complete"] is True and old_receipt["count"] == 144 and old_receipt["report_count"] == 288,
            "Original full public count mismatch")
    require(old_receipt["probes"]["current"] == old_plan["probes"]["current"] == plan["probes"]["current"],
            "Original baseline image changed")
    require(old_plan["source_states"]["current"] == plan["source_states"]["current"] and
            old_receipt["source_digests"]["current"] == plan["source_states"]["current"]["digest"], "Original baseline source changed")
    tasks = {ns["task_id"](t): t for t in frozen["tasks"]}
    config = ns["configuration"](frozen, 0, rounds=2, warmup=0)
    require(old_receipt["configuration"] == config, "Original public schedule changed")
    receipt = payload.json("dense/public.json")
    require(receipt["configuration"] == config and receipt["complete"] is True and receipt["count"] == 144 and
            receipt["report_count"] == 288 and receipt["fresh_candidate_count"] == 144 and receipt["timing_eligible"] is False,
            "Fresh candidate full public contract mismatch")
    require(receipt["plan_sha256"] == payload.sha("dense/plan.json") and receipt["manifest_sha256"] == plan["manifest_sha256"] and
            receipt["probes"] == plan["probes"] and receipt["source_digests"] ==
            {r: s["digest"] for r, s in plan["source_states"].items()}, "Fresh public identity binding changed")
    require(set(receipt["reports"]) == {"public/combined/" + label + ".json" for label in tasks}, "Missing fresh public reports")
    baseline_reports = {}
    for label, task in tasks.items():
        original_path = ORIGINAL + "/public/current/" + label + ".json"
        sha = old_receipt["reports"]["public/current/" + label + ".json"]
        data = payload.original(original_path, sha)
        baseline_reports[original_path] = sha
        report = json.loads(data)
        image = plan["probes"]["current"]
        argv = ["taskset", "-c", "0", *ns["arguments"](image["path"], task | dict(iterations=1), frozen["references"], config)]
        require(report["argv"] == argv and report["returncode"] == 0 and digest(report["stdout"].encode()) == report["stdout_sha256"],
                "Original baseline raw receipt mismatch")
        ns["validate_report"](json.loads(report["stdout"]), task | dict(iterations=1),
                              frozen | dict(config=config, probe_sha256=BASELINE), verify_files=False)
        name = "public/combined/" + label + ".json"
        require(receipt["reports"][name] == payload.sha("dense/" + name), "Fresh public raw report checksum mismatch")
        image = plan["probes"]["combined"]
        ns["verified_child"](payload.physical("dense/" + name), image["path"], image["sha256"],
                             task | dict(iterations=1), config, frozen, True)
    require(receipt["baseline"] == dict(mode="exact-identity-replay", count=144, reports=baseline_reports,
            original_receipt_sha256=payload.sha("dense/original/public.json"),
            original_terminal_sha256=payload.sha("dense/original/public-terminal.json")), "Baseline replay receipt changed")
    require(set(n for n in payload.files if n.startswith("dense/public/")) ==
            {"dense/" + n for n in receipt["reports"]}, "Extra public raw reports")
    public = terminal(payload, "dense/public-terminal.json", "dense/public.",
                      ["/usr/bin/python3", "-B", DENSE + "/matrix_confirm.py", "public"], exit_name="dense/public.exit")
    require(public["identity_after_verified"] is True and public["timing_eligible"] is False and
            public["public_receipt_sha256"] == payload.sha("dense/public.json") and
            public["plan_sha256"] == payload.sha("dense/plan.json"), "Public actual terminal identity mismatch")
    require(payload.json("dense/public-input-before.json") == payload.json("dense/public-input-after.json"), "Public input before-after changed")
    for side in ("before", "after"):
        require(public["input_" + side + "_sha256"] == payload.sha("dense/public-input-" + side + ".json"), "Public input receipt mismatch")
    replay = terminal(payload, "dense/public-replay-terminal.json", "dense/public-replay.",
                      ["/usr/bin/python3", "-B", DENSE + "/matrix_confirm.py", "public", "--replay"])
    require(replay["native_executed"] is False and replay["timing_executed"] is False and
            replay["public_receipt_sha256"] == payload.sha("dense/public.json"), "Public replay terminal mismatch")


def verify_windows(payload, plan, frozen, ns):
    members = {n for n in payload.files if n.startswith("dense/timing/")}
    complete = sorted(n for n in members if n.endswith("/window.json"))
    require(len(complete) == 85, "Expected 85 complete windows")
    tasks = {ns["task_id"](t): t for t in frozen["tasks"]}
    qualified = [0, 0]
    used = set()
    for name in complete:
        parts = PurePosixPath(name).parts
        require(len(parts) == 7, "Unexpected complete window path")
        label, pass_index, epoch, cpu = parts[2:6]
        require(label in plan["scope"]["targets"] + plan["scope"]["controls"] and
                pass_index in ("0", "1") and epoch in ("0", "1") and int(cpu) in plan["scope"]["cpus"],
                "Complete window outside predeclared scope")
        parent = str(PurePosixPath(name).parent)
        expected = {parent + "/window.json", *(parent + "/" + r + "-" + str(i) + ".json"
                    for r in ("current", "combined") for i in range(3))}
        require({n for n in members if str(PurePosixPath(n).parent) == parent} == expected,
                "Complete window missing or extra raw cards")
        card, _ = ns["run_window"](payload.physical(parent), plan, frozen, tasks[label], int(cpu), int(pass_index), replay=True)
        require(card["sibling"] == (int(cpu) + 8) % 16, "Captured SMT sibling identity mismatch")
        qualified[int(pass_index)] += int(card["qualifies"])
        used.update(expected)
    require(qualified == [10, 4], "Qualified complete window counts changed")
    partial = "dense/timing/" + PARTIAL
    expected = {partial + "/" + r + "-" + str(i) + ".json" for r in ("current", "combined") for i in range(3)}
    require(members - used == expected, "Partial window missing, added, or completed")
    require("dense/result.json" not in payload.files and "dense/timing/result.json" not in payload.files,
            "Aborted archive must not contain a full matrix result")
    label, pass_index, epoch, cpu = PARTIAL.split("/")
    config = ns["configuration"](frozen, int(cpu))
    for name in sorted(expected):
        role = PurePosixPath(name).name.split("-")[0]
        image = plan["probes"][role]
        ns["verified_child"](payload.physical(name), image["path"], image["sha256"], tasks[label], config, frozen, True)
    return complete, expected, qualified


def verify_managed(payload, complete, partial, qualified):
    base = "managed/" + RUN + "/"
    supplement = payload.json(base + "supplement.json")
    require(supplement["coordinator_authorized"] is True and supplement["root_terminal0_coordinator_confirmed"] is True and
            supplement["root_handle_not_read"] is True, "Missing coordinator canonical-source gate fact")
    review = payload.json("dense/runner-review.json")
    require(review["timing_authorized"] is False and review["timing_executed"] is False, "Original runner review was overwritten")
    require(review["plan_sha256"] == supplement["plan_sha256"] == payload.sha("dense/plan.json") and
            review["public_receipt_sha256"] == supplement["public_sha256"] == payload.sha("dense/public.json"),
            "Coordinator authority binding changed")
    for key, name in (("wrapper_sha256", "managed/managed_dense.py"),
                      ("manager_sha256", "managed/static-reference/owned-manager.py"),
                      ("huf_pure_guard_reference_sha256", "managed/static-reference/huf-managed-pilot-ready.py")):
        require(supplement[key] == payload.sha(name), "Managed implementation identity changed")
    pins = payload.json(base + "immutable-pins.json")
    initial_pins = payload.json("managed/pins.json")
    require(len(pins) == 198 and len(initial_pins) == 197 and
            pins == initial_pins | {MANAGED + "/managed_dense.py": payload.sha("managed/managed_dense.py")} and
            payload.json("managed/preflight/immutable-pins.json") == pins, "198 immutable pins changed")
    for path, sha in pins.items():
        require(digest(payload.by_original(path)) == sha, "Immutable pin content changed")
    before = payload.json(base + "source-before.json")
    require(before == payload.json(base + "source-after.json") == payload.json("managed/preflight/source-before.json"),
            "Managed source/Vail/image/fixture/reference before-after changed")
    require(before["plan_sha256"] == payload.sha("dense/plan.json") and before["source_states"] == payload.json("dense/plan.json")["source_states"],
            "Managed source binding mismatch")
    require(before == payload.json("dense/public-input-before.json"), "Managed inputs differ from public verified inputs")
    snapshots = sorted(n for n in payload.files if n.startswith(base + "snapshots/"))
    require(snapshots == [base + "snapshots/" + f"{i:06d}.json" for i in range(1, 1379)], "1378 guard snapshots changed")
    previous = (0, 0)
    for name in snapshots:
        value = payload.json(name)
        counters = (value["native_attempts"], value["last_verified_native"])
        require(all(type(v) is int for v in counters) and 0 <= counters[1] <= counters[0] <= 516 and
                counters[0] >= previous[0] and counters[1] >= previous[1], "Guard native counters changed")
        require(value["signals_sent"] == 0 and value["owned_mode"] == "none" and value["owned_processes"] == [],
                "Guard external signal or owned process found")
        previous = counters
    last = payload.json(snapshots[-1])
    require(previous == (516, 515) and last["label"] == "child-after" and last["window"] == PARTIAL,
            "Final guard must preserve unverified child 516")
    events = [json.loads(line) for line in payload.read(base + "events.jsonl").splitlines()]
    for event in events:
        require(event.get("foreign_signals_sent", event.get("signals_sent", 0)) == 0, "Managed event signaled external process")
    aborts = [e for e in events if e["event"] == "native-overlap-abort"]
    require(len(aborts) == 1 and events[-1] == aborts[0], "Expected one terminal foreign-overlap abort")
    abort = aborts[0]
    require(abort["native_attempts"] == 516 and abort["last_verified_native"] == 515 and
            abort["window"] == PARTIAL and abort["label"] == "child-after" and
            abort["owned_mode"] == "none" and abort["owned_processes"] == [], "Foreign abort identity mismatch")
    foreign = abort["foreign"]
    require(len(foreign) == 1 and foreign[0]["pid"] == 1619069 and foreign[0]["starttime"] == 322328547 and
            last["foreign"] == foreign and foreign[0]["cpu_ticks"] > 0, "Foreign PID/starttime snapshot mismatch")
    supervisor = payload.json(base + "supervisor.json")
    terminal_record = terminal(payload, base + "supervisor-terminal.json", base + "controller.",
                               supervisor["argv"], code=1, exit_name=base + "controller.exit")
    require(terminal_record["actual_os_argv"] == terminal_record["argv"] == payload.json(base + "controller-identity.json")["argv"],
            "Actual held controller argv mismatch")
    require(terminal_record["argv"][-4:] == [MANAGED + "/managed_dense.py", "controller", "--run-dir", MANAGED + "/" + RUN],
            "Wrong external controller target")
    require(terminal_record["child_pid"] == 1599338 and terminal_record["waited_terminal"] is True and
            terminal_record["result_sha256"] is None and terminal_record["external_signals_sent"] == 0 and
            terminal_record["owned_processes"] == [] and terminal_record["mode"] == "no-owned" and
            terminal_record["received_signals"] == [] and terminal_record["native_restarted"] is False and
            terminal_record["coordinator_authorized"] is True, "Managed true terminal contract changed")
    for key in ("plan_sha256", "public_sha256", "manager_sha256", "wrapper_sha256"):
        require(terminal_record[key] == supplement[key], "Managed terminal binding mismatch")
    require(payload.json("dense/timing-terminal.json") == terminal_record and
            payload.read("dense/timing.stdout") == payload.read(base + "controller.stdout") and
            payload.read("dense/timing.stderr") == payload.read(base + "controller.stderr") and
            payload.read("dense/timing.exit").decode().strip() == "1", "Frozen actual abort receipts changed")
    result = payload.json(base + "controller-result.json")
    require(result["returncode"] == 1 and result["native_attempts"] == 516 and result["last_verified_native"] == 515 and
            result["source_before_after_equal"] is True and result["native_restarted"] is False and
            result["external_signals_sent"] == 0 and result["owned_processes"] == [] and result["cleanup_ok"] is True and
            all(result["immutable_unchanged"].values()) and set(result["immutable_unchanged"]) == set(pins), "Managed abort result changed")
    require("Possible foreign overlap with new native raw" in result["error"] and
            "Possible foreign overlap with new native raw" in payload.read(base + "controller.stderr").decode(), "Actual abort error missing")
    summary = payload.json("managed/execution-summary.json")
    require(summary["actual_returncode"] == 1 and summary["complete_windows"] == len(complete) and
            summary["native_attempts"] == 516 and summary["last_verified_native"] == 515 and summary["snapshots"] == 1378 and
            summary["qualified_per_pass"] == qualified and summary["result_json_present"] is False and
            summary["source_before_after_equal"] is True and summary["immutable_all"] is True and summary["waited_terminal"] is True and
            summary["actual_argv_equal"] is True and summary["external_signals_sent"] == 0 and summary["owned_processes"] == [] and
            summary["native_restarted"] is False and summary["mode"] == "no-owned", "Execution summary conflicts with captured raw evidence")
    require(len(summary["partial"]) == 1, "Partial summary count changed")
    item = summary["partial"][0]
    require(item["path"] == DENSE + "/timing/" + PARTIAL and set(item["files"]) == {PurePosixPath(n).name for n in partial} and
            item["sha256"] == {PurePosixPath(n).name: payload.sha(n) for n in partial}, "Partial raw identities changed")
    for name in ("supervisor-recovery.json", "supervisor-recovery-ready.json"):
        value = payload.json(base + name)
        require(value["external_signals_sent"] == 0 and value["owned_processes"] == [] and
                value["restoration_required"] is False and value["mode"] == "no-owned", "Recovery contract changed")


def verify_payload(root, manifest, shared_blobs):
    """Return a verified partial-archive receipt; raise ValueError on mismatch."""
    payload = Payload(root, manifest, shared_blobs)
    payload.verify_inventory()
    plan = payload.json("dense/plan.json")
    frozen = payload.json("dense/native-frozen.json")
    old = payload.json("dense/original/native-frozen.json")
    require(payload.sha("dense/plan.json") == PLAN_SHA and payload.sha("dense/public.json") == PUBLIC_SHA,
            "Frozen Dense plan or correctness receipt identity changed")
    require(plan["scope"] == payload.json("dense/scope.json")["scope"], "Predeclared Dense scope changed")
    require(plan["scope"]["rows"] == 14 and len(plan["scope"]["targets"]) == 6 and len(plan["scope"]["controls"]) == 8 and
            len(set(plan["scope"]["targets"] + plan["scope"]["controls"])) == 14 and
            plan["scope"]["cpus"] == [11, 2, 13, 4, 6] and plan["scope"]["max_sibling"] == 0.01 and
            plan["scope"]["floor"] == 0.98 and plan["scope"]["target_gm_min"] == 1.03 and
            plan["scope"]["roles"] == ["current", "combined"] and plan["scope"]["children_per_role"] == 3 and
            plan["scope"]["windows_per_row"] == 2 and plan["scope"]["completion_attempts_per_pass"] == 1 and
            "target_min" not in plan["scope"], "Pilot acceptance scope changed")
    require(len(frozen["fixtures"]) == 72 and len(frozen["tasks"]) == 144 and
            frozen["config"]["iterations"] == {"65536": 100, "1048576": 20, "full": 1}, "Frozen original schedule changed")
    for field in ("config", "fixtures", "tasks", "references"):
        require(frozen[field] == old[field], "Original frozen matrix identity changed: " + field)
    require(plan["manifest_sha256"] == payload.sha("dense/native-frozen.json") and
            plan["original_manifest_sha256"] == payload.sha("dense/original/native-frozen.json"), "Matrix manifest SHA mismatch")
    for role, state in plan["source_states"].items():
        source_state(payload, state, FROZEN_DIGEST if role == "combined" else None,
                     count=3322 if role == "combined" else 3319)
    sources = manifest["sources"]
    worker = payload.json("worker/experiment/candidate-source-state.json")
    require(sources == dict(frozen_current=plan["source_states"]["current"],
                           frozen_combined=plan["source_states"]["combined"],
                           worker_candidate=dict(root=WORKER, revision=worker["revision"], digest=WORKER_DIGEST,
                               sha256=worker["sha256"], dependency=worker["vail_inputs"], allowed_delta=DELTA)),
            "Frozen and original worker content source inventories changed")
    for fixture in frozen["fixtures"]:
        for path, sha, size in (("input_path", "input_sha256", "input_bytes"),
                                ("encoded_input_path", "encoded_sha256", "encoded_bytes")):
            data = payload.original(fixture[path], fixture[sha], fixture[size])
            if path == "input_path":
                require(data and data[0] == fixture["input_first_byte"], "Captured fixture first byte changed")
    for reference in frozen["references"].values():
        for path, sha in reference["file_sha256"].items():
            payload.original(path, sha)
    require(frozen["references"]["zstd"]["version"] == "1.6.0", "Pinned libzstd version changed")
    require(plan["probes"]["current"]["sha256"] == BASELINE and plan["probes"]["combined"]["sha256"] == CANDIDATE,
            "Dense candidate or original baseline image changed")
    payload.original(plan["probes"]["current"]["path"], BASELINE)
    require(payload.sha("dense/bin/dense.elf") == CANDIDATE and payload.read("dense/bin/dense.elf")[:4] == b"\x7fELF",
            "Captured Dense ELF changed")
    require(payload.json("dense/binding-before.json") == payload.json("dense/binding-after.json"), "Dense binding before-after changed")
    binding_input = payload.json("dense/binding-after.json")
    require(binding_input["source_states"] == plan["source_states"] and binding_input["worker_image_sha256"] == CANDIDATE and
            binding_input["baseline_image_sha256"] == BASELINE, "Dense final binding identity changed")
    require(plan["build"]["actual_returncode"] == 0 and plan["build"]["optimize"] == "ReleaseFast", "Actual Dense build binding missing")
    verify_worker(payload, plan)
    ns = replay_namespace(payload, plan)
    verify_public(payload, plan, frozen, ns)
    complete, partial, qualified = verify_windows(payload, plan, frozen, ns)
    verify_managed(payload, complete, partial, qualified)
    return dict(schema="vort.zstd-dense-prepared-offline-verification.v1", verified=True,
                source_digest=WORKER_DIGEST, frozen_candidate_source_digest=FROZEN_DIGEST,
                source_inputs=3322, baseline_source_inputs=3319, vail_inputs=18,
                named_tests_per_target=15, worker_release_build_steps=11,
                baseline_public_replayed=144, candidate_fresh_public_replayed=144,
                public_actual_returncode=0, public_replay_actual_returncode=0,
                complete_windows=85, complete_window_raw_reports=510, partial_windows=1,
                partial_raw_reports=6, partial_path=PARTIAL, partial_raw_validated=6,
                native_attempts=516, last_verified_native=515, guard_snapshots=1378,
                immutable_pins=198, qualified_per_pass=qualified, actual_returncode=1,
                foreign_after_child=dict(pid=1619069, starttime=322328547),
                external_signals_sent=0, owned_processes=[], mode="no-owned", native_restarted=False,
                source_before_after_equal=True, original_runner_review_timing_authorized=False,
                coordinator_authorized_supplement=True,
                original_full_gate="coordinator fact for canonical source; no new Dense full gate",
                original_full_gate_handle_read=False, new_dense_full_gate_executed=False,
                native_executed=False, timing_executed=False, live_reads=False,
                result_json_present=False, complete_matrix=False, adoption=False,
                aggregate_geomean_computed=False, target_ci_computed=False, full_matrix_claim=False,
                claim="verified aborted pilot archive only; no adoption or performance acceptance")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("root", type=Path, help="Materialized offline payload root")
    parser.add_argument("--manifest", type=Path, required=True)
    parser.add_argument("--shared-blobs", type=Path,
                        help="JSON map of SHA256 to already materialized canonical provider blob paths")
    args = parser.parse_args()
    manifest = json.loads(args.manifest.read_bytes())
    shared = json.loads(args.shared_blobs.read_bytes()) if args.shared_blobs else {}
    print(json.dumps(verify_payload(args.root, manifest, shared), indent=2, sort_keys=True))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
