# PaneJet offline macOS CI

The existing Actions job `PaneJet macOS Build and Unit Tests` remains the
required Actions summary. It waits for `PaneJet offline macOS evidence` from
the configured GitHub App on the PR's test merge commit. The check includes
the repository ID, PR number, head, base and tested SHA. Require the App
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
- Install the full offline Xcode at
  `/Users/ciuser/Applications/Xcode.app` and select its Developer directory
  with `xcode-select`. Import the matching Metal component into ciuser's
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
   and Pull requests read. Subscribe it to Pull request events. Save the
   private key and a freshly generated webhook secret as owner-only files
   on the trusted host.
2. Provide an approved HTTPS webhook ingress that forwards the original
   request body and GitHub signature to `http://127.0.0.1:8765/panejet-ci`.
   Configure the App webhook to use that HTTPS URL and the same secret.
   Start the listener under the trusted macOS account as a supervised
   service with the following arguments. It waits on deliveries and uses
   no scheduled polling.

   ```sh
   python3 /path/to/installed/dispatch.py \
     --directory '/private/path/to/ci-state' --template TEMPLATE_UUID \
     --app APP_ID --installation INSTALLATION_ID --key '/private/path/app.pem' \
     --webhook-secret '/private/path/webhook-secret'
   ```

3. Set repository Actions variable `PANEJET_OFFLINE_CI_APP_ID` to that
   dedicated App's numeric ID. Verify the positive and negative paths on
   a draft PR. Record the PR head, base, GitHub test merge SHA, App check,
   Actions summary and build evidence from vm guests.
4. Before merging the migration, add `PaneJet offline macOS evidence`
   to the existing ruleset, pinned to the dedicated App's integration
   ID. Keep the existing Actions context pinned to GitHub Actions (15368)
   and keep enforcement active. Check the merge box and API to confirm
   that GitHub evaluates both contexts for a real PR. Resolve any
   mismatch before merging.

A successful Pages classification requires a nonempty three-dot diff
with paths exclusively under `.github/pages/`. Rename detection is
disabled so moves across the boundary are included. The host publishes
that result without starting a VM. PRs with missing events, unsupported
source inputs, a changed ref, absent evidence or failed builds close the
gate. A change to main can invalidate a previously checked test merge
commit. Update the PR branch to trigger a run for the current base.

For an unavailable host or missed webhook, recover the listener and trigger
a fresh PR update. Check the delivery log, merge SHA and App check before
relying on a rerun. GitHub retains checks on a commit, so an existing
successful result on the identical test merge commit still describes the
same tested code. A failed or offline run for a different test commit
cannot use it. Do not use a check from another publisher or manually post
success.

## Rollback

Prepare a revert that restores the previous GitHub-hosted workflow. Keep
the dedicated App check active while the revert PR is validated. After the
restored workflow is on main and its existing Actions check validates a
real PR, remove only the additional App context. Then stop the
dispatcher, remove the webhook and revoke the App installation and key.
Retain the existing Actions check and its original integration binding.
