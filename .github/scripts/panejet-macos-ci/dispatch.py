"""Reconcile current GitHub PRs with results from offline vm guests."""

import argparse
import base64
import fcntl
import json
import os
from pathlib import Path
import subprocess
import tempfile
import time
import uuid
from urllib.parse import urlencode
from urllib.request import HTTPRedirectHandler, Request, build_opener

from vm import (ENV, GIT, REMOTE, SHA, Blocked, Unresolved, VerificationError, build, output,
                require_retired_clone, run, save, sync_directory)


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
        and pr["number"] == number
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


def binding_for(number, head, base, sha):
    return f"v1:{REPO_ID}:{number}:{head}:{base}:{sha}"


def matching_check(config, check, head, binding):
    return (check["app"]["id"] == config.app and check["name"] == CHECK_NAME
            and check["external_id"] == binding and check["head_sha"] == head)


def matching_checks(config, token, head, binding):
    page = 1
    while True:
        query = urlencode({"filter": "all", "check_name": CHECK_NAME,
                           "per_page": 100, "page": page})
        runs = api(f"{REPO}/commits/{head}/check-runs?{query}", token)["check_runs"]
        yield from (check for check in runs if matching_check(config, check, head, binding))
        if len(runs) < 100:
            return
        page += 1


def latest_check(config, token, head, binding):
    return max(matching_checks(config, token, head, binding), key=lambda run: run["id"], default=None)


def require_current(config, number, head, base, sha):
    token = app_token(config)
    pr = current_pr(token, number, head, base)
    if pr is None or pr["mergeable"] is not True or pr["merge_commit_sha"] != sha:
        raise VerificationError("PR binding changed or is unavailable.")
    commit = api(f"{REPO}/git/commits/{sha}", token)
    if commit["sha"] != sha or [parent["sha"] for parent in commit["parents"]] != [base, head]:
        raise VerificationError("GitHub test commit does not match both PR parents.")
    return token


def identity(state):
    return f"Generation {state['generation']}"


def start_generation(config, token, number, head, base, sha, previous):
    generation = uuid.uuid4().hex
    parent = config.directory / "ci-logs" / f"pr-{number}-{sha}"
    parent.mkdir(mode=0o700, exist_ok=True)
    sync_directory(parent.parent)
    history = parent / generation
    history.mkdir(mode=0o700)
    sync_directory(parent)
    record = history / "generation.json"
    state = {"number": number, "head": head, "base": base, "sha": sha,
             "binding": binding_for(number, head, base, sha), "generation": generation,
             "app": config.app, "previous": previous, "deadline": time.time() + 90 * 60}
    # Store the creation intent before the POST. A lost receipt is reconciled by
    # generation marker, without another POST for this intent.
    save(record, state)
    check = api(f"{REPO}/check-runs", token, {
        "name": CHECK_NAME, "head_sha": head, "external_id": state["binding"],
        "status": "in_progress",
        "output": {"title": "PaneJet offline verification", "summary": identity(state)},
    })
    remember_check(config, record, state, check)
    finish_generation(config, record)


def remember_check(config, record, state, check):
    if (not matching_check(config, check, state["head"], state["binding"])
            or check["output"]["summary"] != identity(state)
            or check["status"] != "in_progress"
            or (state["previous"] is not None and check["id"] <= state["previous"])):
        raise VerificationError("Unexpected check creation receipt.")
    state["check"] = check["id"]
    save(record, state)


def generation_check(config, token, record, state):
    if "check" not in state:
        matches = [check for check in matching_checks(config, token, state["head"], state["binding"])
                   if check["output"]["summary"] == identity(state)]
        if len(matches) != 1:
            raise VerificationError("Check creation is unconfirmed. Inspect this generation.")
        remember_check(config, record, state, matches[0])
        return matches[0]
    check = api(f"{REPO}/check-runs/{state['check']}", token)
    if (check["id"] != state["check"]
            or not matching_check(config, check, state["head"], state["binding"])
            or check["output"]["summary"].splitlines()[0] != identity(state)):
        raise VerificationError("Stored check binding does not match GitHub.")
    return check


def record_result(state, record, conclusion, summary, **details):
    state["result"] = {"conclusion": conclusion, "summary": summary, **details}
    save(record, state)


def finish_generation(config, record):
    state = json.loads(record.read_text())
    if state.get("published"):
        return
    number, head, base, sha = (state[key] for key in ("number", "head", "base", "sha"))
    if (state["app"] != config.app or state["binding"] != binding_for(number, head, base, sha)
            or record.parent.name != state["generation"]):
        raise VerificationError("Local generation binding mismatch.")

    def verify_current():
        return require_current(config, number, head, base, sha)

    token = app_token(config)
    check = generation_check(config, token, record, state)
    latest = latest_check(config, token, head, state["binding"])
    if latest is None or latest["id"] != check["id"]:
        raise VerificationError("Stored check is no longer the latest for this binding.")

    if "result" not in state:
        if check["status"] != "in_progress":
            raise VerificationError("Check closed before local evidence could be published.")
        try:
            if "pages" not in state:
                verify_current()
                state["pages"] = pages_only(config.directory, base, head)
                save(record, state)
            if state["pages"]:
                evidence = "Static Pages paths only."
                attempts = 0
            else:
                result = build(config.template, config.directory, number, sha,
                               history=record.parent, deadline=state["deadline"],
                               verify_current=verify_current)
                attempts = result["attempts"]
                evidence = (f"ReleaseLocal arm64 and x86_64. GhosttyTests on Aqua arm64: "
                            f"{result['passedTests']} passed, 0 failed.")
            if time.time() >= state["deadline"]:
                raise VerificationError("Build deadline expired.")
            verify_current()
            record_result(state, record, "success", evidence, attempts=attempts)
        except Blocked as exc:
            record_result(state, record, "failure", str(exc), fenced=True)
        except Unresolved as exc:
            # Leave the exact check in progress for another wake to recover
            # the same clone. A deadline miss publishes a failure and fences rebuilds.
            if time.time() < state["deadline"]:
                raise
            record_result(state, record, "timed_out", str(exc), fenced=True)
        except VerificationError as exc:
            record_result(state, record, "failure", str(exc))
        except (subprocess.SubprocessError, OSError):
            record_result(state, record, "failure", "Offline verification infrastructure failed.")

    result = state["result"]
    if check["status"] == "in_progress" and result["conclusion"] == "success":
        # Recheck before publishing even when a restart recovered finished local evidence.
        try:
            verify_current()
        except VerificationError as error:
            if state.get("publication_requested"):
                # A previous PATCH may still arrive. Never send an opposing
                # conclusion to the same check after an uncertain receipt.
                raise VerificationError("Publication is unconfirmed and the PR binding changed.") from error
            record_result(state, record, "failure", str(error))
            result = state["result"]

    attempts = result.get("attempts")
    if attempts is None:
        attempts = sum(path.is_file() for path in record.parent.glob("attempt-*/attempt.json"))
    previous = state["previous"]
    summary = (
        f"{identity(state)}\n\nRepository: vein-cyber/panejet ({REPO_ID})\n\nPR #{number}\n\n"
        f"Head: {head}\n\nBase: {base}\n\nTested merge commit: {sha}\n\n"
        f"App check: {check['id']}\n\nGuest attempts: {attempts}\n\n"
        f"Rebuild of App check: {previous if previous is not None else 'none'}\n\n"
        f"{result['summary']}"
    )
    if check["status"] == "completed":
        if check["conclusion"] != result["conclusion"] or check["output"]["summary"] != summary:
            raise VerificationError("Check closed with a different result; inspect the generation.")
    else:
        state["publication_requested"] = True
        save(record, state)
        check = api(f"{REPO}/check-runs/{check['id']}", app_token(config), {
            "status": "completed", "conclusion": result["conclusion"],
            "output": {"title": "PaneJet offline verification", "summary": summary},
        }, method="PATCH")
        if (check["id"] != state["check"]
                or not matching_check(config, check, head, state["binding"])
                or check["status"] != "completed" or check["conclusion"] != result["conclusion"]
                or check["output"]["summary"] != summary):
            raise VerificationError("Check completion receipt did not match the local result.")
    state["published"] = True
    save(record, state)
    print(f"PR {number} App check {check['id']}: {result['conclusion']}. Logs: {record.parent}",
          flush=True)


def process(config, number, head, base, rebuild=None):
    if (type(number) is not int or not 0 < number < 2**31
            or any(not isinstance(sha, str) or not SHA.fullmatch(sha) for sha in (head, base))):
        raise ValueError("Invalid GitHub PR binding")
    token = app_token(config)
    if rebuild is None:
        for _ in range(12):
            pr = current_pr(token, number, head, base)
            if pr is None or pr["mergeable"] is False:
                return
            sha = pr["merge_commit_sha"]
            if isinstance(sha, str) and SHA.fullmatch(sha) and pr["mergeable"] is True:
                break
            time.sleep(5)
        else:
            return
    else:
        sha, _ = rebuild
    token = require_current(config, number, head, base, sha)
    binding = binding_for(number, head, base, sha)
    checks = list(matching_checks(config, token, head, binding))
    latest = max(checks, key=lambda run: run["id"], default=None)
    if rebuild is None and latest is not None:
        return
    generations = (config.directory / "ci-logs" / f"pr-{number}-{sha}").glob("*/generation.json")
    for record in generations:
        state = json.loads(record.read_text())
        if not state.get("published"):
            raise VerificationError("This binding has an unresolved generation. Inspect its local record.")
        if state["result"].get("fenced"):
            require_retired_clone(record.parent)
    if rebuild is None:
        previous = None
    else:
        _, previous = rebuild
        if (latest is None or latest["id"] != previous or latest["status"] != "completed"
                or latest["conclusion"] not in ("failure", "cancelled", "timed_out")
                or any(check["status"] != "completed" or check["conclusion"] == "success"
                       for check in checks)):
            raise VerificationError("Rebuild requires the latest completed failed check for this binding.")
    start_generation(config, token, number, head, base, sha, previous)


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


def reconcile(config):
    for filename in (config.directory, config.key):
        properties = filename.stat()
        if properties.st_uid != os.getuid() or properties.st_mode & 0o077:
            raise ValueError(f"Require an owner-only service path: {filename}")
    if config.app <= 0 or config.app == 15368 or config.installation <= 0:
        raise ValueError("Expected the dedicated CI App and installation ID")

    logs = config.directory / "ci-logs"
    logs.mkdir(mode=0o700, exist_ok=True)
    sync_directory(config.directory)
    with (config.directory / "dispatch.lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        if config.rebuild:
            pr, head, base, sha, check_id = config.rebuild
            if not SHA.fullmatch(sha) or not check_id.isdecimal() or int(check_id) <= 0:
                raise ValueError("Expected a test merge SHA and App check ID")
            process(config, int(pr), head, base, rebuild=(sha, int(check_id)))
            return

        failed = False
        for record in sorted(logs.glob("pr-*/*/generation.json")):
            try:
                finish_generation(config, record)
            except Exception as exc:
                failed = True
                message = str(exc) if isinstance(exc, VerificationError) else type(exc).__name__
                print(f"Generation {record.parent.name} needs attention ({message})", flush=True)
        for pr in open_prs(app_token(config)):
            if pr["base"]["repo"]["id"] != REPO_ID or pr["base"]["ref"] != "main":
                continue
            try:
                process(config, pr["number"], pr["head"]["sha"], pr["base"]["sha"])
            except Exception as exc:
                failed = True
                message = str(exc) if isinstance(exc, VerificationError) else type(exc).__name__
                print(f"PR {pr['number']} verification failed ({message})", flush=True)
        if failed:
            raise VerificationError("One or more PR checks need attention.")


if __name__ == "__main__":
    os.umask(0o077)
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--directory", type=Path, required=True)
    parser.add_argument("--template", required=True)
    parser.add_argument("--app", type=int, required=True)
    parser.add_argument("--installation", type=int, required=True)
    parser.add_argument("--key", type=Path, required=True)
    parser.add_argument("--rebuild", nargs=5, metavar=("PR", "HEAD", "BASE", "MERGE", "CHECK_ID"),
                        help="Rebuild the exact binding of a completed failed App check")
    try:
        reconcile(parser.parse_args())
    except VerificationError as error:
        raise SystemExit(str(error)) from None
    except Exception as error:
        raise SystemExit(f"Offline verification failed ({type(error).__name__})") from None
