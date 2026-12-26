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
The clone checks out the requested commit as ciuser. The host checks
the transfer digest, the build exit code and its XCResult evidence. Local
logs include up to 256 KiB per phase in `ci-logs`. Treat the logs as untrusted
build output. The harness checks the products and results of the source
revision under test. Review changes to build scripts, XCTest targets and
test source as part of PR review.

## Wire GitHub to the host

1. Register a dedicated GitHub App and install it on
   `vein-cyber/panejet` only. Grant repository Checks write, Contents read,
   and Pull requests read. Disable the webhook. Save the private key as
   an owner-only file on the trusted host.
2. Install an on-demand host job under the trusted macOS account using
   the fixed command below. Each invocation reads open PRs through
   GitHub's API, waits briefly for GitHub to produce each test merge commit,
   and skips revisions that already have a check from the dedicated App.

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

For an unavailable host, run the wake command once the host is healthy.
An open PR without a check is picked up on the next successful invocation.
If a check already failed, update the PR to request a new test commit
and run the wake command. If the Actions summary timed out before the App
result arrived, rerun the summary after confirming the exact tested SHA.
Check the merge SHA and the App check before relying on a rerun. GitHub
retains checks on a commit, so an existing
successful result on the identical test merge commit still describes the
same tested code. A failed or offline run for a different test commit
cannot use it. Do not use a check from another publisher or manually post
success.

## Rollback

Prepare a revert that restores the previous GitHub-hosted workflow. Keep
the dedicated App check active while the revert PR is validated. After the
restored workflow is on main and its existing Actions check validates a
real PR, remove the additional App context. Restore the previous
up-to-date setting if you are reverting the entire rollout. Then disable
dispatch and revoke the App installation and key.
Retain the existing Actions check and its original integration binding.
