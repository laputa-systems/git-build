from __future__ import annotations

import subprocess
import sys
from pathlib import Path


git_arg, fixture = sys.argv[1:]
git = Path(git_arg).absolute()
root = Path(fixture).resolve()
root.mkdir()
repo = root / "repo.git"
client = root / "client.git"
env = {
    "PATH": str(git.parent),
    "HOME": str(root),
    "XDG_CONFIG_HOME": str(root / ".config"),
    "GIT_CONFIG_NOSYSTEM": "1",
    "GIT_AUTHOR_NAME": "Smart HTTP Test",
    "GIT_AUTHOR_EMAIL": "http-test@example.com",
    "GIT_COMMITTER_NAME": "Smart HTTP Test",
    "GIT_COMMITTER_EMAIL": "http-test@example.com",
}


def run_git(*args: str | bytes | Path, input: bytes = b"", **environment: str) -> bytes:
    return subprocess.run(
        [git, *args], cwd=root, env={**env, **environment},
        input=input, stdout=subprocess.PIPE, check=True, timeout=15,
    ).stdout


def cgi(
    method: str, path: str, query: str, content_type: bytes,
    request: bytes = b"", **environment: str,
) -> bytes:
    response = run_git(
        "http-backend", input=request,
        GIT_PROJECT_ROOT=str(root), GIT_HTTP_EXPORT_ALL="1",
        REQUEST_METHOD=method, PATH_INFO=f"/repo.git/{path}", QUERY_STRING=query,
        **environment,
    )
    headers, separator, body = response.partition(b"\r\n\r\n")
    assert separator and b"Content-Type: " + content_type in headers.splitlines(), (method, headers)
    return body


run_git("init", "--bare", "--template=", "--initial-branch=main", repo)
tree = run_git("--git-dir", repo, "mktree").strip()
commit = run_git("--git-dir", repo, "commit-tree", tree, "-m", "Smart HTTP fixture").strip()
run_git("--git-dir", repo, "update-ref", "refs/heads/main", commit)

advertisement = cgi(
    "GET", "info/refs", "service=git-upload-pack",
    b"application/x-git-upload-pack-advertisement",
)
assert commit + b" refs/heads/main\n" in advertisement, advertisement

want = b"want " + commit + b"\n"
request = f"{len(want) + 4:04x}".encode() + want + b"00000009done\n"
result = cgi(
    "POST", "git-upload-pack", "", b"application/x-git-upload-pack-result",
    request, CONTENT_TYPE="application/x-git-upload-pack-request",
    CONTENT_LENGTH=str(len(request)),
)
nak = b"0008NAK\n"
assert result.startswith(nak + b"PACK"), result[:64]
run_git("init", "--bare", "--template=", "--initial-branch=main", client)
run_git("--git-dir", client, "index-pack", "--strict", "--stdin", input=result[len(nak):])
run_git("--git-dir", client, "cat-file", "-e", commit + b"^{commit}")
print("smart HTTP CGI advertised refs/heads/main and returned the requested commit")
