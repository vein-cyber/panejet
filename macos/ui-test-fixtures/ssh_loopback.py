"""Start a loopback SSH fixture for PaneJetSSHConnectionUITests.

Requires Paramiko in the Python environment. Pass the printed JSON path in
TEST_RUNNER_PANEJET_SSH_FIXTURE when invoking panejet-ui-test from the repo root.
The service uses an ephemeral keypair and synthetic home directory.
"""

import base64
import json
import os
import pathlib
import pty
import select
import shlex
import socket
import subprocess
import tempfile
import threading
import time
import paramiko

fixture_dir = tempfile.TemporaryDirectory(prefix="panejet-ssh-", dir="/private/tmp")
root = pathlib.Path(fixture_dir.name)
home = root / "synthetic-home"
home.mkdir()
work = home / "build space 'quote' & docs"
work.mkdir()
(work / "remote-only.txt").write_text("Synthetic SSH integration test.\n")
start = home / "start"
start.mkdir()
remote_starts = root / "remote-starts"
local_starts = root / "local-starts"
(home / ".zshrc").write_text(f"""PROMPT='fixture%# '
if [[ ${{PANEJET_FIXTURE_REMOTE-}} == 1 ]]; then
    print -r -- "$PWD" >> {shlex.quote(str(remote_starts))}
elif [[ ${{PANEJET_FIXTURE_LOCAL-}} == 1 ]]; then
    print -r -- "$PWD" >> {shlex.quote(str(local_starts))}
fi
""")
client = root / "client_key"
subprocess.run(["/usr/bin/ssh-keygen", "-q", "-t", "ed25519", "-N", "", "-f", str(client)], check=True)
client_pub = client.with_suffix(".pub").read_text().split()[1]
host_key = paramiko.RSAKey.generate(2048)
cert_key = root / "key with space 'and' % mark"
cert_authority = root / "fixture-ca"
for key in (cert_key, cert_authority):
    subprocess.run(["/usr/bin/ssh-keygen", "-q", "-t", "ed25519", "-N", "", "-f", str(key)], check=True)
subprocess.run([
    "/usr/bin/ssh-keygen", "-q", "-s", str(cert_authority), "-I", "panejet-fixture",
    "-n", "cert-fixture", "-V", "-5m:+2h", str(cert_key) + ".pub",
], check=True)
certificate = pathlib.Path(str(cert_key) + "-cert.pub")
selected_certificate = root / "selected cert 'SSH' %.pub"
certificate.rename(selected_certificate)
certificate_blob = base64.b64decode(selected_certificate.read_text().split()[1])
disconnect = root / "disconnect"
disconnect_generation = 0

def watch_disconnects():
    global disconnect_generation
    while True:
        if disconnect.exists():
            disconnect.unlink()
            disconnect_generation += 1
        time.sleep(0.1)

threading.Thread(target=watch_disconnects, daemon=True).start()


class SFTP(paramiko.SFTPServerInterface):
    def canonicalize(self, path):
        return str(self.resolve(path))

    def resolve(self, path):
        result = (home / path).resolve()
        if result != home and home not in result.parents:
            raise PermissionError(path)
        return result

    def list_folder(self, path):
        try:
            output = []
            for item in self.resolve(path).iterdir():
                attrs = paramiko.SFTPAttributes.from_stat(item.stat())
                attrs.filename = item.name
                output.append(attrs)
            return output
        except OSError as error:
            return paramiko.SFTPServer.convert_errno(error.errno or 13)

    def stat(self, path):
        try:
            return paramiko.SFTPAttributes.from_stat(self.resolve(path).stat())
        except OSError as error:
            return paramiko.SFTPServer.convert_errno(error.errno or 13)

    lstat = stat

def terminal(channel, command):
    remote = ["-c", command.decode()] if command is not None else ["-l"]
    pid, fd = pty.fork()
    if pid == 0:
        os.chdir(home)
        os.execve("/bin/zsh", ["zsh"] + remote, {
            "SHELL": "/bin/zsh", "HOME": str(home), "ZDOTDIR": str(home),
            "PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "TERM": "xterm-256color", "USER": "fixture", "PANEJET_FIXTURE_REMOTE": "1",
        })
    try:
        while not channel.closed:
            ready, _, _ = select.select([fd, channel], [], [], 0.3)
            if fd in ready:
                try:
                    data = os.read(fd, 65536)
                except OSError:
                    break
                if not data:
                    break
                channel.sendall(data)
            if channel in ready:
                data = channel.recv(65536)
                if not data:
                    break
                os.write(fd, data)
    finally:
        os.close(fd)
        _, status = os.waitpid(pid, 0)
        code = os.waitstatus_to_exitcode(status)
        if not channel.closed:
            channel.send_exit_status(code if code >= 0 else 255)
        channel.close()

class Server(paramiko.ServerInterface):
    def get_allowed_auths(self, username):
        return "password" if username == "password-fixture" else "publickey"

    def check_auth_password(self, username, password):
        allowed = username == "password-fixture" and password == "synthetic-ssh-password"
        return paramiko.AUTH_SUCCESSFUL if allowed else paramiko.AUTH_FAILED

    def check_auth_publickey(self, username, key):
        if username == "cert-fixture":
            allowed = key.public_blob is not None and key.public_blob.key_blob == certificate_blob
        else:
            allowed = username == "fixture" and key.get_base64() == client_pub
        return paramiko.AUTH_SUCCESSFUL if allowed else paramiko.AUTH_FAILED

    def check_channel_request(self, kind, chanid):
        return paramiko.OPEN_SUCCEEDED if kind == "session" else paramiko.OPEN_FAILED_ADMINISTRATIVELY_PROHIBITED

    def check_channel_pty_request(self, *args):
        return True

    def check_channel_shell_request(self, channel):
        threading.Thread(target=terminal, args=(channel, None), daemon=True).start()
        return True

    def check_channel_exec_request(self, channel, command):
        threading.Thread(target=terminal, args=(channel, command), daemon=True).start()
        return True

def handle(sock):
    generation = disconnect_generation
    transport = paramiko.Transport(sock)
    transport.add_server_key(host_key)
    transport.set_subsystem_handler("sftp", paramiko.SFTPServer, SFTP)
    try:
        transport.start_server(server=Server())
        channels = []
        while transport.is_active() and disconnect_generation == generation:
            channel = transport.accept(0.5)
            if channel:
                channels.append(channel)
            channels = [channel for channel in channels if not channel.closed]
    finally:
        transport.close()

with socket.socket() as listener:
    listener.bind(("127.0.0.1", 0))
    listener.listen(16)
    port = listener.getsockname()[1]
    known = root / "known_hosts"
    known.write_text(f"[127.0.0.1]:{port} {host_key.get_name()} {host_key.get_base64()}\n")
    config = root / "config"
    config.write_text(f"""Host fixture-stage fixture-auth-failure fixture-cert fixture-password
  HostName 127.0.0.1
  Port {port}
  IdentityFile {client}
  UserKnownHostsFile {known}
  GlobalKnownHostsFile /dev/null
  IdentitiesOnly yes
  IdentityAgent none
  StrictHostKeyChecking yes
Host fixture-stage
  User fixture
Host fixture-auth-failure
  User rejected-fixture
Host fixture-password
  User password-fixture
""")
    strict_known = root / "strict_known_hosts"
    strict_known.write_text(known.read_text())
    strict_config = root / "strict_config"
    strict_config.write_text(config.read_text().replace(str(known), str(strict_known)).replace(
        "StrictHostKeyChecking yes", "StrictHostKeyChecking accept-new",
    ))
    (root / "fixture.json").write_text(json.dumps({
        "config": str(config), "work": str(work), "start": str(start), "home": str(home),
        "remoteStarts": str(remote_starts), "localStarts": str(local_starts),
        "identity": str(cert_key), "certificate": str(selected_certificate), "disconnect": str(disconnect),
        "strictConfig": str(strict_config), "strictKnownHosts": str(strict_known),
    }))
    print(root / "fixture.json", flush=True)
    while True:
        sock, _ = listener.accept()
        threading.Thread(target=handle, args=(sock,), daemon=True).start()
