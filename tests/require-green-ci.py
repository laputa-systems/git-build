from __future__ import annotations

import runpy
import unittest
from pathlib import Path
from unittest.mock import patch

script = Path(__file__).resolve().parents[1] / ".github/workflows/scripts/require-green-ci.py"
require_checks = runpy.run_path(str(script))["require_checks"]


class RequiredChecksTest(unittest.TestCase):
    def test_runs_jobs_and_steps(self) -> None:
        checks = (
            ("ci.yml", "pinned inputs", "fetch and hash-verify the pinned sources"),
            ("lint.yml", "lint", "lint"),
        )
        scenarios = ("green", "missing-ci", "missing-lint", "lone-skipped-ci",
                     "skipped-run", "pending-run",
                     "failed-run", "wrong-sha", "wrong-branch", "wrong-event", "missing-job",
                     "duplicate-job", "pending-job", "failed-job", "skipped-job", "missing-step",
                     "duplicate-step", "pending-step", "failed-step", "skipped-step", "neutral-step")
        success = {"status": "completed", "conclusion": "success"}
        for scenario in scenarios:
            with self.subTest(scenario=scenario):
                fixtures = {}
                for index, (workflow, job, step) in enumerate(checks, 1):
                    run = dict(success, id=index, run_number=2, run_attempt=3, head_sha="commit",
                               head_branch="master", event="push")
                    prior = dict(run, id=100 + index, run_number=1, run_attempt=9,
                                 conclusion="failure")
                    task = dict(success, name=job, head_sha="commit", steps=[dict(success, name=step)])
                    runs = [prior, run]
                    jobs = [task]
                    if scenario in ("missing-lint", "lone-skipped-ci") and workflow == "lint.yml":
                        runs.clear()
                    if workflow == "ci.yml":
                        if scenario == "missing-ci":
                            runs.clear()
                        elif scenario == "wrong-sha":
                            run["head_sha"] = "other"
                        elif scenario == "wrong-branch":
                            run["head_branch"] = "topic"
                        elif scenario == "wrong-event":
                            run["event"] = "pull_request"
                        elif scenario == "failed-run":
                            prior["conclusion"] = "success"
                        elif scenario == "lone-skipped-ci":
                            run["conclusion"] = "skipped"
                        elif scenario == "missing-job":
                            jobs.clear()
                        elif scenario == "duplicate-job":
                            jobs.append(task)
                        elif scenario == "missing-step":
                            task["steps"].clear()
                        elif scenario == "duplicate-step":
                            task["steps"] *= 2
                        for label, record in (("run", run), ("job", task),
                                              ("step", task["steps"][0] if task["steps"] else {})):
                            if scenario == f"pending-{label}":
                                record.update(status="in_progress", conclusion=None)
                            elif scenario == f"failed-{label}":
                                record.update(conclusion="failure")
                            elif scenario == f"skipped-{label}":
                                record.update(conclusion="skipped")
                            elif scenario == f"neutral-{label}":
                                record.update(conclusion="neutral")
                    fixtures[f"actions/workflows/{workflow}/runs"] = runs
                    fixtures[f"actions/runs/{index}/attempts/3/jobs"] = jobs

                def api_items(path: str, _key: str, **query: str) -> list:
                    if "/workflows/" in path:
                        self.assertEqual(query, {"head_sha": "commit", "branch": "master", "event": "push"})
                    else:
                        self.assertEqual(query, {})
                    return fixtures[path]

                with patch.dict(require_checks.__globals__, api_items=api_items):
                    if scenario == "green":
                        require_checks("commit", "master")
                    else:
                        with self.assertRaises(ValueError):
                            require_checks("commit", "master")


if __name__ == "__main__":
    unittest.main()
