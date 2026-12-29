"""Offline fault injection for the installed host scripts. No GitHub or Parallels access."""

import contextlib
import hashlib
import io
import json
import os
from pathlib import Path
import subprocess
import tempfile
import textwrap
import time
from types import SimpleNamespace
import unittest
from unittest.mock import patch
from urllib.parse import urlsplit

import dispatch
import vm


HEAD, BASE, SHA = (character * 40 for character in "abc")
RESULT = b'{"result":"Passed","passedTests":4,"failedTests":0}\n'


class Clock:
    def __init__(self):
        self.now = 1000
        self.sleeps = []
        self.gmtime = time.gmtime
        self.strftime = time.strftime

    def time(self):
        return self.now

    def sleep(self, seconds):
        self.sleeps.append(seconds)
        self.now += seconds


class GuestTransport:
    """Emulate the prlctl boundary, including lost replies after side effects."""

    def __init__(self, *faults, code=0):
        self.faults = list(faults)
        self.code = code
        self.guests = {}
        self.requests = []
        self.launches = []
        self.reads = 0
        self.transfers = 0
        self.states = iter(("RUNNING", "RESULT"))
        self.status = "UNCLAIMED"
        self.log = b"Authorization: Bearer ghp_secret\n" + b"build output\n" * 30000 + b"EOF\n"

    def lose(self, stage, args):
        if self.faults and self.faults[0] == stage:
            self.faults.pop(0)
            raise subprocess.CalledProcessError(255, args, stderr=vm.TRANSPORT_ERRORS[0])

    def run(self, *args, **kwargs):
        _, action, target, *command = args
        self.requests.append(action)
        if action == "clone":
            self.guests[command[1]] = "stopped"
        elif action == "start":
            self.guests[target] = "running"
            self.lose("after-start", args)
        elif action == "stop":
            self.guests[target] = "stopped"
        elif action == "delete":
            del self.guests[target]
            self.lose("after-delete", args)
        elif action == "exec":
            return SimpleNamespace(stdout=self.exec(args, command, kwargs))
        else:
            raise AssertionError(args)
        return SimpleNamespace(stdout=None)

    def exec(self, args, command, kwargs):
        executable = command[0]
        if executable == "/usr/bin/stat":
            return b"ciuser\n"
        if executable == "/bin/mkdir":
            self.lose("before-transfer", args)
            self.digest = None
            return b""
        if executable in ("/usr/bin/tar", "/bin/chmod"):
            self.lose("after-transfer", args)
            return b""
        if executable == "/bin/bash" and command[1] == "-c":
            if kwargs.get("stdin") is not None:
                self.transfers += 1
                self.lose("receive-before-write", args)
                digest = hashlib.sha256(kwargs["stdin"].read()).hexdigest()
                self.digest = digest
                self.lose("receive-after-write", args)
                return b""
            if self.digest is None:
                return b"ABSENT\n"
            self.lose("unavailable-checksum", args)
            if self.faults and self.faults[0] == "bad-checksum":
                self.faults.pop(0)
                self.digest = "0" * 64
            target = command[2].split()[3]
            return f"{self.digest}  {target}\n".encode()
        if executable != "/bin/bash":
            raise AssertionError(command)

        _, _, operation, sha, nonce, *extra = command
        if operation == "launch":
            self.lose("before-launch", args)
            if self.faults and self.faults[0] == "launch-timeout":
                self.faults.pop(0)
                raise subprocess.TimeoutExpired(args, 30)
            self.launches.append(nonce)
            self.status = "RUNNING"
            if self.faults and self.faults[0] == "host-crash":
                self.faults.pop(0)
                raise KeyboardInterrupt
            self.lose("after-launch", args)
            return b""
        if operation == "fence":
            if self.status == "UNCLAIMED":
                self.status = "FENCED"
            self.lose("fence-receipt", args)
            return f"{self.status} {nonce}\n".encode()
        if operation == "status":
            self.reads += 1
            if self.status == "RUNNING":
                self.status = next(self.states, "RESULT")
            if self.status == "RESULT":
                self.lose("completion", args)
                stage = "ghosttytests" if self.code else "none"
                return f"RESULT {nonce} {sha} {self.code} {stage}\n".encode()
            return f"{self.status} {nonce}\n".encode()

        stage = extra[0]
        if stage == "summary":
            payload = RESULT
        elif stage == "ghosttytests":
            payload = self.log
        else:
            payload = b"fixture\n"
        if operation == "manifest":
            if self.code and stage not in ("harness", "ghosttytests"):
                return b"ABSENT\n"
            return f"{hashlib.sha256(payload).hexdigest()}  /{stage}.log\n".encode()
        if operation == "log":
            self.lose("log", args)
            if self.faults and self.faults[0] == "log-mismatch":
                payload += b"extra"
            kwargs["stdout"].write(payload)
            return None
        raise AssertionError(command)

    def isolation(self, name, directory=None):
        return {"ID": name, "State": self.guests.get(name, "stopped")}

    def list(self, *args):
        if args[1:] != ("list", "-a", "-j"):
            raise AssertionError(args)
        return json.dumps([{"uuid": name, "name": name, "status": value}
                           for name, value in self.guests.items()]).encode()


def freeze_source(job, *args):
    archive = job / "source.tar"
    archive.write_bytes(b"source archive")
    return archive


class WorkspaceTest(unittest.TestCase):
    def setUp(self):
        stack = contextlib.ExitStack()
        self.addCleanup(stack.close)
        self.enter_context = stack.enter_context


class AttemptTest(WorkspaceTest):
    def setUp(self):
        super().setUp()
        self.root = Path(self.enter_context(tempfile.TemporaryDirectory()))
        self.history = self.root / "generation"
        self.history.mkdir()
        self.clock = Clock()
        self.enter_context(patch.object(vm, "time", self.clock))
        self.enter_context(patch.object(vm, "freeze_source", freeze_source))

    def inject(self, *faults, code=0):
        guest = GuestTransport(*faults, code=code)
        for name, method in (("run", guest.run), ("output", guest.list),
                             ("require_isolation", guest.isolation), ("vm_info", guest.isolation)):
            self.enter_context(patch.object(vm, name, method))
        return guest

    def build(self, verify=lambda: None, deadline=9000):
        return vm.build("template", self.root, 7, SHA, history=self.history,
                        deadline=deadline, verify_current=verify)

    def record(self, attempt):
        return json.loads((self.history / f"attempt-{attempt}" / "attempt.json").read_text())

    def test_resumed_new_attempt_cannot_prepare_after_deadline(self):
        guest = self.inject()

        def interrupt():
            raise KeyboardInterrupt

        with self.assertRaises(KeyboardInterrupt):
            self.build(verify=interrupt, deadline=1010)
        self.assertEqual(self.record(1)["phase"], "new")
        self.clock.now = 1011
        with patch.object(vm.Attempt, "prepare", autospec=True) as prepare:
            with self.assertRaisesRegex(vm.VerificationError, "deadline expired"):
                self.build(deadline=1010)
            prepare.assert_not_called()
        self.assertFalse(guest.launches)
        self.assertEqual(guest.transfers, 0)

    def test_deadline_crossed_while_freezing_source_prevents_clone(self):
        guest = self.inject()

        def slow_freeze(job, *args):
            self.clock.now = 1011
            return freeze_source(job)

        with patch.object(vm, "freeze_source", slow_freeze):
            with self.assertRaisesRegex(vm.VerificationError, "deadline expired"):
                self.build(deadline=1010)
        self.assertEqual(self.record(1)["phase"], "finished")
        self.assertFalse(guest.guests)
        self.assertFalse((self.history / "attempt-1" / "clone").exists())

    def check_deadline_after_intent(self, phase, guest, *, deadline=1010):
        save = vm.save

        def persist_then_expire(path, record):
            save(path, record)
            if record["phase"] == phase:
                self.clock.now = deadline

        with patch.object(vm, "save", side_effect=persist_then_expire):
            with self.assertRaisesRegex(vm.VerificationError, "deadline expired"):
                self.build(deadline=deadline)
        self.assertFalse(guest.guests)
        self.assertFalse((self.history / "attempt-1" / "clone").exists())
        self.assertEqual(self.record(1)["phase"], "finished")
        self.assertEqual(self.record(1)["outcome"], "failed")

    def test_clone_not_sent_when_clone_intent_persistence_crosses_deadline(self):
        guest = self.inject()
        try:
            self.check_deadline_after_intent("cloning", guest)
        finally:
            self.assertNotIn("clone", guest.requests)

    def test_start_not_sent_when_clone_registration_persistence_crosses_deadline(self):
        guest = self.inject()
        self.check_deadline_after_intent("preparing", guest)
        self.assertNotIn("start", guest.requests)
        self.assertIn("delete", guest.requests)

    def test_launch_not_sent_when_launch_intent_persistence_crosses_deadline(self):
        guest = self.inject()
        try:
            self.check_deadline_after_intent("launched", guest)
        finally:
            self.assertFalse(guest.launches)

    def test_restart_preserves_unknown_issuance_after_an_intent_write(self):
        save = vm.save
        for phase in ("cloning", "launched"):
            with self.subTest(phase=phase):
                guest = self.inject()
                self.history = self.root / phase
                self.history.mkdir()
                self.clock.now = 1000

                def persist_then_crash(path, record):
                    save(path, record)
                    if record["phase"] == phase:
                        raise KeyboardInterrupt

                with patch.object(vm, "save", side_effect=persist_then_crash):
                    with self.assertRaises(KeyboardInterrupt):
                        self.build(deadline=1010)
                self.clock.now = 1010
                with self.assertRaises(vm.Unresolved):
                    self.build(deadline=1010)
                self.assertEqual(self.record(1)["phase"], phase)
                self.assertFalse(guest.launches)
                self.assertNotIn("delete", guest.requests)
                self.assertTrue((self.history / "attempt-1" / "clone").exists())

    def test_before_transfer_retries_after_verified_cleanup(self):
        guest = self.inject("before-transfer")
        self.assertEqual(self.build(), {"passedTests": 4, "attempts": 2})
        self.assertEqual(self.record(1)["outcome"], "retry")
        self.assertFalse(guest.guests)
        self.assertEqual(len(guest.launches), 1)
        self.assertIn(5, self.clock.sleeps)

    def test_before_archive_publish_retries(self):
        guest = self.inject("receive-before-write")
        self.assertEqual(self.build()["attempts"], 2)
        self.assertEqual(guest.transfers, 2)
        self.assertEqual(len(guest.launches), 1)

    def test_after_archive_publish_verifies_digest_without_retransmitting(self):
        guest = self.inject("receive-after-write")
        self.assertEqual(self.build()["attempts"], 1)
        self.assertEqual(guest.transfers, 1)

    def test_after_transfer_infrastructure_retries_without_prior_launch(self):
        guest = self.inject("after-transfer")
        self.assertEqual(self.build()["attempts"], 2)
        self.assertEqual(len(guest.launches), 1)

    def test_bad_checksum_stops_without_launch_or_retry(self):
        guest = self.inject("bad-checksum")
        with self.assertRaisesRegex(vm.VerificationError, "checksum mismatch"):
            self.build()
        self.assertEqual(self.record(1)["outcome"], "failed")
        self.assertEqual(guest.transfers, 1)
        self.assertEqual(len(guest.launches), 0)

    def test_unavailable_checksum_is_not_treated_as_missing(self):
        guest = self.inject(*("unavailable-checksum",) * 3)
        with self.assertRaisesRegex(vm.VerificationError, "state was uncertain"):
            self.build()
        self.assertFalse(guest.launches)
        self.assertEqual(guest.transfers, 1)

    def test_missing_checksum_receipt_retries_only_the_read(self):
        guest = self.inject("unavailable-checksum")
        self.assertEqual(self.build()["attempts"], 1)
        self.assertEqual(guest.transfers, 1)

    def test_lost_start_launch_and_completion_receipts(self):
        guest = self.inject("after-start", "after-launch", "completion", "log")
        self.assertEqual(self.build()["attempts"], 1)
        self.assertEqual(len(guest.launches), 1)
        self.assertGreaterEqual(guest.reads, 3)
        log = (self.history / "attempt-1" / "ghosttytests.log").read_bytes()
        self.assertNotIn(b"ghp_secret", log)
        self.assertEqual(log.count(b"build output\n"), 30000)
        self.assertTrue(log.endswith(b"EOF\n"))

    def test_lost_launch_before_claim_retries_after_positive_fence(self):
        guest = self.inject("before-launch", "fence-receipt")
        self.assertEqual(self.build()["attempts"], 2)
        self.assertEqual(self.record(1)["outcome"], "retry")
        self.assertEqual(len(guest.launches), 1)

    def test_unknown_launch_without_receipt_is_never_resubmitted(self):
        guest = self.inject("launch-timeout")
        for _ in range(2):
            with self.assertRaises(vm.Unresolved):
                self.build()
        self.assertEqual(self.record(1)["phase"], "launched")
        self.assertEqual(guest.transfers, 1)
        self.assertFalse(guest.launches)

    def test_process_restart_observes_original_guest(self):
        guest = self.inject("host-crash")
        with self.assertRaises(KeyboardInterrupt):
            self.build()
        self.assertEqual(self.record(1)["phase"], "launched")
        self.assertEqual(self.build()["attempts"], 1)
        self.assertEqual(self.build()["attempts"], 1)
        self.assertEqual(len(guest.launches), 1)

    def test_restart_after_lost_cleanup_receipt(self):
        guest = self.inject("after-delete")
        with self.assertRaises(vm.Unresolved):
            self.build()
        self.assertEqual(self.record(1)["phase"], "cleanup")
        self.assertEqual(self.build()["attempts"], 1)
        self.assertEqual(len(guest.launches), 1)

    def test_drift_during_backoff_prevents_next_start(self):
        guest = self.inject("before-transfer")
        validations = iter((True, False))

        def verify():
            if not next(validations):
                raise vm.VerificationError("PR binding changed")

        with self.assertRaisesRegex(vm.VerificationError, "binding changed"):
            self.build(verify)
        self.assertEqual(self.record(2)["phase"], "new")
        self.assertFalse(guest.launches)
        self.assertFalse(guest.guests)

    def test_budget_survives_wakes_and_deadline_bounds_backoff(self):
        guest = self.inject(*("before-transfer",) * 5)
        with self.assertRaisesRegex(vm.VerificationError, "Insufficient time"):
            self.build(deadline=1004)
        for _ in range(2):
            with self.assertRaisesRegex(vm.VerificationError, "budget exhausted"):
                self.build()
        self.assertEqual(len(list(self.history.glob("attempt-*/attempt.json"))), 3)
        self.assertFalse(guest.launches)
        self.assertEqual(guest.faults, ["before-transfer", "before-transfer"])

    def test_code_failure_is_terminal(self):
        guest = self.inject(code=65)
        for _ in range(2):
            with self.assertRaisesRegex(vm.VerificationError, "ghosttytests \(exit 65\)"):
                self.build()
        self.assertEqual(len(guest.launches), 1)
        self.assertEqual(self.record(1)["outcome"], "failed")
        self.assertFalse(guest.guests)

    def test_inconsistent_log_is_fenced_without_rereading(self):
        guest = self.inject("log-mismatch")
        for _ in range(2):
            with self.assertRaisesRegex(vm.Blocked, "did not match"):
                self.build()
        self.assertEqual(len(guest.launches), 1)
        self.assertEqual(self.record(1)["phase"], "blocked")

    def test_expired_guest_is_stopped_and_retained(self):
        guest = self.inject("host-crash")
        guest.states = iter(["RUNNING"] * 20)
        with self.assertRaises(KeyboardInterrupt):
            self.build(deadline=1004)
        with self.assertRaises(vm.Unresolved):
            self.build(deadline=1004)
        self.assertEqual(list(guest.guests.values()), ["stopped"])
        self.assertEqual(len(guest.launches), 1)

    def test_secret_redaction_preserves_normal_lines(self):
        raw = io.BytesIO(b"before\n-----BEGIN RSA PRIVATE KEY-----\nsecret data\n"
                         b"-----END RSA PRIVATE KEY-----\nafter\npassword=secret\n"
                         b"https://user:secret@example.test/path\n")
        clean = io.BytesIO()
        vm.scrub(raw, clean)
        self.assertEqual(clean.getvalue(), b"before\n[private key redacted]\nafter\n"
                         b"[redacted]\nhttps://[redacted]@example.test/path\n")


class CheckAPI:
    def __init__(self, app):
        self.app = app
        self.runs = []
        self.fail_post = False
        self.fail_patch = False
        self.delay_post = False
        self.patches = []
        self.drift = False

    def add(self, **fields):
        check = {"id": 100 + len(self.runs), "app": {"id": self.app}, "name": dispatch.CHECK_NAME,
                 "external_id": dispatch.binding_for(7, HEAD, BASE, SHA), "head_sha": HEAD,
                 "status": "completed", "conclusion": "failure", "output": {"summary": "Original"}}
        check.update(fields)
        self.runs.append(check)
        return check

    def api(self, path, token, data=None, method=None):
        if path == f"{dispatch.REPO}/pulls/7":
            return {"state": "open", "number": 7, "head": {"sha": "d" * 40 if self.drift else HEAD},
                    "base": {"repo": {"id": dispatch.REPO_ID}, "ref": "main", "sha": BASE},
                    "mergeable": True, "merge_commit_sha": SHA}
        if path.startswith(f"{dispatch.REPO}/git/commits/"):
            return {"sha": SHA, "parents": [{"sha": BASE}, {"sha": HEAD}]}
        if path.startswith(f"{dispatch.REPO}/commits/"):
            page = int(path.rsplit("=", 1)[1])
            return {"check_runs": list(reversed(self.runs))[(page - 1) * 100:page * 100]}
        if path == f"{dispatch.REPO}/check-runs":
            if self.delay_post:
                raise TimeoutError("Unknown")
            run = self.add(**data, conclusion=None)
            if self.fail_post:
                raise TimeoutError("Lost create receipt")
            return run
        check = self.runs[int(path.rsplit("/", 1)[1]) - 100]
        if method == "PATCH":
            self.patches.append(check["id"])
            check.update(data)
            if self.fail_patch:
                raise TimeoutError("Lost completion receipt")
        return check


class DispatchTest(WorkspaceTest):
    def setUp(self):
        super().setUp()
        root = Path(self.enter_context(tempfile.TemporaryDirectory()))
        (root / "ci-logs").mkdir()
        key = root / "key"
        key.touch(mode=0o600)
        self.config = SimpleNamespace(app=123, directory=root, template="template", key=key,
                                      installation=12, rebuild=None, verify_drained=None,
                                      cancel_legacy=None)
        self.github = CheckAPI(self.config.app)
        self.enter_context(patch.object(dispatch, "api", self.github.api))
        self.enter_context(patch.object(dispatch, "app_token", return_value="credential"))
        self.pages = self.enter_context(patch.object(dispatch, "pages_only", return_value=False))
        self.build = self.enter_context(patch.object(dispatch, "build", return_value={
            "passedTests": 4, "attempts": 1,
        }))
        self.registered = []
        self.enter_context(patch.object(vm, "output", side_effect=lambda *args:
                                       json.dumps(self.registered).encode()))
        self.enter_context(patch.object(dispatch, "open_prs", side_effect=lambda token:
                                       [self.github.api(f"{dispatch.REPO}/pulls/7", token)]))
        self.enter_context(contextlib.redirect_stdout(io.StringIO()))

    def process(self, rebuild=None):
        dispatch.process(self.config, 7, HEAD, BASE, rebuild)

    def history(self):
        return sorted(self.config.directory.glob("ci-logs/pr-*/*/generation.json"))

    def resume(self):
        for record in self.history():
            dispatch.finish_generation(self.config, record)

    def test_failed_check_waits_for_explicit_exact_rebuild(self):
        old = self.github.add()
        self.process()
        self.build.assert_not_called()
        for wrong in (old["id"] - 1, old["id"] + 1):
            with self.assertRaises(dispatch.VerificationError):
                self.process((SHA, wrong))
        self.process((SHA, old["id"]))
        self.resume()
        self.process()
        new = self.github.runs[-1]
        self.assertEqual(old["conclusion"], "failure")
        self.assertEqual(new["conclusion"], "success")
        self.assertEqual(old["external_id"], new["external_id"])
        self.assertIn(f"Rebuild of App check: {old['id']}", new["output"]["summary"])
        self.build.assert_called_once()
        with self.assertRaises(dispatch.VerificationError):
            self.process((SHA, new["id"]))

    def test_duplicate_wake_and_lost_creation_receipt(self):
        self.github.fail_post = True
        with self.assertRaises(TimeoutError):
            self.process()
        self.resume()
        self.resume()
        self.process()
        self.build.assert_called_once()
        self.assertEqual(len(self.github.runs), 1)

    def test_no_check_creation_replay_without_receipt_or_discovery(self):
        self.github.delay_post = True
        with self.assertRaises(TimeoutError):
            self.process()
        self.github.delay_post = False
        for action in (self.resume, self.process):
            with self.assertRaises(dispatch.VerificationError):
                action()
        self.assertEqual(self.github.runs, [])
        self.build.assert_not_called()

    def test_lost_publication_receipt_preserves_success(self):
        self.github.fail_patch = True
        with self.assertRaises(TimeoutError):
            self.process()
        self.github.drift = True
        self.resume()
        self.assertEqual(self.github.runs[0]["conclusion"], "success")
        self.assertEqual(self.github.patches, [100])
        self.build.assert_called_once()

    def test_build_receipt_cannot_publish_success_after_drift(self):
        def build_and_move(*args, **kwargs):
            self.github.drift = True
            return {"passedTests": 4, "attempts": 1}

        self.build.side_effect = build_and_move
        self.process()
        self.assertEqual(self.github.runs[0]["conclusion"], "failure")
        self.assertTrue(self.github.runs[0]["output"]["summary"].endswith("unavailable."))
        with self.assertRaises(dispatch.VerificationError):
            self.process((SHA, 100))

    def test_pages_skips_vm_guest(self):
        self.pages.return_value = True
        self.process()
        self.build.assert_not_called()
        self.assertTrue(self.github.runs[0]["output"]["summary"].endswith("Static Pages paths only."))

    def test_mixed_wake_runs_pages_classification_despite_retained_clone(self):
        self.registered.append({"name": "PaneJet-PJ-retained", "uuid": "old-uuid"})
        inputs = []
        for number, character in ((6, "d"), (7, "a"), (8, "e")):
            inputs.append({"number": number, "head": {"sha": character * 40},
                           "base": {"sha": BASE, "ref": "main", "repo": {"id": dispatch.REPO_ID}}})
        verified = {pr["number"]: {"mergeable": True, "merge_commit_sha": str(pr["number"]) * 40}
                    for pr in inputs}

        def classify(directory, base, head):
            if head == "e" * 40:
                raise subprocess.CalledProcessError(1, "git diff")
            return head == HEAD

        self.pages.side_effect = classify
        self.build.side_effect = vm.build
        with patch.object(dispatch, "open_prs", return_value=inputs), \
             patch.object(dispatch, "current_pr", side_effect=lambda token, number, *args: verified[number]), \
             patch.object(dispatch, "require_current", return_value="credential"), \
             patch.object(vm.Attempt, "prepare", autospec=True) as prepare:
            with self.assertRaisesRegex(dispatch.VerificationError, "need attention"):
                dispatch.reconcile(self.config)
            prepare.assert_not_called()
        self.assertEqual(self.pages.call_count, 3)
        self.assertEqual([run["conclusion"] for run in self.github.runs], [None, "success", "failure"])
        self.assertTrue(self.github.runs[1]["output"]["summary"].endswith("Static Pages paths only."))
        self.assertEqual(self.build.call_count, 1)

    def test_paginates_and_ignores_a_different_publisher_and_binding(self):
        old = self.github.add()
        for _ in range(105):
            self.github.add(app={"id": 300}, conclusion="success")
        self.github.add(external_id=dispatch.binding_for(7, HEAD, BASE, "d" * 40),
                        conclusion="success")
        self.process((SHA, old["id"]))
        self.assertEqual(self.github.runs[-1]["conclusion"], "success")
        self.build.assert_called_once()

    def test_unresolved_old_guest_blocks_every_new_binding_and_manual_entry(self):
        self.build.side_effect = dispatch.Unresolved("Cannot read original guest.")
        with self.assertRaises(dispatch.Unresolved):
            self.process()
        attempt = self.history()[0].parent / "attempt-1"
        attempt.mkdir()
        vm.save(attempt / "attempt.json", {"nonce": "9" * 32, "vm": "old-uuid", "phase": "launched"})
        self.registered.append({"name": "renamed-guest", "uuid": "old-uuid", "status": "running"})
        old_binding = dispatch.binding_for(6, HEAD, BASE, SHA)
        failed = self.github.add(external_id=old_binding)
        self.build.side_effect = vm.build
        with patch.object(dispatch, "require_current", return_value="credential"):
            changed = {"mergeable": True, "merge_commit_sha": "e" * 40}
            with patch.object(dispatch, "current_pr", return_value=changed):
                for number in (7, 6):
                    with self.assertRaisesRegex(dispatch.VerificationError, "old-uuid"):
                        dispatch.process(self.config, number, "d" * 40, BASE)
            with self.assertRaisesRegex(dispatch.VerificationError, "old-uuid"):
                dispatch.process(self.config, 7, "d" * 40, BASE, (SHA, 100))
            with self.assertRaisesRegex(dispatch.VerificationError, "old-uuid"):
                dispatch.process(self.config, 6, HEAD, BASE, (SHA, failed["id"]))
        self.assertEqual(self.build.call_count, 3)
        self.assertEqual(len(self.github.runs), 4)
        self.assertTrue(all(check["status"] == "in_progress" for check in self.github.runs[-2:]))

    def test_unconfirmed_clone_issuance_blocks_until_retirement_is_attested(self):
        root = self.config.directory
        attempt = root / "diagnostic-interrupted" / "attempt-1"
        attempt.mkdir(parents=True)
        state = attempt / "attempt.json"
        vm.save(state, {"nonce": "a" * 32, "phase": "cloning"})
        with patch.object(dispatch, "build", side_effect=vm.build):
            with self.assertRaisesRegex(dispatch.VerificationError, "Clone creation is unconfirmed"):
                self.process()
        self.config.confirm_retirement = "a" * 32
        self.registered.append({"name": "PaneJet-PJ" + "A" * 32, "uuid": "orphan-uuid"})
        with self.assertRaisesRegex(dispatch.VerificationError, "still registered"):
            dispatch.reconcile(self.config)
        self.registered.clear()
        dispatch.reconcile(self.config)
        self.assertIn("retirement_confirmed_at", json.loads(state.read_text()))
        self.resume()
        self.build.assert_called_once()

    def test_historical_orphan_cancellation_recovers_lost_receipt(self):
        retired = self.github.add(status="in_progress", conclusion=None, output={"summary": None})
        with patch.object(dispatch, "open_prs", return_value=[]):
            self.config.verify_drained = [retired["id"]]
            with self.assertRaisesRegex(dispatch.VerificationError, "outstanding"):
                dispatch.reconcile(self.config)
            self.config.verify_drained = None
            self.config.cancel_legacy = retired["id"]
            self.github.fail_patch = True
            with self.assertRaises(TimeoutError):
                dispatch.reconcile(self.config)
            self.github.fail_patch = False
            dispatch.reconcile(self.config)
            audit = self.config.directory / "ci-logs" / f"handoff-check-{retired['id']}.json"
            self.assertIn("confirmed_at", json.loads(audit.read_text()))
            self.assertEqual(self.github.patches, [retired["id"]])
            self.config.cancel_legacy = None
            self.config.verify_drained = [retired["id"]]
            dispatch.reconcile(self.config)

    def test_upgrade_and_rollback_gate_require_terminal_checks(self):
        root = self.config.directory.resolve()
        legacy, stable, link = (root / name for name in ("legacy", "stable", "current"))
        for release in (legacy, stable):
            release.mkdir()
            for script in ("dispatch.py", "vm.py", "guest.sh"):
                (release / script).touch()
        link.symlink_to(legacy)
        old = self.github.add(status="in_progress", conclusion=None, output={"summary": None})
        self.config.verify_drained = []
        self.config.switch_release = (link, legacy, stable)
        with self.assertRaisesRegex(dispatch.VerificationError, str(old["id"])):
            dispatch.reconcile(self.config)
        self.assertEqual(link.resolve(), legacy)
        self.config.verify_drained = None
        self.config.cancel_legacy = old["id"]
        dispatch.reconcile(self.config)
        self.assertEqual(old["conclusion"], "cancelled")
        self.config.cancel_legacy = None
        self.config.verify_drained = []
        dispatch.reconcile(self.config)
        self.assertEqual(link.resolve(), stable)
        self.config.verify_drained = None
        self.build.side_effect = dispatch.Unresolved("Cannot read guest.")
        with self.assertRaises(dispatch.Unresolved):
            self.process((SHA, old["id"]))
        self.config.verify_drained = []
        self.config.switch_release = (link, stable, legacy)
        with self.assertRaisesRegex(dispatch.VerificationError, "Unpublished"):
            dispatch.reconcile(self.config)
        self.assertEqual(link.resolve(), stable)
        self.build.side_effect = None
        self.resume()
        dispatch.reconcile(self.config)
        self.assertEqual(link.resolve(), legacy)
        self.assertEqual(self.github.runs[-1]["conclusion"], "success")
        self.assertEqual(len(list((root / "ci-logs").glob("handoff-release-*.json"))), 2)


class ActionsTest(WorkspaceTest):
    def setUp(self):
        super().setUp()
        root = Path(self.enter_context(tempfile.TemporaryDirectory()))
        workflow = (Path(__file__).resolve().parents[2] / "workflows" / "panejet-macos-ci.yml")
        verifier = workflow.read_text().split("Verify the dedicated PaneJet CI App")[1]
        source = verifier.split("python3 - <<'PY'\n", 1)[1].split("\n          PY", 1)[0]
        self.code = compile(textwrap.dedent(source), str(workflow), "exec")
        self.summary = root / "summary"
        self.github = CheckAPI(123)
        self.enter_context(patch.dict(os.environ, {
            "APP_ID": "123", "PR_NUMBER": "7", "HEAD_SHA": HEAD, "BASE_SHA": BASE,
            "GITHUB_SHA": SHA, "PAGES_ONLY": "false", "GITHUB_REPOSITORY_ID": str(dispatch.REPO_ID),
            "GITHUB_STEP_SUMMARY": str(self.summary), "GH_TOKEN": "fixture",
        }))
        self.enter_context(patch("urllib.request.urlopen", side_effect=self.get))
        self.sleep = self.enter_context(patch("time.sleep", side_effect=AssertionError("Unexpected wait")))
        self.enter_context(contextlib.redirect_stdout(io.StringIO()))

    def get(self, request, timeout):
        url = urlsplit(request.full_url)
        self.assertEqual(url.netloc, "api.github.com")
        path = url.path + ("?" + url.query if url.query else "")
        return io.StringIO(json.dumps(self.github.api(path, "fixture")))

    def success(self, **fields):
        return self.github.add(conclusion="success", output={
            "summary": "ReleaseLocal arm64 and x86_64. GhosttyTests on Aqua arm64: 4 passed, 0 failed.",
        }, **fields)

    def test_newest_failure_cannot_reuse_previous_success(self):
        self.success()
        new = self.github.add()
        with self.assertRaisesRegex(SystemExit, f"App check {new['id']}"):
            exec(self.code, {})
        self.assertFalse(self.summary.exists())

    def test_pending_rebuild_waits_for_new_check(self):
        self.github.add()
        rebuild = self.success(status="in_progress")
        self.sleep.side_effect = lambda _: rebuild.update(status="completed")
        exec(self.code, {})
        self.sleep.assert_called_once()
        self.assertIn(f"App check {rebuild['id']} for PR #7 merge {SHA}", self.summary.read_text())

    def test_actions_rerun_refuses_drift(self):
        self.success()
        self.github.drift = True
        with self.assertRaisesRegex(SystemExit, "current PR test merge"):
            exec(self.code, {})

    def test_pages_mode_cannot_accept_build_summary(self):
        self.success()
        with patch.dict(os.environ, {"PAGES_ONLY": "true"}):
            with self.assertRaisesRegex(SystemExit, "required CI mode"):
                exec(self.code, {})


if __name__ == "__main__":
    unittest.main()
