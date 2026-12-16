#!/usr/bin/env python3
"""Reversibly pause one identified build around the unchanged frozen matrix.

Only ``launch`` is a public entry point. Its child is the controller; the parent
records that child's real OS argv, wait result, stdout, stderr and exit marker.
No source, plan, public receipt, sampling rule or confidence interval is changed.

Examples (the starttime is Linux /proc field 22, measured in clock ticks):
  python3 -B managed_sampling.py launch dry-stop --root-pid 1077871 --root-starttime 320676181
  python3 -B managed_sampling.py launch timing --root-pid 1077871 --root-starttime 320676181

dry-stop performs no codec invocation. Both modes refuse foreign active Zig
threads before sending any signal. SIGSTOP/SIGCONT use pidfds exclusively.
"""

import argparse
import datetime
import fcntl
import hashlib
import json
import os
from pathlib import Path
import shutil
import signal
import subprocess
import sys
import time
import traceback


BASE = Path(__file__).resolve().parent
MATRIX = BASE / "current-matrix"
WORKTREE = Path("/home/passchaos/project-z/vort-zstd-generic-admission-20261216")
ROOT_ARGV = ["zig", "build", "-j12", "test", "check", "check-wasm",
             "-Doptimize=ReleaseSafe", "--summary", "all"]
SCHEMA = "vort.managed-medium-sampling.v1"
STOPPED = {"T", "t"}
DEAD = {"Z", "X", "x"}
WINDOW_FILES = {"window.json"} | {
    f"{role}-{draw}.json" for role in ("current", "combined") for draw in range(3)
}


class Interrupted(Exception):
    def __init__(self, signum):
        super().__init__(f"Received signal {signum}")
        self.signum = signum


def require(condition, message):
    if not condition:
        raise RuntimeError(message)


def sha_file(path):
    digest = hashlib.sha256()
    with Path(path).open("rb") as stream:
        for block in iter(lambda: stream.read(1 << 20), b""):
            digest.update(block)
    return digest.hexdigest()


def write_json(path, value):
    """Atomic receipts live outside timing windows, never in frozen scripts."""
    path = Path(path)
    path.parent.mkdir(parents=True, exist_ok=True)
    temporary = path.with_name(path.name + f".tmp-{os.getpid()}")
    with temporary.open("x") as stream:
        json.dump(value, stream, indent=2, sort_keys=True)
        stream.write("\n")
        stream.flush()
        os.fsync(stream.fileno())
    temporary.replace(path)


def read_json(path):
    return json.loads(Path(path).read_text())


def proc_stat(path):
    raw = Path(path).read_text()
    close = raw.rfind(")")
    fields = raw[close + 2:].split()
    require(close >= 0 and len(fields) >= 22, f"Bad proc stat: {path}")
    return dict(pid=int(raw[:raw.index(" (")]), comm=raw[raw.index(" (") + 2:close],
                state=fields[0], ppid=int(fields[1]), starttime=int(fields[19]),
                utime=int(fields[11]), stime=int(fields[12]),
                cpu_ticks=int(fields[11]) + int(fields[12]))


def snapshot(pid):
    directory = Path("/proc") / str(pid)
    leader = proc_stat(directory / "stat")
    argv = [item.decode(errors="surrogateescape") for item in
            (directory / "cmdline").read_bytes().split(b"\0") if item]
    result = leader | dict(argv=argv, cwd=os.readlink(directory / "cwd"),
                           uid=directory.stat().st_uid,
                           threads={})
    for task in sorted((directory / "task").iterdir(), key=lambda p: int(p.name)):
        thread = proc_stat(task / "stat")
        result["threads"][task.name] = thread
    after = proc_stat(directory / "stat")
    require((after["pid"], after["starttime"]) == (leader["pid"], leader["starttime"]),
            f"PID identity changed while reading {pid}")
    require(str(pid) in result["threads"], f"Missing process leader thread {pid}")
    return result


def identity(value):
    return {key: value[key] for key in ("pid", "starttime", "argv", "cwd", "uid")}


def process_table():
    table = {}
    for directory in Path("/proc").iterdir():
        if directory.name.isdecimal():
            try:
                item = proc_stat(directory / "stat")
            except (FileNotFoundError, ProcessLookupError):
                continue
            table[item["pid"]] = item
    return table


def descendants(table, root):
    require(root in table, f"Owned root {root} is no longer live")
    found = {root}
    while True:
        children = {pid for pid, item in table.items() if item["ppid"] in found}
        combined = found | children
        if combined == found:
            return found
        found = combined


def foreign_zig(table, owned):
    active = []
    for pid, item in sorted(table.items()):
        if pid in owned or item["comm"] != "zig":
            continue
        try:
            current = snapshot(pid)
        except (FileNotFoundError, ProcessLookupError):
            continue
        if current["starttime"] != item["starttime"]:
            raise RuntimeError(f"Foreign Zig identity changed during preflight: {pid}")
        busy = [t for t in current["threads"].values()
                if t["state"] not in STOPPED | DEAD]
        if busy:
            active.append(current)
    return active


def require_no_other_sampling():
    """Inspect once; never wait for, poll or signal unrelated jobs."""
    ours = {os.getpid(), os.getppid()}
    active = []
    for pid in process_table():
        if pid in ours:
            continue
        try:
            args = [part.decode(errors="surrogateescape") for part in
                    (Path("/proc") / str(pid) / "cmdline").read_bytes().split(b"\0") if part]
        except (FileNotFoundError, ProcessLookupError):
            continue
        candidates = [Path(arg) for arg in args if Path(arg).name in {
            "managed_sampling.py", "matrix_confirm.py", "launch.py"}]
        if not candidates:
            continue
        try:
            cwd = Path(os.readlink(Path("/proc") / str(pid) / "cwd"))
        except (FileNotFoundError, ProcessLookupError):
            continue
        paths = {(path if path.is_absolute() else cwd / path).resolve() for path in candidates}
        managed = Path(__file__).resolve() in paths and any(
            part in {"controller", "launch"} for part in args)
        frozen = bool(paths & {MATRIX / name for name in ("matrix_confirm.py", "launch.py")})
        if managed or frozen and "timing" in args:
            active.append(dict(pid=pid, argv=args))
    require(not active, f"Another sampling controller is live: {active!r}")


def same_identity(expected, actual):
    return identity(expected) == identity(actual)


def stopped_cpu(value):
    require(value["state"] in STOPPED, f"Process {value['pid']} is not stopped: {value['state']}")
    require(value["threads"], f"No threads for stopped process {value['pid']}")
    for tid, thread in value["threads"].items():
        require(thread["state"] in STOPPED,
                f"Thread {tid} of {value['pid']} is not stopped: {thread['state']}")
    return dict(process_ticks=value["cpu_ticks"], threads={
        tid: dict(starttime=t["starttime"], cpu_ticks=t["cpu_ticks"], utime=t["utime"], stime=t["stime"])
        for tid, t in value["threads"].items()
    })


def stop_acknowledged(expected):
    """Bounded synchronous stop acknowledgement, with no background monitor."""
    for _ in range(512):
        current = snapshot(expected["pid"])
        require(same_identity(expected, current), f"Identity changed while stopping {expected['pid']}")
        require(current["ppid"] == expected["ppid"], f"Parent changed while stopping {expected['pid']}")
        require(current["state"] not in DEAD, f"Owned process {expected['pid']} exited during stop")
        if current["state"] in STOPPED and all(
                t["state"] in STOPPED for t in current["threads"].values()):
            return current
    raise RuntimeError(f"No complete thread-stop acknowledgement for {expected['pid']}")


class OwnedBuild:
    def __init__(self, args, run):
        self.args, self.run = args, run
        self.initial = {}
        self.fds = {}
        self.order = []
        self.signaled = []
        self.frozen = {}
        self.guard_index = 0
        self.window = None

    def save_leases(self):
        write_json(self.run / "leases.json", dict(schema=SCHEMA, root_pid=self.args.root_pid,
                   root_starttime=self.args.root_starttime, signaled=self.signaled,
                   processes={str(pid): self.initial[pid] for pid in self.order}))

    def acquire(self, pid, parent=None):
        before = snapshot(pid)
        require(before["uid"] == os.getuid(), f"Owned process {pid} has another UID")
        require(Path(before["cwd"]).resolve() == Path(self.args.worktree).resolve(),
                f"Owned process {pid} has unexpected cwd: {before['cwd']}")
        require(before["state"] not in STOPPED | DEAD and all(
                t["state"] not in STOPPED | DEAD for t in before["threads"].values()),
                f"Process {pid} already has stopped or exited threads; ownership is ambiguous")
        if parent is None:
            require(pid == self.args.root_pid and before["starttime"] == self.args.root_starttime,
                    f"Root starttime identity does not match: {before!r}")
            require(before["argv"] == ROOT_ARGV, f"Root command does not match: {before['argv']!r}")
        else:
            require(parent in self.frozen and before["ppid"] == parent,
                    f"Process {pid} is not a child of the identified stopped parent {parent}")
            parent_now = snapshot(parent)
            require(same_identity(self.initial[parent], parent_now), f"Parent {parent} identity changed")
            require(stopped_cpu(parent_now) == stopped_cpu(self.frozen[parent]),
                    f"Parent {parent} ran after its stop acknowledgement")
        fd = os.pidfd_open(pid, 0)
        try:
            after = snapshot(pid)
            require(same_identity(before, after) and before["ppid"] == after["ppid"],
                    f"PID changed while acquiring pidfd for {pid}")
        except BaseException:
            os.close(fd)
            raise
        self.initial[pid], self.fds[pid] = before, fd
        self.order.append(pid)
        self.save_leases()
        return before

    def stop(self):
        require(hasattr(os, "pidfd_open") and hasattr(signal, "pidfd_send_signal"),
                "This launcher requires Python/Linux pidfd signal support")
        require_no_other_sampling()
        table = process_table()
        require(table.get(self.args.root_pid, {}).get("starttime") == self.args.root_starttime,
                "Owned root PID/starttime no longer matches")
        owned = descendants(table, self.args.root_pid)
        initial_tree = {}
        for pid in sorted(owned):
            initial_tree[str(pid)] = snapshot(pid)
            require(initial_tree[str(pid)]["starttime"] == table[pid]["starttime"],
                    f"Initial subtree identity changed: {pid}")
        foreigners = foreign_zig(table, owned)
        write_json(self.run / "snapshots/initial.json", dict(
            timestamp_ns=time.time_ns(), owned=initial_tree, foreign_active_zig=foreigners))
        require(not foreigners, f"Foreign active Zig processes/threads; no suspension: {foreigners!r}")
        self.acquire(self.args.root_pid)
        # All threads of a parent stop before discovering and stopping children.
        # A second complete ancestry check catches descendants forked before acknowledgement.
        pending = [(self.args.root_pid, None)]
        for pid, parent in pending:
            if pid not in self.initial:
                self.acquire(pid, parent)
            # Persist the identity before signaling, so the external supervisor can recover.
            self.signaled.append(pid)
            self.save_leases()
            signal.pidfd_send_signal(self.fds[pid], signal.SIGSTOP)
            self.frozen[pid] = stop_acknowledged(self.initial[pid])
            table = process_table()
            require(table.get(pid, {}).get("starttime") == self.initial[pid]["starttime"],
                    f"Stopped parent identity disappeared: {pid}")
            children = sorted(child for child, data in table.items() if data["ppid"] == pid)
            pending.extend((child, pid) for child in children)
        self.save_leases()
        self.checkpoint("suspended-initial")

    def checkpoint(self, label):
        table = process_table()
        states, errors = {}, []
        try:
            require(descendants(table, self.args.root_pid) == set(self.frozen),
                    "Stopped subtree membership changed")
        except BaseException as error:
            errors.append(f"{type(error).__name__}: {error}")
        for pid in self.order:
            try:
                current = snapshot(pid)
                states[str(pid)] = current
                require(same_identity(self.initial[pid], current), f"Owned identity changed: {pid}")
                require(current["ppid"] == self.initial[pid]["ppid"], f"Owned parent changed: {pid}")
                require(stopped_cpu(current) == stopped_cpu(self.frozen[pid]),
                        f"Owned process/thread CPU accounting changed while stopped: {pid}")
            except BaseException as error:
                errors.append(f"{type(error).__name__}: {error}")
        try:
            foreigners = foreign_zig(table, set(self.frozen))
        except BaseException as error:
            foreigners = []
            errors.append(f"{type(error).__name__}: {error}")
        self.guard_index += 1
        write_json(self.run / "snapshots" / f"{self.guard_index:06d}-{label}.json", dict(
            timestamp_ns=time.time_ns(), guard=label, window=self.window,
            owned=states, foreign_active_zig=foreigners, cpu_unchanged=not errors,
            validation_errors=errors))
        require(not errors, "Owned stop/accounting verification failed: " + repr(errors))
        require(not foreigners, f"Foreign active Zig processes/threads during managed sampling: {foreigners!r}")

    def resume(self):
        # SIGINT/SIGTERM must not interrupt the recovery of a previously stopped tree.
        for signum in (signal.SIGINT, signal.SIGTERM):
            signal.signal(signum, signal.SIG_IGN)
        before, signals, after, errors = {}, [], {}, []
        for pid in reversed(self.signaled):
            try:
                current = snapshot(pid)
                require(same_identity(self.initial[pid], current),
                        f"Resume identity mismatch; no signal sent to current PID {pid}")
                before[str(pid)] = current
                signal.pidfd_send_signal(self.fds[pid], signal.SIGCONT)
                signals.append(dict(pid=pid, starttime=current["starttime"], signal="SIGCONT"))
            except (FileNotFoundError, ProcessLookupError):
                signals.append(dict(pid=pid, starttime=self.initial[pid]["starttime"], exited=True))
            except BaseException as error:
                errors.append(f"{type(error).__name__}: {error}")
        for pid in self.signaled:
            try:
                for _ in range(512):
                    current = snapshot(pid)
                    # An exited/reused PID is never signaled. A live owned process can execute
                    # another command after SIGCONT; starttime still binds its original identity.
                    if current["starttime"] != self.initial[pid]["starttime"]:
                        current = dict(pid=pid, original_exited=True, reused_pid=True)
                        break
                    if all(t["state"] not in STOPPED for t in current["threads"].values()):
                        break
                else:
                    raise RuntimeError(f"Owned process {pid} still has stopped threads after SIGCONT")
                after[str(pid)] = current
            except (FileNotFoundError, ProcessLookupError):
                after[str(pid)] = dict(pid=pid, exited=True)
            except BaseException as error:
                errors.append(f"{type(error).__name__}: {error}")
        for fd in self.fds.values():
            os.close(fd)
        write_json(self.run / "snapshots/final-resumed.json", dict(
            timestamp_ns=time.time_ns(), before_resume=before, signals=signals,
            after_resume=after, errors=errors, resumed=not errors))
        return not errors


def previous_receipt(directory, required=False):
    terminal, marker = directory / "timing-terminal.json", directory / "timing.exit"
    outputs = [directory / ("timing" + suffix) for suffix in (".stdout", ".stderr")]
    present = [path.exists() for path in (terminal, marker, *outputs)]
    if not any(present):
        require(not required, "Timing windows exist without a confirmed previous terminal receipt")
        return None
    require(all(present), "Previous timing execution has no complete external terminal receipt")
    data = read_json(terminal)
    require(type(data.get("returncode")) is int and data.get("argv"), "Invalid previous terminal record")
    require(marker.read_text().strip() == str(data["returncode"]), "Previous timing exit marker mismatch")
    require(data["plan_sha256"] == sha_file(MATRIX / "plan.json"), "Previous terminal plan mismatch")
    for suffix, path in zip(("stdout", "stderr"), outputs):
        require(data[suffix + "_sha256"] == sha_file(path), f"Previous terminal {suffix} hash mismatch")
    return data


def existing_windows():
    timing = MATRIX / "timing"
    if not timing.exists():
        return {}
    require(timing.is_dir() and not timing.is_symlink(), "Unsafe timing directory")
    found = {}
    for path in timing.rglob("*"):
        require(not path.is_symlink(), f"Symlink in timing evidence: {path}")
        relative = path.relative_to(timing)
        if path.is_file():
            require(len(relative.parts) == 5, f"Unexpected timing file location: {path}")
        if path.is_dir() and len(relative.parts) == 4:
            require(all(child.is_file() and not child.is_symlink() for child in path.iterdir()),
                    f"Non-file in timing window: {path}")
            found[str(relative)] = {child.name for child in path.iterdir()}
    return found


def prepare_windows(run, module, plan, frozen):
    windows = existing_windows()
    proof = previous_receipt(run / "previous-timing", required=bool(windows))
    tasks = {module.task_id(task) for task in frozen["tasks"]}
    completed, quarantine, completed_hashes = set(), [], {}
    for name, names in sorted(windows.items()):
        label, pass_index, epoch, cpu = Path(name).parts
        require(label in tasks and pass_index in {"0", "1"} and epoch in {"0", "1"}
                and cpu in {str(value) for value in module.CPUS}, f"Unexpected window coordinates: {name}")
        path = MATRIX / "timing" / name
        if names == WINDOW_FILES:
            completed.add(name)
            completed_hashes[name] = {item.name: sha_file(item) for item in path.iterdir()}
            continue
        # window.json is the completion marker. An inconsistent marker is corruption,
        # never a reason to discard a completed measurement and sample another.
        require("window.json" not in names, f"Inconsistent completed window; refusing resampling: {name}")
        require(names <= WINDOW_FILES - {"window.json"}, f"Unknown files in incomplete window: {name}")
        require(proof is not None, f"Cannot quarantine without a previous terminal: {name}")
        destination = run / "quarantine" / name
        destination.parent.mkdir(parents=True, exist_ok=True)
        path.rename(destination)
        quarantine.append(dict(window=name, path=str(destination), files={
            item.name: sha_file(item) for item in destination.iterdir()
        }))
    write_json(run / "window-continuation.json", dict(
        completed_before=sorted(completed), quarantined=quarantine,
        completed_hashes=completed_hashes,
        previous_terminal=proof, policy="Replay all complete windows; quarantine only uncommitted incomplete windows"))
    return completed


def run_matrix(build, run, module, completed):
    original_window = module.run_window
    original_guard = module.ensure_compilers_inactive
    replayed, visited = set(), set()

    def guarded():
        # Keep the frozen ps-based check and strengthen it with every thread of
        # both the identified stopped tree and foreign Zig processes.
        try:
            original_guard()
        finally:
            build.checkpoint("matrix-guard")

    def window(path, plan, frozen, task, cpu, pass_index, replay=False):
        name = str(path.relative_to(MATRIX / "timing"))
        build.window = name
        visited.add(name)
        if path.exists():
            require({item.name for item in path.iterdir()} == WINDOW_FILES,
                    f"Unexpected incomplete window in this execution: {name}")
            guarded()
            result = original_window(path, plan, frozen, task, cpu, pass_index, replay=True)
            guarded()
            replayed.add(name)
            return result
        require(not replay, f"Missing replay window: {name}")
        return original_window(path, plan, frozen, task, cpu, pass_index, replay=False)

    module.ensure_compilers_inactive = guarded
    module.run_window = window
    old_argv = sys.argv
    # This is the imported original parser's argument list, not an OS terminal receipt.
    # The supervisor separately records the actual managed controller OS argv.
    sys.argv = [str(MATRIX / "matrix_confirm.py"), "timing"]
    try:
        code = module.main()
        require(completed <= replayed, f"Completed evidence was not replayed: {sorted(completed - replayed)}")
        actual = {str(path.parent.relative_to(MATRIX / "timing"))
                  for path in (MATRIX / "timing").rglob("window.json")}
        require(visited == actual, "Unvisited/orphan completed windows in timing evidence")
        return code
    finally:
        module.ensure_compilers_inactive = original_guard
        module.run_window = original_window
        sys.argv = old_argv
        before_hashes = read_json(run / "window-continuation.json")["completed_hashes"]
        preserved = {name: {item.name: sha_file(item) for item in
                     (MATRIX / "timing" / name).iterdir()} == hashes
                     for name, hashes in before_hashes.items()}
        write_json(run / "window-replay.json", dict(
            completed_before=sorted(completed), replayed=sorted(replayed), visited=sorted(visited),
            completed_windows_unchanged=preserved))
        require(all(preserved.values()), "Previously completed window bytes changed")


def controller(args):
    run = Path(args.run_dir).resolve()
    require(run.parent == BASE / "managed-runs", "Controller run directory is outside managed-runs")
    supervisor = read_json(run / "supervisor.json")
    require(supervisor["pid"] == os.getppid(), "Controller requires its live external supervisor")
    parent = snapshot(os.getppid())
    require(same_identity(supervisor["process"], parent), "Supervisor identity changed")
    own = snapshot(os.getpid())
    write_json(run / "controller-identity.json", own)
    require(own["argv"] == supervisor["controller_argv"], "Actual controller OS argv mismatch")
    require(supervisor["controller_sha256"] == sha_file(__file__), "Controller source changed after launch")
    for signum in (signal.SIGINT, signal.SIGTERM):
        signal.signal(signum, lambda received, frame: (_ for _ in ()).throw(Interrupted(received)))
    os.sched_setaffinity(0, {0})
    build = OwnedBuild(args, run)
    code, cleanup_ok, error = 1, False, None
    immutable = {str(path): sha_file(path) for path in (
        MATRIX / "plan.json", MATRIX / "public.json", MATRIX / "public-terminal.json",
        *sorted(MATRIX.glob("*.py")), *sorted((MATRIX / "helpers").glob("*.py")))}
    write_json(run / "supplement.json", dict(
        schema=SCHEMA, controller_source=str(Path(__file__).resolve()),
        controller_sha256=sha_file(__file__), actual_controller_argv=own["argv"],
        mode=args.mode, immutable_inputs=immutable,
        method="Import original matrix.main; wrap compiler guards and replay complete windows only",
        sampling_changed=False, confidence_interval_changed=False, performance_selection_added=False))
    try:
        require_no_other_sampling()
        completed, module = set(), None
        if args.mode == "timing":
            sys.path.insert(0, str(MATRIX))
            import matrix_confirm as module
            frozen, plan = module.manifest(), module.read(MATRIX / "plan.json")
            require(plan["scope"] == module.SCOPE, "Frozen scope mismatch")
            module.validate_input(plan, frozen, False)
            module.require_public_receipt(plan, frozen)
            completed = prepare_windows(run, module, plan, frozen)
        build.stop()
        if args.mode == "dry-stop":
            build.checkpoint("dry-stop-confirmation")
            code = 0
        else:
            code = run_matrix(build, run, module, completed)
        build.window = None
        build.checkpoint("suspended-final")
    except Interrupted as caught:
        error, code = str(caught), 128 + caught.signum
        print(error, file=sys.stderr, flush=True)
    except BaseException as caught:
        error, code = f"{type(caught).__name__}: {caught}", 1
        traceback.print_exc()
    finally:
        cleanup_ok = build.resume()
        unchanged = {path: sha_file(path) == checksum for path, checksum in immutable.items()}
        if not cleanup_ok or not all(unchanged.values()):
            code = code or 3
        write_json(run / "controller-result.json", dict(
            returncode=code, error=error, cleanup_ok=cleanup_ok, immutable_unchanged=unchanged))
    return code


def emergency_resume(run):
    """Parent recovery if a controller terminates before its finally receipt."""
    lease_file = run / "leases.json"
    result_file = run / "controller-result.json"
    if result_file.exists() and read_json(result_file).get("cleanup_ok"):
        return dict(needed=False, resumed=True)
    if not lease_file.exists():
        return dict(needed=False, resumed=True, reason="No identity was leased or stopped")
    leases = read_json(lease_file)
    actions, errors = [], []
    for pid in reversed(leases["signaled"]):
        expected = leases["processes"][str(pid)]
        fd = None
        try:
            before = snapshot(pid)
            require(same_identity(expected, before), f"Emergency resume identity mismatch at PID {pid}")
            fd = os.pidfd_open(pid, 0)
            current = snapshot(pid)
            require(same_identity(before, current), f"Emergency resume PID changed at {pid}")
            signal.pidfd_send_signal(fd, signal.SIGCONT)
            actions.append(dict(pid=pid, starttime=expected["starttime"], signal="SIGCONT"))
        except (FileNotFoundError, ProcessLookupError):
            actions.append(dict(pid=pid, starttime=expected["starttime"], exited=True))
        except BaseException as error:
            errors.append(f"{type(error).__name__}: {error}")
        finally:
            if fd is not None:
                os.close(fd)
    return dict(needed=True, actions=actions, errors=errors, resumed=not errors)


def launch(args):
    require(hasattr(os, "pidfd_open") and hasattr(signal, "pidfd_send_signal"),
            "Python/Linux pidfd support is required")
    with (BASE / "managed-sampling.lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        require_no_other_sampling()
        windows = existing_windows() if args.mode == "timing" else {}
        previous = previous_receipt(MATRIX, required=bool(windows)) if args.mode == "timing" else None
        stamp = datetime.datetime.now(datetime.timezone.utc).strftime("%Y%m%dT%H%M%S.%fZ")
        run = BASE / "managed-runs" / f"{stamp}-{os.getpid()}-{args.mode}"
        run.mkdir(parents=True)
        if previous is not None:
            prior = run / "previous-timing"
            prior.mkdir()
            for name in ("timing-terminal.json", "timing.exit", "timing.stdout", "timing.stderr"):
                shutil.copyfile(MATRIX / name, prior / name)
        argv = [sys.executable, "-B", str(Path(__file__).resolve()), "controller", args.mode,
                "--root-pid", str(args.root_pid), "--root-starttime", str(args.root_starttime),
                "--worktree", str(Path(args.worktree).resolve()), "--run-dir", str(run)]
        write_json(run / "supervisor.json", dict(
            schema=SCHEMA, pid=os.getpid(), process=snapshot(os.getpid()),
            actual_supervisor_argv=snapshot(os.getpid())["argv"], controller_argv=argv,
            controller_sha256=sha_file(__file__), previous_terminal_confirmed=previous is not None))
        stdout_path, stderr_path = run / "controller.stdout", run / "controller.stderr"
        child, received, observed_child = None, [], None

        def forward(signum, frame):
            received.append(signum)
            if child is not None and child.poll() is None:
                # The dedicated session contains only this controller and its probes.
                # The pre-existing build subtree is signaled individually via pidfds.
                try:
                    os.killpg(child.pid, signum)
                except ProcessLookupError:
                    pass

        old_handlers = {signum: signal.signal(signum, forward)
                        for signum in (signal.SIGINT, signal.SIGTERM)}
        try:
            with stdout_path.open("xb") as stdout, stderr_path.open("xb") as stderr:
                child = subprocess.Popen(argv, cwd=MATRIX, stdout=stdout, stderr=stderr,
                                         start_new_session=True)
                # Popen has returned after exec succeeded. Read the child's OS argv
                # from the external supervisor, independently of any child claim.
                try:
                    observed_child = snapshot(child.pid)
                    require(observed_child["argv"] == argv, "External OS argv observation mismatch")
                    write_json(run / "external-controller-identity.json", observed_child)
                except (FileNotFoundError, ProcessLookupError):
                    observed_child = None
                if args.mode == "timing":
                    for name in ("timing.exit", "timing-terminal.json"):
                        (MATRIX / name).unlink(missing_ok=True)
                print(json.dumps(dict(event="launched", mode=args.mode, controller_pid=child.pid,
                                      controller_starttime=observed_child["starttime"] if observed_child else None,
                                      argv=argv, run_directory=str(run),
                                      stdout=str(stdout_path), stderr=str(stderr_path))), flush=True)
                # A signal arriving before Popen returned is forwarded once the child exists.
                for signum in list(received):
                    try:
                        os.killpg(child.pid, signum)
                    except ProcessLookupError:
                        pass
                returncode = child.wait()
            for signum in old_handlers:
                signal.signal(signum, signal.SIG_IGN)
            recovery = emergency_resume(run)
            write_json(run / "supervisor-recovery.json", recovery)
            actual = observed_child["argv"] if observed_child is not None else None
            terminal = dict(
                schema=SCHEMA, argv=argv, actual_os_argv=actual, returncode=returncode,
                child_pid=child.pid, waited_terminal=True,
                controller_sha256=sha_file(__file__), plan_sha256=sha_file(MATRIX / "plan.json"),
                stdout_sha256=sha_file(stdout_path), stderr_sha256=sha_file(stderr_path),
                supplement=str(run / "supplement.json"), run_directory=str(run),
                received_signals=received, recovery_ok=recovery["resumed"])
            write_json(run / "supervisor-terminal.json", terminal)
            (run / "controller.exit").write_text(str(returncode) + "\n")
            if args.mode == "timing":
                shutil.copyfile(stdout_path, MATRIX / "timing.stdout")
                shutil.copyfile(stderr_path, MATRIX / "timing.stderr")
                write_json(MATRIX / "timing-terminal.json", terminal)
                (MATRIX / "timing.exit").write_text(str(returncode) + "\n")
            print(json.dumps(dict(mode=args.mode, returncode=returncode, run_directory=str(run),
                                  terminal=str(run / "supervisor-terminal.json"),
                                  recovery_ok=recovery["resumed"])), flush=True)
            if not recovery["resumed"]:
                return 3
            return returncode if returncode >= 0 else 128 - returncode
        finally:
            # Also recover if the supervisor itself encounters an exception. A live
            # child receives SIGTERM in its dedicated session, runs its finally and
            # is waited to an actual terminal before identity-checked parent recovery.
            for signum in old_handlers:
                signal.signal(signum, signal.SIG_IGN)
            if child is not None:
                if child.poll() is None:
                    try:
                        os.killpg(child.pid, signal.SIGTERM)
                    except ProcessLookupError:
                        pass
                    child.wait()
                if not (run / "supervisor-recovery.json").exists():
                    write_json(run / "supervisor-recovery.json", emergency_resume(run))
            for signum, handler in old_handlers.items():
                signal.signal(signum, handler)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("action", choices=("launch", "controller"))
    parser.add_argument("mode", choices=("dry-stop", "timing"))
    parser.add_argument("--root-pid", type=int, default=1077871)
    parser.add_argument("--root-starttime", type=int, default=320676181)
    parser.add_argument("--worktree", type=Path, default=WORKTREE)
    parser.add_argument("--run-dir", type=Path, help=argparse.SUPPRESS)
    args = parser.parse_args()
    require(args.root_pid > 1 and args.root_starttime > 0, "Invalid root process identity")
    require(Path(args.worktree).resolve() == WORKTREE, "Only the authorized build worktree is managed")
    if args.action == "launch":
        require(args.run_dir is None, "launch chooses a fresh external receipt directory")
        return launch(args)
    require(args.run_dir is not None, "controller requires its supervisor-created run directory")
    return controller(args)


if __name__ == "__main__":
    raise SystemExit(main())
