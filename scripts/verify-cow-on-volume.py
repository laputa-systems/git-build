from __future__ import annotations

import os
import platform
import shutil
import signal
import subprocess
import sys
import tempfile
from pathlib import Path


def run(*args: str | Path) -> None:
    subprocess.run(args, check=True)


def verify() -> None:
    system = platform.system()
    if system not in ("Darwin", "Linux"):
        raise ValueError("CoW qualification requires macOS or Linux")
    # XFS on a loop device left 31,046 kworkers on a shared Linux 7.3.9 host and exhausted its PIDs.
    if system == "Linux" and (
        not shutil.which("systemd-detect-virt")
        or subprocess.run(["systemd-detect-virt", "--vm", "--quiet"]).returncode != 0
    ):
        raise ValueError("refusing to mount XFS on a loop device outside a virtual machine: "
                         "it can exhaust the host's PIDs; run this in a disposable systemd VM")
    if system == "Linux" and sys.argv[1:] == ["--install-xfs"] and not shutil.which("mkfs.xfs"):
        run("sudo", "apt-get", "update")
        run("sudo", "apt-get", "install", "-y", "xfsprogs")

    volume = Path(tempfile.mkdtemp(prefix="git-cow-volume.")).resolve()
    mountpoint = volume / "mount"
    image = volume / "cow.img"
    try:
        mountpoint.mkdir()
        if system == "Darwin":
            run("hdiutil", "create", "-size", "1g", "-fs", "APFS", "-type", "SPARSE", image)
            run("hdiutil", "attach", "-nobrowse", "-owners", "on",
                "-mountpoint", mountpoint, volume / "cow.img.sparseimage")
        else:
            run("truncate", "-s", "1G", image)
            run("mkfs.xfs", "-m", "reflink=1", image)
            run("sudo", "mount", "-o", "loop", image, mountpoint)
            run("sudo", "chown", f"{os.getuid()}:{os.getgid()}", mountpoint)
            run("xfs_info", mountpoint)
        run("make", "verify-cow", f"COW_TEST_ROOT={mountpoint}")
    finally:
        if mountpoint.is_mount():
            if system == "Darwin":
                run("hdiutil", "detach", mountpoint)
            else:
                run("sudo", "umount", mountpoint)
        shutil.rmtree(volume)


def interrupted(signum: int, _frame: object) -> None:
    raise InterruptedError(signum)


if __name__ == "__main__":
    if sys.argv[1:] not in ([], ["--install-xfs"]):
        sys.exit("usage: python3 scripts/verify-cow-on-volume.py [--install-xfs]")
    for sig in (signal.SIGINT, signal.SIGTERM, signal.SIGHUP):
        signal.signal(sig, interrupted)
    try:
        verify()
    except InterruptedError as error:
        number = error.args[0]
        print("Native CoW verification interrupted", file=sys.stderr)
        signal.signal(number, signal.SIG_DFL)
        os.kill(os.getpid(), number)
    except (subprocess.CalledProcessError, OSError, ValueError) as error:
        print(f"Native CoW verification failed: {error}", file=sys.stderr)
        sys.exit(1)
