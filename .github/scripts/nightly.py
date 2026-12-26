"""Pin one Core publication and publish one verified App nightly, on attempt one only."""

import http.client
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tomllib

sys.path.insert(0, str(Path(__file__).resolve().parent))
from release_assets import (ANDROID, PROTO, TARGETS, core_digest, digest, filename,
                            install_core, require, unpack_core, verify_bundle)

REPO, REPO_ID = "enbop/fungi-app", 1106494929
CORE, CORE_ID = "enbop/fungi", 667026379
AUTHOR = ("enbop-dev", 274148099)
PENDING = "fungi-app-nightly-publication"
WORKFLOW = ".github/workflows/nightly-comment.yml"
SHA = os.environ["GITHUB_SHA"]
RUN = int(os.environ["GITHUB_RUN_ID"])
TEMP = Path(os.environ["RUNNER_TEMP"])


def api(path, *args):
    return json.loads(subprocess.check_output(["gh", "api", f"repos/{REPO}/{path}", *args]))


def identity(user):
    return user["login"], user["id"]


def unedited(node):
    # REST timestamps have second precision. An edit and revert can share one.
    query = "query($id:ID!){node(id:$id){... on IssueComment{body lastEditedAt}}}"
    response = subprocess.check_output(["gh", "api", "graphql", "-f", f"query={query}", "-f", f"id={node}"])
    return json.loads(response)["data"]["node"] == {"body": "/nightly", "lastEditedAt": None}


def authorize():
    env = os.environ
    event = json.loads(Path(env["GITHUB_EVENT_PATH"]).read_bytes())
    issue, comment = event["issue"], event["comment"]
    require(env["GITHUB_RUN_ATTEMPT"] == "1" and env["GITHUB_EVENT_NAME"] == "issue_comment"
            and event["action"] == "created" and env["GITHUB_REF"] == "refs/heads/master"
            and env["GITHUB_REPOSITORY"] == event["repository"]["full_name"] == REPO
            and event["repository"]["id"] == REPO_ID and event["repository"]["default_branch"] == "master"
            and issue["pull_request"] and issue["state"] == "closed"
            and (env["GITHUB_ACTOR"], int(env["GITHUB_ACTOR_ID"])) == AUTHOR
            and env["GITHUB_TRIGGERING_ACTOR"] == AUTHOR[0]
            and identity(event["sender"]) == identity(comment["user"]) == AUTHOR
            and comment["body"] == "/nightly", "Unauthorized request")
    run = api(f"actions/runs/{RUN}")
    require(run["id"] == RUN and run["run_attempt"] == 1 and run["head_sha"] == SHA
            and run["repository"]["id"] == run["head_repository"]["id"] == REPO_ID
            and run["path"] == WORKFLOW and run["event"] == "issue_comment" and run["head_branch"] == "master"
            and identity(run["actor"]) == identity(run["triggering_actor"]) == AUTHOR, "Wrong workflow run")
    current = api(f"issues/comments/{comment['id']}")
    number = issue["number"]
    require(current["issue_url"] == f"https://api.github.com/repos/{REPO}/issues/{number}"
            and current["id"] == comment["id"] and identity(current["user"]) == AUTHOR
            and current["body"] == "/nightly" and current["updated_at"] == current["created_at"]
            == comment["created_at"] == comment["updated_at"] and unedited(current["node_id"]), "Comment changed")
    pr = api(f"pulls/{number}")
    require(pr["merged"] is True and pr["base"]["repo"]["id"] == REPO_ID
            and pr["base"]["ref"] == "master" and pr["merge_commit_sha"] == SHA
            and pr["merged_at"] <= current["created_at"], "Wrong merged PR")
    page = api(f"actions/workflows/tests.yml/runs?branch=master&event=push&head_sha={SHA}&per_page=1")
    test = page["workflow_runs"][0]
    require(test["head_repository"]["id"] == REPO_ID and test["path"] == ".github/workflows/tests.yml"
            and test["head_branch"] == "master" and test["head_sha"] == SHA and test["event"] == "push"
            and test["status"] == "completed" and test["conclusion"] == "success", "Missing green push Tests")
    branch = api("branches/master")
    require(branch["name"] == "master" and branch["commit"]["sha"] == SHA, "Master moved")
    return comment["id"]


def fetch(url):
    # Raw sources and release downloads may redirect. Keep credentials out of curl.
    env = {k: v for k, v in os.environ.items() if k not in ("GH_TOKEN", "GITHUB_TOKEN")}
    return subprocess.check_output(["curl", "-q", "-fsSL", "--proto", "=https", "--", url], env=env)


def core_api(path):
    require(path == "releases/tags/nightly" or re.fullmatch(r"releases/assets/[1-9][0-9]*", path)
            or re.fullmatch(r"actions/runs/[1-9][0-9]*/attempts/[1-9][0-9]*", path), "Unexpected Core API path")
    token = os.environ.get("GH_TOKEN", "")
    require(re.fullmatch(r"[A-Za-z0-9_.-]+", token), "Invalid GitHub token")
    # HTTPSConnection makes a single request and never follows redirects.
    conn = http.client.HTTPSConnection("api.github.com", timeout=30)
    try:
        conn.request("GET", f"/repos/{CORE}/{path}", headers={
            "User-Agent": "fungi-app", "Accept": "application/vnd.github+json",
            "Authorization": "Bearer " + token,
        })
        response = conn.getresponse()
        if response.status != 200:
            limits = {key: value for key, value in response.getheaders() if key.lower() in
                      ("x-ratelimit-remaining", "x-ratelimit-reset", "retry-after") and value.isdecimal()}
            raise ValueError(f"Core {path} returned HTTP {response.status} {limits}")
        return json.load(response)
    finally:
        conn.close()


def assets(release, expected):
    result = {}
    for asset in release["assets"]:
        require(asset["state"] == "uploaded" and asset["size"] > 0 and asset["id"] > 0
                and re.fullmatch(r"sha256:[a-f0-9]{64}", asset["digest"]), "Invalid release asset")
        result[asset["name"]] = {k: asset[k] for k in ("id", "size", "digest")}
    require(result.keys() == expected and len(result) == len(release["assets"])
            == len({a["id"] for a in result.values()}), "Unexpected release asset set")
    return result


def core_release():
    release = core_api("releases/tags/nightly")
    match = re.fullmatch(r"Latest development build from commit ([0-9a-f]{40}) "
                         r"\(Actions run ([1-9]\d*), attempt ([1-9]\d*)\)", release["body"] or "")
    require(match and release["tag_name"] == "nightly" and release["draft"] is False
            and release["prerelease"] is True and release["target_commitish"] == match[1],
            "Incomplete or inconsistent Core nightly")
    archives = {f"fungi-{t}.tar.gz" for t in (*TARGETS, "linux-aarch64")}
    checksums = {n + ".sha256" for n in archives if n != f"fungi-{ANDROID}.tar.gz"}
    return dict(repo=CORE, release_id=release["id"], sha=match[1], channel="nightly",
                run_id=int(match[2]), attempt=int(match[3]),
                assets=assets(release, archives | checksums | {PROTO}))


def download(source, name):
    # Resolve the pinned ID as JSON. Download public bytes without using the
    # anonymous REST quota, and reject a replacement at the same filename.
    asset = source["assets"][name]
    current = core_api(f"releases/assets/{asset['id']}")
    url = f"https://github.com/{CORE}/releases/download/nightly/{name}"
    require(current["name"] == name and current["state"] == "uploaded"
            and current["browser_download_url"] == url
            and all(current[key] == asset[key] for key in ("id", "size", "digest")), "Core metadata changed")
    data = fetch(url)
    require(len(data) == asset["size"] and digest(data) == asset["digest"], "Core asset changed")
    return data


def snapshot():
    source = core_release()
    run = core_api(f"actions/runs/{source['run_id']}/attempts/{source['attempt']}")
    require(run["id"] == source["run_id"] and run["run_attempt"] == source["attempt"]
            and run["repository"]["id"] == run["head_repository"]["id"] == CORE_ID
            and run["head_sha"] == source["sha"] and run["head_branch"] == "master"
            and run["path"] == WORKFLOW and run["event"] == "issue_comment"
            and run["status"] == "completed" and run["conclusion"] == "success", "Wrong Core publication")
    # The mutable nightly tag may still refer to an older commit.
    raw = f"https://raw.githubusercontent.com/{CORE}/{source['sha']}"
    version = tomllib.loads(fetch(raw + "/Cargo.toml").decode())["workspace"]["package"]["version"]
    proto = download(source, PROTO)
    require(proto == fetch(raw + "/crates/daemon-grpc/proto/" + PROTO), "Core proto differs from source")
    Path("fungi-artifacts").mkdir(exist_ok=True)
    Path("fungi-artifacts", PROTO).write_bytes(proto)
    binaries = {}
    for target in (*TARGETS, "linux-aarch64"):
        name = f"fungi-{target}.tar.gz"
        asset = source["assets"][name]
        binary = unpack_core(target, download(source, name))
        binaries[target] = core_digest(target, binary, dict(source, version=version))
        if target != ANDROID:
            checksum = download(source, name + ".sha256")
            require(checksum.decode().split() == [asset["digest"][7:], name], "Wrong Core checksum")
    require(source == core_release(), "Core changed during resolution")
    return dict(source, binaries=binaries, version=version)


def plan():
    comment = authorize()
    version, = re.findall(r"^version: (\d+\.\d+\.\d+\+\d+)$", Path("pubspec.yaml").read_text(), re.M)
    return dict(repo=REPO, repo_id=REPO_ID, run_id=RUN, attempt=1, comment=comment, sha=SHA,
                channel="nightly", version=version)


def context():
    data = json.loads(os.environ["PLAN"])
    require(data == dict(plan(), core=data["core"]), "Wrong run or request")
    source = data["core"]
    require(source == dict(core_release(), binaries=source["binaries"], version=source["version"]),
            "Core release moved")
    return data


def prepare(target, data):
    source = data["core"]
    archive = download(source, f"fungi-{target}.tar.gz")
    binary = unpack_core(target, archive)
    require(core_digest(target, binary, source) == source["binaries"][target], "Wrong Core binary")
    install_core(target, data["channel"], binary)


def manifest(data, target, path):
    return dict(data, target=target, files={path.name: digest(path.read_bytes())})


def package(target):
    data = json.loads(os.environ["PLAN"])
    folder = TEMP / "package"
    folder.mkdir()
    path = folder / filename(target)
    Path(path.name).replace(path)
    (folder / "manifest.json").write_text(json.dumps(manifest(data, target, path)))


def select():
    page = api(f"actions/runs/{RUN}/artifacts?per_page=100")
    ids = {}
    for artifact in page["artifacts"]:
        run = artifact["workflow_run"]
        require(run["id"] == RUN and run["head_sha"] == SHA and run["head_branch"] == "master"
                and run["repository_id"] == run["head_repository_id"] == REPO_ID
                and artifact["expired"] is False and artifact["size_in_bytes"] > 0
                and re.fullmatch(r"sha256:[0-9a-f]{64}", artifact["digest"]), "Wrong artifact provenance")
        ids[artifact["name"]] = str(int(artifact["id"]))
    require(ids.keys() == {"nightly-" + t for t in TARGETS}
            and len(ids) == len(set(ids.values())) == len(page["artifacts"]) == page["total_count"],
            "Expected just five stage artifacts")
    return ",".join(ids.values())


def verify(data):
    root = TEMP / "downloads"
    require({p.name for p in root.iterdir()} == {"nightly-" + t for t in TARGETS}, "Wrong downloads")
    files = {}
    for target in TARGETS:
        folder = root / ("nightly-" + target)
        path = folder / filename(target)
        record = folder / "manifest.json"
        require(not folder.is_symlink() and set(folder.iterdir()) == {record, path}
                and all(p.is_file() and not p.is_symlink() and p.stat().st_size for p in (record, path)),
                "Wrong stage contents")
        expected = manifest(data, target, path)
        require(json.loads(record.read_text()) == expected, "Manifest mismatch")
        verify_bundle(target, path, expected)
        files[path.name] = dict(path=str(path), size=path.stat().st_size, digest=expected["files"][path.name])
    return files


def release():
    result = api("releases/tags/nightly")
    require(result["tag_name"] == "nightly" and result["prerelease"] is True
            and result["draft"] is False and result["immutable"] is False, "Wrong App nightly")
    return result


def check_upload(current, files, old):
    actual = assets(current, files.keys())
    for name, item in actual.items():
        require(item["id"] not in old and item["digest"] == files[name]["digest"]
                and item["size"] == files[name]["size"], f"Partial upload: {name}")
    return actual


def publish(files):
    data = context()
    previous = release()
    old = {a["id"] for a in assets(previous, files.keys()).values()}
    body = previous["body"] or ""
    require(PENDING not in body.casefold() and f"Actions run {RUN}," not in body
            and f"comment {data['comment']}," not in body, "Pending or replayed publication")
    pending = ("**Nightly update in progress. Do not download these assets.** "
               "If interrupted, reconcile all five assets before clearing this warning.\n"
               f"<!-- {PENDING}: pending run={RUN} sha={SHA} -->")
    guarded = body + "\n\n" + pending
    notes = (f"Latest development build from commit {SHA} (Actions run {RUN}, attempt 1, "
             f"comment {data['comment']}, Core {data['core']['sha']})")

    def read(expected):
        current = release()
        require(current["id"] == previous["id"] and current["body"] == expected, "App release changed")
        return current

    def edit(text, *args):
        api(f"releases/{previous['id']}", "--method", "PATCH", "-f", f"body={text}", *args)
        return read(text)

    # GitHub replaces assets individually. Leave a visible guard on interrupted
    # uploads. Reconcile manually before authorizing a new comment.
    locked = edit(guarded)
    require(assets(locked, files.keys()) == assets(previous, files.keys()), "Old assets changed")
    subprocess.run(["gh", "release", "upload", "nightly", "--repo", REPO, "--clobber",
                    *(item["path"] for item in files.values())], check=True)
    uploaded = check_upload(read(guarded), files, old)
    context()
    current = edit(notes + "\n\n" + pending, "-f", f"target_commitish={SHA}")
    require(current["target_commitish"] == SHA and check_upload(current, files, old) == uploaded,
            "Nightly changed while finalizing")
    current = edit(notes)
    require(current["target_commitish"] == SHA and check_upload(current, files, old) == uploaded,
            "Final release check failed")
    context()


def main(command):
    require(os.environ["GITHUB_RUN_ATTEMPT"] == "1"
            and subprocess.check_output(["git", "rev-parse", "HEAD"], text=True).strip() == SHA,
            "Wrong attempt or checkout")
    if command in ("prepare", "package"):
        target = os.environ["PLATFORM"]
        require(target in TARGETS, "Invalid target")
        return prepare(target, context()) if command == "prepare" else package(target)
    if command == "publish":
        return publish(verify(context()))
    with open(os.environ["GITHUB_OUTPUT"], "a") as output:
        if command == "plan":
            print("plan=" + json.dumps(dict(plan(), core=snapshot())), file=output)
        elif command == "select":
            context()
            print("ids=" + select(), file=output)
        else:
            raise ValueError("Unknown command")


if __name__ == "__main__":
    main(sys.argv[1])
