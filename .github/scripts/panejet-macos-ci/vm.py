"""Run one fixed Git commit using disposable, offline vm guests."""

import argparse
import hashlib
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
        raise RuntimeError("Isolation preflight failed")

    hardware = info["Hardware"]
    allowed = {"cpu", "memory", "video", "memory_quota", "hdd0", "sound0"}
    if hardware.keys() != allowed or not (
        Path(hardware["hdd0"]["image"]).resolve().is_relative_to(Path(info["Home"]).resolve())
    ):
        raise RuntimeError("Unexpected virtual hardware")
    return info


def wait_for_guest(vm):
    deadline = time.monotonic() + 180
    while time.monotonic() < deadline:
        try:
            console = output(PRLCTL, "exec", vm, "/usr/bin/stat", "-f", "%Su",
                             "/dev/console", timeout=8).strip()
        except (subprocess.CalledProcessError, subprocess.TimeoutExpired):
            console = None
        if console == b"ciuser":
            return
        time.sleep(3)
    raise TimeoutError("Aqua did not become ready")


def transfer(vm, archive):
    incoming = "/private/var/tmp/panejet-input"
    run(PRLCTL, "exec", vm, "/bin/mkdir", "-m", "755", incoming)
    with archive.open("rb") as stream:
        digest = hashlib.sha256()
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(chunk)
        stream.seek(0)
        run(PRLCTL, "exec", vm, "/bin/bash", "-c",
            f"'umask 077; /bin/cat > {incoming}/source.tar'", stdin=stream, timeout=300)
    checksum = output(PRLCTL, "exec", vm, "/usr/bin/shasum", "-a", "256",
                      f"{incoming}/source.tar").split()
    if not checksum or checksum[0] != digest.hexdigest().encode():
        raise RuntimeError("Guest input checksum mismatch")
    run(PRLCTL, "exec", vm, "/usr/bin/tar", "--no-same-owner", "-xf",
        f"{incoming}/source.tar", "-C", incoming)
    run(PRLCTL, "exec", vm, "/bin/chmod", "500", f"{incoming}/guest.sh")
    run(PRLCTL, "exec", vm, "/bin/chmod", "-R", "a+rX", f"{incoming}/source.git")
    return incoming


def collect_logs(vm, destination):
    for stage in ("xcode", "metal", "checkout", "ghosttykit", "release",
                  "architectures", "ghosttytests", "summary"):
        with (destination / f"{stage}.log").open("xb") as log:
            subprocess.run((PRLCTL, "exec", vm, "/usr/bin/tail", "-c", "262144",
                            f"/private/var/tmp/panejet-ci/logs/{stage}.log"),
                           stdout=log, stderr=log, env=ENV, timeout=15)


def require_evidence(raw, sha):
    marker, _, data = raw.partition(b"\n")
    if len(raw) > 65536 or marker != f"PANEJET_CI_RESULT {sha}".encode():
        raise RuntimeError("Missing build evidence for the requested SHA")
    result = json.loads(data)
    if (
        result["result"] != "Passed"
        or type(result["passedTests"]) is not int
        or result["passedTests"] < 1
        or type(result["failedTests"]) is not int
        or result["failedTests"] != 0
    ):
        raise RuntimeError("GhosttyTests did not pass")
    return result


def build(template, directory, number, sha, *, ref="merge"):
    if not SHA.fullmatch(sha) or not 0 < number < 2**31 or ref not in ("merge", "head"):
        raise ValueError("Expected a PR number, ref type and exact commit SHA")
    if require_isolation(template, directory)["State"] != "stopped":
        raise RuntimeError("CI template must be powered off")

    job = Path(tempfile.mkdtemp(prefix="job-", dir=directory))
    preserve_job = False
    try:
        media = job / "media"
        media.mkdir()
        repo = media / "source.git"
        run(GIT, "init", "--bare", "--initial-branch=ci", "--template=", repo)
        run(GIT, "-C", repo, "-c", "fetch.fsckObjects=true", "-c", "http.sslVerify=true",
            "fetch", "--no-tags", "--no-auto-maintenance", "--depth=1", REMOTE,
            f"+refs/pull/{number}/{ref}:refs/heads/ci", timeout=300)
        if output(GIT, "-C", repo, "rev-parse", "refs/heads/ci").strip() != sha.encode():
            raise RuntimeError("PR ref changed before the source was frozen")
        run(GIT, "-C", repo, "symbolic-ref", "HEAD", "refs/heads/ci")
        shutil.copyfile(Path(__file__).with_name("guest.sh"), media / "guest.sh")

        archive = job / "source.tar"
        run("/usr/bin/tar", "--no-mac-metadata", "-cf", archive, "-C", media,
            "source.git", "guest.sh")
        name = f"PaneJet-PJ{uuid.uuid4().hex[:12].upper()}"
        logs = directory / "ci-logs" / name
        logs.parent.mkdir(mode=0o700, exist_ok=True)
        logs.mkdir(mode=0o700)
        # A failed clone or cleanup can leave a registered VM. Keep its
        # files available to the operator until deletion is confirmed.
        preserve_job = True
        run(PRLCTL, "clone", template, "--name", name, "--dst", job, timeout=300)
        vm = require_isolation(name, job)["ID"]
        try:
            run(PRLCTL, "start", vm)
            wait_for_guest(vm)
            incoming = transfer(vm, archive)
            stdout = logs / "result.json"
            with stdout.open("xb") as result_file:
                with (logs / "guest.stderr").open("xb") as error_file:
                    try:
                        run(PRLCTL, "exec", vm, "/bin/bash", f"{incoming}/guest.sh", sha,
                            f"{incoming}/source.git", stdout=result_file, stderr=error_file,
                            timeout=75 * 60)
                    finally:
                        collect_logs(vm, logs)
            with stdout.open("rb") as result_file:
                return require_evidence(result_file.read(65537), sha)
        finally:
            if vm_info(vm)["State"] != "stopped":
                run(PRLCTL, "stop", vm, "--kill")
            run(PRLCTL, "delete", vm)
            preserve_job = False
    finally:
        if not preserve_job:
            shutil.rmtree(job)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--template", required=True)
    parser.add_argument("--directory", type=Path, required=True)
    parser.add_argument("--ref", choices=("merge", "head"), default="merge")
    parser.add_argument("number", type=int)
    parser.add_argument("sha")
    args = parser.parse_args()
    try:
        print(json.dumps(build(args.template, args.directory, args.number, args.sha, ref=args.ref)))
    except subprocess.CalledProcessError as error:
        raise SystemExit(f"Offline CI command failed with exit code {error.returncode}") from None
    except subprocess.TimeoutExpired:
        raise SystemExit("Offline CI command timed out") from None
