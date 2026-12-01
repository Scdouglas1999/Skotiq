"""version.yaml: the release, its build number and its channel, and the copies
of the release that other files carry.

    python3 scripts/version_file.py build_number      # print one field
    python3 scripts/version_file.py set 9.6.0 49      # stamp a release everywhere

`set` writes version.yaml and every copy in STAMPED (the app pubspecs, the
Windows installer, the release a linked client compares, the default Docker
bundle name), or nothing when any of them is not where it expects it.
tools/production/version_consistency_audit.dart checks the copies CI reads.
"""

import re
import sys
from pathlib import Path

CHANNELS = ("stable", "beta", "alpha")
ROOT = Path(__file__).resolve().parent.parent
RELEASE = re.compile(r"^\d+\.\d+\.\d+$")


def read(text):
    """{version, build_number, channel} from version.yaml text; a field that is
    missing or malformed is None. A channel declared more than once is None."""
    version = re.search(r"""^version:[ \t]*["']?([^"'#\s]+)""", text, re.M)
    build = re.search(r"^build_number:[ \t]*(\d+)", text, re.M)
    channels = list(re.finditer(
        r"^channel:[ \t]*(?P<quote>[\"']?)(?P<channel>stable|beta|alpha)(?P=quote)[ \t]*(?:#.*)?$",
        text, re.M,
    ))
    declarations = re.findall(r"^channel:", text, re.M)
    return {
        "version": version.group(1) if version else None,
        "build_number": int(build.group(1)) if build else None,
        "channel": channels[0].group("channel")
        if len(channels) == 1 and len(declarations) == 1 else None,
    }


# (file, pattern, replacement, how many times the pattern must match; None:
# at least once). The replacement sees the release as {v} and the build as {b}.
STAMPED = (
    ("version.yaml", r"""(?m)^version:([ \t]*)(["']?)[^"'#\s]+\2""", r'version:\g<1>\g<2>{v}\g<2>', 1),
    ("version.yaml", r"(?m)^build_number:([ \t]*)\d+", r"build_number:\g<1>{b}", 1),
    ("apps/desktop/pubspec.yaml", r"(?m)^version: \S+", "version: {v}+{b}", 1),
    ("apps/mobile/pubspec.yaml", r"(?m)^version: \S+", "version: {v}+{b}", 1),
    ("apps/desktop/installer/installer.iss", r'(?m)^#define MyAppVersion "[^"]*"',
     '#define MyAppVersion "{v}"', 1),
    ("packages/skotiq_remote_protocol/lib/src/link_version.dart",
     r"(?m)^const String skotiqRelease = '[^']*';", "const String skotiqRelease = '{v}';", 1),
    ("packaging/appliance/docker/docker-compose.yml",
     r"skotiq-linux-x64-\d+\.\d+\.\d+\.tar\.gz", "skotiq-linux-x64-{v}.tar.gz", None),
    ("packaging/appliance/docker/Dockerfile",
     r"skotiq-linux-x64-\d+\.\d+\.\d+\.tar\.gz", "skotiq-linux-x64-{v}.tar.gz", None),
)


def stamp(root, version, build_number):
    """Write `version`+`build_number` into version.yaml and every copy; raise
    ValueError, having written nothing, when a copy is not found."""
    if not RELEASE.match(version):
        raise ValueError(f"{version} is not a release (x.y.z)")
    if build_number < 1:
        raise ValueError(f"build number {build_number} is not positive")
    texts = {}
    for name, pattern, replacement, count in STAMPED:
        path = root / name
        text = texts.get(name)
        if text is None:
            text = path.read_text()
        filled = replacement.replace("{v}", version).replace("{b}", str(build_number))
        text, found = re.subn(pattern, filled, text)
        if found == 0 or (count is not None and found != count):
            raise ValueError(f"{name}: expected {count or 'at least 1'} match of {pattern}, found {found}")
        texts[name] = text
    for name, text in texts.items():
        (root / name).write_text(text)
    return sorted(texts)


def main(argv):
    if len(argv) >= 2 and argv[1] == "set":
        if len(argv) != 4 or not argv[3].isdigit():
            print("usage: version_file.py set <x.y.z> <build_number>", file=sys.stderr)
            return 2
        try:
            written = stamp(ROOT, argv[2], int(argv[3]))
        except ValueError as error:
            print(f"::error::{error}", file=sys.stderr)
            return 1
        print("\n".join(written))
        return 0
    if len(argv) not in (2, 3) or argv[1] not in ("version", "build_number", "channel"):
        print("usage: version_file.py version|build_number|channel [path]", file=sys.stderr)
        print("       version_file.py set <x.y.z> <build_number>", file=sys.stderr)
        return 2
    path = Path(argv[2]) if len(argv) == 3 else Path("version.yaml")
    value = read(path.read_text())[argv[1]]
    if value is None:
        print(f"::error::{path} declares no valid {argv[1]}.", file=sys.stderr)
        return 1
    print(value)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
