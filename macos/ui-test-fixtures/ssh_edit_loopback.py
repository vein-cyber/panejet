"""Run an isolated real OpenSSH server in the disposable PaneJet CI guest.

The client uses a dedicated config and keys. This fixture does not use or
modify the guest's Remote Login service or the account's SSH configuration.
"""
import json
import os
import pathlib
import pwd
import secrets
import signal
import subprocess
import sys
import tempfile
import time


def key(path):
    subprocess.run(["/usr/bin/ssh-keygen", "-q", "-t", "ed25519", "-N", "", "-f", str(path)], check=True)
    return pathlib.Path(str(path) + ".pub").read_text().strip()


def stop(_number, _frame):
    raise SystemExit(0)


def main():
    if os.geteuid() != 0 or sys.argv[1:] != ["--disposable-ci-guest"]:
        raise SystemExit("Run as root in a disposable offline CI guest with --disposable-ci-guest.")
    os.umask(0o077)
    user = pwd.getpwnam("ciuser")
    signal.signal(signal.SIGTERM, stop)
    with tempfile.TemporaryDirectory(prefix="panejet-edit-server-") as server_dir, \
            tempfile.TemporaryDirectory(prefix=".panejet-edit-client-", dir=user.pw_dir) as client_dir:
        server = pathlib.Path(server_dir)
        client = pathlib.Path(client_dir)
        remote = client / "remote"
        remote.mkdir(mode=0o700)
        (remote / "remote-edit.txt").write_text("original")
        local_home = client / "local-home"
        local_home.mkdir(mode=0o700)
        identity = client / "identity"
        (client / "authorized").write_text(key(identity) + "\n")
        host_key = server / "host"
        host_public = key(host_key)
        config = server / "sshd_config"
        process = None
        for _ in range(8):
            port = 49152 + secrets.randbelow(65535 - 49152)
            config.write_text(f"""Port {port}
ListenAddress 127.0.0.1
HostKey {host_key}
PidFile {server / "pid"}
UsePAM no
AuthorizedKeysFile {client / "authorized"}
PasswordAuthentication no
KbdInteractiveAuthentication no
PermitRootLogin no
AllowUsers ciuser
DisableForwarding yes
Subsystem sftp /usr/libexec/sftp-server
""")
            process = subprocess.Popen(["/usr/sbin/sshd", "-D", "-e", "-f", str(config)])
            time.sleep(0.25)
            if process.poll() is None:
                break
        else:
            raise SystemExit("Could not start the fixture server.")
        try:
            known = client / "known_hosts"
            known.write_text(f"[127.0.0.1]:{port} {host_public}\n")
            ssh_config = client / "config"
            ssh_config.write_text(f"""Host fixture-edit
  HostName 127.0.0.1
  Port {port}
  User ciuser
  IdentityFile {identity}
  IdentitiesOnly yes
  IdentityAgent none
  UserKnownHostsFile {known}
  GlobalKnownHostsFile /dev/null
""")
            fixture = client / "fixture.json"
            fixture.write_text(json.dumps({
                "config": str(ssh_config), "directory": str(remote), "localHome": str(local_home),
            }))
            for item in [client, *client.rglob("*")]:
                os.chown(item, user.pw_uid, user.pw_gid, follow_symlinks=False)
            subprocess.run(["/usr/bin/sudo", "-u", "ciuser", "/usr/bin/ssh", "-F", str(ssh_config),
                            "-oBatchMode=yes", "-oStrictHostKeyChecking=yes", "fixture-edit", "/usr/bin/true"], check=True)
            print(fixture, flush=True)
            if process.wait() != 0:
                raise SystemExit("Fixture server stopped unexpectedly.")
        finally:
            if process.poll() is None:
                process.terminate()
                process.wait(timeout=10)


if __name__ == "__main__":
    main()
