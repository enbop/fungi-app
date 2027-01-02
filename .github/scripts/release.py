"""Stage and verify five App builds from one authorized comment and Core snapshot."""

import http.client
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tomllib
from urllib.parse import quote

sys.path.insert(0, str(Path(__file__).resolve().parent))
from release_assets import (ANDROID, PROTO, TARGETS, LEGACY_CORE, core_digest, digest, filename,
                            install_core, require, unpack_core, verify_bundle)

REPO, REPO_ID = "enbop/fungi-app", 1106494929
CORE, CORE_ID = "enbop/fungi", 667026379
CHANNEL = os.environ["DIST_CHANNEL"]
REQUESTS = {"nightly": ("/nightly", ("enbop-dev", 274148099)), "stable": ("/release", ("Heap-Hop", 62206297))}
VERSION = r"(?:0|[1-9][0-9]*)(?:\.(?:0|[1-9][0-9]*)){2}"
PENDING = "fungi-app-nightly-publication"
WORKFLOW = ".github/workflows/release-comment.yml"
SHA = os.environ["GITHUB_SHA"]
RUN = int(os.environ["GITHUB_RUN_ID"])
TEMP = Path(os.environ["RUNNER_TEMP"])


def api(path, *args):
    return json.loads(subprocess.check_output(["gh", "api", f"repos/{REPO}/{path}", *args]))


def identity(user):
    return user["login"], user["id"]


def unedited(node, command):
    # REST timestamps have second precision. An edit and revert can share one.
    query = "query($id:ID!){node(id:$id){... on IssueComment{body lastEditedAt}}}"
    response = subprocess.check_output(["gh", "api", "graphql", "-f", f"query={query}", "-f", f"id={node}"])
    return json.loads(response)["data"]["node"] == {"body": command, "lastEditedAt": None}


def authorize():
    comment, _, _ = check_request(*REQUESTS[CHANNEL], WORKFLOW)
    return comment


def check_request(command, author, workflow):
    env = os.environ
    event = json.loads(Path(env["GITHUB_EVENT_PATH"]).read_bytes())
    issue, comment = event["issue"], event["comment"]
    require(env["GITHUB_RUN_ATTEMPT"] == "1" and env["GITHUB_EVENT_NAME"] == "issue_comment"
            and event["action"] == "created" and env["GITHUB_REF"] == "refs/heads/master"
            and env["GITHUB_REPOSITORY"] == event["repository"]["full_name"] == REPO
            and event["repository"]["id"] == REPO_ID and event["repository"]["default_branch"] == "master"
            and issue["pull_request"] and issue["state"] == "closed"
            and (env["GITHUB_ACTOR"], int(env["GITHUB_ACTOR_ID"])) == author
            and env["GITHUB_TRIGGERING_ACTOR"] == author[0]
            and identity(event["sender"]) == identity(comment["user"]) == author
            and comment["body"] == command, "Unauthorized request")
    run = api(f"actions/runs/{RUN}")
    require(run["id"] == RUN and run["run_attempt"] == 1 and run["head_sha"] == SHA
            and run["repository"]["id"] == run["head_repository"]["id"] == REPO_ID
            and run["path"] == workflow and run["event"] == "issue_comment" and run["head_branch"] == "master"
            and identity(run["actor"]) == identity(run["triggering_actor"]) == author, "Wrong workflow run")
    current = api(f"issues/comments/{comment['id']}")
    number = issue["number"]
    require(current["issue_url"] == comment["issue_url"] == f"https://api.github.com/repos/{REPO}/issues/{number}"
            and current["id"] == comment["id"] and identity(current["user"]) == author
            and current["body"] == command and current["updated_at"] == current["created_at"]
            == comment["created_at"] == comment["updated_at"] and unedited(current["node_id"], command), "Comment changed")
    pr = api(f"pulls/{number}")
    require(pr["merged"] is True and pr["base"]["repo"]["id"] == REPO_ID
            and pr["base"]["ref"] == "master" and pr["merge_commit_sha"] == SHA
            and pr["merged_at"] <= current["created_at"], "Wrong merged PR")
    page = api(f"actions/workflows/tests.yml/runs?branch=master&event=push&head_sha={SHA}&per_page=1")
    require(page["workflow_runs"], "Missing push Tests")
    test = page["workflow_runs"][0]
    require(test["repository"]["id"] == test["head_repository"]["id"] == REPO_ID
            and test["path"] == ".github/workflows/tests.yml"
            and test["head_branch"] == "master" and test["head_sha"] == SHA and test["event"] == "push"
            and test["status"] == "completed" and test["conclusion"] == "success", "Missing green push Tests")
    branch = api("branches/master")
    require(branch["name"] == "master" and branch["commit"]["sha"] == SHA, "Master moved")
    if CHANNEL == "stable":
        require(branch.get("protected") is True, "Enable branch protection on master before using /release")
    return comment["id"], pr, page


def fetch(url):
    # Raw sources and release downloads may redirect. Keep credentials out of curl.
    env = {k: v for k, v in os.environ.items() if k not in ("GH_TOKEN", "GITHUB_TOKEN")}
    return subprocess.check_output(["curl", "-q", "-fsSL", "--proto", "=https", "--", url], env=env)


def core_api(path):
    if CHANNEL == "stable":
        allowed = (path == "" or re.fullmatch(r"(?:releases/tags|git/ref/tags)/v" + VERSION, path)
                   or re.fullmatch(r"git/tags/[0-9a-f]{40}", path))
    else:
        allowed = path == "releases/tags/nightly" or re.fullmatch(r"actions/runs/[1-9][0-9]*/attempts/[1-9][0-9]*", path)
    require(allowed or re.fullmatch(r"releases/assets/[1-9][0-9]*", path), "Unexpected Core API path")
    token = os.environ.get("GH_TOKEN", "")
    require(re.fullmatch(r"[A-Za-z0-9_.-]+", token), "Invalid GitHub token")
    # HTTPSConnection makes a single request and never follows redirects.
    conn = http.client.HTTPSConnection("api.github.com", timeout=30)
    try:
        conn.request("GET", f"/repos/{CORE}/{path}".removesuffix("/"), headers={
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


def stable_core_tag():
    tag = Path("FUNGI_VERSION").read_text().removesuffix("\n")
    require(re.fullmatch("v" + VERSION, tag), "Expected stable Core vX.Y.Z")
    return tag


def core_release():
    archives = {f"fungi-{t}.tar.gz" for t in (*TARGETS, "linux-aarch64")}
    checksums = {n + ".sha256" for n in archives if n != f"fungi-{ANDROID}.tar.gz"}
    expected = archives | checksums | {PROTO}
    if CHANNEL == "stable":
        tag = stable_core_tag()
        require(core_api("")["id"] == CORE_ID, "Wrong Core repository")
        release = core_api(f"releases/tags/{tag}")
        require(release["tag_name"] == tag and release["published_at"]
                and release["draft"] is False and release["prerelease"] is False, "Invalid stable Core release")
        ref = core_api(f"git/ref/tags/{tag}")
        require(ref["ref"] == f"refs/tags/{tag}", "Wrong Core tag")
        obj = ref["object"]
        if obj["type"] == "tag":
            obj = core_api(f"git/tags/{obj['sha']}")["object"]
        commit = obj["sha"]
        require(obj["type"] == "commit" and re.fullmatch("[a-f0-9]{40}", commit), "Invalid Core commit")
        source = dict(repo=CORE, release_id=release["id"], sha=commit, channel=CHANNEL, tag=tag,
                      assets=assets(release, expected))
        if tag == LEGACY_CORE["tag"]:
            require(source == LEGACY_CORE, "Unrecognized legacy Core release")
        return source

    release = core_api("releases/tags/nightly")
    match = re.fullmatch(r"Latest development build from commit ([0-9a-f]{40}) "
                         r"\(Actions run ([1-9]\d*), attempt ([1-9]\d*)\)", release["body"] or "")
    require(match and release["tag_name"] == "nightly" and release["draft"] is False
            and release["prerelease"] is True and release["target_commitish"] == match[1],
            "Incomplete or inconsistent Core nightly")
    return dict(repo=CORE, release_id=release["id"], sha=match[1], channel="nightly",
                run_id=int(match[2]), attempt=int(match[3]),
                assets=assets(release, expected))


def download(source, name):
    # Resolve the pinned ID as JSON. Download public bytes without using the
    # anonymous REST quota, and reject a replacement at the same filename.
    asset = source["assets"][name]
    current = core_api(f"releases/assets/{asset['id']}")
    tag = source["tag"] if CHANNEL == "stable" else "nightly"
    url = f"https://github.com/{CORE}/releases/download/{tag}/{name}"
    require(current["name"] == name and current["state"] == "uploaded"
            and current["browser_download_url"] == url
            and all(current[key] == asset[key] for key in ("id", "size", "digest")), "Core metadata changed")
    data = fetch(url)
    require(len(data) == asset["size"] and digest(data) == asset["digest"], "Core asset changed")
    return data


def snapshot():
    source = core_release()
    if CHANNEL == "nightly":
        run = core_api(f"actions/runs/{source['run_id']}/attempts/{source['attempt']}")
        require(run["id"] == source["run_id"] and run["run_attempt"] == source["attempt"]
                and run["repository"]["id"] == run["head_repository"]["id"] == CORE_ID
                and run["head_sha"] == source["sha"] and run["head_branch"] == "master"
                and run["path"] == ".github/workflows/nightly-comment.yml" and run["event"] == "issue_comment"
                and run["status"] == "completed" and run["conclusion"] == "success", "Wrong Core publication")
    # The mutable nightly tag may still refer to an older commit.
    raw = f"https://raw.githubusercontent.com/{CORE}/{source['sha']}"
    version = tomllib.loads(fetch(raw + "/Cargo.toml").decode())["workspace"]["package"]["version"]
    if CHANNEL == "stable":
        require(source["tag"] == "v" + version, "Core tag and source version differ")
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
            # Windows sha256sum may mark binary mode with an asterisk.
            value = asset["digest"][7:]
            require(checksum.decode().split() in ([value, name], [value, "*" + name]), "Wrong Core checksum")
    require(source == core_release(), "Core changed during resolution")
    return dict(source, binaries=binaries, version=version)


def stable_notes(version):
    changelog = Path("CHANGELOG.md").read_text(encoding="utf-8")
    heading = re.compile(r"\[" + re.escape(version) + r"\](?: - \d{4}-\d{2}-\d{2})?[ \t]*")
    fence = None
    collecting = False
    matches = []
    for line in changelog.split("\n"):
        if fence:
            closer = re.fullmatch(r" {0,3}(`+|~+)[ \t]*", line)
            if closer and closer[1].startswith(fence):
                fence = None
        elif opener := re.fullmatch(r" {0,3}(?:(`{3,})[^`]*|(~{3,}).*)", line):
            fence = opener[1] or opener[2]
        elif title := re.match(r"##[ \t]+(.*)", line):
            collecting = heading.fullmatch(title[1]) is not None
            if collecting:
                matches.append([])
            continue
        if collecting:
            matches[-1].append(line)
    body = "\n".join(matches[0]).strip("\n") if len(matches) == 1 else ""
    require(body.strip(), f"Expected one nonempty CHANGELOG.md section for {version}")
    return body + "\n"


def plan():
    return release_plan(authorize())


def release_plan(comment):
    version, = re.findall(r"^version: (.+)$", Path("pubspec.yaml").read_text(), re.M)
    require(re.fullmatch(VERSION + r"\+[1-9][0-9]*", version), "Expected App version X.Y.Z+N")
    data = dict(repo=REPO, repo_id=REPO_ID, run_id=RUN, attempt=1, comment=comment, sha=SHA,
                channel=CHANNEL, version=version)
    if CHANNEL == "stable":
        require(stable_core_tag() == "v" + version.split("+")[0], "App version must match FUNGI_VERSION")
        data["notes_digest"] = digest(stable_notes(version).encode())
    return data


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
    return artifact_ids(CHANNEL)


def artifact_ids(prefix):
    page = api(f"actions/runs/{RUN}/artifacts?per_page=100")
    ids = {}
    for artifact in page["artifacts"]:
        run = artifact["workflow_run"]
        require(run["id"] == RUN and run["head_sha"] == SHA and run["head_branch"] == "master"
                and run["repository_id"] == run["head_repository_id"] == REPO_ID
                and artifact["expired"] is False and artifact["size_in_bytes"] > 0
                and re.fullmatch(r"sha256:[0-9a-f]{64}", artifact["digest"]), "Wrong artifact provenance")
        ids[artifact["name"]] = str(int(artifact["id"]))
    require(ids.keys() == {prefix + "-" + t for t in TARGETS}
            and len(ids) == len(set(ids.values())) == len(page["artifacts"]) == page["total_count"],
            "Expected just five stage artifacts")
    return ",".join(ids.values())


def verify(data):
    root = TEMP / "downloads"
    require({p.name for p in root.iterdir()} == {CHANNEL + "-" + t for t in TARGETS}, "Wrong downloads")
    files = {}
    for target in TARGETS:
        folder = root / (CHANNEL + "-" + target)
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


def publish_nightly(files):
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


def available(version, *, draft_id=None):
    name, number = version.split("+")
    current = tuple(map(int, name.split(".")))
    build = int(number)
    require(build <= 2_100_000_000, "Android build number too large")
    refs = api("git/matching-refs/tags/v")
    require(isinstance(refs, list), "Invalid tag list")
    reserved = "v" + version
    previous = set()
    for ref in refs:
        if draft_id is not None and ref["ref"] == "refs/tags/" + reserved:
            require(ref["object"]["type"] == "commit" and ref["object"]["sha"] == SHA, "Stable tag moved")
            continue
        previous.add(ref["ref"].removeprefix("refs/tags/"))
    # The publisher repeats this check with write access so it can also see drafts.
    page = 1
    while True:
        rows = api(f"releases?per_page=100&page={page}")
        require(isinstance(rows, list), "Invalid release list")
        for row in rows:
            if (draft_id is not None and row["tag_name"] == reserved and row["id"] == draft_id
                    and row["draft"] is True and row["prerelease"] is False):
                continue
            previous.add(row["tag_name"])
        if len(rows) < 100:
            break
        page += 1
    require(reserved not in previous, "Tag, release or draft already exists")
    for tag in previous:
        match = re.fullmatch(r"v([0-9]+\.[0-9]+\.[0-9]+)(?:\+([0-9]+))?", tag)
        if match:
            require(current >= tuple(map(int, match[1].split("."))), "App version must not decrease")
            if match[2] is not None:
                require(build > int(match[2]), "Android build number must increase")


def write(path, body, method="POST"):
    # Send stable writes exactly once, without following redirects or retrying uploads.
    upload = isinstance(body, bytes)
    host = "uploads.github.com" if upload else "api.github.com"
    headers = {"User-Agent": "fungi-app-release", "Authorization": "Bearer " + os.environ["GH_TOKEN"],
               "Content-Type": "application/octet-stream" if upload else "application/json"}
    connection = http.client.HTTPSConnection(host, timeout=180)
    try:
        connection.request(method, f"/repos/{REPO}/{path}", body if upload else json.dumps(body), headers)
        response = connection.getresponse()
        require(response.status == (201 if method == "POST" else 200), f"{method} {path} returned {response.status}")
        return json.load(response)
    finally:
        connection.close()


def publish_stable(data, files):
    tag = "v" + data["version"]
    ref = "refs/tags/" + tag

    def check_tag():
        current = api("git/ref/tags/" + quote(tag, safe=""))
        require(current["ref"] == ref and current["object"]["type"] == "commit"
                and current["object"]["sha"] == SHA, "Stable tag moved")

    def check_release(current, draft):
        require(current["id"] == created["id"] and current["tag_name"] == tag
                and current["draft"] is draft and current["prerelease"] is False, "Stable release changed")
        require(current["body"] == notes, "Stable release notes changed")

    available(data["version"])
    require(context() == data, "Release inputs changed")
    notes = stable_notes(data["version"])
    require(digest(notes.encode()) == data["notes_digest"], "Changelog changed")
    # Reserve once. Leave the tag and any draft for manual recovery on failure.
    write("git/refs", {"ref": ref, "sha": SHA})
    check_tag()
    created = write("releases", {"tag_name": tag, "target_commitish": SHA, "name": tag,
                                 "draft": True, "body": notes})
    check_release(created, True)
    require(not created["assets"], "Expected an empty draft")
    path = f"releases/{int(created['id'])}"
    for name, item in files.items():
        content = Path(item["path"]).read_bytes()
        require(digest(content) == item["digest"], "Staged asset changed")
        write(f"{path}/assets?name={name}", content)

    require(context() == data, "Release inputs changed")
    check_tag()
    ready = api(path)
    check_release(ready, True)
    uploaded = check_upload(ready, files, set())
    # Recheck ordering after uploads. GitHub cannot make this check and publication atomic.
    available(data["version"], draft_id=created["id"])
    public = write(path, {"draft": False, "prerelease": False, "make_latest": "true"}, "PATCH")
    check_release(public, False)
    require(check_upload(public, files, set()) == uploaded, "Published assets changed")
    check_tag()
    # The Homebrew updater reads latest, so do not request it for a different release.
    latest = api("releases/latest")
    check_release(latest, False)
    require(check_upload(latest, files, set()) == uploaded, "Latest assets changed")


def main(command):
    require(os.environ["GITHUB_RUN_ATTEMPT"] == "1"
            and subprocess.check_output(["git", "rev-parse", "HEAD"], text=True).strip() == SHA,
            "Wrong attempt or checkout")
    if command in ("prepare", "package"):
        target = os.environ["PLATFORM"]
        require(target in TARGETS, "Invalid target")
        return prepare(target, context()) if command == "prepare" else package(target)
    if command == "publish":
        data = context()
        files = verify(data)
        if CHANNEL == "stable":
            return publish_stable(data, files)
        return publish_nightly(files)
    with open(os.environ["GITHUB_OUTPUT"], "a") as output:
        if command == "plan":
            data = plan()
            if CHANNEL == "stable":
                available(data["version"])
            print("plan=" + json.dumps(dict(data, core=snapshot())), file=output)
        elif command == "select":
            context()
            print("ids=" + select(), file=output)
        else:
            raise ValueError("Unknown command")


if __name__ == "__main__":
    main(sys.argv[1])
