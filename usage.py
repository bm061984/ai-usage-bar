"""Read quota snapshots through the installed provider CLIs."""

import errno
import fcntl
import hashlib
import json
import os
from pathlib import Path
import pty
import re
import select
import shutil
import struct
import subprocess
import sys
import tempfile
import termios
import time


class Unavailable(Exception):
    pass


def dictionary(value):
    return value if isinstance(value, dict) else {}


def codex_windows(result):
    buckets = dictionary(result.get("rateLimitsByLimitId"))
    snapshot = dictionary(buckets.get("codex")) or dictionary(result.get("rateLimits"))
    if snapshot.get("limitId") not in (None, "codex"):
        return []
    rows = []
    for key in ("primary", "secondary"):
        window = dictionary(snapshot.get(key))
        used = window.get("usedPercent")
        if isinstance(used, bool) or not isinstance(used, (int, float)) or not 0 <= used <= 100:
            continue
        mins = window.get("windowDurationMins")
        reset = window.get("resetsAt")
        rows.append({"kind": key, "used": used, "durationMins": mins if type(mins) is int and mins > 0 else None,
                     "resetEpoch": reset if type(reset) is int and 0 < reset < 253402300800 else None})
    return rows


def codex_reset_credits(result):
    summary = dictionary(result.get("rateLimitResetCredits"))
    count = summary.get("availableCount")
    if isinstance(count, bool) or not isinstance(count, int) or count < 0:
        return None
    deadlines = []
    no_expiry = 0
    seen = set()
    details = summary.get("credits")
    if isinstance(details, list):
        for row in details:
            if len(deadlines) + no_expiry >= count:
                break
            credit = dictionary(row)
            identifier = credit.get("id")
            if (not isinstance(identifier, str) or identifier in seen or
                    credit.get("status") != "available" or credit.get("resetType") != "codexRateLimits"):
                continue
            seen.add(identifier)
            expires = credit.get("expiresAt")
            if expires is None and "expiresAt" in credit:
                no_expiry += 1
            elif isinstance(expires, int) and not isinstance(expires, bool) and 0 < expires < 253402300800:
                deadlines.append(expires)
    return {"availableCount": count, "deadlines": sorted(deadlines), "noExpiryCount": no_expiry}


ANSI = re.compile(r"\x1b\[[0-?]*[ -/]*[@-~]|\x1b\][^\x07\x1b]*(?:\x07|\x1b\\)")
WEEKLY = re.compile(r"Weekly limit(?:[ \t]*\([^\r\n)]*\))?[ \t│█░▓▒▌▏▎▍▊▉━─]*"
                    r"(\d{1,3}(?:\.\d+)?)%"
                    r"(?:[ \t│]+Resets:[ \t│]*([A-Za-z]+ \d{1,2}, \d{1,2}:\d{2}(?: [AP]M)?))?")


def grok_windows(text):
    matches = list(WEEKLY.finditer(ANSI.sub("", text)))
    if not matches:
        return []
    match = matches[-1]
    used = float(match[1])
    return [{"kind": "weekly", "used": used, "resetText": match[2], "durationMins": 10080}] if used <= 100 else []


def executable(provider):
    path = os.pathsep.join(filter(None, (os.environ.get("PATH"),
        str(Path.home() / ".grok/bin"), str(Path.home() / ".local/bin"),
        str(Path.home() / ".npm-global/bin"), "/opt/homebrew/bin", "/usr/local/bin")))
    found = shutil.which(provider, path=path)
    if not found:
        raise Unavailable("cli_missing")
    return os.path.abspath(found), {**os.environ, "PATH": path}


def stop(process):
    if process.poll() is None:
        # Signal only this CLI instance, never the user's shared Grok leader.
        process.terminate()
        try:
            process.wait(timeout=1)
        except subprocess.TimeoutExpired:
            process.kill()
            process.wait()


def codex_identity(result):
    account = dictionary(result.get("account"))
    email = account.get("email")
    workspace = account.get("workspaceName")
    if account.get("type") != "chatgpt" or not isinstance(email, str) or not email.strip():
        return None
    if workspace is not None and not isinstance(workspace, str):
        return None
    return email.strip().casefold(), workspace


def codex_account_key(identity, snapshot):
    account_id = snapshot.get("accountId")
    if identity is None or not isinstance(account_id, str) or not account_id.strip():
        return None
    key_data = json.dumps([identity[0], account_id], ensure_ascii=True)
    return hashlib.sha256(key_data.encode()).hexdigest()

def codex_limit(binary, env, cwd):
    with subprocess.Popen([binary, "app-server", "--listen", "stdio://"], env=env, cwd=cwd,
                          stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL) as proc:
        stdin, stdout = proc.stdin, proc.stdout
        assert stdin is not None and stdout is not None

        def send(message):
            stdin.write(json.dumps(message).encode() + b"\n")
            stdin.flush()

        deadline = time.monotonic() + 12
        pending = b""
        identity = None
        snapshot = {}
        try:
            send({"id": 1, "method": "initialize", "params": {
                "clientInfo": {"name": "ai_usage_bar", "version": "0.2.0"}}})
            while time.monotonic() < deadline:
                if not select.select([stdout], [], [], max(0, deadline - time.monotonic()))[0]:
                    break
                chunk = os.read(stdout.fileno(), 65536)
                if not chunk:
                    break
                pending += chunk
                if len(pending) > 1024 * 1024:
                    break
                *lines, pending = pending.split(b"\n")
                for line in lines:
                    try:
                        message = dictionary(json.loads(line))
                    except (ValueError, UnicodeError):
                        continue
                    if message.get("id") == 1 and "result" in message:
                        send({"method": "initialized"})
                        send({"id": 2, "method": "account/read", "params": {"refreshToken": False}})
                    elif message.get("id") == 2:
                        identity = codex_identity(dictionary(message.get("result")))
                        send({"id": 3, "method": "account/rateLimits/read"})
                    elif message.get("id") == 3:
                        snapshot = dictionary(message.get("result"))
                        send({"id": 4, "method": "account/read", "params": {"refreshToken": False}})
                    elif message.get("id") == 4:
                        account = dictionary(message.get("result"))
                        if identity != codex_identity(account):
                            raise Unavailable("account_changed")
                        return snapshot, codex_account_key(identity, snapshot)
        finally:
            stop(proc)
    return {}, None


TERMINAL_REPLIES = {b"\x1b[6n": b"\x1b[1;1R", b"\x1b[c": b"\x1b[?1;2c", b"\x1b[>c": b"\x1b[>0;95;0c"}


def grok_limit(binary, env, cwd):
    # `grok usage --json` returns no plan data in 1.0.89. `/usage` is a documented
    # local slash command; submit only when Grok displays its command picker.
    master, slave = pty.openpty()
    proc = None
    try:
        fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", 40, 120, 0, 0))
        proc = subprocess.Popen([binary, "--no-alt-screen"], cwd=cwd,
                                env={**env, "TERM": "xterm-256color"}, stdin=slave, stdout=slave, stderr=slave)
        os.close(slave)
        slave = None
        deadline = time.monotonic() + 18
        type_after = time.monotonic() + 3
        confirm_after = float("inf")
        data = b""
        phase = "startup"
        last_rows = []
        row_time = 0
        while time.monotonic() < deadline:
            if last_rows and time.monotonic() - row_time > 0.5:
                return last_rows
            if phase == "startup" and data and time.monotonic() >= type_after:
                phase, data = "picker", b""
                os.write(master, b"/usage")
            if phase == "confirmed" and time.monotonic() >= confirm_after:
                phase, data = "result", b""
                os.write(master, b"\r")
            if not select.select([master], [], [], 0.2)[0]:
                continue
            try:
                chunk = os.read(master, 65536)
            except OSError as exc:
                if exc.errno == errno.EIO:
                    break
                raise
            if not chunk:
                break
            data = (data + chunk)[-256 * 1024:]
            for request, reply in TERMINAL_REPLIES.items():
                if request in data:
                    os.write(master, reply)
                    data = data.replace(request, b"")
            text = data.decode(errors="replace")
            plain = ANSI.sub("", text)
            if phase == "picker" and re.search(r"❯[ \t]*/usage[ \t]+View usage\b", plain):
                phase = "confirmed"
                confirm_after = time.monotonic() + 0.4
            elif phase == "result":
                rows = grok_windows(text)
                if rows and rows[0].get("resetText"):
                    return rows
                if rows and not last_rows:
                    last_rows, row_time = rows, time.monotonic()
        return last_rows
    finally:
        try:
            if proc is not None:
                stop(proc)
        finally:
            os.close(master)
            if slave is not None:
                os.close(slave)


def main(provider):
    account_key = None
    try:
        binary, env = executable(provider)
        credits = None
        # No client repo, worktree, or project prompt is involved in polling.
        if provider == "codex":
            with tempfile.TemporaryDirectory(prefix="ai-usage-bar-") as cwd:
                snapshot, account_key = codex_limit(binary, env, cwd)
            rows = codex_windows(snapshot)
            credits = codex_reset_credits(snapshot)
        else:
            rows = grok_limit(binary, env, Path.home())
        if not rows and credits is None:
            raise Unavailable("no_data")
        result = {"windows": rows, "measuredAt": time.time(), "resetCredits": credits, "accountKey": account_key}
    except Unavailable as exc:
        result = {"errorCode": str(exc), "accountKey": account_key}
    except OSError:
        result = {"errorCode": "read_failed"}
    print(json.dumps(result, ensure_ascii=True, allow_nan=False))


if __name__ == "__main__":
    if len(sys.argv) == 3 and sys.argv[1] in ("codex", "grok") and sys.argv[2] == "--check-installed":
        try:
            executable(sys.argv[1])
        except Unavailable:
            raise SystemExit(1)
        raise SystemExit(0)

    if len(sys.argv) != 2 or sys.argv[1] not in ("codex", "grok"):
        raise SystemExit("usage: usage.py codex|grok")
    main(sys.argv[1])
