# PaneJet offline macOS CI

The existing Actions job `PaneJet macOS Build and Unit Tests` remains the
required Actions summary. It waits for `PaneJet offline macOS evidence` from
the configured GitHub App on the PR head. The check includes the
repository ID, PR number, head, base and tested merge SHA. Require the App
check separately. A job in a PR can use the same name as an Actions summary,
so the App rule is necessary even when the summary validates App evidence.

## Prepare the Mac

- Clone the offline CI MacOS VM while powered off. Keep the clone powered off
  as the template. Use its immutable UUID in the service configuration.
  Keep its directory and the service files accessible to the trusted host
  user only. Keep templates and job files separate from release inputs,
  signing accounts and notary credentials.
- Keep an Aqua autologin for the standard account `ciuser`. Remove it from
  the template's admin group. Leave vm guests without network, USB, auxiliary
  disks, shared folders, profile, apps, clipboard, SSH key or cloud sharing.
  The dispatcher clones the template for a single job and deletes that clone.
- Install the full offline Xcode at `/opt/panejet-ci/root-xcode/Xcode.app`.
  Copy or extract it as root, with readable files, executable directories
  and no write access for ciuser. Select its Developer directory with
  `xcode-select` and import the matching Metal component into ciuser's
  environment while preparing the template. Install Zig 0.17.1 and portable
  gettext at `/opt/panejet-ci/zig` and `/opt/panejet-ci/gettext-portable`
  as root. Populate ciuser's `PaneJetOffline/zig-global` and
  `PaneJetOffline/SourcePackages` from the known offline dependency cache.
  Refresh dependencies on the template from trusted inputs when pins change.
- Install these reviewed scripts into a private directory outside all
  worktrees. The service launches the installed copy. Keep credentials in
  separately permissioned host files. Do not invoke this code from a
  checkout of a PR or install repo-defined setup hooks on the service host.

The host fetches Git objects without a checkout, packages a shallow bare
repository and streams it to the clone along with the installed harness.
The clone checks out the requested commit as ciuser. A root-owned launcher
in vm guests uses a durable one-time claim per attempt and publishes a result
bound to the commit and attempt nonce. The host reads the result even if
Parallels loses the launch or completion receipt. Before retrying a recognized
launch transport error, the host checks the original claim. An unclaimed
attempt can be atomically fenced against delayed launches.

The host checks the transfer digest, validates the guest result and XCResult
summary, and keeps each generation under
`ci-logs/pr-<number>-<tested-merge>/<generation>/`. Match the generation and
App check ID with the check summary. Each attempt has its own state, host log
and all available guest stage logs. The host verifies complete log transfers
before saving them and redacts credential patterns, key blocks, home paths
and oversized lines. Treat the logs as untrusted build output and keep them
private. When vm guests become unreachable, their on-disk logs can remain
in the retained clone. Inspect the attempt's host log before retiring it.
The harness checks the products and results of the source revision under test.
Review changes to build scripts, XCTest targets and test source in the PR.

## Wire GitHub to the host

1. Register a dedicated GitHub App and install it on
   `vein-cyber/panejet` only. Grant repository Checks write, Contents read,
   and Pull requests read. Disable the webhook. Save the private key as
   an owner-only file on the trusted host.
2. Install an on-demand host job under the trusted macOS account using
   the fixed command below. Each invocation reads open PRs through
   GitHub's API, waits briefly for GitHub to produce each test merge commit,
   recovers unfinished local generations, and skips revisions that already
   have a check from the dedicated App.

   ```sh
   python3 /path/to/installed/dispatch.py \
     --directory '/private/path/to/ci-state' --template TEMPLATE_UUID \
     --app APP_ID --installation INSTALLATION_ID --key '/private/path/app.pem'
   ```

   On the PaneJet CI Mac, run the installed wake command immediately after
   creating a PR, reopening one, or pushing new commits to an open PR that
   targets main.

   ```sh
   "$HOME/Library/Application Support/PaneJetVerification/installed/panejet-ci-trigger"
   ```

   Use the same command for a missed trigger or a PR updated elsewhere.
   It accepts no arguments and records a wake request in a private host
   queue. The one-shot host job claims that request and owns the dispatch
   lock. Wakes received during a build coalesce into one follow-up pass,
   which reads the current PRs again. There is no periodic schedule,
   inbound listener, or global Git hook. Track results in GitHub's PR
   checks, then use the installed `dispatcher.log` for host failures.

   On macOS, configure the job with a private launchd `QueueDirectories`
   directory. The wake command atomically renames a request file into the
   directory. The job moves the request out of the queue before running
   the dispatcher, leaving any later request for a follow-up invocation.

3. Set repository Actions variable `PANEJET_OFFLINE_CI_APP_ID` to that
   dedicated App's numeric ID. Verify the positive and negative paths on
   a draft PR. Record the PR head, base, GitHub test merge SHA, App check,
   Actions summary and build evidence from vm guests.
4. Before merging the migration, add `PaneJet offline macOS evidence`
   to the existing ruleset, pinned to the dedicated App's integration
   ID. Keep the existing Actions context pinned to GitHub Actions (15368)
   and keep enforcement active. Require branches to be up to date so a
   new base cannot reuse the App result on an unchanged PR head.
   Check the merge box and API to confirm
   that GitHub evaluates both contexts for a real PR. Resolve any
   mismatch before merging.

A successful Pages classification requires a nonempty three-dot diff
with paths exclusively under `.github/pages/`. Rename detection is
disabled so moves across the boundary are included. The host publishes
that result without starting a VM. PRs with no dispatch, unsupported
source inputs, a changed ref, absent evidence or failed builds close the
gate. A change to main can invalidate a previously checked test merge
commit. Update the PR branch to trigger a run for the current base.

## Recovery and same-commit rebuilds

Each check generation has up to three guest attempts. The ledger is written
before a clone can start. The two backoffs are five and ten seconds and
consume the original 90-minute generation deadline. A new clone is allowed
after a recognized Parallels transport error or confirmed Aqua readiness
failure before the workload, or after a positively fenced launch. The previous
clone must be retired and the live PR binding verified before another attempt
starts. Build and test failures, failed integrity checks and unresolved state
close the gate. Read-only probes can recover lost replies while the host is
working on an active request.

After a host interruption, use the usual wake command. The installed dispatcher
checks for the existing guest claim or App check receipt and resumes the same
generation. If a clone remains registered after a terminal failure, use the
attempt ledger to identify its exact UUID and directory. On the trusted host,
preserve its diagnostics and retire only that clone before requesting a rebuild.
If the ledger cannot establish a check or workload outcome, keep the gate closed
and correlate the journal, registered clones and GitHub check history.

To rebuild an unchanged PR after a terminal App failure, copy the current
PR number, head, base, test merge SHA and the latest failed App check ID.
Run the following as the trusted CI account using the installed configuration.
This command shares the dispatch lock and creates a new check for the same
binding. The previous check and logs remain in history. A successful check
for this binding prevents a same-commit rebuild.

```sh
python3 /path/to/installed/dispatch.py \
  --directory '/private/path/to/ci-state' --template TEMPLATE_UUID \
  --app APP_ID --installation INSTALLATION_ID --key '/private/path/app.pem' \
  --rebuild PR_NUMBER HEAD_SHA BASE_SHA TEST_MERGE_SHA FAILED_APP_CHECK_ID
```

After the new App check succeeds, rerun all jobs of the Actions run for that
PR and test merge using GitHub's **Re-run all jobs** or `gh run rerun RUN_ID`.
This also applies when Actions timed out while awaiting valid App evidence.
Confirm **Verify PaneJet offline macOS evidence** names the new App check ID
and the same test merge SHA. The verification uses the highest ID for the
exact binding, checks the current PR before accepting, and fails when that App
check failed. If the PR or base changed, use the Actions run and on-demand dispatch
for the new test merge. Both required check contexts must pass.

## Deploy the stability update

On a separate test installation or with the local fault-injection suite,
verify guest receipt loss, a genuine compilation failure, Pages-only
classification, same-binding rebuild and Actions re-acceptance. Run the
local suite from the repository root.

```sh
python3 -m unittest discover -s .github/scripts/panejet-macos-ci -v
shellcheck .github/scripts/panejet-macos-ci/*.sh
actionlint .github/workflows/panejet-macos-ci.yml
```

For an authorized rollout, drain the old one-shot dispatcher and any retained
clones. Stage `dispatch.py`, `vm.py`, `guest.sh` and `guest-control.sh` as a
single reviewed release in a private installed directory. Keep the previous
release, the CI state directory, logs, App credentials and existing lock path.
Switch the trusted host job to the staged release as a unit and preserve the
same on-demand queue, permissions and branch rules. The App check name and
external binding are compatible with the previous Actions verifier. Review
the workflow on a draft test PR with the two required checks enforced.

## Rollback

To revert just the stability update, drain the dispatcher, resolve or record
any in-progress generations and retained clones, and switch the installed job
back to the previous reviewed release. Keep the state and logs so the new
release can reconcile its outstanding checks if restored. Revert the workflow
changes separately while retaining both required contexts and their App IDs.

To revert the entire offline CI migration, use the following order.

Prepare a revert that restores the previous GitHub-hosted workflow. Keep
the dedicated App check active while the revert PR is validated. After the
restored workflow is on main and its existing Actions check validates a
real PR, remove the additional App context. Restore the previous
up-to-date setting if you are reverting the entire rollout. Then disable
dispatch and revoke the App installation and key.
Retain the existing Actions check and its original integration binding.
