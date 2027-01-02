"""Read-only stable build rehearsal. Reports are not inputs to the publisher."""

import json
import os
from pathlib import Path
import re
import subprocess
import sys

sys.path.insert(0, str(Path(__file__).resolve().parent))
import release as app
from release_assets import ANDROID, TARGETS, android_payload, digest, filename, require, verify_bundle, verify_payload

WORKFLOW = ".github/workflows/prepare-release.yml"
TESTS = ".github/workflows/tests.yml"
JOBS = {"nightly_checks", "Test on ubuntu-22.04", "Test on macos-15", "Test on windows-latest"}


def checked_run(run, workflow_id, event, sha, repo_id, branch):
    require(run["repository"]["id"] == app.REPO_ID and run["head_repository"]["id"] == repo_id
            and run["workflow_id"] == workflow_id and run["path"] == TESTS and run["event"] == event
            and run["head_sha"] == sha and run["head_branch"] == branch and run["run_attempt"] == 1
            and run["status"] == "completed" and run["conclusion"] == "success", "Wrong Tests run")
    page = app.api(f"actions/runs/{run['id']}/jobs?per_page=100")
    jobs = page["jobs"]
    require(page["total_count"] == len(jobs) == len(JOBS) and {j["name"] for j in jobs} == JOBS
            and all(j["run_id"] == run["id"] and j["run_attempt"] == 1 and j["head_sha"] == sha
                    and j["status"] == "completed" and j["conclusion"] == "success" for j in jobs),
            "Expected all first-attempt Tests jobs")
    return dict(run_id=run["id"], attempt=1, sha=sha, repo_id=repo_id)


def ci_evidence(pr, push):
    workflow = app.api("actions/workflows/tests.yml")
    require(workflow["path"] == TESTS and workflow["state"] == "active", "Wrong Tests workflow")
    head = pr["head"]
    sha = head["sha"]
    require(re.fullmatch("[0-9a-f]{40}", sha), "Invalid PR head")
    page = app.api(f"actions/workflows/tests.yml/runs?event=pull_request&head_sha={sha}&per_page=100")
    require(page["total_count"] == len(page["workflow_runs"]) == 1, "Missing or ambiguous PR Tests")
    run = page["workflow_runs"][0]
    require(pr["created_at"] <= run["created_at"] <= run["updated_at"] <= pr["merged_at"],
            "PR Tests must complete before merge")
    require(pr["merged_at"] <= push["created_at"], "Push Tests predate merge")
    links = run["pull_requests"]
    if not links:
        # GitHub omits pull_requests on fork runs. Require unique association of
        # the exact fork, ref and commit with the merged PR on this repository.
        links = app.api(f"commits/{sha}/pulls?per_page=100")
        require(len(links) < 100, "Incomplete PR associations")
    require(len(links) == 1 and links[0]["number"] == pr["number"]
            and links[0]["base"]["repo"]["id"] == app.REPO_ID and links[0]["base"]["ref"] == "master"
            and all(links[0]["head"][k] == head[k] for k in ("sha", "ref"))
            and links[0]["head"]["repo"]["id"] == head["repo"]["id"], "Unrelated PR Tests")
    return dict(workflow_id=workflow["id"],
                pull_request=checked_run(run, workflow["id"], "pull_request", sha, head["repo"]["id"], head["ref"]),
                push=checked_run(push, workflow["id"], "push", app.SHA, app.REPO_ID, "master"))


def plan():
    comment, pr, page = app.check_request("/prepare-release", app.REQUESTS["nightly"][1], WORKFLOW)
    require(page["total_count"] == len(page["workflow_runs"]) == 1, "Ambiguous push Tests")
    data = app.release_plan(comment)
    app.available(data["version"])
    blob = subprocess.check_output(["git", "rev-parse", f"HEAD:{WORKFLOW}"], text=True).strip()
    return dict(data, purpose="build-check", pr=pr["number"], workflow=WORKFLOW,
                workflow_blob=blob, ci=ci_evidence(pr, page["workflow_runs"][0]))


def recheck(data):
    core = data["core"]
    require(data == dict(plan(), core=core), "Preparation changed")
    require(core == dict(app.core_release(), binaries=core["binaries"], version=core["version"]),
            "Core release changed")


def inspect(target, data):
    if target == ANDROID:
        # This APK never leaves the runner. Publication still requires apksigner
        # and the pinned certificate in release_assets.android.
        path = Path("build/app/outputs/flutter-apk/app-stable-release.apk")
        core, aot = android_payload(path, "stable", data["version"])
        verify_payload(target, core, aot, data)
    else:
        path = Path(filename(target))
        verify_bundle(target, path, data)
    report = dict(data, target=target, size=path.stat().st_size, digest=digest(path.read_bytes()))
    (app.TEMP / "report.json").write_text(json.dumps(report))


def summarize(data):
    root = app.TEMP / "reports"
    require({p.name for p in root.iterdir()} == {"check-" + t for t in TARGETS}, "Wrong report set")
    rows = []
    for target in TARGETS:
        folder = root / ("check-" + target)
        report = folder / "report.json"
        require(not folder.is_symlink() and list(folder.iterdir()) == [report] and not report.is_symlink()
                and report.is_file() and 0 < report.stat().st_size < 100_000, "Wrong report files")
        record = json.loads(report.read_bytes())
        size, value = record.pop("size"), record.pop("digest")
        require(record == dict(data, target=target) and type(size) is int and size > 0
                and re.fullmatch("sha256:[0-9a-f]{64}", value), "Wrong build report")
        rows.append(f"| {target} | {size} | `{value}` |")
    recheck(data)
    with open(os.environ["GITHUB_STEP_SUMMARY"], "a") as summary:
        print(f"### Build checks for {data['version']} at `{app.SHA}`\n", file=summary)
        print("Checks only. No release signing or publication. Packages were not retained.\n", file=summary)
        print("| Platform | Bytes | Local build digest |\n| --- | ---: | --- |", *rows, sep="\n", file=summary)


def main(command):
    env = os.environ
    require(env["PREPARE_ENABLED"] == "true" and app.CHANNEL == "stable" and env["GITHUB_RUN_ATTEMPT"] == "1"
            and env["GITHUB_WORKFLOW_REF"] == f"{app.REPO}/{WORKFLOW}@refs/heads/master"
            and env["GITHUB_WORKFLOW_SHA"] == app.SHA
            and subprocess.check_output(["git", "rev-parse", "HEAD"], text=True).strip() == app.SHA,
            "Disabled or wrong workflow, attempt or checkout")
    if command == "plan":
        data = dict(plan(), core=app.snapshot())
        with open(env["GITHUB_OUTPUT"], "a") as output:
            print("preparation=" + json.dumps(data), file=output)
        return
    data = json.loads(env["PREPARATION"])
    if command in ("install", "inspect"):
        target = env["PLATFORM"]
        require(target in TARGETS, "Invalid platform")
        if command == "inspect":
            return inspect(target, data)
        recheck(data)
        return app.prepare(target, data)
    if command == "select":
        recheck(data)
        with open(env["GITHUB_OUTPUT"], "a") as output:
            print("ids=" + app.artifact_ids("check"), file=output)
        return
    if command == "summarize":
        return summarize(data)
    raise ValueError("Unknown preparation command")


if __name__ == "__main__":
    main(sys.argv[1])
