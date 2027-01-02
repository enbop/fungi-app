"""Offline checks for the read-only stable build workflow."""

import copy
import json
import os
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

import test_release
import prepare_release as prep
import release_assets as assets

app = prep.app


class PreparationTests(test_release.RequestTests):
    channel = "stable"
    command = "/prepare-release"

    def setUp(self):
        super().setUp()
        self.run["path"] = prep.WORKFLOW
        self.branch["protected"] = True
        self.head = dict(sha="b" * 40, ref="feature", repo=dict(id=99))
        self.pr.update(number=1, head=self.head, created_at="2025-12-01T00:00:00Z")
        self.test_run.update(workflow_id=5, id=10, created_at=self.pr["merged_at"])
        self.fork = dict(self.test_run, id=11, head_repository=self.head["repo"], head_branch="feature",
                         head_sha=self.head["sha"], event="pull_request", pull_requests=[],
                         created_at=self.pr["created_at"], updated_at=self.pr["created_at"])
        self.push_page = dict(workflow_runs=[self.test_run], total_count=1)
        self.pr_page = dict(workflow_runs=[self.fork], total_count=1)
        self.links = [copy.deepcopy(self.pr)]
        self.pages = {
            "actions/workflows/tests.yml": dict(path=prep.TESTS, id=5, state="active"),
            f"actions/workflows/tests.yml/runs?event=pull_request&head_sha={self.head['sha']}&per_page=100":
                self.pr_page,
            f"actions/workflows/tests.yml/runs?branch=master&event=push&head_sha={app.SHA}&per_page=1":
                self.push_page,
            f"commits/{self.head['sha']}/pulls?per_page=100": self.links,
        }
        for run in (self.fork, self.test_run):
            jobs = [dict(name=name, status="completed", conclusion="success", run_id=run["id"],
                         run_attempt=1, head_sha=run["head_sha"]) for name in prep.JOBS]
            self.pages[f"actions/runs/{run['id']}/jobs?per_page=100"] = dict(total_count=len(jobs), jobs=jobs)
        original = app.api.side_effect
        app.api.side_effect = lambda path: self.pages[path] if path in self.pages else original(path)
        self.available = self.enterContext(patch.object(app, "available"))
        self.enterContext(patch.object(app, "release_plan", return_value=dict(version="1.0.0+9", channel="stable")))
        self.graphql.side_effect = lambda args, **kwargs: "f" * 40 if args[0] == "git" else self.graphql.return_value

    def check(self):
        self.event.write_text(json.dumps(self.request))
        return app.check_request(self.command, self.actor, prep.WORKFLOW)[0]

    def test_preparation_is_not_a_release_request(self):
        self.assertEqual(self.check(), 9)
        plan = prep.plan()
        self.available.assert_called_once_with("1.0.0+9")
        self.assertEqual(plan["ci"]["pull_request"]["run_id"], 11)
        self.assertEqual(plan["ci"]["push"]["run_id"], 10)
        self.assertEqual(plan["workflow_blob"], "f" * 40)
        for channel in app.REQUESTS:
            with patch.object(app, "CHANNEL", channel), self.assertRaises(ValueError):
                app.authorize()
        with patch.dict(self.run, path=app.WORKFLOW), self.assertRaises(ValueError):
            prep.plan()
        with patch.dict(self.branch, protected=False), self.assertRaises(ValueError):
            prep.plan()
        with patch.object(app, "plan", return_value=app.release_plan.return_value), \
                patch.dict(os.environ, PLAN=json.dumps(dict(plan, core={}))), self.assertRaises(ValueError):
            app.context()

    def test_first_attempt_and_exact_fork_association(self):
        self.check()
        prep.plan()
        with patch.dict(self.fork, pull_requests=self.links):
            prep.plan()
        for record, change in [
            (self.fork, dict(head_repository=dict(id=app.REPO_ID))),
            (self.fork, dict(head_branch="other")), (self.fork, dict(event="push")),
            (self.fork, dict(head_sha=app.SHA)), (self.fork, dict(run_attempt=2)),
            (self.fork, dict(updated_at="2026-01-02T00:00:00Z")),
            (self.links[0], dict(number=2)), (self.links[0]["head"], dict(ref="other")),
            (self.fork, dict(pull_requests=self.links * 2)),
            (self.pr_page, dict(total_count=2)), (self.push_page, dict(total_count=2)),
            (self.test_run, dict(run_attempt=2)), (self.test_run, dict(workflow_id=6)),
            (self.test_run, dict(created_at=self.pr["created_at"])),
        ]:
            with self.subTest(change=change), patch.dict(record, change), self.assertRaises(ValueError):
                prep.plan()
        for run in (10, 11):
            page = self.pages[f"actions/runs/{run}/jobs?per_page=100"]
            for record, change in [(page, dict(total_count=5)), (page["jobs"][0], dict(conclusion="skipped")),
                                   (page["jobs"][1], dict(run_attempt=2)), (page["jobs"][2], dict(run_id=42))]:
                with self.subTest(run=run, change=change), patch.dict(record, change), self.assertRaises(ValueError):
                    prep.plan()


class ReportTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.enterContext(patch.object(app, "TEMP", self.root))
        self.enterContext(patch.object(app, "CHANNEL", "stable"))
        self.summary = self.root / "summary"
        self.enterContext(patch.dict(os.environ, PREPARE_ENABLED="true", GITHUB_RUN_ATTEMPT="1",
                                     GITHUB_WORKFLOW_REF=f"{app.REPO}/{prep.WORKFLOW}@refs/heads/master",
                                     GITHUB_WORKFLOW_SHA=app.SHA, GITHUB_STEP_SUMMARY=str(self.summary)))
        self.plan = dict(sha=app.SHA, purpose="build-check", run_id=app.RUN, version="1.0.0+9")
        self.core = dict(sha="c" * 40)
        self.data = dict(self.plan, core=dict(self.core, version="1.0.0", binaries={}))
        self.enterContext(patch.object(prep, "plan", return_value=self.plan))
        self.enterContext(patch.object(app, "core_release", return_value=self.core))

    def test_only_enabled_first_attempt_on_master(self):
        with patch.object(prep.subprocess, "check_output", return_value=app.SHA), \
                patch.dict(os.environ, PREPARATION=json.dumps(self.data), PLATFORM=prep.ANDROID), \
                patch.object(app, "prepare") as install:
            prep.main("install")
            install.assert_called_once_with(prep.ANDROID, self.data)
            for key, value in [("PREPARE_ENABLED", ""), ("PREPARE_ENABLED", "TRUE"), ("GITHUB_RUN_ATTEMPT", "2"),
                               ("GITHUB_WORKFLOW_REF", app.WORKFLOW), ("GITHUB_WORKFLOW_SHA", "d" * 40)]:
                with self.subTest(key=key), patch.dict(os.environ, {key: value}), self.assertRaises(ValueError):
                    prep.main("install")
            with self.assertRaises(ValueError):
                prep.main("publish")
            install.assert_called_once()

    def test_only_reports_match_the_current_snapshot(self):
        for target in prep.TARGETS:
            folder = self.root / "reports" / ("check-" + target)
            folder.mkdir(parents=True)
            report = folder / "report.json"
            data = dict(self.data, target=target, digest=prep.digest(b"snapshot"), size=8)
            report.write_text(json.dumps(data))
        prep.summarize(self.data)
        self.assertIn(prep.ANDROID, self.summary.read_text())
        for change in [dict(size=0), dict(digest="bad"), dict(run_id=0), dict(target="other")]:
            report.write_text(json.dumps(dict(data, **change)))
            with self.subTest(change=change), self.assertRaises(ValueError):
                prep.summarize(self.data)
        report.write_text(json.dumps(data))
        with patch.dict(self.core, sha="d" * 40), self.assertRaises(ValueError):
            prep.summarize(self.data)
        with patch.dict(self.plan, sha="e" * 40), self.assertRaises(ValueError):
            prep.summarize(self.data)
        (folder / "package.apk").touch()
        with self.assertRaises(ValueError):
            prep.summarize(self.data)

    def test_inspection_emits_metadata_only_after_verification(self):
        report = self.root / "report.json"
        with patch.object(Path, "read_bytes", return_value=b"test package"), \
                patch.object(Path, "stat") as stat, patch.object(prep, "verify_bundle") as desktop, \
                patch.object(prep, "android_payload", return_value=(b"core", b"app")) as android, \
                patch.object(prep, "verify_payload") as verify:
            stat.return_value.st_size = 12
            for target in prep.TARGETS:
                prep.inspect(target, self.data)
                record = json.loads(report.read_text())
                self.assertEqual(record, dict(self.data, size=12, target=target, digest=prep.digest(b"test package")))
            self.assertEqual(desktop.call_count, 4)
            android.assert_called_once_with(Path("build/app/outputs/flutter-apk/app-stable-release.apk"),
                                            "stable", self.data["version"])
            verify.assert_called_once_with(prep.ANDROID, b"core", b"app", self.data)
        self.assertEqual(list(self.root.iterdir()), [report])
        report.unlink()
        with patch.object(prep, "android_payload", side_effect=ValueError), self.assertRaises(ValueError):
            prep.inspect(prep.ANDROID, self.data)
        self.assertFalse(report.exists())

    def test_android_release_still_requires_the_pinned_certificate(self):
        with patch.dict(os.environ, ANDROID_HOME="sdk"), \
                patch.object(app.subprocess, "check_output", return_value=""), \
                patch.object(assets, "android_payload") as payload, self.assertRaises(ValueError):
            assets.android("unsigned.apk", "stable", "1.0.0+9")
        payload.assert_not_called()
