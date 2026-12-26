"""Reconcile current GitHub PRs with results from offline vm guests."""

import argparse
import base64
from datetime import datetime, timezone
import fcntl
import json
import os
from pathlib import Path
import subprocess
import tempfile
import time
from urllib.parse import urlencode
from urllib.request import HTTPRedirectHandler, Request, build_opener

from vm import ENV, GIT, REMOTE, SHA, build, output, run


REPO = "/repos/vein-cyber/panejet"
REPO_ID = 1324601074
CHECK_NAME = "PaneJet offline macOS evidence"


class NoRedirect(HTTPRedirectHandler):
    def redirect_request(self, *args, **kwargs):
        return None


def api(path, token, data=None, method=None):
    request = Request("https://api.github.com" + path,
                      data=None if data is None else json.dumps(data).encode(),
                      method=method,
                      headers={"Authorization": f"Bearer {token}",
                               "Accept": "application/vnd.github+json",
                               "Content-Type": "application/json",
                               "X-GitHub-Api-Version": "2022-11-28",
                               "User-Agent": "panejet-offline-ci"})
    with build_opener(NoRedirect()).open(request, timeout=20) as result:
        return json.load(result)


def app_jwt(config):
    def encode(value):
        return base64.urlsafe_b64encode(value).rstrip(b"=")

    now = int(time.time())
    claims = json.dumps({"iat": now - 30, "exp": now + 540, "iss": config.app}).encode()
    unsigned = encode(b'{"alg":"RS256","typ":"JWT"}') + b"." + encode(claims)
    signature = subprocess.run(
        ("/usr/bin/openssl", "dgst", "-sha256", "-sign", config.key),
        input=unsigned, stdout=subprocess.PIPE, env=ENV, timeout=15, check=True,
    ).stdout
    return (unsigned + b"." + encode(signature)).decode()


def app_token(config):
    return api(f"/app/installations/{config.installation}/access_tokens", app_jwt(config),
               {"repository_ids": [REPO_ID], "permissions": {
                   "checks": "write", "pull_requests": "read", "contents": "read"
               }})["token"]


def current_pr(token, number, head, base):
    pr = api(f"{REPO}/pulls/{number}", token)
    if (
        pr["state"] == "open"
        and pr["base"]["repo"]["id"] == REPO_ID
        and pr["base"]["ref"] == "main"
        and pr["base"]["sha"] == base
        and pr["head"]["sha"] == head
    ):
        return pr
    return None


def pages_only(directory, base, head):
    with tempfile.TemporaryDirectory(prefix="diff-", dir=directory) as repo:
        run(GIT, "init", "--quiet", "--bare", "--initial-branch=ci", "--template=", repo)
        git = (GIT, "-C", repo)
        run(*git, "-c", "fetch.fsckObjects=true", "fetch", "--no-tags", "--no-auto-maintenance",
            REMOTE, base, head, timeout=300)
        bases = output(*git, "merge-base", "--all", base, head).splitlines()
        if len(bases) != 1:
            raise RuntimeError("Unable to establish a unique merge base")
        paths = output(*git, "diff", "--no-relative", "--no-renames", "--no-ext-diff",
                       "--no-textconv", "--name-only", "-z", bases[0].decode(), head).split(b"\0")[:-1]
        return bool(paths) and all(path.startswith(b".github/pages/") for path in paths)


def process(config, number, head, base):
    deadline = time.monotonic() + 90 * 60
    token = app_token(config)
    sha = None
    for _ in range(12):
        pr = current_pr(token, number, head, base)
        if pr is None or pr["mergeable"] is False:
            return False
        sha = pr["merge_commit_sha"]
        if isinstance(sha, str) and SHA.fullmatch(sha) and pr["mergeable"] is True:
            break
        time.sleep(5)
    else:
        return False

    commit = api(f"{REPO}/git/commits/{sha}", token)
    if [parent["sha"] for parent in commit["parents"]] != [base, head]:
        raise RuntimeError("GitHub test commit does not match both PR parents")

    binding = f"v1:{REPO_ID}:{number}:{head}:{base}:{sha}"
    check = api(f"{REPO}/check-runs", token, {
        "name": CHECK_NAME, "head_sha": head, "external_id": binding, "status": "in_progress",
    })
    if check["app"]["id"] != config.app or check["head_sha"] != head:
        raise RuntimeError("Unexpected check publisher or commit")

    conclusion = "failure"
    summary = "Offline build infrastructure failed or evidence was missing."
    try:
        if pages_only(config.directory, base, head):
            evidence = "Static Pages paths only."
        else:
            result = build(config.template, config.directory, number, sha)
            evidence = (f"ReleaseLocal arm64 and x86_64. GhosttyTests on Aqua arm64: "
                        f"{result['passedTests']} passed, 0 failed.")
        token = app_token(config)
        latest = current_pr(token, number, head, base)
        if latest is None or latest["merge_commit_sha"] != sha:
            raise RuntimeError("PR changed before result publication")
        if time.monotonic() > deadline:
            raise TimeoutError("Job exceeded its deadline")
        summary = evidence
        conclusion = "success"
    finally:
        token = app_token(config)
        api(f"{REPO}/check-runs/{check['id']}", token, {
            "status": "completed", "conclusion": conclusion,
            "output": {"title": "PaneJet offline verification",
                       "summary": f"PR #{number}\n\nHead: {head}\n\nBase: {base}\n\n"
                                  f"Tested merge commit: {sha}\n\n{summary}"},
        }, method="PATCH")
    return True


def open_prs(token):
    page = 1
    while True:
        query = urlencode({"state": "open", "base": "main", "sort": "updated",
                           "direction": "asc", "per_page": 100, "page": page})
        prs = api(f"{REPO}/pulls?{query}", token)
        yield from prs
        if len(prs) < 100:
            return
        page += 1


def existing_check(config, token, number, head, base, sha):
    binding = f"v1:{REPO_ID}:{number}:{head}:{base}:{sha}"
    query = urlencode({"filter": "all", "check_name": CHECK_NAME, "per_page": 100})
    runs = api(f"{REPO}/commits/{head}/check-runs?{query}", token)["check_runs"]
    matching = [run for run in runs if run["app"]["id"] == config.app
                and run["name"] == CHECK_NAME and run["external_id"] == binding
                and run["head_sha"] == head]
    return max(matching, key=lambda run: run["id"], default=None)


def reconcile(config):
    for filename in (config.directory, config.key):
        properties = filename.stat()
        if properties.st_uid != os.getuid() or properties.st_mode & 0o077:
            raise ValueError(f"Require an owner-only service path: {filename}")

    with (config.directory / "dispatch.lock").open("a") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            return

        token = app_token(config)
        for pr in open_prs(token):
            number, head, base = pr["number"], pr["head"]["sha"], pr["base"]["sha"]
            sha = pr["merge_commit_sha"]
            if pr["base"]["repo"]["id"] != REPO_ID or pr["base"]["ref"] != "main":
                continue
            if type(number) is not int or not 0 < number < 2**31:
                raise ValueError("Invalid GitHub PR number")
            if not isinstance(sha, str) or any(not SHA.fullmatch(s) for s in (head, base, sha)):
                continue

            check = existing_check(config, token, number, head, base, sha)
            if check is not None:
                if check["status"] == "in_progress":
                    started = datetime.fromisoformat(check["started_at"].replace("Z", "+00:00"))
                    if (datetime.now(timezone.utc) - started).total_seconds() > 90 * 60:
                        api(f"{REPO}/check-runs/{check['id']}", token, {
                            "status": "completed", "conclusion": "timed_out",
                            "output": {"title": "Offline verification timed out",
                                       "summary": "No completed evidence arrived before the deadline."},
                        }, method="PATCH")
                continue

            # Process one new test commit per invocation. Later invocations
            # discover the remaining PRs independently from GitHub.
            if process(config, number, head, base):
                return


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--directory", type=Path, required=True)
    parser.add_argument("--template", required=True)
    parser.add_argument("--app", type=int, required=True)
    parser.add_argument("--installation", type=int, required=True)
    parser.add_argument("--key", type=Path, required=True)
    try:
        reconcile(parser.parse_args())
    except Exception as error:
        raise SystemExit(f"Offline verification failed ({type(error).__name__})") from None
