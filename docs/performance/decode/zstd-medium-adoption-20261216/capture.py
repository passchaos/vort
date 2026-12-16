"""Copy immutable inputs and all failed/successful management receipts for sealing."""

import argparse
import datetime
import hashlib
import json
import os
from pathlib import Path
import shutil


BASE = Path("/tmp/vort-medium-adoption-20261216")
PACKAGE = Path(__file__).resolve().parent
MANAGER_SHA = "4e9eb1177e23fdc1459a2a9aa61863c0d9aead3a33c2005a04f2506d065470b9"
EARLY_MANAGER_SHA = "35f73255eafa2de687b1a0f2306f2bfe50142992144effa285ec02f13c59fe9a"
OLD_QUEUE_SHA = "4ec1b79d6cc15c24609f49f072d142b2842c41971a73c5ea0f5cc787ca8e70b2"
QUEUE_SHA = "52099a5f1ba5bfd58859aa019eac64ecde7ea1b3bdb868edce81c08088cc27f3"


def read(path):
    return json.loads(Path(path).read_bytes())


def sha(path):
    digest = hashlib.sha256()
    with Path(path).open("rb") as stream:
        for data in iter(lambda: stream.read(1 << 20), b""):
            digest.update(data)
    return digest.hexdigest()


def write(path, value):
    path = Path(path)
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(value, indent=2, sort_keys=True) + "\n")


def process(pid):
    directory = Path("/proc") / str(pid)
    try:
        text = (directory / "stat").read_text()
        fields = text[text.rfind(")") + 2:].split()
        threads = {}
        for task in (directory / "task").iterdir():
            value = (task / "stat").read_text()
            parts = value[value.rfind(")") + 2:].split()
            threads[task.name] = dict(state=parts[0], starttime=int(parts[19]),
                                      utime=int(parts[11]), stime=int(parts[12]))
        return dict(pid=pid, state=fields[0], starttime=int(fields[19]), ppid=int(fields[1]),
                    argv=[part.decode(errors="surrogateescape") for part in
                          (directory / "cmdline").read_bytes().split(b"\0") if part],
                    cwd=os.readlink(directory / "cwd"), threads=threads)
    except (FileNotFoundError, ProcessLookupError):
        return dict(pid=pid, process_lifetime_no_longer_observed=True, exit_code=None)


def capture(target):
    original = BASE / "current-matrix"
    if target.exists():
        raise ValueError(f"Refusing to overwrite capture: {target}")
    shutil.copytree(original, target, ignore=shutil.ignore_patterns("__pycache__"))
    plan, frozen = read(target / "plan.json"), read(target / "native-frozen.json")
    inputs = {}
    blobs = target / "assets/input-blobs"
    blobs.mkdir(parents=True)

    def add_input(path, expected):
        path = Path(path)
        actual = sha(path)
        if actual != expected:
            raise ValueError(f"Pinned input changed: {path}")
        relative = "assets/input-blobs/" + actual
        stored = target / relative
        if not stored.exists():
            shutil.copyfile(path, stored)
        inputs[str(path)] = dict(path=relative, bytes=path.stat().st_size, sha256=actual)
        return stored

    for state in plan["source_states"].values():
        for name, expected in state["sha256"].items():
            add_input(Path(state["root"]) / name, expected)
        dependency = state["dependency"]
        for name, expected in dependency["sha256"].items():
            add_input(Path(dependency["root"]) / name, expected)
    for fixture in frozen["fixtures"]:
        for path_key, hash_key in (("input_path", "input_sha256"), ("encoded_input_path", "encoded_sha256")):
            add_input(fixture[path_key], fixture[hash_key])
    for reference in frozen["references"].values():
        for path, expected in reference["file_sha256"].items():
            add_input(path, expected)
    reference = frozen["references"]["zstd"]
    header = Path(reference["path"]).parent / "zstd.h"
    add_input(header, reference["header_sha256"])
    write(target / "assets/input-map.json", dict(schema="vort.medium-archived-inputs.v1", originals=inputs,
                                                scope="complete source states, local dependency, all plain/wire fixtures and pinned reference"))
    for role, image in plan["probes"].items():
        current = add_input(image["path"], image["sha256"])
        destination = target / "assets/images" / (role + ".elf")
        destination.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(current, destination)
        saved = read(target / "assets" / (role + "-identity.json"))
        accepted = add_input(saved["accepted_path"], saved["accepted_elf_sha256"])
        destination = target / "assets/accepted" / (role + ".elf")
        destination.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(accepted, destination)
    shutil.copyfile(Path(reference["path"]), target / "assets/images/libzstd.elf")
    destination = target / "assets/references/zstd.h"
    destination.parent.mkdir(parents=True, exist_ok=True)
    shutil.copyfile(header, destination)
    write(target / "assets/references/zstd.json", reference)
    for name in plan["candidate_delta"]:
        destination = target / "assets/source" / name
        destination.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(Path(plan["source_states"]["combined"]["root"]) / name, destination)
    # Rewrite the index only after adding current/accepted image input mappings.
    write(target / "assets/input-map.json", dict(schema="vort.medium-archived-inputs.v1", originals=inputs,
                                                scope="complete source states, local dependency, plain/wire fixtures, references and runtime images"))

    management = target / "management"
    shutil.copytree(BASE / "managed-runs", management / "managed-runs", ignore=shutil.ignore_patterns("__pycache__"))
    shutil.copytree(BASE / "queue-runs", management / "queue-runs", ignore=shutil.ignore_patterns("__pycache__"))
    source_index = {}
    old_queue = BASE / "queue-runs/20261216T120123.527848Z-1296212/queued_sampling.executed.py"
    sources = [(BASE / "managed_sampling.py", MANAGER_SHA, "manager", "frozen executed source"),
               (PACKAGE / "manager-original-35f73255.py", EARLY_MANAGER_SHA, "manager",
                "inverse of recorded lifetime-recovery patch; byte identity verified to first terminal SHA"),
               (old_queue, OLD_QUEUE_SHA, "queue", "exact executed source reconstructed and SHA verified"),
               (BASE / "queued_sampling.py", QUEUE_SHA, "queue", "READY/ACK source used by second queue")]
    for original_source, expected, role, method in sources:
        if sha(original_source) != expected:
            raise ValueError(f"Management source changed: {original_source}")
        relative = "management/sources/" + expected + ".py"
        destination = target / relative
        destination.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(original_source, destination)
        program = BASE / ("managed_sampling.py" if role == "manager" else "queued_sampling.py")
        source_index[expected] = dict(path=relative, original_paths=[str(program)], role=role,
                                     sha256=expected, provenance_method=method,
                                     copied_from=str(original_source))
    write(management / "source-index.json", source_index)
    write(management / "observer-race.json", dict(
        observer_exec_session=86223, observer_pid=1427880, observer_actual_returncode=1,
        reason="Read-only observer saw queue.exit after creation before its bytes were written; premature marker mismatch",
        primary_affected=False, subsequent_offline_recheck=dict(queue_actual_returncode=1, marker="1",
           waited_terminal=True, actual_argv_equal=True, stdout_sha256_equal=True, stderr_sha256_equal=True),
        repair_scope="Offline verifier requires completed, nonempty exit marker; original primary receipts are unchanged"))
    # Preserve raw run-independent setup/build receipts and the experiment context.
    context = management / "context"
    context.mkdir()
    for name in ("build-receipts.json", "candidate-identity.json", "frozen-baseline-build.json",
                 "frozen-baseline-identity.json", "initial-baseline-identity.json", "provenance.json",
                 "continuation.json", "identity_elf.py", "production.patch"):
        path = BASE / name
        if path.exists():
            shutil.copyfile(path, context / name)
    for directory in ("baseline", "baseline-frozen", "candidate"):
        source = BASE / directory
        if source.exists():
            shutil.copytree(source, context / directory, ignore=shutil.ignore_patterns("__pycache__"))
    public = read(target / "public-terminal.json")
    write(target / "capture-origin.json", dict(
        schema="vort.medium-capture-origin.v1", logical_root=str(original),
        public_actual_argv=public["argv"], public_interpreter=public["argv"][0],
        original_frozen_scripts_unchanged=True, production_source_changed_by_archiver=False,
        original_plan_sha256=sha(original / "plan.json"), original_public_sha256=sha(original / "public.json")))
    observation = datetime.datetime.now(datetime.timezone.utc).isoformat()
    observed = {str(pid): process(pid) for pid in (1077871, 1077874, 1141515)}
    root = observed["1077871"]
    status = "live_observed" if root.get("starttime") == 320676181 and root.get("state") not in ("Z", "X", "x") else "terminal_unobserved"
    write(target / "assets/full-gate.json", dict(
        schema="vort.live-build-gate-observation.v1", session_id=13147, pid=1077871,
        root_starttime=320676181, runner_pid=1077874, compiler_pid=1141515,
        command="taskset -c 1-6,9-14 zig build -j12 test check check-wasm -Doptimize=ReleaseSafe --summary all",
        status=status, exit_code=None, result=None, terminal_verified=False,
        observation_utc=observation, observed_processes=observed,
        policy="Original handle13147 retained; no wait, signal, pause, takeover or inferred exit code"))
    tools = target / "assets/tools"
    tools.mkdir(parents=True, exist_ok=True)
    shutil.copyfile(PACKAGE / "management_verify.py", tools / "management_verify.py")
    # Every original frozen Python/plan/public file retains its original bytes.
    for name in [*plan["scripts"], "plan.json", "public.json", "public-terminal.json", "native-frozen.json"]:
        if sha(original / name) != sha(target / name):
            raise ValueError(f"Frozen capture mutation: {name}")
    print(json.dumps(dict(capture=str(target), original_paths=len(inputs),
                          management_runs=len(list((management / "managed-runs").iterdir())),
                          queue_runs=len(list((management / "queue-runs").iterdir())),
                          full_gate_status=status, full_gate_exit_code=None)), flush=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("capture", type=Path)
    args = parser.parse_args()
    os.sched_setaffinity(0, {0})
    capture(args.capture.resolve())
