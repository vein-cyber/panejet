"""Receive authenticated PR events and publish results from offline vm guests."""

import argparse
import base64
import hashlib
import hmac
from http.server import BaseHTTPRequestHandler, HTTPServer
import json
import os
from pathlib import Path
import sqlite3
import subprocess
import tempfile
import threading
import time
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


def app_token(config):
    def encode(value):
        return base64.urlsafe_b64encode(value).rstrip(b"=")

    now = int(time.time())
    claims = json.dumps({"iat": now - 30, "exp": now + 540, "iss": config.app}).encode()
    unsigned = encode(b'{"alg":"RS256","typ":"JWT"}') + b"." + encode(claims)
    signature = subprocess.run(
        ("/usr/bin/openssl", "dgst", "-sha256", "-sign", config.key),
        input=unsigned, stdout=subprocess.PIPE, env=ENV, timeout=15, check=True,
    ).stdout
    jwt = (unsigned + b"." + encode(signature)).decode()
    return api(f"/app/installations/{config.installation}/access_tokens", jwt,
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


def process(config, number, head, base, received):
    if time.time() - received > 90 * 60:
        raise TimeoutError("Queued event exceeded its deadline")
    token = app_token(config)
    sha = None
    for _ in range(12):
        pr = current_pr(token, number, head, base)
        if pr is None:
            return
        sha = pr["merge_commit_sha"]
        if isinstance(sha, str) and SHA.fullmatch(sha) and pr["mergeable"] is True:
            break
        time.sleep(5)
    else:
        raise RuntimeError("GitHub has not produced a mergeable test commit")

    commit = api(f"{REPO}/git/commits/{sha}", token)
    if [parent["sha"] for parent in commit["parents"]] != [base, head]:
        raise RuntimeError("GitHub test commit does not match both PR parents")

    binding = f"v1:{REPO_ID}:{number}:{head}:{base}:{sha}"
    check = api(f"{REPO}/check-runs", token, {
        "name": CHECK_NAME, "head_sha": sha, "external_id": binding, "status": "in_progress",
    })
    if check["app"]["id"] != config.app or check["head_sha"] != sha:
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
        if time.time() - received > 90 * 60:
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


def event(body):
    data = json.loads(body)
    if data["repository"]["id"] != REPO_ID:
        return None
    pr = data["pull_request"]
    if (data["action"] not in ("opened", "synchronize", "reopened", "edited", "ready_for_review")
            or pr["base"]["ref"] != "main" or pr["base"]["repo"]["id"] != REPO_ID):
        return None
    number, head, base = pr["number"], pr["head"]["sha"], pr["base"]["sha"]
    if type(number) is not int or not 0 < number < 2**31:
        raise ValueError("Invalid PR number")
    if not SHA.fullmatch(head) or not SHA.fullmatch(base):
        raise ValueError("Invalid PR ref")
    return number, head, base


def serve(config):
    for path in (config.directory, config.key, config.webhook_secret):
        properties = path.stat()
        if properties.st_uid != os.getuid() or properties.st_mode & 0o077:
            raise ValueError(f"Require an owner-only service path: {path}")
    secret = config.webhook_secret.read_bytes().strip()
    if len(secret) < 32:
        raise ValueError("Webhook secret must contain at least 32 bytes")
    database = config.directory / "dispatch.sqlite3"
    wake = threading.Event()
    with sqlite3.connect(database) as db:
        db.execute("CREATE TABLE IF NOT EXISTS events (digest TEXT PRIMARY KEY, number INTEGER,"
                   " head TEXT, base TEXT, received REAL, completed INTEGER DEFAULT 0)")

    class Handler(BaseHTTPRequestHandler):
        def do_POST(self):
            try:
                if self.path != "/panejet-ci":
                    self.send_error(404)
                    return
                length = int(self.headers.get("Content-Length", "0"))
                if not 0 < length <= 1024 * 1024:
                    self.send_error(413)
                    return
                self.connection.settimeout(5)
                body = self.rfile.read(length)
                supplied = self.headers.get("X-Hub-Signature-256", "")
                expected = "sha256=" + hmac.new(secret, body, hashlib.sha256).hexdigest()
                if not hmac.compare_digest(expected, supplied):
                    self.send_error(403)
                    return
                if self.headers.get("X-GitHub-Event") == "pull_request":
                    job = event(body)
                    if job is not None:
                        with sqlite3.connect(database) as db:
                            db.execute("INSERT OR IGNORE INTO events VALUES (?, ?, ?, ?, ?, 0)",
                                       (hashlib.sha256(body).hexdigest(), *job, time.time()))
                        wake.set()
                self.send_response(202)
                self.end_headers()
            except (KeyError, ValueError, TypeError, TimeoutError):
                self.send_error(400)

    def execute():
        while True:
            wake.clear()
            with sqlite3.connect(database) as db:
                pending = db.execute("SELECT digest, number, head, base, received FROM events"
                                     " WHERE completed = 0 ORDER BY received LIMIT 1").fetchone()
            if pending is None:
                wake.wait()
                continue
            digest, *job = pending
            try:
                process(config, *job)
            except Exception as error:
                print(f"PR {job[0]} job failed: {type(error).__name__}", flush=True)
            with sqlite3.connect(database) as db:
                db.execute("UPDATE events SET completed = 1 WHERE digest = ?", (digest,))

    threading.Thread(target=execute, daemon=True).start()
    HTTPServer(("127.0.0.1", config.port), Handler).serve_forever()


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--directory", type=Path, required=True)
    parser.add_argument("--template", required=True)
    parser.add_argument("--app", type=int, required=True)
    parser.add_argument("--installation", type=int, required=True)
    parser.add_argument("--key", type=Path, required=True)
    parser.add_argument("--webhook-secret", type=Path, required=True)
    parser.add_argument("--port", type=int, default=8765)
    serve(parser.parse_args())
