from __future__ import annotations

import os
import pty
import subprocess
import sys
from pathlib import Path


def terminal_output(*command: str) -> list[str]:
    master, terminal = pty.openpty()
    try:
        result = subprocess.run(command, stdout=terminal, stderr=subprocess.PIPE,
                                check=True, timeout=15)
        assert not result.stderr, result.stderr
        os.set_blocking(master, False)
        output = bytearray()
        while True:
            try:
                chunk = os.read(master, 4096)
            except BlockingIOError:
                break
            if not chunk:
                break
            output.extend(chunk)
        return output.decode().splitlines()
    finally:
        os.close(terminal)
        os.close(master)


git, version, footer_path = sys.argv[1:]
version_line = f"git version {version}"
footer = Path(footer_path).read_text().splitlines()
for flag in ("-v", "--version"):
    assert terminal_output(git, flag) == [version_line, "", *footer], flag
    result = subprocess.run((git, flag), capture_output=True, text=True, check=True, timeout=15)
    assert result.stdout == f"{version_line}\n" and not result.stderr, result
assert terminal_output(git, "version") == [version_line]
assert terminal_output(git, "--version", "--build-options") == terminal_output(
    git, "version", "--build-options")
