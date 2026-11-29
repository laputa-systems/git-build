from __future__ import annotations

import json
import os
import sys
from collections.abc import Iterator
from urllib.error import URLError
from urllib.parse import urlencode
from urllib.request import Request, urlopen


def api_items(path: str, key: str, **query: str) -> Iterator[dict]:
    base = os.environ.get("GITHUB_API_URL", "https://api.github.com")
    headers = {
        "Accept": "application/vnd.github+json",
        "Authorization": f"Bearer {os.environ['GH_TOKEN']}",
    }
    for page in range(1, 11):
        params = urlencode(query | {"per_page": "100", "page": str(page)})
        request = Request(f"{base}/repos/{os.environ['GITHUB_REPOSITORY']}/{path}?{params}",
                          headers=headers)
        with urlopen(request, timeout=30) as response:
            items = json.load(response)[key]
        yield from items
        if len(items) < 100:
            return
    raise ValueError(f"GitHub API paging limit reached for {path}")


def succeeded(record: dict) -> bool:
    return record["status"] == "completed" and record["conclusion"] == "success"


def require_checks(sha: str, branch: str) -> None:
    for workflow, job, step in (
        ("ci.yml", "pinned inputs", "fetch and hash-verify the pinned sources"),
        ("lint.yml", "lint", "lint"),
    ):
        runs = api_items(f"actions/workflows/{workflow}/runs", "workflow_runs",
                         head_sha=sha, branch=branch, event="push")
        matching = (run for run in runs if run["head_sha"] == sha and
                    run["head_branch"] == branch and run["event"] == "push")
        latest = max(matching, key=lambda run: (run["run_number"], run["run_attempt"]),
                     default=None)
        if latest is None or not succeeded(latest):
            raise ValueError(f"{workflow}: latest push run is missing or unsuccessful for {sha}")

        attempt = f"{latest['id']}/attempts/{latest['run_attempt']}"
        jobs = [item for item in api_items(f"actions/runs/{attempt}/jobs", "jobs")
                if item["name"] == job]
        steps = [item for item in jobs[0]["steps"] if item["name"] == step] if len(jobs) == 1 else []
        if (len(jobs) != 1 or jobs[0]["head_sha"] != sha or not succeeded(jobs[0])
                or len(steps) != 1 or not succeeded(steps[0])):
            raise ValueError(f"{workflow}: run {attempt} did not successfully execute {job} / {step}")


def main() -> int:
    try:
        sha = os.environ["SHA"]
        require_checks(sha, os.environ["DEFAULT_BRANCH"])
    except (KeyError, ValueError, URLError, TimeoutError) as error:
        print(f"release CI: {error}", file=sys.stderr)
        return 1
    print(f"Required CI checks passed for {sha}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
