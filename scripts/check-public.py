#!/usr/bin/env python3
"""Review the checkout without printing file contents or matched credentials."""
import json
import os
import re
import struct
import subprocess
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
ASSETS = "Resources/Assets.xcassets/"
IMAGES = {
    ASSETS + "AppIcon.appiconset/AppIcon.png": 1024,
    ASSETS + "SettingsIcon.appiconset/SettingsIcon.png": 1024,
    ASSETS + "LinkMark.imageset/LinkMark.png": 256,
}
SUFFIXES = {".md", ".swift", ".py", ".sh", ".yml", ".plist", ".strings", ".xcprivacy"}
SPECIAL = {".gitignore", "LICENSE", "NOTICE", "Makefile", "Artwork/Pointer.usda"}
RUNNERS = {"ubuntu-24.04", "xcode-27"}
EVENTS = {"push", "pull_request"}
RULES = {
    "local home path": r"/(?:Users|home)/[^/$\s]+/",
    "local build path": r"/(?:private/)?var/folders/[a-z0-9]{2}/",
    "email address": r"[\w.+-]+@[a-z0-9.-]+\.[a-z]{2,}\b",
    "private key": r"-----BEGIN [\w ]*PRIVATE KEY-----",
    "access token": r"\b(?:mgst_|gh[psuro]_|github_pat_|sk-)[\w-]{10,}",
    "credential literal": r'''["'](?:access_token|refresh_token|sdk_token)["']\s*:\s*["'][^"'\n]{15,}["']''',
    "personal device identifier": r"\b[0-9A-F]{8}-[0-9A-F]{16}\b",
    "signing identifier": r"\b(?:DEVELOPMENT_TEAM|TEAM_ID)\s*[:=]\s*[\"']?[A-Z0-9]{10}\b",
    "device log": r"\b\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d(?:\.\d+)?Z [MU]\d\d\b",
    "private network address": r"\b(?:192\.168|10\.\d{1,3}|100\.(?:6[4-9]|[7-9]\d|1[01]\d|12[0-7]))\.\d{1,3}\.\d{1,3}\b",
}


def files():
    if (ROOT / ".git").exists():
        names = subprocess.check_output(
            ["git", "ls-files", "-z", "--cached", "--others", "--exclude-standard"], cwd=ROOT
        )
        for item in names.split(b"\0"):
            if item:
                yield ROOT / os.fsdecode(item)
    else:
        for here, dirs, names in os.walk(ROOT):
            dirs[:] = [d for d in dirs if d not in {"build", ".git", ".venv", "__pycache__"}
                       and not d.endswith(".xcodeproj")]
            for name in names:
                yield Path(here) / name


def check_png(data, size):
    if not data.startswith(b"\x89PNG\r\n\x1a\n") or len(data) < 32:
        return False
    if struct.unpack(">II", data[16:24]) != (size, size):
        return False
    cursor = 8
    while cursor + 12 <= len(data):
        length, kind = struct.unpack(">I4s", data[cursor:cursor + 8])
        if kind in {b"tEXt", b"zTXt", b"iTXt", b"eXIf"}:
            return False
        cursor += 12 + length
        if kind == b"IEND":
            return cursor == len(data)
    return False


def check_links(path, content):
    targets = re.findall(r"\]\(([^)\s]+)\)", content)
    targets += re.findall(r'<img\s+src="([^"]+)"', content)
    for target in targets:
        if target.startswith("https://"):
            continue
        resource, _, fragment = target.partition("#")
        linked = (path.parent / resource).resolve() if resource else path.resolve()
        if ROOT not in linked.parents or not linked.exists():
            return ["broken or external file link"]
        if fragment and linked.suffix == ".md":
            headings = re.findall(r"^#{1,6} (.+)$", linked.read_text(encoding="utf-8"), re.MULTILINE)
            anchors = {re.sub(r"[^\w -]", "", heading.lower()).replace(" ", "-") for heading in headings}
            if fragment not in anchors:
                return ["broken heading link"]
    return []


def children(content, key):
    """List the keys under a top-level mapping, or the words of its inline value."""
    match = re.search(rf"^{key}:[ \t]*(.*)\n((?:[ \t]+.*\n|[ \t]*\n)*)", content + "\n", re.MULTILINE)
    if not match:
        return []
    inline = match[1].split("#")[0]
    if inline.strip():
        return re.findall(r"[\w-]+", inline)
    indent = re.match(r"(?:[ \t]*\n)*([ \t]+)", match[2])
    return re.findall(rf"^{indent[1]}([\w-]+):", match[2], re.MULTILINE) if indent else []


def check_workflow(content):
    """A pull request can edit this check. Repository settings remain the control."""
    flags = []
    jobs = children(content, "jobs")
    hosts = re.findall(r"^\s*runs-on:\s*(.+)$", content, re.MULTILINE)
    if not jobs or len(hosts) != len(jobs) or set(hosts) - RUNNERS:
        flags.append("unapproved CI runner")
    if len(re.findall(r"^\s*timeout-minutes:\s*\d+\s*$", content, re.MULTILINE)) < len(jobs):
        flags.append("job without a time limit")
    events = set(children(content, "on"))
    if not events or events - EVENTS:
        flags.append("unapproved workflow trigger")
    if children(content, "permissions") != ["contents"] or re.search(
        r"self-hosted|\bsecrets\b|:[ \t]*write\b", content, re.IGNORECASE
    ):
        flags.append("privileged workflow")
    uses = re.findall(r"^\s*(?:-\s+)?uses:\s*(\S+)", content, re.MULTILINE)
    if not all(re.fullmatch(r"[^@]+@[a-f0-9]{40}", action) for action in uses):
        flags.append("unpinned action")
    if content.count("actions/checkout@") != content.count("persist-credentials: false"):
        flags.append("checkout keeps credentials")
    return flags


def check_file(path):
    name = path.relative_to(ROOT).as_posix()
    if path.is_symlink() or not path.is_file() or path.stat().st_size > 2_000_000:
        return ["unexpected file, link, size or deletion"]
    if name in IMAGES:
        return [] if check_png(path.read_bytes(), IMAGES[name]) else ["review image dimensions and metadata"]
    if name not in SPECIAL and path.suffix not in SUFFIXES and not (
        name.startswith(ASSETS) and path.name == "Contents.json"
    ):
        return ["unreviewed file type"]
    try:
        content = path.read_text(encoding="utf-8")
    except UnicodeError:
        return ["binary data"]
    flags = [reason for reason, regex in RULES.items() if re.search(regex, content, re.IGNORECASE)]
    if "\0" in content:
        flags.append("binary content")
    if name.endswith(".md"):
        flags.extend(check_links(path, content))
    if name.startswith(".github/workflows/"):
        flags.extend(check_workflow(content))
    return flags


def translations(bundle, lang, filename):
    path = ROOT / bundle / (lang + ".lproj") / filename
    result = {}
    for line in path.read_text(encoding="utf-8").splitlines():
        key, value = (json.loads(text) for text in line.rstrip(";").split(" = ", 1))
        if key in result or not value:
            raise ValueError(f"Duplicate or missing {lang} translation")
        result[key] = sorted(re.findall(r"%(?:lld|@)", value))
    return result


def main():
    paths = list(files())
    problems = 0
    for path in paths:
        for flag in check_file(path):
            print(f"Check {path.relative_to(ROOT)}: {flag}")
            problems += 1
    for bundle in ("Resources", "Live"):
        for file in ("Localizable.strings", "InfoPlist.strings"):
            if translations(bundle, "en", file) != translations(bundle, "ja", file):
                raise SystemExit(f"{bundle}/{file} translation keys or format arguments differ")
    if problems:
        raise SystemExit(f"Found {problems} public-tree review item(s)")
    print(f"Checked {len(paths)} source files and both localizations.")


if __name__ == "__main__":
    main()
