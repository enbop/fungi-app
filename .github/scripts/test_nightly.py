"""Offline regression tests. Run with python3 -m unittest discover -s .github/scripts."""

import copy
import io
import json
import os
from pathlib import Path
import plistlib
import struct
import tarfile
import tempfile
import unittest
from unittest.mock import patch

with patch.dict(os.environ, GITHUB_SHA="a" * 40, GITHUB_RUN_ID="123", RUNNER_TEMP="."):
    import nightly as n
    import release_assets as a


def asset(i, name):
    return dict(id=i, name=name, size=1, digest=a.digest(bytes([i])), state="uploaded")


class RequestTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.event = Path(tmp.name, "event")
        actor = dict(login=n.AUTHOR[0], id=n.AUTHOR[1])
        repo = dict(id=n.REPO_ID, full_name=n.REPO, default_branch="master")
        comment = dict(id=9, node_id="comment", body="/nightly", created_at="2026-01-01T01:00:00Z", user=actor,
                       updated_at="2026-01-01T01:00:00Z", issue_url=f"https://api.github.com/repos/{n.REPO}/issues/1")
        self.request = dict(action="created", issue=dict(number=1, pull_request=True, state="closed"),
                            sender=actor, repository=repo, comment=comment)
        self.enterContext(patch.dict(os.environ, GITHUB_EVENT_PATH=str(self.event), GITHUB_RUN_ATTEMPT="1",
                                     GITHUB_REPOSITORY=n.REPO, GITHUB_REF="refs/heads/master",
                                     GITHUB_EVENT_NAME="issue_comment", GITHUB_ACTOR=n.AUTHOR[0],
                                     GITHUB_ACTOR_ID=str(n.AUTHOR[1]), GITHUB_TRIGGERING_ACTOR=n.AUTHOR[0]))
        self.run = dict(id=n.RUN, head_sha=n.SHA, head_branch="master", repository=repo, head_repository=repo,
                        path=n.WORKFLOW, event="issue_comment", actor=actor, triggering_actor=actor, run_attempt=1)
        self.test_run = dict(self.run, path=".github/workflows/tests.yml", event="push",
                             status="completed", conclusion="success")
        self.current = comment.copy()
        self.graphql = self.enterContext(patch.object(n.subprocess, "check_output",
            return_value=json.dumps(dict(data=dict(node=dict(body="/nightly", lastEditedAt=None))))))
        self.pr = dict(merged=True, merge_commit_sha=n.SHA, base=dict(repo=repo, ref="master"),
                       merged_at="2026-01-01T00:00:00Z")
        self.branch = dict(name="master", commit=dict(sha=n.SHA))
        self.enterContext(patch.object(n, "api", side_effect={
            f"actions/runs/{n.RUN}": self.run, "issues/comments/9": self.current, "pulls/1": self.pr,
            f"actions/workflows/tests.yml/runs?branch=master&event=push&head_sha={n.SHA}&per_page=1":
                dict(workflow_runs=[self.test_run]), "branches/master": self.branch,
        }.__getitem__))

    def check(self):
        self.event.write_bytes(json.dumps(self.request, ensure_ascii=False).encode("utf-8"))
        return n.authorize()

    def test_utf8_event(self):
        self.request["issue"]["title"] = "更新桌面版 · デバイス 🚀"
        self.assertEqual(self.check(), 9)

    def test_only_original_request_for_green_master(self):
        self.assertEqual(self.check(), 9)
        for record, change in [
            (self.request, dict(sender=dict(login=n.AUTHOR[0], id=1))),
            (self.request["comment"], dict(body="/NIGHTLY")),
            (self.current, dict(updated_at="2026-01-01T02:00:00Z")),
            (self.current, dict(id=10)), (self.pr, dict(merged=False)),
            (self.pr, dict(merge_commit_sha="b" * 40)), (self.run, dict(run_attempt=2)),
            (self.test_run, dict(event="pull_request")), (self.test_run, dict(conclusion="failure")),
            (self.test_run, dict(status="in_progress")), (self.branch, dict(commit=dict(sha="b" * 40))),
            (os.environ, dict(GITHUB_RUN_ATTEMPT="2")), (os.environ, dict(GITHUB_TRIGGERING_ACTOR="other")),
        ]:
            with self.subTest(change=change), patch.dict(record, change), self.assertRaises(ValueError):
                self.check()


    def test_same_second_edit(self):
        self.graphql.return_value = json.dumps(dict(data=dict(node=dict(body="/nightly", lastEditedAt=self.current["created_at"]))))
        with self.assertRaises(ValueError):
            self.check()


class ArtifactTests(unittest.TestCase):
    def test_core_snapshot(self):
        names = [f"fungi-{t}.tar.gz" for t in (*a.TARGETS, "linux-aarch64")]
        names += [x + ".sha256" for x in names if "android" not in x] + [a.PROTO]
        body = f"Latest development build from commit {n.SHA} (Actions run 10, attempt 1)"
        release = dict(id=12, body=body, target_commitish=n.SHA, tag_name="nightly", draft=False,
                       prerelease=True, assets=[asset(i, x) for i, x in enumerate(names, 1)])
        with patch.object(n, "core_api", return_value=release):
            source = n.core_release()
            for change in [dict(target_commitish="b" * 40), dict(body=body + " pending"),
                           dict(prerelease=False), dict(assets=release["assets"][:-1])]:
                with patch.dict(release, change), self.assertRaises(ValueError):
                    n.core_release()
            plan = dict(core=dict(source, binaries={}, version="1"))
            with patch.dict(os.environ, PLAN=json.dumps(plan)), patch.object(n, "plan", return_value={}):
                n.context()
                release["assets"][0]["id"] += 100
                with self.assertRaises(ValueError):
                    n.context()

    def test_authenticated_metadata_only(self):
        with patch.dict(os.environ, GH_TOKEN="test-token"), patch.object(n.http.client, "HTTPSConnection") as https:
            conn = https.return_value
            response = conn.getresponse.return_value
            response.status = 200
            response.read.return_value = b'{"id": 42}'
            for path in ("releases/tags/nightly", "releases/assets/42", "actions/runs/1/attempts/2"):
                https.reset_mock()
                self.assertEqual(n.core_api(path), {"id": 42})
                https.assert_called_once_with("api.github.com", timeout=30)
                conn.request.assert_called_once_with("GET", "/repos/enbop/fungi/" + path, headers={
                    "User-Agent": "fungi-app", "Accept": "application/vnd.github+json",
                    "Authorization": "Bearer test-token",
                })
                conn.close.assert_called_once()

    def test_reject_invalid_request_before_connecting(self):
        with patch.dict(os.environ, GH_TOKEN="test-token"), patch.object(n.http.client, "HTTPSConnection") as https:
            for path in ("", "//example.org", "releases/tags/nightly?x", "releases/assets/1/../2",
                         "releases/assets/1%0a", "actions/runs/1/attempts/0", "actions/runs/1/attempts/2/logs"):
                with self.assertRaisesRegex(ValueError, "Unexpected Core API path"):
                    n.core_api(path)
            for token in ("", " ", "bad token", "bad\r\nX-Test: true", "bad\n"):
                os.environ["GH_TOKEN"] = token
                with self.assertRaisesRegex(ValueError, "Invalid GitHub token"):
                    n.core_api("releases/tags/nightly")
            https.assert_not_called()

    def test_no_redirect_or_anonymous_retry(self):
        with patch.dict(os.environ, GH_TOKEN="test-token"), patch.object(n.http.client, "HTTPSConnection") as https:
            conn = https.return_value
            response = conn.getresponse.return_value
            response.getheaders.return_value = [("Location", "https://example.org/private"),
                                                ("Retry-After", "private"), ("X-RateLimit-Remaining", "0")]
            for status in (302, 403, 429):
                https.reset_mock()
                response.status = status
                with self.assertRaisesRegex(ValueError, f"HTTP {status}") as error:
                    n.core_api("releases/tags/nightly")
                self.assertNotIn("private", str(error.exception))
                self.assertNotIn("test-token", str(error.exception))
                self.assertIn("X-RateLimit-Remaining", str(error.exception))
                conn.request.assert_called_once()
                response.read.assert_not_called()
                conn.close.assert_called_once()

    def test_public_asset_matches_id_url_and_digest(self):
        url = f"https://github.com/{n.CORE}/releases/download/nightly/{a.PROTO}"
        metadata = dict(asset(1, a.PROTO), browser_download_url=url)
        source = {"assets": {a.PROTO: {k: metadata[k] for k in ("id", "size", "digest")}}}
        with patch.object(n, "core_api", return_value=metadata) as api, \
                patch.dict(os.environ, GH_TOKEN="test-token", GITHUB_TOKEN="test-token"), \
                patch.object(n.subprocess, "check_output", return_value=b"\x01") as curl:
            self.assertEqual(n.download(source, a.PROTO), b"\x01")
            api.assert_called_once_with("releases/assets/1")
            self.assertEqual(curl.call_args.args[0], ["curl", "-q", "-fsSL", "--proto", "=https", "--", url])
            self.assertFalse({"GH_TOKEN", "GITHUB_TOKEN"} & curl.call_args.kwargs["env"].keys())
            curl.reset_mock()
            for change in (dict(id=2), dict(name="other"), dict(state="new"), dict(size=2),
                           dict(digest=a.digest(b"x")), dict(browser_download_url="https://example.org/other")):
                with patch.dict(metadata, change), self.assertRaisesRegex(ValueError, "metadata changed"):
                    n.download(source, a.PROTO)
            curl.assert_not_called()
            curl.return_value = b"x"
            with self.assertRaisesRegex(ValueError, "Core asset changed"):
                n.download(source, a.PROTO)

    def test_android_loaded_bytes_and_marker(self):
        data = bytearray(256)
        data[:7] = b"\x7fELF\x02\x01\x01"
        struct.pack_into("<HH", data, 16, 3, 183)
        struct.pack_into("<Q", data, 32, 64)
        struct.pack_into("<HH", data, 54, 56, 1)
        struct.pack_into("<II6Q", data, 64, 1, 5, 0, 0, 0, 200, 200, 4096)
        data[140:140] = b"\0fungi-build-v1:1:nightly:aaaaaaaaaaaa\0"
        source = dict(sha=n.SHA, version="1", channel="nightly")
        before = a.core_digest(a.ANDROID, data, source)
        data[40] = data[-1] = 1
        self.assertEqual(before, a.android_digest(data))
        data[128] ^= 1
        self.assertNotEqual(before, a.android_digest(data))
        for field in [dict(sha="b" * 40), dict(version="2"), dict(channel="stable")]:
            with self.assertRaises(ValueError):
                a.core_digest(a.ANDROID, data, dict(source, **field))
        with self.assertRaises(ValueError):
            a.executable("linux-x86_64", data)

    def test_desktop_runtime(self):
        elf = b"\x7fELF\x02\x01\x01" + bytes(9) + struct.pack("<HH", 3, 62) + bytes(44)
        pe = b"MZ" + bytes(58) + struct.pack("<I", 64) + b"PE\0\0\x64\x86" + bytes(18) + b"\x0b\x02"
        for target in a.TARGETS:
            if target == a.ANDROID:
                continue
            links = {}
            assets = "data/flutter_assets/"
            icu = "data/icudtl.dat"
            if target.startswith("macos-"):
                cpu = 0x0100000C if target.endswith("aarch64") else 0x01000007
                runner = struct.pack("<4I", 0xFEEDFACF, cpu, 0, 2) + bytes(16)
                library = struct.pack("<4I", 0xFEEDFACF, cpu, 0, 6) + bytes(16)
                root = "Fungi Dev.app/Contents/"
                engine = root + "Frameworks/FlutterMacOS.framework/Versions/A/FlutterMacOS"
                icu = root + "Frameworks/FlutterMacOS.framework/Versions/A/Resources/icudtl.dat"
                assets = root + "Frameworks/App.framework/Versions/A/Resources/flutter_assets/"
                info = dict(CFBundleIdentifier="rs.fungi.FungiApp.nightly", CFBundleExecutable="Fungi Dev",
                            CFBundleShortVersionString="1", CFBundleVersion="2")
                files = {root + "MacOS/Fungi Dev": runner, root + "Info.plist": plistlib.dumps(info),
                         root + "Frameworks/App.framework/Versions/A/App": library + n.SHA[:12].encode(),
                         engine: library}
                for name in ("App", "FlutterMacOS"):
                    prefix = root + f"Frameworks/{name}.framework/"
                    links[prefix + "Versions/Current"] = "A"
                    links[prefix + name] = "Versions/Current/" + name
                    links[prefix + "Resources"] = "Versions/Current/Resources"
                core = root + "Resources/fungi"
            else:
                windows = target.startswith("windows-")
                runner = pe if windows else elf
                engine = "flutter_windows.dll" if windows else "lib/libflutter_linux_gtk.so"
                files = {"fungi_app_nightly.exe" if windows else "fungi_app_nightly": runner,
                         "data/app.so" if windows else "lib/libapp.so": elf + n.SHA[:12].encode(),
                         engine: runner}
                core = "fungi.exe" if windows else "fungi"
            manifest = assets + "AssetManifest.bin"
            files[manifest] = files[icu] = b"data"
            files[core] = runner + b"\0fungi-build-v1:1:nightly:aaaaaaaaaaaa\0"
            source = dict(version="1", channel="nightly", sha=n.SHA, binaries={target: a.digest(files[core])})
            plan = dict(sha=n.SHA, version="1+2", channel="nightly", core=source)
            with tempfile.TemporaryDirectory() as tmp:
                archive = Path(tmp, a.filename(target))
                for missing in (None, engine, icu, manifest, *links):
                    with self.subTest(target=target, missing=missing), tarfile.open(archive, "w:gz") as tar:
                        for key, value in {**files, **links}.items():
                            if key == missing:
                                continue
                            item = tarfile.TarInfo(key)
                            if key in links:
                                item.type, item.linkname = tarfile.SYMTYPE, value
                                tar.addfile(item)
                            else:
                                item.mode, item.size = 0o755, len(value)
                                tar.addfile(item, io.BytesIO(value))
                    with self.subTest(target=target, missing=missing):
                        if missing:
                            with self.assertRaisesRegex(ValueError, "Missing bundle"):
                                a.verify_bundle(target, archive, plan)
                        else:
                            a.verify_bundle(target, archive, plan)

    def test_apk_tools_have_no_github_token(self):
        outputs = [f"Signer #1 certificate SHA-256 digest: {a.SIGNER}", "wrong package"]
        with patch.dict(os.environ, ANDROID_HOME="sdk", GH_TOKEN="test", GITHUB_TOKEN="test"), \
                patch.object(a.subprocess, "check_output", side_effect=outputs) as inspect:
            with self.assertRaisesRegex(ValueError, "Wrong APK"):
                a.android("app.apk", "nightly", "1+2")
            for call in inspect.call_args_list:
                self.assertFalse({"GH_TOKEN", "GITHUB_TOKEN"} & call.kwargs["env"].keys())

    def test_artifact_origin_and_exact_set(self):
        run = dict(id=n.RUN, head_sha=n.SHA, head_branch="master", repository_id=n.REPO_ID,
                   head_repository_id=n.REPO_ID)
        rows = [dict(asset(i, "nightly-" + t), workflow_run=run, expired=False, size_in_bytes=1)
                for i, t in enumerate(a.TARGETS, 1)]
        with patch.object(n, "api", return_value=dict(artifacts=rows, total_count=5)):
            self.assertEqual(n.select(), "1,2,3,4,5")
            for change in [dict(id=1), dict(head_sha="b" * 40), dict(repository_id=1)]:
                with patch.dict(run, change), self.assertRaises(ValueError):
                    n.select()
            rows.pop()
            with self.assertRaises(ValueError):
                n.select()

    def test_mixed_or_missing_stage(self):
        data = dict(run_id=n.RUN, attempt=1, sha=n.SHA, comment=9, version="1+2", core=dict(release_id=7))
        with tempfile.TemporaryDirectory() as tmp, patch.object(n, "TEMP", Path(tmp)), patch.object(n, "verify_bundle"):
            for target in a.TARGETS:
                folder = n.TEMP / "downloads" / ("nightly-" + target)
                folder.mkdir(parents=True)
                path = folder / a.filename(target)
                path.write_bytes(b"file")
                record = folder / "manifest.json"
                expected = n.manifest(data, target, path)
                record.write_text(json.dumps(expected))
            self.assertEqual(len(n.verify(data)), 5)
            for field in ("comment", "run_id", "attempt", "version", "core", "sha", "target"):
                record.write_text(json.dumps(dict(expected, **{field: None})))
                with self.assertRaises(ValueError):
                    n.verify(data)
            record.write_text(json.dumps(expected))
            path.write_bytes(b"replacement")
            with self.assertRaises(ValueError):
                n.verify(data)
            path.unlink()
            with self.assertRaises(ValueError):
                n.verify(data)


class PublishTests(unittest.TestCase):
    def setUp(self):
        self.old = [asset(i, a.filename(t)) for i, t in enumerate(a.TARGETS, 1)]
        self.new = [asset(i, a.filename(t)) for i, t in enumerate(a.TARGETS, 11)]
        self.state = dict(id=10, body="previous", tag_name="nightly", draft=False, prerelease=True,
                          immutable=False, assets=self.old)
        self.files = {x["name"]: dict(size=x["size"], digest=x["digest"], path=x["name"]) for x in self.new}
        self.enterContext(patch.object(n, "context", return_value=dict(comment=9, core=dict(sha=n.SHA))))
        self.enterContext(patch.object(n, "api", side_effect=self.api))
        self.upload = self.enterContext(patch.object(n.subprocess, "run", side_effect=self.replace))

    def api(self, path, *args):
        if path == "releases/tags/nightly":
            return copy.deepcopy(self.state)
        self.assertEqual((path, *args[:2]), ("releases/10", "--method", "PATCH"))
        for arg in args[3::2]:
            key, value = arg.split("=", 1)
            self.state[key] = value

    def replace(self, command, check):
        self.assertTrue(check)
        self.assertEqual(command, ["gh", "release", "upload", "nightly", "--repo", n.REPO, "--clobber",
                                   *self.files])
        self.assertIn(n.PENDING, self.state["body"])
        self.assertIn("Do not download", self.state["body"].split("<!--")[0])
        self.state["assets"] = self.new

    def test_replace_once(self):
        n.publish(self.files)
        self.assertNotIn(n.PENDING, self.state["body"])
        with self.assertRaises(ValueError):
            n.publish(self.files)
        self.upload.assert_called_once()

    def test_partial_upload_stays_guarded(self):
        self.new[-1] = self.old[-1]
        with self.assertRaises(ValueError):
            n.publish(self.files)
        self.assertIn(n.PENDING, self.state["body"])
        with self.assertRaises(ValueError):
            n.publish(self.files)
        self.upload.assert_called_once()

    def test_reused_id_even_with_correct_bytes(self):
        self.new[-1]["id"] = self.old[-1]["id"]
        with self.assertRaises(ValueError):
            n.publish(self.files)
        self.assertIn(n.PENDING, self.state["body"])

    def test_incomplete_previous_release(self):
        self.old.pop()
        with self.assertRaises(ValueError):
            n.publish(self.files)
        self.upload.assert_not_called()
