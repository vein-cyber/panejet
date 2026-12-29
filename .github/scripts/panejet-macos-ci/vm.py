"""Run one fixed Git commit using disposable, offline vm guests."""

import argparse
import fcntl
import hashlib
import io
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile
import time
import uuid


PRLCTL = "/usr/local/bin/prlctl"
GIT = "/usr/bin/git"
REMOTE = "https://github.com/vein-cyber/panejet.git"
SHA = re.compile(r"[0-9a-f]{40}")
ENV = {
    "HOME": str(Path.home()),
    "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
    "LC_ALL": "C",
    "GIT_CONFIG_NOSYSTEM": "1",
    "GIT_CONFIG_GLOBAL": "/dev/null",
    "GIT_TERMINAL_PROMPT": "0",
}


def run(*args, timeout=90, **kwargs):
    if args[0] == PRLCTL:
        kwargs.setdefault("stdout", subprocess.DEVNULL)
        kwargs.setdefault("stderr", subprocess.DEVNULL)
    return subprocess.run(args, env=ENV, check=True, timeout=timeout, **kwargs)


def output(*args, timeout=90):
    return run(*args, timeout=timeout, stdout=subprocess.PIPE).stdout


def vm_info(vm):
    return json.loads(output(PRLCTL, "list", "-i", vm, "-j"))[0]


def require_isolation(vm, directory):
    info = vm_info(vm)
    sharing = info["Miscellaneous Sharing"]
    apps = info["Shared Applications"]
    advanced = info["Advanced"]
    if (
        info["Type"] != "APPLE_VZ_VM"
        or not Path(info["Home"]).resolve().is_relative_to(directory.resolve())
        or any(info[name]["enabled"] is not False for name in (
            "Host Shared Folders", "Shared Profile", "SmartMount"
        ))
        or info["Host defined sharing"] != "Off"
        or any(sharing[name] != "off" for name in ("Shared clipboard mode", "Shared cloud"))
        or any(apps[name] != "off" for name in (
            "Host-to-guest apps sharing", "Guest-to-host apps sharing"
        ))
        or advanced["Public SSH keys synchronization"] != "off"
        or advanced["Share host location"] != "off"
    ):
        raise VerificationError("Isolation preflight failed.")

    hardware = info["Hardware"]
    allowed = {"cpu", "memory", "video", "memory_quota", "hdd0", "sound0"}
    if hardware.keys() != allowed or not (
        Path(hardware["hdd0"]["image"]).resolve().is_relative_to(Path(info["Home"]).resolve())
    ):
        raise VerificationError("Unexpected virtual hardware.")
    return info


class VerificationError(RuntimeError):
    """Message safe to publish in a check summary."""


class Retryable(VerificationError):
    """A recognized transport interruption or guest readiness fault."""


class Unresolved(VerificationError):
    """Keep the clone for diagnosis and fence this binding."""


class Blocked(Unresolved):
    """Protocol or evidence disagreement which requires operator inspection."""


class FencedLaunch(Retryable):
    """The guest prevented a delayed launch from ever claiming this attempt."""


STAGES = ("harness", "xcode", "metal", "checkout", "ghosttykit", "release",
          "architectures", "ghosttytests", "summary")
TRANSPORT_ERRORS = (
    b"PrlJob_GetRetCode: Invalid argument. An invalid argument was passed.",
    b"PrlJob_GetResult: Invalid argument. An invalid argument was passed.",
    b"Unable to open new session in this virtual machine. Make sure your virtual machine "
    b"has finished booting, runs the latest version of Parallels Tools, and is not isolated from the host OS.",
)
MAX_ATTEMPTS = 3


def atomic_write(path, data):
    with tempfile.NamedTemporaryFile(dir=path.parent, delete=False) as stream:
        temp = Path(stream.name)
        try:
            stream.write(data)
            stream.flush()
            os.fsync(stream.fileno())
            os.replace(temp, path)
            sync_directory(path.parent)
        finally:
            temp.unlink(missing_ok=True)


def sync_directory(path):
    fd = os.open(path, os.O_RDONLY)
    try:
        os.fsync(fd)
    finally:
        os.close(fd)


def save(path, record):
    atomic_write(path, (json.dumps(record, indent=2) + "\n").encode())


def redacted(line):
    for prefix in (str(Path.home()), "/Users/ciuser"):
        line = line.replace(prefix.encode(), b"[home]")
    line = re.sub(rb"(?i)(https?://)[^/\s]+@", rb"\1[redacted]@", line)
    line = re.sub(rb"(?i)(?:(?:authorization[=:]?[ \t]*)?(?:bearer|basic)[ \t]+|"
                  rb"\b[\w-]*(?:token|password|secret|api[_-]?key)[\"']?[ \t]*[=:][ \t]*)"
                  rb"(?:(?:\"[^\"\n]*\"|'[^'\n]*')|\S+)",
                  b"[redacted]", line)
    line = re.sub(rb"\b(?:gh[pousr]_[a-zA-Z0-9_]+|github_pat_[a-zA-Z0-9_]+|"
                  rb"eyJ[a-zA-Z0-9_-]+\.[a-zA-Z0-9_-]+\.[a-zA-Z0-9_-]+)\b",
                  b"[redacted]", line)
    return re.sub(rb"[\x00-\x08\x0b-\x1f\x7f]", b"?", line)


def scrub(source, destination):
    # Stream complete logs and omit multiline key bodies and oversized lines.
    private_key = False
    while line := source.readline(1024 * 1024):
        oversize = not line.endswith(b"\n") and len(line) == 1024 * 1024
        if oversize and not private_key:
            destination.write(b"[oversized line redacted]\n")
        if re.search(rb"-----BEGIN [A-Z ]*PRIVATE KEY-----", line):
            private_key = True
            if not oversize:
                destination.write(b"[private key redacted]\n")
        if re.search(rb"-----END [A-Z ]*PRIVATE KEY-----", line):
            private_key = False
        elif not private_key and not oversize:
            destination.write(redacted(line))
        if oversize:
            # A marker might straddle any chunk boundary. Discard the whole
            # oversized record, including any remaining PEM body in it.
            while line and not line.endswith(b"\n"):
                previous = line
                line = source.readline(1024 * 1024)
                boundary = previous[-64:] + line
                if re.search(rb"-----BEGIN [A-Z ]*PRIVATE KEY-----", boundary):
                    private_key = True
                if re.search(rb"-----END [A-Z ]*PRIVATE KEY-----", boundary):
                    private_key = False


class Attempt:
    def __init__(self, directory, path, record, deadline):
        self.directory = directory
        self.path = path
        self.record = record
        self.deadline = deadline
        self.nonce = record["nonce"]
        self.sha = record["sha"]
        self.incoming = f"/private/var/tmp/panejet-input-{self.nonce}"
        self.name = f"PaneJet-PJ{self.nonce.upper()}"
        self.job = path / "clone"

    def update(self, **changes):
        self.record.update(changes)
        save(self.path / "attempt.json", self.record)

    def event(self, message):
        with (self.path / "host.log").open("a") as log:
            log.write(f"{time.strftime('%Y-%m-%dT%H:%M:%SZ', time.gmtime())} {message}\n")
            log.flush()
            os.fsync(log.fileno())

    def log_transport_error(self, error):
        if error.stdout or error.stderr:
            with (self.path / "transport.log").open("ab") as log:
                for payload in (error.stdout, error.stderr):
                    if payload:
                        scrub(io.BytesIO(payload), log)
                        if not payload.endswith(b"\n"):
                            log.write(b"\n")
                log.flush()
                os.fsync(log.fileno())

    def guest(self, *args, timeout=30, stdin=None, stdout=subprocess.PIPE):
        command = (PRLCTL, "exec", self.record["vm"], *args)
        try:
            return run(*command, timeout=timeout, stdin=stdin, stdout=stdout,
                       stderr=subprocess.PIPE).stdout
        except subprocess.CalledProcessError as exc:
            self.event(f"Guest command {args[0]} failed (exit {exc.returncode})")
            if exc.stderr.strip() in TRANSPORT_ERRORS and not exc.stdout:
                self.event(exc.stderr.decode().strip())
                raise Retryable("Parallels guest transport failed.") from None
            self.log_transport_error(exc)
            raise VerificationError("Guest command failed.") from None
        except subprocess.TimeoutExpired as exc:
            self.event(f"Guest command {args[0]} timed out")
            self.log_transport_error(exc)
            raise Unresolved("Guest command timed out.") from None

    def control(self, action, *args, **kwargs):
        return self.guest("/bin/bash", f"{self.incoming}/guest-control.sh", action,
                          self.sha, self.nonce, *args, **kwargs)

    def read_guest(self, command, *args, stream=None, timeout=30):
        for delay in (1, 2, None):
            try:
                if stream is None:
                    return command(*args, timeout=timeout)
                stream.seek(0)
                stream.truncate()
                return command(*args, stdout=stream, timeout=timeout)
            except (Retryable, Unresolved):
                if delay is None:
                    raise
                time.sleep(delay)

    def wait_for_guest(self):
        until = min(self.deadline, time.time() + 180)
        observed_boot = False
        while time.time() < until:
            try:
                console = self.guest("/usr/bin/stat", "-f", "%Su", "/dev/console", timeout=8)
                if console == b"ciuser\n":
                    return
                observed_boot = True
            except Retryable:
                observed_boot = True
            except Unresolved:
                # A read-only probe may be repeated within this boot window.
                pass
            time.sleep(3)
        if not observed_boot or vm_info(self.record["vm"])["State"] != "running":
            raise Unresolved("Guest readiness could not be determined after startup.")
        raise Retryable("Aqua did not become ready in the boot window.")

    def transfer(self, archive):
        self.require_time()
        self.guest("/bin/mkdir", "-m", "755", self.incoming)
        target = f"{self.incoming}/source.tar"
        receipt_lost = False
        with archive.open("rb") as stream:
            digest = file_digest(stream)
            stream.seek(0)
            self.require_time()
            # A published file means the writer closed stdin successfully.
            try:
                self.guest("/bin/bash", "-c", f"'umask 077; /bin/cat > {target}.tmp && "
                           f"/bin/mv {target}.tmp {target}'", stdin=stream, timeout=300)
            except Retryable:
                receipt_lost = True

        # The absence sentinel is separate from a digest or a transport error.
        try:
            checksum = self.read_guest(
                self.guest, "/bin/bash", "-c",
                f"'if [ -f {target} ]; then /usr/bin/shasum -a 256 {target}; "
                "else /bin/echo ABSENT; fi'",
            )
        except Retryable:
            raise Unresolved("Could not verify the transferred archive.") from None
        if checksum == b"ABSENT\n" and receipt_lost:
            raise Retryable("Transfer receipt was lost and the archive was not published.")
        if checksum != f"{digest}  {target}\n".encode():
            raise VerificationError("Guest input checksum mismatch.")
        if receipt_lost:
            self.event("Recovered the transferred archive by checking its digest.")
        self.require_time()
        self.guest("/usr/bin/tar", "--no-same-owner", "-xf", target, "-C", self.incoming)
        self.require_time()
        self.guest("/bin/chmod", "-R", "a+rX", f"{self.incoming}/source.git")

    def prepare(self, template, number, ref):
        self.require_time()
        self.job.mkdir(mode=0o700)
        archive = freeze_source(self.job, number, self.sha, ref)
        if require_isolation(template, self.directory)["State"] != "stopped":
            raise VerificationError("CI template must be powered off.")
        self.require_time()
        self.update(phase="cloning")
        if self.expire_unsent():
            return
        run(PRLCTL, "clone", template, "--name", self.name, "--dst", self.job, timeout=300)
        vm = require_isolation(self.name, self.job)["ID"]
        self.update(vm=vm, phase="preparing")
        self.require_time()
        try:
            run(PRLCTL, "start", vm)
        except subprocess.SubprocessError:
            if require_isolation(vm, self.job)["State"] != "running":
                raise
            self.event("Recovered the VM start receipt by confirming the clone is running.")
        self.wait_for_guest()
        self.require_time()
        self.transfer(archive)

    def require_time(self):
        if time.time() >= self.deadline:
            raise VerificationError("Build deadline expired.")

    def expire_unsent(self):
        if time.time() < self.deadline:
            return False
        # Only the issuing process knows the request hasn't been sent. A
        # restart that sees the intent must still treat issuance as unknown.
        self.update(phase="cleanup", outcome="failed", reason="Build deadline expired.")
        return True

    def launch(self):
        if self.expire_unsent():
            return
        self.update(phase="launched")
        self.event("Guest launch intent persisted.")
        if self.expire_unsent():
            return
        try:
            self.control("launch")
        except Retryable:
            self.update(launch_transport_lost=True)
            self.event("Launch transport failed. Inspecting the guest claim.")
        except VerificationError:
            self.event("Launch receipt unavailable. Inspecting the guest claim.")

    def observe(self):
        # Read-only RPCs are safe to repeat. Launch is never replayed.
        until = min(self.deadline, time.time() + 30)
        while True:
            try:
                status = self.control("status", timeout=8)
                if (status == f"UNCLAIMED {self.nonce}\n".encode()
                        and self.record.get("launch_transport_lost")):
                    status = self.control("fence", timeout=8)
            except (Retryable, Unresolved):
                if time.time() >= until:
                    break
                time.sleep(3)
                continue
            match = re.fullmatch(
                rb"RESULT " + self.nonce.encode() + b" " + self.sha.encode() +
                rb" ([0-9]{1,3}) ([a-z]+)\n", status,
            )
            if match:
                code, stage = int(match[1]), match[2].decode()
                if code > 255 or stage not in (*STAGES, "none") or (code == 0 and stage != "none"):
                    raise VerificationError("Invalid guest result.")
                return code, stage
            if status == f"FENCED {self.nonce}\n".encode() and self.record.get("launch_transport_lost"):
                raise FencedLaunch("Launch transport failed and guest fenced the unclaimed workload.")
            if status == f"RUNNING {self.nonce}\n".encode():
                # The durable claim has a root worker. Give it the normal runtime window.
                until = self.deadline
            elif status in (f"CLAIMED {self.nonce}\n".encode(),
                            f"UNCLAIMED {self.nonce}\n".encode()):
                # A claim can precede the PID write or the worker can exit between reads.
                until = min(until, time.time() + 30)
            else:
                raise VerificationError("Invalid guest status.")
            if time.time() >= until:
                break
            time.sleep(3)
        raise Unresolved("Guest completion could not be established before the deadline.")

    def collect(self, *, required):
        evidence = None
        for stage in STAGES:
            manifest = self.read_guest(self.control, "manifest", stage)
            if manifest == b"ABSENT\n":
                if required:
                    raise VerificationError(f"Required guest log {stage} is missing.")
                self.event(f"Guest did not produce {stage}.log.")
                continue
            match = re.fullmatch(rb"([0-9a-f]{64})  [^\r\n]+\n", manifest)
            if not match:
                raise VerificationError("Invalid guest log manifest.")
            with tempfile.TemporaryFile(dir=self.path) as raw:
                self.read_guest(self.control, "log", stage, stream=raw, timeout=90)
                raw.seek(0)
                if file_digest(raw).encode() != match[1]:
                    raise VerificationError("Guest log transfer did not match its manifest.")
                raw.seek(0)
                if stage == "summary":
                    evidence = raw.read(65537)
                    raw.seek(0)
                write_log(raw, self.path / f"{stage}.log")
        return evidence

    def stop_retained(self):
        vm = self.record["vm"]
        if require_isolation(vm, self.job)["State"] != "stopped":
            run(PRLCTL, "stop", vm, "--kill")
        if vm_info(vm)["State"] != "stopped":
            raise Unresolved("Retained clone stop was not confirmed.")
        self.event("Powered off the retained clone after the deadline.")

    def cleanup(self):
        vm = self.record.get("vm")
        if vm:
            registered = json.loads(output(PRLCTL, "list", "-a", "-j"))
            if any(item["uuid"].strip("{}") == vm.strip("{}") for item in registered):
                if require_isolation(vm, self.job)["State"] != "stopped":
                    run(PRLCTL, "stop", vm, "--kill")
                run(PRLCTL, "delete", vm)
            registered = json.loads(output(PRLCTL, "list", "-a", "-j"))
            if any(item["uuid"].strip("{}") == vm.strip("{}") for item in registered):
                raise Unresolved("Clone deletion could not be confirmed.")
        if self.job.exists():
            shutil.rmtree(self.job)

    def execute(self, template, number, ref):
        phase = self.record["phase"]
        if phase == "new" and self.expire_unsent():
            phase = "cleanup"
        if phase == "new":
            # Enter staging before the first side effect. This branch runs once.
            self.update(phase="staging")
            self.event("Preparing isolated clone.")
            try:
                self.prepare(template, number, ref)
            except Unresolved:
                # No build ran, but the host lacks a positive transient classification.
                self.update(phase="cleanup", outcome="failed", reason="Pre-launch state was uncertain.")
            except (Retryable, VerificationError, subprocess.SubprocessError, OSError) as error:
                if self.record["phase"] == "cloning":
                    raise Unresolved("Clone creation was not confirmed. Retained clone files.") from None
                self.update(phase="cleanup",
                            outcome="retry" if isinstance(error, Retryable) else "failed",
                            reason=str(error) if isinstance(error, VerificationError)
                            else "Offline preparation failed.")
            else:
                if self.record["phase"] != "cleanup":
                    self.launch()
        elif phase in ("staging", "preparing"):
            self.update(phase="cleanup", outcome="failed", reason="Host interrupted before launch.")
        elif phase == "cloning":
            if not self.record.get("retirement_confirmed_at"):
                raise Unresolved("Clone creation was not confirmed. Retained clone files.")
            self.update(phase="finished", outcome="failed", reason="Operator verified clone retirement.")
        elif phase == "launched":
            require_isolation(self.record["vm"], self.job)

        if self.record["phase"] == "launched":
            try:
                code, stage = self.observe()
                self.event(f"Guest result exit {code}, stage {stage}. Collecting complete logs.")
                summary = self.collect(required=code == 0)
            except FencedLaunch as error:
                self.update(phase="cleanup", outcome="retry", reason=str(error))
            except (Retryable, Unresolved, subprocess.SubprocessError, OSError):
                if time.time() >= self.deadline:
                    self.stop_retained()
                raise Unresolved("Guest result or logs unavailable. Clone retained for recovery.") from None
            except VerificationError as error:
                self.update(phase="blocked", outcome="failed", reason=str(error))
                raise
            else:
                if code:
                    self.update(phase="cleanup", outcome="failed",
                                reason=f"Guest verification failed at {stage} (exit {code})."
                                if stage != "none" else f"Guest harness failed (exit {code}).")
                else:
                    try:
                        result = require_evidence(summary)
                    except (VerificationError, ValueError, TypeError, KeyError):
                        self.update(phase="cleanup", outcome="failed", reason="Invalid build evidence.")
                    else:
                        self.update(phase="cleanup", outcome="passed", passed=result["passedTests"],
                                    reason="Guest verification passed.")

        if self.record["phase"] == "blocked":
            raise Blocked(self.record["reason"])
        if self.record["phase"] == "cleanup":
            self.cleanup()
            reason = self.record["reason"]
            self.event(reason)
            self.update(phase="finished", retry_at=time.time() + min(30, 5 * 2**self.record["index"]))
        return self.record


def write_log(raw, path):
    with tempfile.NamedTemporaryFile(dir=path.parent, delete=False) as stream:
        temp = Path(stream.name)
        try:
            scrub(raw, stream)
            stream.flush()
            os.fsync(stream.fileno())
            os.replace(temp, path)
            sync_directory(path.parent)
        finally:
            temp.unlink(missing_ok=True)


def file_digest(stream):
    digest = hashlib.sha256()
    for chunk in iter(lambda: stream.read(1024 * 1024), b""):
        digest.update(chunk)
    return digest.hexdigest()


def require_evidence(data):
    if data is None or len(data) > 65536:
        raise VerificationError("Missing build evidence for the requested SHA.")
    result = json.loads(data)
    if (
        result["result"] != "Passed"
        or type(result["passedTests"]) is not int
        or result["passedTests"] < 1
        or type(result["failedTests"]) is not int
        or result["failedTests"] != 0
    ):
        raise VerificationError("GhosttyTests did not pass.")
    return result


def freeze_source(job, number, sha, ref):
    media = job / "media"
    media.mkdir()
    repo = media / "source.git"
    run(GIT, "init", "--bare", "--initial-branch=ci", "--template=", repo,
        stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    run(GIT, "-C", repo, "-c", "fetch.fsckObjects=true", "-c", "http.sslVerify=true",
        "fetch", "--no-tags", "--no-auto-maintenance", "--depth=1", REMOTE,
        f"+refs/pull/{number}/{ref}:refs/heads/ci", timeout=300,
        stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    if output(GIT, "-C", repo, "rev-parse", "refs/heads/ci").strip() != sha.encode():
        raise VerificationError("PR ref changed before the source was frozen.")
    run(GIT, "-C", repo, "symbolic-ref", "HEAD", "refs/heads/ci")
    for script in ("guest.sh", "guest-control.sh"):
        shutil.copyfile(Path(__file__).with_name(script), media / script)
    archive = job / "source.tar"
    run("/usr/bin/tar", "--no-mac-metadata", "-cf", archive, "-C", media,
        "source.git", "guest.sh", "guest-control.sh")
    return archive


def build(template, directory, number, sha, *, history, deadline, verify_current,
          ref="merge"):
    if not SHA.fullmatch(sha) or not 0 < number < 2**31 or ref not in ("merge", "head"):
        raise ValueError("Expected a PR number, ref type and exact commit SHA")

    for index in range(MAX_ATTEMPTS):
        path = history / f"attempt-{index + 1}"
        state = path / "attempt.json"
        if state.exists():
            record = json.loads(state.read_text())
            if record["sha"] != sha or record["index"] != index:
                raise Unresolved("Build attempt binding mismatch.")
        else:
            if time.time() >= deadline:
                raise VerificationError("Build deadline expired.")
            path.mkdir(mode=0o700, exist_ok=True)
            sync_directory(history)
            record = {"sha": sha, "index": index, "nonce": uuid.uuid4().hex, "phase": "new"}
            save(state, record)
        if record["phase"] == "new" and time.time() < deadline:
            require_idle_guests(directory)
            verify_current()
        attempt = Attempt(directory, path, record, deadline)
        try:
            result = attempt.execute(template, number, ref)
        except (VerificationError, subprocess.SubprocessError, OSError) as error:
            reason = str(error) if isinstance(error, VerificationError) else "Clone operation failed."
            attempt.event(reason)
            if attempt.record["phase"] == "blocked":
                raise Blocked(reason) from None
            raise Unresolved(reason) from None
        if result["outcome"] == "passed":
            return {"passedTests": result["passed"], "attempts": index + 1}
        if result["outcome"] != "retry":
            raise VerificationError(result["reason"])
        if index + 1 < MAX_ATTEMPTS:
            if result["retry_at"] >= deadline:
                raise VerificationError("Insufficient time for another attempt.")
            time.sleep(max(0, min(30, result["retry_at"] - time.time())))
    raise VerificationError(f"Guest infrastructure retry budget exhausted ({MAX_ATTEMPTS} attempts).")


def attempt_records(directory):
    attempts = list(directory.glob("ci-logs/pr-*/*/attempt-*/attempt.json"))
    attempts.extend(directory.glob("diagnostic-*/attempt-*/attempt.json"))
    return attempts


def require_idle_guests(directory, *, confirming=False):
    registered = json.loads(output(PRLCTL, "list", "-a", "-j"))
    for state in attempt_records(directory):
        attempt = json.loads(state.read_text())
        name = f"PaneJet-PJ{attempt['nonce'].upper()}"
        uuid_ = attempt.get("vm")
        if any(item["name"] == name or (uuid_ and item["uuid"].strip("{}") == uuid_.strip("{}"))
               for item in registered):
            raise Unresolved(f"Clone {uuid_ or name} is still registered. Inspect {state}.")
        if (not confirming and attempt["phase"] == "cloning"
                and not attempt.get("retirement_confirmed_at")):
            raise Unresolved(f"Clone creation is unconfirmed. Inspect {state}.")
    for item in registered:
        if item["name"].startswith("PaneJet-PJ"):
            raise Unresolved(f"Clone {item['uuid']} is still registered ({item['name']}).")


if __name__ == "__main__":
    os.umask(0o077)
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--template", required=True)
    parser.add_argument("--directory", type=Path, required=True)
    parser.add_argument("--ref", choices=("merge", "head"), default="merge")
    parser.add_argument("number", type=int)
    parser.add_argument("sha")
    args = parser.parse_args()
    with (args.directory / "dispatch.lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        history = Path(tempfile.mkdtemp(prefix="diagnostic-", dir=args.directory))
        try:
            print(json.dumps(build(args.template, args.directory, args.number, args.sha, ref=args.ref,
                                   history=history, deadline=time.time() + 90 * 60,
                                   verify_current=lambda: None)))
        except VerificationError as error:
            raise SystemExit(str(error)) from None
