"""Inspect release inputs and bundles without executing or extracting their contents."""

import hashlib
import io
import json
import os
from pathlib import Path, PurePosixPath
import plistlib
import re
import struct
import subprocess
import tarfile
import zipfile

ANDROID = "android-aarch64"
TARGETS = ("linux-x86_64", "macos-aarch64", "macos-x86_64", "windows-x86_64", ANDROID)
PROTO = "fungi_daemon.proto"
# This is the only supported release predating Core's embedded build marker.
LEGACY = json.loads(Path(__file__).with_name("core-v0.8.1.json").read_text())
LEGACY_CORE = LEGACY["release"]
# Public SHA-256 fingerprint of the Android release certificate. Update on key rotation.
SIGNER = "0320e459e06f365af710c8b10509519165cc52759e752445ebd8ad5eed606cab"


def require(condition, message):
    if not condition:
        raise ValueError(message)


def digest(data):
    return "sha256:" + hashlib.sha256(data).hexdigest()


def filename(target):
    return f"fungi-app-{target}" + (".apk" if target == ANDROID else ".tar.gz")


def core_name(target):
    return {ANDROID: "libfungi.so", "windows-x86_64": "fungi.exe"}.get(target, "fungi")


def elf(data, arm):
    require(len(data) >= 64 and data.startswith(b"\x7fELF\x02\x01\x01")
            and struct.unpack_from("<H", data, 16)[0] in (2, 3)
            and struct.unpack_from("<H", data, 18)[0] == (183 if arm else 62), "Wrong ELF architecture")


def android_digest(data):
    # Gradle may strip non-loadable symbols and rewrite the section table.
    # Bind the ELF/program headers and every loaded byte except section metadata.
    elf(data, True)
    offset, = struct.unpack_from("<Q", data, 32)
    size, count = struct.unpack_from("<HH", data, 54)
    require(offset == 64 and size == 56 and 0 < count <= 128
            and offset + size * count <= len(data), "Invalid program headers")
    normalized = bytearray(data)
    normalized[40:48] = bytes(8)
    normalized[58:64] = bytes(6)
    loaded = hashlib.sha256(normalized[:offset + size * count])
    segments = 0
    for i in range(count):
        kind, _, start, _, _, length, memory, _ = struct.unpack_from("<II6Q", data, offset + size * i)
        if kind == 1:
            require(start + length <= len(data) and length <= memory, "Invalid load segment")
            loaded.update(normalized[start:start + length])
            segments += 1
    require(segments, "Missing load segments")
    return "sha256:" + loaded.hexdigest()


def macho(data, arm, kind):
    # Flutter can produce a universal runner and App.framework even for an ARM build.
    cpu = 0x0100000C if arm else 0x01000007
    if data.startswith(b"\xca\xfe\xba\xbe"):
        count, = struct.unpack_from(">I", data, 4)
        require(0 < count <= 16, "Invalid Mach-O slice count")
        slices = [struct.unpack_from(">5I", data, 8 + i * 20) for i in range(count)]
        (entry,) = [s for s in slices if s[0] == cpu]
        start, size = entry[2:4]
        require(start + size <= len(data), "Truncated Mach-O slice")
        data = data[start:start + size]
    require(len(data) >= 32 and data.startswith(b"\xcf\xfa\xed\xfe")
            and struct.unpack_from("<I", data, 4)[0] == cpu
            and struct.unpack_from("<I", data, 12)[0] == kind, "Wrong Mach-O architecture or type")
    return data


def executable(target, data):
    if target.startswith("windows-"):
        offset = int.from_bytes(data[60:64], "little")
        require(data.startswith(b"MZ") and 64 <= offset <= len(data) - 26
                and data[offset:offset + 6] == b"PE\0\0\x64\x86"
                and data[offset + 24:offset + 26] == b"\x0b\x02", "Expected x64 PE executable")
    elif target.startswith("macos-"):
        macho(data, target.endswith("aarch64"), 2)
    else:
        elf(data, target.endswith("aarch64"))


def core_digest(target, data, source):
    executable(target, data)
    marker = f"\0fungi-build-v1:{source['version']}:{source['channel']}:{source['sha'][:12]}\0".encode()
    value = android_digest(data) if target == ANDROID else digest(data)
    if source["channel"] == "stable" and "v" + source["version"] == LEGACY_CORE["tag"]:
        require(all(source.get(k) == v for k, v in LEGACY_CORE.items())
                and value == LEGACY["binaries"][target], "Wrong legacy Core snapshot")
    else:
        require(marker in data and data.count(b"\0fungi-build-v1:") == 1, "Wrong Core build marker")
    return value


def unpack_core(target, archive):
    with tarfile.open(fileobj=io.BytesIO(archive), mode="r|gz") as tar:
        member = tar.next()
        require(member and member.isfile() and member.name == core_name(target)
                and 0 < member.size < 200_000_000, "Invalid Core archive")
        data = tar.extractfile(member).read()
        require(tar.next() is None, "Extra Core archive member")
        return data


def install_core(target, channel, data):
    platform, arch = target.split("-")
    path = Path("fungi-artifacts", channel, platform, "arm64-v8a" if target == ANDROID else arch,
                core_name(target))
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(data)
    path.chmod(0o755)


def desktop_files(archive, wanted, links, frameworks):
    files, seen = {}, set()
    with tarfile.open(archive, "r|gz") as tar:
        for member in tar:
            path = PurePosixPath(member.name)
            name = str(path)
            require(not path.is_absolute() and ".." not in path.parts and "\\" not in name
                    and ":" not in name and name.casefold() not in seen, "Unsafe or duplicate path")
            seen.add(name.casefold())
            if member.issym():
                link = PurePosixPath(member.linkname)
                require(frameworks and name.startswith(frameworks) and not link.is_absolute()
                        and ".." not in link.parts and name not in wanted, "Unsafe framework link")
                if name in links:
                    require(member.linkname == links.pop(name), "Wrong framework link")
                continue
            require(member.isfile() or member.isdir(), "Unexpected archive member type")
            if name in wanted:
                require(member.isfile() and 0 < member.size < 300_000_000, f"Invalid {name}")
                if wanted[name] in ("runner", "core") and not name.endswith(".exe"):
                    require(member.mode & 0o111, f"Not executable: {name}")
                files[wanted[name]] = tar.extractfile(member).read()
            elif path.name.lower() in ("fungi", "fungi.exe", "libfungi.so"):
                raise ValueError("Unexpected Core location")
    require(not links and files.keys() == set(wanted.values()), "Missing bundle files or framework links")
    return files


def desktop(target, archive, channel, version):
    mac = target.startswith("macos-")
    nightly = channel == "nightly"
    runner = "fungi_app_nightly" if nightly else "fungi_app"
    links = {}
    frameworks = None
    if mac:
        name = "Fungi Dev" if nightly else "Fungi"
        root = f"{name}.app/Contents/"
        frameworks = root + "Frameworks/"
        app = frameworks + "App.framework/Versions/A/"
        engine = frameworks + "FlutterMacOS.framework/Versions/A/"
        wanted = {root + "MacOS/" + name: "runner", root + "Resources/fungi": "core",
                  root + "Info.plist": "info", app + "App": "aot", engine + "FlutterMacOS": "engine",
                  engine + "Resources/icudtl.dat": "icu"}
        assets = app + "Resources/flutter_assets/"
        for framework in ("App", "FlutterMacOS"):
            prefix = frameworks + f"{framework}.framework/"
            links[prefix + "Versions/Current"] = "A"
            links[prefix + framework] = "Versions/Current/" + framework
            links[prefix + "Resources"] = "Versions/Current/Resources"
    else:
        if target.startswith("windows-"):
            wanted = {runner + ".exe": "runner", "fungi.exe": "core", "data/app.so": "aot",
                      "flutter_windows.dll": "engine"}
        else:
            wanted = {runner: "runner", "fungi": "core", "lib/libapp.so": "aot",
                      "lib/libflutter_linux_gtk.so": "engine"}
        wanted["data/icudtl.dat"] = "icu"
        assets = "data/flutter_assets/"
    # Flutter releases have used both binary and JSON asset manifests.
    for suffix in (".bin", ".json"):
        wanted[assets + "AssetManifest" + suffix] = "assets"
    files = desktop_files(archive, wanted, links, frameworks)
    executable(target, files["runner"])
    if mac:
        info = plistlib.loads(files["info"])
        bundle = "rs.fungi.FungiApp" + (".nightly" if nightly else "")
        require(info["CFBundleIdentifier"] == bundle and info["CFBundleExecutable"] == name
                and info["CFBundleShortVersionString"] + "+" + info["CFBundleVersion"] == version,
                "Wrong macOS bundle")
        macho(files["engine"], target.endswith("aarch64"), 6)
        files["aot"] = macho(files["aot"], target.endswith("aarch64"), 6)
    else:
        executable(target, files["engine"])
        # The Windows runner is PE, but its Flutter AOT snapshot uses ELF.
        elf(files["aot"], False)
    return files["core"], files["aot"]


def apk_tool(name, *args):
    tools = Path(os.environ["ANDROID_HOME"], "build-tools", "36.0.0")
    env = {k: v for k, v in os.environ.items() if k not in ("GH_TOKEN", "GITHUB_TOKEN")}
    return subprocess.check_output([tools / name, *args], text=True, env=env)


def android(archive, channel, version):
    certs = apk_tool("apksigner", "verify", "--print-certs", archive)
    require(re.findall(r"^Signer #\d+ certificate SHA-256 digest: (\w+)$", certs, re.M) == [SIGNER],
            "Wrong Android signing certificate")
    return android_payload(archive, channel, version)


def android_payload(archive, channel, version):
    info = apk_tool("aapt", "dump", "badging", archive)
    package = "rs.fungi.fungi_app" + (".nightly" if channel == "nightly" else "")
    name, code = version.split("+")
    require(info.startswith(f"package: name='{package}' versionCode='{code}' versionName='{name}' "),
            "Wrong APK package or version")
    with zipfile.ZipFile(archive) as apk:
        root = "lib/arm64-v8a/"
        names = apk.namelist()
        require(len(names) == len(set(names)) and
                [n for n in names if n.endswith("/libfungi.so")] == [root + "libfungi.so"],
                "Unexpected APK libraries")
        for item in ("libapp.so", "libflutter.so", "libfungi.so"):
            require(0 < apk.getinfo(root + item).file_size < 200_000_000, "Invalid APK library")
        elf(apk.read(root + "libflutter.so"), True)
        aot = apk.read(root + "libapp.so")
        elf(aot, True)
        return apk.read(root + "libfungi.so"), aot


def verify_bundle(target, archive, manifest):
    args = archive, manifest["channel"], manifest["version"]
    core, aot = android(*args) if target == ANDROID else desktop(target, *args)
    verify_payload(target, core, aot, manifest)


def verify_payload(target, core, aot, manifest):
    require(manifest["sha"][:12].encode() in aot, "Wrong Flutter build commit")
    source = manifest["core"]
    require(core_digest(target, core, source) == source["binaries"][target], "Embedded Core changed")
