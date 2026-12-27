# SSH loopback UI regression

Run from the repository root on a Mac with an active graphical login. Install the
`panejet-ui-test` wrapper as described in `macos/AGENTS.md`. Use a Python
environment with Paramiko installed and start the fixture in a separate terminal.

```sh
python3 macos/ui-test-fixtures/ssh_loopback.py
```

Keep that process running while the tests execute. Set the environment variable
to the JSON path printed by the fixture.

```sh
TEST_RUNNER_PANEJET_SSH_FIXTURE=/private/tmp/panejet-ssh-EXAMPLE/fixture.json \
  panejet-ui-test -parallel-testing-enabled NO \
  -only-testing:GhosttyUITests/PaneJetSSHConnectionUITests \
  -only-testing:GhosttyUITests/PaneJetLeftSidebarUITests
```

The fixture listens on a random loopback port and creates its own SSH host and
client keys, known-hosts file, and synthetic working directories. Stop it after
the tests. Retained XCTest attachments show the fixture windows. The tests
exercise the bundled Zsh directory hook, certificate and password authentication,
and authentication failure. Inherited SSH connections must reject an unknown host
key even if the fixture configuration specifies `accept-new`. Other remote shells
and real network hosts are outside this fixture's coverage.

To exercise the file browser through Finder, start a fresh fixture in a dedicated
graphical login. The test opens the synthetic Finder folder and a separate Debug
window. Keep enough screen space for both windows and let the wrapper manage the
input source. The Finder case skips if macOS denies pointer injection to the test
runner. In that case open the fixture's `finder` folder and drag in both directions
using the fixture's `localFiles` and `remoteFiles` directories.

```sh
TEST_RUNNER_PANEJET_SSH_FIXTURE=/private/tmp/panejet-ssh-EXAMPLE/fixture.json \
TEST_RUNNER_PANEJET_FINDER_TESTS=1 \
  panejet-ui-test -parallel-testing-enabled NO \
  -only-testing:GhosttyUITests/PaneJetSSHConnectionUITests/testFinderCopiesBothWaysWithLocalAndSSHFiles \
  -only-testing:GhosttyUITests/PaneJetSSHConnectionUITests/testNewFileAndDeleteConfirmationStayInFileList
```

The fixture creates separate local, remote and Finder folders with deterministic
binary files. The tests check copied bytes, refusal to overwrite, an injected
remote commit failure, empty files and cancellation of the delete confirmation.
Restart the fixture between Finder runs so its synthetic destinations are empty.

For terminal-drop timing checks, write `{"path": "<absolute synthetic file>",
"seconds": 0.8}` to the `delayLstat` path from the fixture JSON. The next
matching SFTP LSTAT consumes it and records start and finish times in
`lstatTiming`. Arm it after the file is already visible in the browser.
