"""Read-only replay of managed sampling receipts, without importing launchers.

``verify_management(root)`` accepts the extracted archival root and returns a
JSON-serializable summary. Invalid evidence raises ``ValueError`` with the
receipt path. Missing historical source bytes and the unknown original build
terminal are reported explicitly; a source hash claim is never a source copy.
The function does not read /proc, execute codecs, or send signals.
"""

import argparse
from collections import Counter, defaultdict
import hashlib
import json
from pathlib import Path
import re


BASE = Path("/tmp/vort-medium-adoption-20261216")
WORKTREE = "/home/passchaos/project-z/vort-zstd-generic-admission-20261216"
ROOT_PID, ROOT_STARTTIME = 1077871, 320676181
ROOT_ARGV = ["zig", "build", "-j12", "test", "check", "check-wasm",
             "-Doptimize=ReleaseSafe", "--summary", "all"]
MANAGED_SCHEMA = "vort.managed-medium-sampling.v1"
QUEUE_SCHEMA = "vort.medium-managed-queue.v1"
MANAGER_SHA = "4e9eb1177e23fdc1459a2a9aa61863c0d9aead3a33c2005a04f2506d065470b9"
EARLY_MANAGER_SHA = "35f73255eafa2de687b1a0f2306f2bfe50142992144effa285ec02f13c59fe9a"
OLD_QUEUE_SHA = "4ec1b79d6cc15c24609f49f072d142b2842c41971a73c5ea0f5cc787ca8e70b2"
FIXED_QUEUE_SHA = "52099a5f1ba5bfd58859aa019eac64ecde7ea1b3bdb868edce81c08088cc27f3"
EARLY_RUN = "20261216T115258.101806Z-1284034-dry-stop"
FINAL_RUN = "20261216T131926.875697Z-1445950-timing"
OLD_QUEUE = "20261216T120123.527848Z-1296212"
FIXED_QUEUE = "20261216T130554.099129Z-1417944"
STOPPED = {"T", "t"}
DEAD = {"Z", "X", "x"}
WINDOW_FILES = {"window.json"} | {
    f"{role}-{draw}.json" for role in ("current", "combined") for draw in range(3)
}


def require(condition, path, message):
    if not condition:
        raise ValueError(f"{path}: {message}")


def read(path):
    try:
        return json.loads(path.read_bytes())
    except (OSError, ValueError) as error:
        raise ValueError(f"{path}: cannot read JSON: {error}") from error


def identity(value):
    return tuple(value[key] for key in ("pid", "starttime", "argv", "cwd", "uid"))


def lifetime(value):
    return tuple(value[key] for key in ("pid", "starttime", "uid"))


class Verifier:
    def __init__(self, root):
        self.root = Path(root)
        self.management = self.root / "management"
        self.counts = Counter()
        self.hashes = {}
        self.missing_sources = defaultdict(set)
        self.sources = defaultdict(list)
        self.managed = {}
        self.returns = Counter()
        self.queue_returns = {}
        self.foreign_identities = set()
        self.source_claims = set()
        source_dir = self.management / "sources"
        require(source_dir.is_dir(), source_dir, "missing management source snapshots")
        for path in sorted(source_dir.rglob("*")):
            if path.is_file() and "__pycache__" not in path.parts:
                self.sources[self.sha(path)].append(path)
        index_path = self.management / "source-index.json"
        index = read(index_path)
        require({MANAGER_SHA, OLD_QUEUE_SHA, FIXED_QUEUE_SHA} <= set(index),
                index_path, "missing original manager/old/fixed queue source identities")
        for checksum, item in index.items():
            relative = Path(item["path"])
            require(not relative.is_absolute() and ".." not in relative.parts
                    and relative == Path("management/sources") / (checksum + ".py"),
                    index_path, "source index path escapes snapshot directory")
            require(self.sha(self.root / relative) == checksum, index_path, "source index SHA differs from copied bytes")
            require(item.get("role") in {"manager", "queue"} and item.get("original_paths"),
                    index_path, "source index has no original path/role")
            require(all(Path(original).is_relative_to(BASE) for original in item["original_paths"]),
                    index_path, "source index original path is outside experiment")
        require(index[MANAGER_SHA]["role"] == "manager"
                and all(index[sha]["role"] == "queue" for sha in (OLD_QUEUE_SHA, FIXED_QUEUE_SHA)),
                index_path, "source index role differs from pinned identity")

    def sha(self, path):
        if path not in self.hashes:
            digest = hashlib.sha256()
            try:
                with path.open("rb") as stream:
                    for block in iter(lambda: stream.read(1 << 20), b""):
                        digest.update(block)
            except OSError as error:
                raise ValueError(f"{path}: cannot hash file: {error}") from error
            self.hashes[path] = digest.hexdigest()
        return self.hashes[path]

    def source(self, original, checksum, receipt, missing_ok=False):
        require(isinstance(checksum, str) and re.fullmatch(r"[0-9a-f]{64}", checksum),
                receipt, f"invalid source SHA for {original}")
        original = Path(original)
        require(original.is_relative_to(BASE), receipt, f"unexpected source path {original}")
        relative = original.relative_to(BASE)
        candidates = []
        if relative.parts[0] == "current-matrix":
            candidates.append(self.root.joinpath(*relative.parts[1:]))
            candidates.append(self.management / "sources" / relative)
        else:
            candidates.append(self.management / "sources" / relative)
            candidates.append(self.management / relative)
        matches = [path for path in candidates if path.is_file() and self.sha(path) == checksum]
        # Versioned launcher snapshots have .executed/.fixed names. Their bytes
        # independently bind the recorded SHA even when no same-name copy exists.
        if not matches and relative.name in {"managed_sampling.py", "queued_sampling.py"}:
            matches = self.sources.get(checksum, [])
        if not matches:
            if missing_ok:
                self.missing_sources[(str(original), checksum)].add(
                    str(receipt.relative_to(self.root)))
                return False
            require(False, receipt, f"source bytes absent or SHA differs: {original} {checksum}")
        self.source_claims.add((str(original), checksum))
        return True

    def terminal(self, directory, prefix, name, schema):
        path = directory / name
        value = read(path)
        require(value.get("schema") == schema, path, "terminal schema mismatch")
        require(type(value.get("returncode")) is int, path, "missing actual integer returncode")
        require(value.get("waited_terminal") is True, path, "terminal was not waited")
        require(value.get("argv"), path, "missing requested argv")
        for kind in ("stdout", "stderr"):
            output = directory / f"{prefix}.{kind}"
            require(self.sha(output) == value.get(kind + "_sha256"), path, f"{kind} SHA mismatch")
            self.counts["terminal_output_hashes"] += 1
        marker = directory / f"{prefix}.exit"
        require(marker.is_file() and marker.read_text().strip() == str(value["returncode"]),
                path, "actual exit marker mismatch")
        self.counts["terminals"] += 1
        return value

    def process(self, value, key, path, stopped=False):
        require(str(value.get("pid")) == str(key), path, f"process key/PID mismatch {key}")
        require(type(value.get("starttime")) is int and value["starttime"] > 0,
                path, f"invalid process starttime {key}")
        require(type(value.get("uid")) is int, path, f"invalid process UID {key}")
        require(isinstance(value.get("argv"), list) and isinstance(value.get("cwd"), str),
                path, f"missing command/cwd {key}")
        self.accounting(value, path)
        threads = value.get("threads")
        require(isinstance(threads, dict) and str(key) in threads, path, f"missing leader thread {key}")
        if stopped:
            require(value.get("state") in STOPPED, path, f"owned process {key} is active")
        for tid, thread in threads.items():
            require(str(thread.get("pid")) == tid, path, f"thread key/TID mismatch {key}/{tid}")
            require(type(thread.get("starttime")) is int and thread["starttime"] > 0,
                    path, f"invalid thread starttime {key}/{tid}")
            require(thread.get("ppid") == value.get("ppid"), path, f"thread parent mismatch {key}/{tid}")
            self.accounting(thread, path)
            if stopped:
                require(thread.get("state") in STOPPED, path, f"owned thread {key}/{tid} is active")
        require(threads[str(key)]["starttime"] == value["starttime"], path, f"leader starttime mismatch {key}")

    @staticmethod
    def accounting(value, path):
        require(all(type(value.get(k)) is int and value[k] >= 0 for k in ("utime", "stime", "cpu_ticks")),
                path, "invalid CPU accounting")
        require(value["cpu_ticks"] == value["utime"] + value["stime"], path, "CPU ticks != utime + stime")

    def root_identity(self, value, path):
        require(value.get("pid") == ROOT_PID and value.get("starttime") == ROOT_STARTTIME,
                path, "authorized root PID/starttime differs")
        require(value.get("argv") == ROOT_ARGV and value.get("cwd") == WORKTREE,
                path, "authorized root command/cwd differs")

    def ancestry(self, table, path):
        require(str(ROOT_PID) in table, path, "owned root missing")
        self.root_identity(table[str(ROOT_PID)], path)
        for key, value in table.items():
            self.process(value, key, path)
            require(value["cwd"] == WORKTREE, path, f"owned worktree differs {key}")
            require(value["uid"] == table[str(ROOT_PID)]["uid"], path, f"owned UID differs {key}")
            seen, cursor = set(), key
            while cursor != str(ROOT_PID):
                require(cursor not in seen and cursor in table, path, f"child lacks root ancestry {key}")
                seen.add(cursor)
                cursor = str(table[cursor]["ppid"])

    def foreign(self, values, owned, path):
        seen = set()
        for value in values:
            key = str(value.get("pid"))
            self.process(value, key, path)
            require(key not in owned and key not in seen, path, "foreign PID is owned or duplicate")
            require(value.get("comm") == "zig", path, "foreign process is not Zig")
            require(any(t["state"] not in STOPPED | DEAD for t in value["threads"].values()),
                    path, "foreign active receipt has no active threads")
            seen.add(key)
            self.foreign_identities.add((value["pid"], value["starttime"]))

    def frozen(self, current, baseline, leased, path):
        require(set(current) == set(baseline) == set(leased), path, "stopped subtree membership differs")
        self.ancestry(current, path)
        for key, value in current.items():
            self.process(value, key, path, stopped=True)
            require(identity(value) == identity(leased[key]) and value["ppid"] == leased[key]["ppid"],
                    path, f"leased command/cwd/identity/parent changed {key}")
            old = baseline[key]
            require(all(value[k] == old[k] for k in ("utime", "stime", "cpu_ticks")),
                    path, f"process CPU changed after STOP acknowledgement {key}")
            require(set(value["threads"]) == set(old["threads"]), path, f"thread membership changed {key}")
            for tid, thread in value["threads"].items():
                require(all(thread[k] == old["threads"][tid][k]
                            for k in ("starttime", "utime", "stime", "cpu_ticks")),
                        path, f"thread identity/CPU changed after STOP acknowledgement {key}/{tid}")
            self.counts["stopped_process_checks"] += 1
            self.counts["stopped_thread_checks"] += len(value["threads"])

    def resume(self, directory, leases):
        path = directory / "snapshots/final-resumed.json"
        value = read(path)
        require(value.get("resumed") is True and value.get("errors") == [], path, "finally recovery failed")
        signaled = leases.get("signaled", [])
        owned = leases.get("processes", {})
        require(set(value["before_resume"]) == set(value["after_resume"]) == {str(p) for p in signaled},
                path, "finally recovery membership differs from original loans")
        signals = value.get("signals", [])
        require([item.get("pid") for item in signals] == list(reversed(signaled)),
                path, "SIGCONT order/membership differs from original identities")
        for action in signals:
            key = str(action["pid"])
            require(action.get("starttime") == owned[key]["starttime"], path, "SIGCONT starttime differs")
            require(action.get("signal") == "SIGCONT" or action.get("exited") is True,
                    path, "unexpected signal to owned process")
            self.counts["original_resume_actions"] += 1
        for key in map(str, signaled):
            for phase in ("before_resume", "after_resume"):
                current = value[phase][key]
                require(current.get("pid") == int(key), path, "resume PID differs")
                if current.get("exited") is True:
                    continue
                if current.get("original_exited") is True:
                    require(current.get("reused_pid") is True, path, "unexplained original exit/reuse")
                    continue
                require("snapshot_error" not in current, path, "resume snapshot is unverifiable")
                self.process(current, key, path)
                require(lifetime(current) == lifetime(owned[key]), path, "resume lifetime differs")
                if phase == "after_resume":
                    require(current["state"] not in STOPPED and all(
                        t["state"] not in STOPPED for t in current["threads"].values()),
                        path, f"original process/thread still stopped after SIGCONT {key}")
                    self.counts["resumed_processes"] += 1
                    self.counts["resumed_threads"] += len(current["threads"])
        recovery_path = directory / "supervisor-recovery.json"
        recovery = read(recovery_path)
        require(recovery.get("resumed") is True and not recovery.get("errors") and recovery.get("needed") is False,
                recovery_path, "unexpected external emergency recovery")

    def managed_run(self, directory):
        terminal_path = directory / "supervisor-terminal.json"
        terminal = self.terminal(directory, "controller", "supervisor-terminal.json", MANAGED_SCHEMA)
        supplement = read(directory / "supplement.json")
        supervisor = read(directory / "supervisor.json")
        result = read(directory / "controller-result.json")
        mode = supplement.get("mode")
        require(mode in {"dry-stop", "timing"} and directory.name.endswith("-" + mode),
                terminal_path, "run mode differs")
        original_run = str(BASE / "managed-runs" / directory.name)
        argv = ["/usr/bin/python3", "-B", str(BASE / "managed_sampling.py"), "controller", mode,
                "--root-pid", str(ROOT_PID), "--root-starttime", str(ROOT_STARTTIME),
                "--worktree", WORKTREE, "--run-dir", original_run]
        require(terminal.get("argv") == terminal.get("actual_os_argv") == argv,
                terminal_path, "actual controller argv differs from authorized command")
        require(terminal.get("received_signals") == [], terminal_path, "unexpected external controller signal")
        require(terminal.get("run_directory") == original_run and terminal.get("supplement") == original_run + "/supplement.json",
                terminal_path, "terminal run binding differs")
        expected_sha = EARLY_MANAGER_SHA if directory.name == EARLY_RUN else MANAGER_SHA
        require(all(d.get("controller_sha256") == expected_sha for d in (terminal, supplement, supervisor)),
                terminal_path, "historical manager SHA differs")
        self.source(BASE / "managed_sampling.py", expected_sha, terminal_path,
                    missing_ok=directory.name == EARLY_RUN)
        require(supervisor.get("controller_argv") == supplement.get("actual_controller_argv") == argv,
                terminal_path, "controller request/receipt argv differs")
        for name in ("controller-identity.json", "external-controller-identity.json"):
            path = directory / name
            current = read(path)
            self.process(current, str(current.get("pid")), path)
            require(current["pid"] == terminal.get("child_pid") and current["argv"] == argv,
                    path, "controller OS identity differs")
            require(current["cwd"] == str(BASE / "current-matrix") and current["ppid"] == supervisor["pid"],
                    path, "controller cwd/parent differs")
            if name == "controller-identity.json":
                controller = current
            else:
                require(identity(current) == identity(controller), path, "external/controller lifetime differs")
        self.process(supervisor["process"], str(supervisor["pid"]), directory / "supervisor.json")
        require(supervisor["actual_supervisor_argv"] == supervisor["process"]["argv"],
                terminal_path, "external supervisor argv differs")
        require(all(supplement.get(key) is False for key in (
            "sampling_changed", "confidence_interval_changed", "performance_selection_added")),
            terminal_path, "sampling/statistics/performance selection changed")
        pins = supplement.get("immutable_inputs", {})
        require(pins and set(pins) == set(result.get("immutable_unchanged", {})),
                terminal_path, "immutable map membership differs")
        require(all(flag is True for flag in result["immutable_unchanged"].values()),
                terminal_path, "immutable source map records a changed input")
        for source, checksum in pins.items():
            self.source(source, checksum, directory / "supplement.json")
            self.counts["immutable_input_checks"] += 1
        require(terminal.get("plan_sha256") == pins[str(BASE / "current-matrix/plan.json")],
                terminal_path, "terminal plan SHA differs from frozen input")
        require(result.get("returncode") == terminal["returncode"] and result.get("cleanup_ok") is True
                and terminal.get("recovery_ok") is True, terminal_path, "actual result/recovery differs")
        initial_path = directory / "snapshots/initial.json"
        initial = read(initial_path)
        self.ancestry(initial["owned"], initial_path)
        self.foreign(initial["foreign_active_zig"], initial["owned"], initial_path)
        lease_path = directory / "leases.json"
        guards = sorted((directory / "snapshots").glob("[0-9]*.json"))
        if not lease_path.exists():
            require(directory.name == EARLY_RUN and initial["foreign_active_zig"] and not guards
                    and terminal["returncode"] == 1 and (result.get("error") or "").startswith(
                        "RuntimeError: Foreign active Zig processes/threads; no suspension:"),
                    lease_path, "missing leases without documented foreign preflight refusal")
            leases = {"signaled": [], "processes": {}}
            self.counts["no_loan_foreign_refusals"] += 1
        else:
            leases = read(lease_path)
            require(leases.get("schema") == MANAGED_SCHEMA and leases.get("root_pid") == ROOT_PID
                    and leases.get("root_starttime") == ROOT_STARTTIME, lease_path, "lease root identity differs")
            owned = leases["processes"]
            self.ancestry(owned, lease_path)
            require(len(leases["signaled"]) == len(set(leases["signaled"]))
                    and {str(p) for p in leases["signaled"]} == set(owned), lease_path, "signal list differs from loans")
            require(leases["signaled"][0] == ROOT_PID, lease_path, "first stopped identity is not root")
            stopped = set()
            for pid in leases["signaled"]:
                if pid != ROOT_PID:
                    require(owned[str(pid)]["ppid"] in stopped, lease_path, "child STOP precedes parent acknowledgement")
                stopped.add(pid)
            require(guards and guards[0].name.endswith("-suspended-initial.json"), lease_path, "missing STOP checkpoint")
            baseline = read(guards[0])["owned"]
            foreign_guards, last_time = 0, initial["timestamp_ns"]
            for index, path in enumerate(guards, 1):
                guard = read(path)
                require(path.name.startswith(f"{index:06d}-") and path.name.endswith("-" + guard["guard"] + ".json"),
                        path, "guard sequence/label differs")
                require(guard.get("cpu_unchanged") is True and guard.get("validation_errors") == [],
                        path, "owned guard validation failed")
                require(guard["timestamp_ns"] >= last_time, path, "guard time runs backwards")
                last_time = guard["timestamp_ns"]
                self.frozen(guard["owned"], baseline, owned, path)
                self.foreign(guard["foreign_active_zig"], owned, path)
                foreign_guards += bool(guard["foreign_active_zig"])
                self.counts["guard_snapshots"] += 1
            if foreign_guards:
                require(foreign_guards == 1 and read(guards[-1])["foreign_active_zig"] and terminal["returncode"] == 1
                        and (result.get("error") or "").startswith(
                            "RuntimeError: Foreign active Zig processes/threads during managed sampling:"),
                        terminal_path, "foreign guard failure does not match actual terminal")
                self.counts["foreign_guard_failures"] += 1
            else:
                require(terminal["returncode"] in {0, 2} and result.get("error") is None
                        and read(guards[-1])["guard"] == "suspended-final", terminal_path, "successful guard terminal differs")
            self.counts["leased_runs"] += 1
            require(read(directory / "snapshots/final-resumed.json")["timestamp_ns"] >= last_time,
                    terminal_path, "finally recovery predates final stopped guard")
        self.resume(directory, leases)
        self.previous_and_windows(directory, pins)
        self.returns[str(terminal["returncode"])] += 1
        self.managed[directory.name] = terminal
        self.counts["managed_runs"] += 1

    def previous_and_windows(self, directory, pins):
        previous = directory / "previous-timing"
        if previous.exists():
            value = self.terminal(previous, "timing", "timing-terminal.json", MANAGED_SCHEMA)
            require(value.get("argv") == value.get("actual_os_argv"), previous, "previous actual argv differs")
            require(value.get("plan_sha256") == pins[str(BASE / "current-matrix/plan.json")],
                    previous, "previous terminal frozen plan differs")
            self.source(BASE / "managed_sampling.py", value["controller_sha256"], previous / "timing-terminal.json")
            self.counts["previous_terminals"] += 1
        continuation = directory / "window-continuation.json"
        if not continuation.exists():
            return
        value = read(continuation)
        replay_path = directory / "window-replay.json"
        replay = read(replay_path)
        completed = set(value["completed_before"])
        require(len(completed) == len(value["completed_before"]) and set(value["completed_hashes"]) == completed,
                continuation, "inherited window membership differs")
        require(replay["completed_before"] == value["completed_before"]
                and len(set(replay["replayed"])) == len(replay["replayed"])
                and len(set(replay["visited"])) == len(replay["visited"])
                and set(replay["replayed"]) <= completed & set(replay["visited"])
                and set(replay["completed_windows_unchanged"]) == completed
                and all(flag is True for flag in replay["completed_windows_unchanged"].values()),
                replay_path, "complete-window replay changed existing evidence")
        if value["previous_terminal"] is not None:
            require(previous.exists() and value["previous_terminal"] == read(previous / "timing-terminal.json"),
                    continuation, "continuation prior terminal binding differs")
        for window, hashes in value["completed_hashes"].items():
            relative = Path(window)
            require(not relative.is_absolute() and ".." not in relative.parts and len(relative.parts) == 4,
                    continuation, "unsafe inherited window path")
            require(set(hashes) == WINDOW_FILES, continuation, "inherited complete window lacks seven receipts")
            for name, checksum in hashes.items():
                require(self.sha(self.root / "timing" / relative / name) == checksum,
                        continuation, f"inherited window changed: {window}/{name}")
                self.counts["inherited_window_file_hashes"] += 1
        quarantined_files = set()
        for item in value["quarantined"]:
            relative = Path(item["window"])
            require(not relative.is_absolute() and ".." not in relative.parts and len(relative.parts) == 4,
                    continuation, "unsafe quarantined window path")
            original = BASE / "managed-runs" / directory.name / "quarantine" / relative
            require(item["path"] == str(original), continuation, "quarantine original run binding differs")
            destination = directory / "quarantine" / relative
            require(set(item["files"]) <= WINDOW_FILES - {"window.json"}
                    and {p.name for p in destination.iterdir()} == set(item["files"]),
                    continuation, "quarantine contains a completed or unknown window")
            for name, checksum in item["files"].items():
                path = destination / name
                require(self.sha(path) == checksum, continuation, "quarantined raw receipt SHA differs")
                draw = read(path)
                require(type(draw.get("returncode")) is int and draw.get("argv")
                        and isinstance(draw.get("stdout"), str) and isinstance(draw.get("stderr"), str),
                        path, "quarantined draw lacks actual argv/exit/stdout/stderr")
                require(hashlib.sha256(draw["stdout"].encode()).hexdigest() == draw.get("stdout_sha256"),
                        path, "quarantined actual draw stdout SHA differs")
                quarantined_files.add(path)
                self.counts["quarantined_draws"] += 1
        require(quarantined_files == {p for p in (directory / "quarantine").rglob("*") if p.is_file()},
                continuation, "unrecorded quarantine raw receipt")
        self.counts["window_continuations"] += 1

    def queue_run(self, directory):
        terminal_path = directory / "queue-terminal.json"
        terminal = self.terminal(directory, "queue", "queue-terminal.json", QUEUE_SCHEMA)
        result = read(directory / "queue-result.json")
        supervisor = read(directory / "supervisor.json")
        expected_sha = OLD_QUEUE_SHA if directory.name == OLD_QUEUE else FIXED_QUEUE_SHA
        require(directory.name in {OLD_QUEUE, FIXED_QUEUE}, terminal_path, "unexpected queue identity")
        require(terminal.get("queue_sha256") == supervisor.get("queue_sha256") == expected_sha
                and terminal.get("manager_sha256") == supervisor.get("manager_sha256") == MANAGER_SHA,
                terminal_path, "queue/manager source SHA differs")
        self.source(BASE / "queued_sampling.py", expected_sha, terminal_path)
        self.source(BASE / "managed_sampling.py", MANAGER_SHA, terminal_path)
        require(terminal["argv"] == terminal.get("actual_os_argv") == supervisor["queue_argv"],
                terminal_path, "queue actual OS argv differs")
        require(terminal.get("received_signals") == [], terminal_path, "unexpected external queue signal")
        external_path = directory / "external-queue-identity.json"
        external = read(external_path)
        self.process(external, str(terminal["queue_pid"]), external_path)
        require(external["argv"] == terminal["argv"] and external["starttime"] == terminal["queue_starttime"]
                and external["ppid"] == supervisor["pid"], external_path, "queue external identity differs")
        self.process(supervisor["identity"], str(supervisor["pid"]), directory / "supervisor.json")
        require(supervisor["actual_os_argv"] == supervisor["identity"]["argv"], terminal_path, "queue supervisor argv differs")
        pins_path = directory / "immutable-pins.json"
        pins = read(pins_path)
        require(pins.get(str(BASE / "managed_sampling.py")) == MANAGER_SHA, pins_path, "manager pin differs")
        for original, checksum in pins.items():
            self.source(original, checksum, pins_path)
            self.counts["immutable_input_checks"] += 1
        require(result.get("foreign_signals_sent") == 0 and result.get("root_exitcode") is None
                and result.get("full_gate_handle") == 13147, terminal_path, "foreign signal/root terminal contract differs")
        require(terminal["returncode"] == result.get("intended_returncode") == 1 and result.get("status") == "error",
                terminal_path, "queue actual failure was relabeled")
        attempts = sorted((directory / "attempts").iterdir())
        require(len(attempts) == len(result["manager_attempts"]), terminal_path, "queue attempt count differs")
        actual = []
        for index, attempt in enumerate(attempts, 1):
            require(attempt.name.startswith(f"{index:03d}-"), attempt, "queue attempt sequence differs")
            path = attempt / "manager-terminal.json"
            value = self.terminal(attempt, "manager", "manager-terminal.json", QUEUE_SCHEMA)
            require(value == result["manager_attempts"][index - 1], path, "result actual manager terminal differs")
            actual.append(value)
            linked = value.get("managed_run")
            if linked is None:
                require(directory.name == OLD_QUEUE and attempt.name == "049-dry-stop"
                        and value.get("actual_os_argv") == [] and value["returncode"] == -15,
                        path, "unlinked attempt is not actual empty-argv startup failure")
                require(not (attempt / "external-manager-identity.json").exists()
                        and not (attempt / "leases.json").exists(),
                        path, "startup failure unexpectedly acquired a loan")
                require((attempt / "manager.stdout").stat().st_size == 0
                        and (attempt / "manager.stderr").stat().st_size == 0,
                        path, "empty-argv startup failure produced managed output")
                self.counts["empty_argv_startup_failures"] += 1
            else:
                original = Path(linked)
                require(original.parent == BASE / "managed-runs" and original.name in self.managed,
                        path, "manager attempt does not bind an archived managed run")
                managed = self.managed[original.name]
                require(value["returncode"] == managed["returncode"], path, "actual manager/controller terminal differs")
                require(value.get("actual_os_argv") == value["argv"], path, "manager external OS argv differs")
                external = read(attempt / "external-manager-identity.json")
                self.process(external, str(value["pid"]), path)
                require(external["argv"] == value["argv"], path, "manager external argv differs")
                if directory.name == FIXED_QUEUE:
                    require(value.get("manager_sha256") == MANAGER_SHA and value.get("manager_request")
                            and value["argv"][2] == "-c"
                            and value["argv"][6:] == value["manager_request"], path, "fixed bootstrap request binding differs")
                self.counts["linked_manager_attempts"] += 1
            self.counts["queue_attempts"] += 1
        self.queue_events(directory, actual)
        if directory.name == OLD_QUEUE:
            bug_path = directory / "startup-bug.json"
            bug = read(bug_path)
            require(bug.get("actual_os_argv") == [] and bug.get("actual_returncode") == -15
                    and bug.get("queue_actual_returncode") == 1 and bug.get("observed_attempt") == "049-dry-stop"
                    and bug.get("executed_queue_sha256") == OLD_QUEUE_SHA and bug.get("fixed_queue_sha256") == FIXED_QUEUE_SHA
                    and bug.get("manager_unchanged_sha256") == MANAGER_SHA and bug.get("root_resumed_confirmed") is True,
                    bug_path, "startup bug receipt differs from actual failure")
            require(result["error"] == "RuntimeError: External manager supervisor OS argv mismatch",
                    terminal_path, "old queue failure reason differs")
        else:
            require(actual[-1]["managed_run"] == str(BASE / "managed-runs" / FINAL_RUN)
                    and actual[-1]["returncode"] == 2 and result["error"] ==
                    "RuntimeError: Managed timing failed with actual terminal 2: ; automatic retry refused",
                    terminal_path, "fixed queue failed for an invented terminal/reason")
        self.queue_returns[directory.name] = terminal["returncode"]
        self.counts["queue_runs"] += 1

    def queue_events(self, directory, actual):
        path = directory / "events.jsonl"
        try:
            events = [json.loads(line) for line in path.read_text().splitlines()]
            stdout = [json.loads(line) for line in (directory / "queue.stdout").read_text().splitlines()]
        except (OSError, ValueError) as error:
            raise ValueError(f"{path}: invalid event stream: {error}") from error
        require(events == stdout, path, "queue event log differs from actual stdout")
        require([event.get("index") for event in events] == list(range(1, len(events) + 1)),
                path, "event sequence differs")
        terminals, preflights = [], []
        last_time = 0
        for event in events:
            require(event.get("schema") == QUEUE_SCHEMA and event.get("timestamp_ns", 0) >= last_time,
                    path, "event schema/time differs")
            last_time = event["timestamp_ns"]
            if "foreign_signals_sent" in event:
                require(event["foreign_signals_sent"] == 0, path, "signal was sent to a foreign identity")
            kind = event["event"]
            require(kind in {"owned-root-pidfd", "foreign-preflight", "foreign-pidfd-acquired",
                            "pidfd-blocking-wait", "foreign-actual-exit-events", "manager-launched",
                            "manager-output", "manager-actual-terminal", "managed-success-restored",
                            "foreign-race-only-retry", "foreign-gone-before-validated-pidfd",
                            "queue-stopped-error", "owned-root-exit-event", "queue-stopped-root-gone"},
                    path, "unexpected queue event/action")
            if kind == "owned-root-pidfd":
                self.root_identity(event["identity"], path)
            elif kind == "foreign-preflight":
                snapshot = directory / "snapshots" / Path(event["snapshot"]).name
                value = read(snapshot)
                self.process(value["root"], str(ROOT_PID), snapshot)
                self.root_identity(value["root"], snapshot)
                require(value["owned_pids"] == event["owned_pids"] and ROOT_PID in value["owned_pids"],
                        snapshot, "foreign preflight owned subtree differs")
                self.foreign(value["foreign_active_zig"], {str(p) for p in value["owned_pids"]}, snapshot)
                require(event["foreign"] == [dict(zip(("pid", "starttime", "argv", "cwd", "uid"), identity(v)))
                                              for v in value["foreign_active_zig"]],
                        snapshot, "foreign event identity differs from snapshot")
                preflights.append(snapshot.name)
            elif kind == "manager-actual-terminal":
                terminals.append(event["terminal"])
            elif kind in {"owned-root-exit-event", "queue-stopped-root-gone"}:
                require(event.get("root_exitcode") is None, path, "root terminal guessed from lifetime event")
            elif kind == "pidfd-blocking-wait":
                require(event.get("timeout") is None and event.get("root_pid") == ROOT_PID,
                        path, "foreign wait used a guessed timeout/root")
        require(terminals == actual, path, "event actual terminals differ from attempt receipts")
        require(set(preflights) == {p.name for p in (directory / "snapshots").glob("*.json")}
                and len(set(preflights)) == len(preflights), path, "foreign snapshots missing/duplicated in event log")
        require(events[-1]["event"] == "queue-stopped-error", path, "queue error has no actual final event")
        self.counts["queue_events"] += len(events)
        self.counts["queue_foreign_preflights"] += len(preflights)

    def verify(self):
        managed_root = self.management / "managed-runs"
        require(managed_root.is_dir(), managed_root, "missing all-run management evidence")
        for directory in sorted(managed_root.iterdir()):
            require(directory.is_dir(), directory, "unexpected managed-root file")
            self.managed_run(directory)
        require(len(self.managed) == 63 and EARLY_RUN in self.managed and FINAL_RUN in self.managed,
                managed_root, "archive does not contain all 63 original managed runs")
        queue_root = self.management / "queue-runs"
        require(queue_root.is_dir() and {p.name for p in queue_root.iterdir()} == {OLD_QUEUE, FIXED_QUEUE},
                queue_root, "archive does not contain both original queues")
        for directory in sorted(queue_root.iterdir()):
            self.queue_run(directory)
        self.source(BASE / "queued_sampling.py", FIXED_QUEUE_SHA, queue_root / OLD_QUEUE / "startup-bug.json")
        require(self.managed[FINAL_RUN]["returncode"] == 2, managed_root, "final actual matrix terminal was relabeled")
        timing_path = self.root / "timing-terminal.json"
        if timing_path.exists():
            final = self.terminal(self.root, "timing", "timing-terminal.json", MANAGED_SCHEMA)
            require(final == self.managed[FINAL_RUN], timing_path, "top-level terminal differs from last actual managed run")
        result_path = self.root / "result.json"
        result = read(result_path)
        require(result.get("rows_complete") == 139 and len(result.get("rows", [])) == 144
                and result.get("scope", {}).get("rows") == 144 and result.get("complete") is False,
                result_path, "partial matrix completion was relabeled")
        gate_path = self.root / "assets/full-gate.json"
        if gate_path.exists():
            gate = read(gate_path)
            gate_result = gate.get("result")
            require(gate.get("exit_code") is None and (gate_result is None or
                    isinstance(gate_result, dict) and gate_result.get("exit_code") is None),
                    gate_path, "unobserved original full-gate terminal was guessed")
        windows = list((self.root / "timing").rglob("window.json"))
        require(len(windows) == 717, self.root / "timing", "final raw scope is not 717 complete windows")
        for window in windows:
            require({p.name for p in window.parent.iterdir()} == WINDOW_FILES, window, "final window is incomplete")
        missing = [dict(original=key[0], sha256=key[1], receipts=sorted(paths))
                   for key, paths in sorted(self.missing_sources.items())]
        conditions = ["Frozen matrix is partial: 139 of 144 rows complete; actual terminal 2.",
                      "Original full-gate handle 13147 has no verified terminal; no exit code is inferred."]
        if missing:
            conditions.append("Initial preflight-refusal manager source bytes were not archived; its recorded historical SHA remains unverified.")
        return dict(schema="vort.medium-management-verification.v1", integrity_verified=True,
                    counters=dict(sorted(self.counts.items())), managed_actual_returncodes=dict(sorted(self.returns.items())),
                    queue_actual_returncodes=self.queue_returns, final_managed_run=FINAL_RUN,
                    final_managed_actual_returncode=2, final_complete_windows=len(windows),
                    matrix_rows_complete=139, matrix_scope_rows=144, matrix_complete=False,
                    unique_foreign_identities=len(self.foreign_identities), foreign_signals_sent=0,
                    verified_source_identities=len(self.source_claims), unverifiable_sources=missing,
                    source_bytes_complete=not missing, full_gate_handle=13147, full_gate_returncode=None,
                    partial_conditions=conditions)


def verify_management(root):
    """Validate every archived run and return counters plus honest limitations."""
    try:
        return Verifier(root).verify()
    except (KeyError, TypeError, IndexError, AttributeError, OSError) as error:
        raise ValueError(f"{root}: malformed management receipt structure: {error}") from error


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("root", type=Path)
    args = parser.parse_args()
    print(json.dumps(verify_management(args.root), indent=2, sort_keys=True))


if __name__ == "__main__":
    main()
