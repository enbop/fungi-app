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

with patch.dict(os.environ, GITHUB_SHA="a" * 40, GITHUB_RUN_ID="123", RUNNER_TEMP=".", DIST_CHANNEL="nightly"):
    import release as n
    import release_assets as a


def asset(i, name):
    return dict(id=i, name=name, size=1, digest=a.digest(bytes([i])), state="uploaded")


class RequestTests(unittest.TestCase):
    channel = "nightly"
    actor = ("enbop-dev", 274148099)
    command = "/nightly"

    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.event = Path(tmp.name, "event")
        self.enterContext(patch.object(n, "CHANNEL", self.channel))
        author = self.actor
        actor = dict(login=author[0], id=author[1])
        repo = dict(id=n.REPO_ID, full_name=n.REPO, default_branch="master")
        comment = dict(id=9, node_id="comment", body=self.command, created_at="2026-01-01T01:00:00Z", user=actor,
                       updated_at="2026-01-01T01:00:00Z", issue_url=f"https://api.github.com/repos/{n.REPO}/issues/1")
        self.request = dict(action="created", issue=dict(number=1, pull_request=True, state="closed"),
                            sender=actor, repository=repo, comment=comment)
        self.enterContext(patch.dict(os.environ, GITHUB_EVENT_PATH=str(self.event), GITHUB_RUN_ATTEMPT="1",
                                     GITHUB_REPOSITORY=n.REPO, GITHUB_REF="refs/heads/master",
                                     GITHUB_EVENT_NAME="issue_comment", GITHUB_ACTOR=author[0],
                                     GITHUB_ACTOR_ID=str(author[1]), GITHUB_TRIGGERING_ACTOR=author[0]))
        self.run = dict(id=n.RUN, head_sha=n.SHA, head_branch="master", repository=repo, head_repository=repo,
                        path=n.WORKFLOW, event="issue_comment", actor=actor, triggering_actor=actor, run_attempt=1)
        self.test_run = dict(self.run, path=".github/workflows/tests.yml", event="push",
                             status="completed", conclusion="success")
        self.current = comment.copy()
        self.graphql = self.enterContext(patch.object(n.subprocess, "check_output",
            return_value=json.dumps(dict(data=dict(node=dict(body=self.command, lastEditedAt=None))))))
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
            (self.request, dict(sender=dict(login="enbop-dev", id=1))),
            (self.request["comment"], dict(body=self.command.upper())),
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
        self.graphql.return_value = json.dumps(dict(data=dict(node=dict(body=self.command, lastEditedAt=self.current["created_at"]))))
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
        n.publish_nightly(self.files)
        self.assertNotIn(n.PENDING, self.state["body"])
        with self.assertRaises(ValueError):
            n.publish_nightly(self.files)
        self.upload.assert_called_once()

    def test_partial_upload_stays_guarded(self):
        self.new[-1] = self.old[-1]
        with self.assertRaises(ValueError):
            n.publish_nightly(self.files)
        self.assertIn(n.PENDING, self.state["body"])
        with self.assertRaises(ValueError):
            n.publish_nightly(self.files)
        self.upload.assert_called_once()

    def test_reused_id_even_with_correct_bytes(self):
        self.new[-1]["id"] = self.old[-1]["id"]
        with self.assertRaises(ValueError):
            n.publish_nightly(self.files)
        self.assertIn(n.PENDING, self.state["body"])

    def test_incomplete_previous_release(self):
        self.old.pop()
        with self.assertRaises(ValueError):
            n.publish_nightly(self.files)
        self.upload.assert_not_called()


class StableRequestTests(RequestTests):
    channel = "stable"
    actor = ("Heap-Hop", 62206297)
    command = "/release"

    def setUp(self):
        super().setUp()
        self.branch["protected"] = True

    def test_master_protection_required_at_authorization_and_publication(self):
        self.assertEqual(self.check(), 9)
        del self.branch["protected"]
        with patch.object(n, "available"), patch.object(n, "write") as write, patch.dict(os.environ, PLAN="{}"):
            for state in ({}, {"protected": False}, {"protected": 1}):
                with self.subTest(state=state), patch.dict(self.branch, state):
                    with self.assertRaisesRegex(ValueError, "branch protection"):
                        self.check()
                    with self.assertRaisesRegex(ValueError, "branch protection"):
                        n.publish_stable(dict(version="1.2.3+9"), {})
            write.assert_not_called()

    def test_exact_owner_command(self):
        self.assertEqual(self.check(), 9)
        for body in ("/nightly", "/Release", "/release ", "/release\n", "/release v1.0.0"):
            with self.subTest(body=body), patch.dict(self.request["comment"], body=body), self.assertRaises(ValueError):
                self.check()
        for record, change in [
            (self.request, dict(action="edited")), (self.current, dict(body="/nightly")),
            (self.current, dict(user=dict(login="Heap-Hop", id=1))),
            (self.run, dict(triggering_actor=dict(login="enbop-dev", id=274148099))),
            (self.run, dict(head_repository=dict(id=1))),
            (self.test_run, dict(head_repository=dict(id=1))),
            (os.environ, dict(GITHUB_ACTOR_ID="274148099")),
        ]:
            with self.subTest(change=change), patch.dict(record, change), self.assertRaises(ValueError):
                self.check()
        with patch.object(n, "CHANNEL", "nightly"), self.assertRaises(ValueError):
            self.check()


class StableCoreTests(unittest.TestCase):
    def test_stable_metadata_paths(self):
        with patch.object(n, "CHANNEL", "stable"), patch.dict(os.environ, GH_TOKEN="test-token"), \
                patch.object(n.http.client, "HTTPSConnection") as https:
            conn = https.return_value
            conn.getresponse.return_value.status = 200
            conn.getresponse.return_value.read.return_value = b"{}"
            for path in ("", "releases/tags/v1.2.3", "git/ref/tags/v1.2.3", "git/tags/" + n.SHA, "releases/assets/42"):
                n.core_api(path)
                self.assertEqual(conn.request.call_args.args, ("GET", "/repos/enbop/fungi" + ("/" + path if path else "")))
            https.reset_mock()
            for path in ("/", "releases/tags/nightly", "actions/runs/1/attempts/1", "git/ref/tags/v1.2.3/..",
                         "git/ref/tags/v1.2.3?x", "git/tags/main", "releases/tags/v1.2.3-rc1"):
                with self.assertRaisesRegex(ValueError, "Unexpected Core API path"):
                    n.core_api(path)
            https.assert_not_called()

    def test_stable_download_requires_pinned_tag(self):
        url = f"https://github.com/{n.CORE}/releases/download/v1.2.3/{a.PROTO}"
        metadata = dict(asset(1, a.PROTO), browser_download_url=url)
        source = dict(tag="v1.2.3", assets={a.PROTO: metadata.copy()})
        with patch.object(n, "CHANNEL", "stable"), patch.object(n, "core_api", return_value=metadata), \
                patch.object(n, "fetch", return_value=b"\x01") as fetch:
            self.assertEqual(n.download(source, a.PROTO), b"\x01")
            fetch.assert_called_once_with(url)
            fetch.reset_mock()
            for other in ("nightly", "v1.2.4"):
                metadata["browser_download_url"] = url.replace("v1.2.3", other)
                with self.assertRaisesRegex(ValueError, "metadata changed"):
                    n.download(source, a.PROTO)
            fetch.assert_not_called()

    def test_legacy_release_is_exact(self):
        locked = a.LEGACY_CORE
        release = dict(id=locked["release_id"], tag_name=locked["tag"], published_at="published",
                       prerelease=False, draft=False, assets=[
                           dict(item, name=name, state="uploaded") for name, item in locked["assets"].items()])
        ref = dict(ref="refs/tags/" + locked["tag"], object=dict(type="commit", sha=locked["sha"]))
        responses = {"": dict(id=n.CORE_ID), "releases/tags/" + locked["tag"]: release,
                     "git/ref/tags/" + locked["tag"]: ref}
        with patch.object(n, "CHANNEL", "stable"), patch.object(n, "core_api", side_effect=responses.__getitem__), \
                patch.object(Path, "read_text", return_value=locked["tag"] + "\n"):
            self.assertEqual(n.core_release(), locked)
            for record, change in [
                (release, dict(id=1)), (release, dict(draft=True)), (ref["object"], dict(sha=n.SHA)),
                (release["assets"][0], dict(id=1)), (release["assets"][-1], dict(digest=a.digest(b"other"))),
            ]:
                with self.subTest(change=change), patch.dict(record, change), self.assertRaises(ValueError):
                    n.core_release()

    def test_no_marker_fallback(self):
        binary = bytearray(128)
        binary[:7] = b"\x7fELF\x02\x01\x01"
        struct.pack_into("<HH", binary, 16, 3, 62)
        source = dict(a.LEGACY_CORE, version="0.8.1")
        for version in ("0.8.1", "1.0.0"):
            with self.assertRaises(ValueError):
                a.core_digest("linux-x86_64", binary, dict(source, version=version))
        binary += b"\0fungi-build-v1:1.0.0:stable:aaaaaaaaaaaa\0"
        source.update(version="1.0.0", sha=n.SHA, tag="v1.0.0")
        self.assertEqual(n.digest(binary), a.core_digest("linux-x86_64", binary, source))


class StablePublishTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.files = {}
        for target in a.TARGETS:
            name = a.filename(target)
            path = Path(tmp.name, name)
            data = name.encode()
            path.write_bytes(data)
            self.files[name] = dict(path=str(path), digest=a.digest(data), size=len(data))
        self.notes = "### Changed\n\n- [更新](https://example.org)  \n  **Details**\n"
        self.changelog = ("## [1.2.3+90] - 2026-02-01\n\nLater\n\n"
                          "## [1.2.3+9] - 2026-01-01\n\n" + self.notes + "\n## [1.2.3+8]\n\nEarlier\n")
        self.enterContext(patch.object(Path, "read_text", return_value=self.changelog))
        self.data = dict(version="1.2.3+9", notes_digest=a.digest(self.notes.encode()))
        self.refs = []
        self.first = []
        self.second = []
        self.ref = dict(ref="refs/tags/v1.2.3+9", object=dict(type="commit", sha=n.SHA))
        self.draft = dict(id=12, tag_name="v1.2.3+9", assets=[], draft=True, prerelease=False)
        self.enterContext(patch.object(n, "api", side_effect={
            "git/matching-refs/tags/v": self.refs, "releases?per_page=100&page=1": self.first,
            "releases?per_page=100&page=2": self.second, "git/ref/tags/v1.2.3%2B9": self.ref,
            "releases/12": self.draft, "releases/latest": self.draft,
        }.__getitem__))
        self.context = self.enterContext(patch.object(n, "context", return_value=self.data))
        self.writer = self.enterContext(patch.object(n, "write", side_effect=self.write))

    def write(self, path, body, method="POST"):
        if path == "git/refs":
            self.assertEqual(body, dict(ref=self.ref["ref"], sha=n.SHA))
            self.refs.append(self.ref)
        elif path == "releases":
            self.assertEqual(body, dict(tag_name="v1.2.3+9", target_commitish=n.SHA, name="v1.2.3+9",
                                        draft=True, body=self.notes))
            self.draft["body"] = body["body"]
            self.first.append(self.draft)
            return self.draft.copy()
        elif path.startswith("releases/12/assets?name="):
            self.draft["assets"].append(dict(name=path.split("=")[1], size=len(body), state="uploaded",
                                             id=20 + len(self.draft["assets"]), digest=a.digest(body)))
        else:
            self.assertEqual((method, path), ("PATCH", "releases/12"))
            self.assertEqual(len(self.draft["assets"]), 5)
            self.draft.update(body)
            return self.draft.copy()

    def test_plan_pins_only_stable_notes(self):
        with patch.object(n, "authorize", return_value=9), patch.object(Path, "read_text", side_effect=[
                "version: 1.2.3+9", "v1.2.3\n", self.changelog, "version: 1.2.3+9"]):
            with patch.object(n, "CHANNEL", "stable"):
                self.assertEqual(n.plan()["notes_digest"], self.data["notes_digest"])
            with patch.object(n, "CHANNEL", "nightly"):
                self.assertNotIn("notes_digest", n.plan())

    def test_stable_version_must_match_pinned_core(self):
        with patch.object(n, "CHANNEL", "stable"), patch.object(n, "authorize"), \
                patch.object(Path, "read_text", side_effect=["version: 1.2.3+9", "v1.2.2\n", self.changelog]):
            with self.assertRaisesRegex(ValueError, "FUNGI_VERSION"):
                n.plan()

    def test_invalid_section_blocks_plan_and_writes(self):
        for text in ("## [1.2.3+90]\nWrong build", self.changelog * 2, "## [1.2.3+9]\n \n## [1.2.3+8]\nEarlier"):
            with self.subTest(text=text), patch.object(n, "CHANNEL", "stable"), patch.object(n, "authorize"), \
                    patch.object(Path, "read_text", side_effect=["version: 1.2.3+9", "v1.2.3\n", text, text]):
                with self.assertRaisesRegex(ValueError, "CHANGELOG.md"):
                    n.plan()
                with self.assertRaisesRegex(ValueError, "CHANGELOG.md"):
                    n.publish_stable(self.data, self.files)
        with patch.object(Path, "read_text", return_value="## [1.2.3+9]\nChanged"), \
                self.assertRaisesRegex(ValueError, "Changelog changed"):
            n.publish_stable(self.data, self.files)
        self.writer.assert_not_called()

    def test_fenced_version_heading_cannot_authorize_writes(self):
        for fence in ("```", "~~~"):
            text = f"{fence}markdown\n## [1.2.3+9]\nExample\n{fence}\n"
            with self.subTest(fence=fence), patch.object(n, "CHANNEL", "stable"), patch.object(n, "authorize"), \
                    patch.object(Path, "read_text", side_effect=["version: 1.2.3+9", "v1.2.3\n", text, text]):
                with self.assertRaisesRegex(ValueError, "CHANGELOG.md"):
                    n.plan()
                with self.assertRaisesRegex(ValueError, "CHANGELOG.md"):
                    n.publish_stable(self.data, self.files)
        self.writer.assert_not_called()

    def test_fenced_shell_comment_preserves_entire_section(self):
        for fence in ("````", "~~~~"):
            body = f"  {fence}sh\n{fence[:3]}\n## Configuration\necho ok\n{fence}{fence[0]}\n\nMore notes\n"
            text = f"## [1.2.3+9]\n\n{body}\n## [1.2.3+8]\nEarlier\n"
            with self.subTest(fence=fence), patch.object(Path, "read_text", return_value=text):
                self.assertEqual(n.stable_notes("1.2.3+9"), body)

    def test_edited_draft_notes_block_publication(self):
        def upload(path, body, method="POST"):
            result = self.write(path, body, method)
            if isinstance(body, bytes):
                self.draft["body"] = "Edited"
            return result

        self.writer.side_effect = upload
        with self.assertRaisesRegex(ValueError, "release notes changed"):
            n.publish_stable(self.data, self.files)
        self.assertEqual(self.writer.call_count, 7)
        self.assertTrue(self.draft["draft"])

    def test_changed_published_notes_fail_verification(self):
        def publish(path, body, method="POST"):
            result = self.write(path, body, method)
            return dict(result, body="Edited") if method == "PATCH" else result

        self.writer.side_effect = publish
        with self.assertRaisesRegex(ValueError, "release notes changed"):
            n.publish_stable(self.data, self.files)
        self.assertEqual(self.writer.call_count, 8)

    def test_publish_once(self):
        n.publish_stable(self.data, self.files)
        self.assertFalse(self.draft["draft"])
        self.assertEqual(self.writer.call_count, 8)
        with self.assertRaises(ValueError):
            n.publish_stable(self.data, self.files)
        self.assertEqual(self.writer.call_count, 8)

    def assert_upload_conflict(self, records, record, message):
        def upload(path, body, method="POST"):
            result = self.write(path, body, method)
            if isinstance(body, bytes) and len(self.draft["assets"]) == 5:
                records.append(record)
            return result

        self.writer.side_effect = upload
        with self.assertRaisesRegex(ValueError, message):
            n.publish_stable(self.data, self.files)
        self.assertEqual(self.writer.call_count, 7)
        self.assertTrue(self.draft["draft"])

    def test_newer_version_during_upload_leaves_draft(self):
        self.assert_upload_conflict(self.refs, dict(ref="refs/tags/v1.3.0+8"), "must not decrease")

    def test_higher_build_during_upload_leaves_draft(self):
        self.assert_upload_conflict(self.first, dict(tag_name="v1.2.3+10"), "must increase")

    def test_another_draft_for_reserved_tag_blocks_publication(self):
        self.assert_upload_conflict(self.first, dict(self.draft, id=13), "already exists")

    def test_occupied_or_reused_build(self):
        self.first.extend([dict(tag_name="nightly")] * 100)
        for tag in ("v1.2.3+9", "v1.2.1+9", "v1.2.2+12"):
            self.second[:] = [dict(tag_name=tag, draft=True)]
            with self.subTest(tag=tag), self.assertRaises(ValueError):
                n.publish_stable(self.data, self.files)
        with self.assertRaises(ValueError):
            n.available("1.2.3+2100000001")
        self.writer.assert_not_called()

    def test_version_order_is_numeric_and_independent_of_build_number(self):
        self.refs.append(dict(ref="refs/tags/v0.8.1+6"))
        for version in ("0.7.0+7", "0.8.0+7"):
            with self.subTest(version=version), self.assertRaisesRegex(ValueError, "must not decrease"):
                n.publish_stable(dict(version=version), self.files)
        for version in ("0.8.1+7", "0.8.2+7", "0.10.0+7", "1.0.0+7"):
            with self.subTest(version=version):
                n.available(version)
        self.first.append(dict(tag_name="v1.0.0"))
        with self.assertRaisesRegex(ValueError, "must not decrease"):
            n.available("0.10.0+7")
        self.writer.assert_not_called()

    def test_changed_inputs_leave_draft(self):
        self.context.side_effect = [self.data, ValueError("Master moved")]
        with self.assertRaises(ValueError):
            n.publish_stable(self.data, self.files)
        self.assertEqual(self.writer.call_count, 7)
        self.assertTrue(self.draft["draft"])

    def test_wrong_upload_digest_leaves_draft(self):
        def upload(path, body, method="POST"):
            return self.write(path, b"wrong" if isinstance(body, bytes) else body, method)
        self.writer.side_effect = upload
        with self.assertRaises(ValueError):
            n.publish_stable(self.data, self.files)
        self.assertEqual(self.writer.call_count, 7)
        self.assertTrue(self.draft["draft"])

    def test_reservation_failure_stops_writes(self):
        self.writer.side_effect = OSError("Conflict")
        with self.assertRaises(OSError):
            n.publish_stable(self.data, self.files)
        self.writer.assert_called_once()
