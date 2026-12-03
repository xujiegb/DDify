import errno
import os
import pty
import select
import subprocess
import tempfile
import termios
import time
from pathlib import Path


def run_terminal(work, commands, prompts, status):
    master, slave = pty.openpty()
    env = {**os.environ, "TERM": "xterm", "NO_COLOR": "1", "TMPDIR": str(work)}
    env.pop("CI", None)
    proc = subprocess.Popen(
        ["sh", "-c", '. "$DDIFY_HELPER_DIR/functions.sh"\n' + commands],
        stdin=slave,
        stdout=slave,
        stderr=slave,
        env=env,
    )
    seen = bytearray()
    cursor = 0
    deadline = time.monotonic() + 10
    try:
        while time.monotonic() < deadline:
            if not select.select([master], [], [], 0.1)[0]:
                if proc.poll() is not None:
                    break
                continue
            try:
                chunk = os.read(master, 8192)
            except OSError as exc:
                if exc.errno == errno.EIO:
                    break
                raise
            seen.extend(chunk)
            if prompts and prompts[0][0] in seen[cursor:]:
                prompt, reply = prompts.pop(0)
                cursor = seen.index(prompt, cursor) + len(prompt)
                assert not termios.tcgetattr(slave)[3] & termios.ECHO
                os.write(master, reply)
        assert not prompts, seen.decode(errors="replace")
        assert proc.wait(timeout=2) == status, seen.decode(errors="replace")
        assert termios.tcgetattr(slave)[3] & termios.ECHO
        return bytes(seen)
    finally:
        if proc.poll() is None:
            proc.kill()
            proc.wait()
        os.close(master)
        os.close(slave)


with tempfile.TemporaryDirectory(dir=os.environ["DDIFY_HELPER_DIR"]) as tmpdir:
    work = Path(tmpdir)
    secret = b"fixture-query-secret"
    output = run_terminal(
        work,
        """
        reset_config
        TARGET_OS=redhat
        trap 'ui_exit "$?"' 0
        ui_init
        curl() { printf '%s\\n' 'fixture-query-secret' >&2; return 22; }
        ui_image_settings
        ui_task 'Check target image URL' image-url preflight_target_image_on_host
        """,
        [(b"HTTPS image URL (hidden): ", b"https://example.test/image.qcow2?sig=" + secret + b"\n")],
        1,
    )
    assert b"[redacted]" in output
    assert b"preflight failed on host" in output
    assert secret not in output
    [log] = work.glob("ddify-ui.*/image-url.log")
    assert secret not in log.read_bytes()

    output = run_terminal(
        work,
        """
        reset_config
        trap 'ui_exit "$?"' 0
        ui_init
        append_ssh_key() { SSH_KEYS_ALL=fixture; }
        SSH_PORT=22
        ui_auth_settings
        """,
        [(b"Enter = password, input hidden): ", b"fixture-public-key-field\n")],
        0,
    )
    assert b"fixture-public-key-field" not in output
    assert b"Validated keys  1" in output or b"Validated keys" in output
