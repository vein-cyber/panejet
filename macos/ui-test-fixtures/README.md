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
