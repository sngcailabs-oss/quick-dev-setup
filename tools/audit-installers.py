#!/usr/bin/env python3
# Copyright 2026 SNGC AI Labs OSS
# SPDX-License-Identifier: Apache-2.0
#
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
#
#     http://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.

"""Generate docs/installers.md: one row per remote execution/download path.

Inputs are the repository itself, never the network:

* `catalog.json` install entries whose type is a remote fetch or execution
  (`script`, `script-tag`, `git-clone`, `chrome`, `brew-tap`, `npm-g`, `uv-py`,
  `fnm-node`, `ollama-model`), and
* every `https://` literal in `lib/*.sh` and `devsetup.ps1`.

The disposition column is resolved against `SECURITY.md`'s URL or backticked
token. `--strict` fails when a row has no disposition, so a new remote URL
cannot land without a documented disposition.

Usage:
    python3 -B tools/audit-installers.py            # write docs/installers.md
    python3 -B tools/audit-installers.py --check    # fail if it is stale
    python3 -B tools/audit-installers.py --strict   # fail on a missing disposition

Python 3.9 compatible. No third-party imports.
"""

import argparse
import difflib
import fnmatch
import json
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
CATALOG = ROOT / "catalog.json"
SECURITY = ROOT / "SECURITY.md"
OUTPUT = ROOT / "docs" / "installers.md"

OS_ORDER = {"macos": 0, "linux": 1, "windows": 2, "all": 3}

# The catalog types this inventory covers. Package-manager types (brew, apt,
# winget, ...) are excluded: they fetch through the package manager's own
# signed/checksummed channel, which is documented separately.
INCLUDED_TYPES = {
    "script",
    "script-tag",
    "git-clone",
    "chrome",
    "brew-tap",
    "npm-g",
    "uv-py",
    "fnm-node",
    "ollama-model",
}

RUNTIME_TYPES = {
    "npm-g": (
        "runtime (npm latest)",
        "package manager (npm registry integrity)",
        "user (npm -g)",
    ),
    "ollama-model": (
        "runtime (mutable model tag)",
        "none (no digest recorded)",
        "user (ollama pull)",
    ),
    "uv-py": (
        "runtime (latest stable)",
        "package manager (uv, no hash recorded)",
        "user (uv)",
    ),
    "fnm-node": (
        "runtime (LTS)",
        "package manager (fnm, no hash recorded)",
        "user (fnm)",
    ),
}

# URL literals that have a specific, known disposition. A literal that is not
# in here still gets a row (generic fallback) and `--strict` reports it as
# missing, so it cannot be forgotten.
APT_URLS = {
    "https://cli.github.com/packages/githubcli-archive-keyring.gpg": (
        "repo.github-cli", "apt-key", "none",
        "GPG fingerprint pin",
        "user download; sudo writes /etc/apt/keyrings",
    ),
    "https://cli.github.com/packages": (
        "repo.github-cli", "apt-source", "none",
        "apt signature via pinned keyring",
        "sudo (apt update)",
    ),
    "https://pkgs.k8s.io/core:/stable:/v1.34/deb/Release.key": (
        "repo.kubernetes", "apt-key", "v1.34 repository line",
        "GPG fingerprint pin",
        "user download; sudo writes /etc/apt/keyrings",
    ),
    "https://pkgs.k8s.io/core:/stable:/v1.34/deb/": (
        "repo.kubernetes", "apt-source", "v1.34 repository line",
        "apt signature via pinned keyring",
        "sudo (apt update)",
    ),
    "https://apt.releases.hashicorp.com/gpg": (
        "repo.hashicorp", "apt-key", "none",
        "GPG fingerprint pin",
        "user download; sudo writes /etc/apt/keyrings",
    ),
    "https://apt.releases.hashicorp.com": (
        "repo.hashicorp", "apt-source", "none",
        "apt signature via pinned keyring",
        "sudo (apt update)",
    ),
    "https://raw.githubusercontent.com/eza-community/eza/main/deb.asc": (
        "repo.eza", "apt-key", "none (branch main)",
        "GPG fingerprint pin (mutable URL)",
        "user download; sudo writes /etc/apt/keyrings",
    ),
    "https://deb.gierens.de": (
        "repo.eza", "apt-source", "none",
        "apt signature via pinned keyring",
        "sudo (apt update)",
    ),
    "https://packages.microsoft.com/keys/microsoft.asc": (
        "repo.azure-cli", "apt-key", "none",
        "GPG fingerprint pin",
        "user download; sudo writes /etc/apt/keyrings",
    ),
    "https://packages.microsoft.com/repos/azure-cli/": (
        "repo.azure-cli", "apt-source", "none",
        "apt signature via pinned keyring",
        "sudo (apt update)",
    ),
}

# Templates in lib/*.sh that cannot be a literal URL. Each is rendered to the
# concrete URL the only caller uses, so the row can be matched in SECURITY.md.
DYNAMIC_URLS = {
    "https://api.github.com/repos/${repo}/releases/latest": {
        "capability": "ops.lazydocker",
        "os": "linux",
        "type": "github-api",
        "target": "https://api.github.com/repos/jesseduffield/lazydocker/releases/latest",
        "pin": "runtime (latest release tag)",
        "integrity": "none (read-only lookup)",
        "executes": "user (read-only curl)",
    },
    "https://raw.githubusercontent.com/${repo}/${tag}/${path}": {
        "capability": "ops.lazydocker",
        "os": "linux",
        "type": "script",
        "target": (
            "https://raw.githubusercontent.com/jesseduffield/lazydocker/"
            "<tag>/scripts/install_update_linux.sh"
        ),
        "pin": "runtime (latest release tag)",
        "integrity": "none (tag recorded in state)",
        "executes": "user (curl | bash)",
    },
}

URL_RE = re.compile(r"https://[^\s\"'`]+")
SEC_URL_RE = re.compile(r"https://[^\s`'\")\]]+")
BACKTICK_RE = re.compile(r"`([^`\n]+)`")
SHA_RE = re.compile(r"^[0-9a-f]{40}$")


def esc(value):
    """Escape a value for a Markdown table cell."""
    return str(value).replace("|", "\\|").replace("\n", " ")


def code(value):
    return "`%s`" % esc(value)


def norm_url(url):
    """Normalise a URL for comparison: no trailing slash, placeholders -> *."""
    url = url.strip().rstrip("/")
    url = re.sub(r"<[^>]+>", "*", url)
    url = re.sub(r"\$\{[^}]+\}", "*", url)
    return url


def ref_pin(ref):
    """Classify a git ref from a URL path or fragment."""
    if SHA_RE.match(ref):
        return "commit %s" % ref[:7]
    if ref in ("main", "master", "HEAD"):
        return "none (branch %s)" % ref
    return "tag %s" % ref


def pin_from_script_url(url, extra):
    """Resolve a script URL's pin from the URL, then from its arguments."""
    match = re.search(r"/releases/download/([^/]+)/", url)
    if match:
        return ref_pin(match.group(1))
    match = re.search(r"raw\.githubusercontent\.com/[^/]+/[^/]+/([^/]+)/", url)
    if match:
        return ref_pin(match.group(1))
    for pattern in (r"--version\s+(\S+)", r"--release\s+(\S+)"):
        match = re.search(pattern, extra)
        if match:
            return ref_pin(match.group(1))
    match = re.search(r"OLLAMA_VERSION=(\S+)", extra)
    if match:
        return ref_pin(match.group(1))
    return "none"


def binary_pin_from_extra(extra):
    match = re.search(r"\b(bun-v[0-9][^\s]*)", extra)
    if match:
        return match.group(1)
    match = re.search(r"\b(v[0-9]+\.[0-9]+\.[0-9]+)\b", extra)
    if match:
        return match.group(1)
    return ""


def integrity_for_pin(pin):
    if pin.startswith("commit "):
        return "commit pin"
    if pin.startswith("tag "):
        return "tag pin (movable)"
    if pin.startswith("none (branch "):
        return "none (branch)"
    return "none"


def add_row(rows, seen, row):
    """Append a row unless an identical inventory row already exists."""
    key = (row["capability"], row["os"], row["type"], row["target"])
    if key in seen:
        raise SystemExit(
            "duplicate inventory row: %s / %s / %s / %s" % key
        )
    seen.add(key)
    rows.append(row)


def catalog_rows(catalog, rows, seen):
    catalog_urls = set()
    for phase in catalog["phases"]:
        for item in phase["items"]:
            for os_name in ("macos", "linux", "windows"):
                install = item["install"].get(os_name, {})
                kind = install.get("type", "na")
                if kind not in INCLUDED_TYPES:
                    continue
                package = str(install.get("package", ""))
                extra = str(install.get("extra", ""))
                capability = item["capability"]
                needles = []

                if kind in RUNTIME_TYPES:
                    pin, integrity, executes = RUNTIME_TYPES[kind]
                    if kind == "npm-g":
                        target = "npm:%s" % package
                        needles = [package]
                    elif kind == "ollama-model":
                        target = "ollama:%s" % package
                        needles = [package]
                    elif kind == "uv-py":
                        target = "uv python install --default (%s)" % package
                        needles = ["uv python install --default"]
                    else:  # fnm-node
                        target = "fnm install --lts"
                        needles = ["fnm install --lts"]
                elif kind == "brew-tap":
                    target = "%s (package %s)" % (package, extra or package)
                    pin = "none (tap HEAD)"
                    integrity = "package manager (Homebrew formula/cask sha256)"
                    executes = "user (brew)"
                    needles = ["brew tap %s" % package]
                elif kind == "script-tag":
                    target = "%s@<latest tag>/%s" % (package, extra)
                    pin = "runtime (latest release tag)"
                    integrity = "none (tag recorded in state)"
                    executes = "user (curl | bash)"
                    needles = [package]
                elif kind == "git-clone":
                    url, _, ref = package.partition("#")
                    target = package
                    pin = ref_pin(ref) if ref else "none"
                    integrity = integrity_for_pin(pin) if ref else "none"
                    executes = "user (git clone)"
                    needles = [url]
                    catalog_urls.add(url)
                else:  # script, chrome
                    target = package
                    needles = [package]
                    catalog_urls.add(package)
                    executes = "user (curl | bash)"

                if kind == "script":
                    pin = pin_from_script_url(package, extra)
                    integrity = integrity_for_pin(pin)
                    binary = binary_pin_from_extra(extra)
                    if pin == "none" and binary:
                        pin = "none (installer script); binary %s" % binary
                        integrity = "none (no script hash)"
                elif kind == "chrome":
                    pin = "none (stable channel)"
                    integrity = "sha256 vs apt Packages index"
                    executes = "sudo (apt/dpkg)"

                add_row(rows, seen, {
                    "capability": capability,
                    "os": os_name,
                    "type": kind,
                    "target": target,
                    "pin": pin,
                    "integrity": integrity,
                    "executes": executes,
                    "needles": needles,
                })
    return catalog_urls


def literal_urls():
    """Return [(relative path, line number, URL literal)] for platform code."""
    found = []
    paths = sorted((ROOT / "lib").glob("*.sh")) + [ROOT / "devsetup.ps1"]
    for path in paths:
        rel = str(path.relative_to(ROOT))
        with path.open(encoding="utf-8") as handle:
            for lineno, line in enumerate(handle, 1):
                for match in URL_RE.finditer(line):
                    url = re.split(r"\\", match.group(0))[0]
                    url = url.rstrip(".,;:")
                    if url:
                        found.append((rel, lineno, url))
    return found


def classify_literal(url):
    """Map a literal URL to its row fields."""
    if url in APT_URLS:
        capability, kind, pin, integrity, executes = APT_URLS[url]
        return {
            "capability": capability, "type": kind, "pin": pin,
            "integrity": integrity, "executes": executes,
        }
    if url.startswith("https://endoflife.date/api/"):
        return {
            "capability": "catalog.versions", "os": "all", "type": "version-feed",
            "pin": "none (read-only feed)", "integrity": "none (read-only)",
            "executes": "user (read-only curl)",
        }
    if url == "https://github.com/settings/keys":
        return {
            "capability": "git.ssh", "os": "all", "type": "instruction",
            "pin": "none", "integrity": "n/a (not fetched)",
            "executes": "never (printed instruction)",
        }
    if url.startswith("https://dl.google.com/linux/chrome/deb/"):
        return {
            "capability": "app.chrome", "os": "linux", "type": "chrome-index",
            "pin": "none (stable channel)",
            "integrity": "sha256 source (index not signature-verified)",
            "executes": "user (read-only curl)",
        }
    if "raw.githubusercontent.com/Homebrew/install/" in url:
        pin = pin_from_script_url(url, "")
        return {
            "capability": "bootstrap.homebrew", "os": "macos", "type": "script",
            "pin": pin, "integrity": integrity_for_pin(pin),
            "executes": "user (curl | bash)",
        }
    # Generic fallback: still inventoried, and `--strict` will flag it until
    # SECURITY.md carries a disposition for it.
    pin = pin_from_script_url(url, "")
    host = re.sub(r"^https://", "", url).split("/")[0]
    return {
        "capability": "remote.%s" % host, "os": "all", "type": "script",
        "pin": pin, "integrity": integrity_for_pin(pin),
        "executes": "user (curl | bash)",
    }


def literal_rows(literals, catalog_urls, rows, seen):
    sources = {}
    emitted = set()
    for rel, lineno, url in literals:
        sources.setdefault(url, []).append("%s:%d" % (rel, lineno))
        if url in emitted:
            continue
        emitted.add(url)
        if url in DYNAMIC_URLS:
            spec = DYNAMIC_URLS[url]
            row = dict(spec)
            row["os"] = spec["os"]
            row["needles"] = [spec["target"]]
            add_row(rows, seen, row)
            continue
        if url in catalog_urls:
            # The catalog row already covers this URL.
            continue
        fields = classify_literal(url)
        add_row(rows, seen, {
            "capability": fields["capability"],
            "os": fields.get("os", "linux" if "platform-linux" in rel else "all"),
            "type": fields["type"],
            "target": url,
            "pin": fields["pin"],
            "integrity": fields["integrity"],
            "executes": fields["executes"],
            "needles": [url],
        })
    return sources


def security_index():
    text = SECURITY.read_text(encoding="utf-8")
    urls = set()
    for match in SEC_URL_RE.finditer(text):
        urls.add(norm_url(match.group(0).rstrip(".,;:")))
    tokens = set(BACKTICK_RE.findall(text))
    return urls, tokens


def has_disposition(row, sec_urls, sec_tokens):
    for needle in row["needles"]:
        if needle.startswith("https://"):
            wanted = norm_url(needle)
            for known in sec_urls:
                if wanted == known:
                    return True
                if "*" in known and fnmatch.fnmatchcase(wanted, known):
                    return True
        elif needle in sec_tokens:
            return True
    return False


def build_rows():
    catalog = json.loads(CATALOG.read_text(encoding="utf-8"))
    rows = []
    seen = set()
    catalog_urls = catalog_rows(catalog, rows, seen)
    literals = literal_urls()
    sources = literal_rows(literals, catalog_urls, rows, seen)
    sec_urls, sec_tokens = security_index()
    for row in rows:
        row["disposition"] = (
            "present" if has_disposition(row, sec_urls, sec_tokens) else "missing"
        )
    rows.sort(key=lambda row: (
        row["capability"],
        OS_ORDER.get(row["os"], 99),
        row["type"],
        row["target"],
    ))
    return rows, sources


def render(rows, sources):
    lines = []
    lines.append("# Installer inventory")
    lines.append("")
    lines.append("One row per remote execution or download path, generated by")
    lines.append("`tools/audit-installers.py` from `catalog.json` and every `https://`")
    lines.append("literal in `lib/*.sh` and `devsetup.ps1`. **Do not edit this file by")
    lines.append("hand.**")
    lines.append("")
    lines.append("```sh")
    lines.append("python3 -B tools/audit-installers.py            # regenerate")
    lines.append("python3 -B tools/audit-installers.py --check    # fail if stale")
    lines.append("python3 -B tools/audit-installers.py --strict   # fail on a missing disposition")
    lines.append("```")
    lines.append("")
    lines.append("`Pin` is the version selector that travels with this release. `runtime`")
    lines.append("means the version is chosen at install time. `Integrity` is what is")
    lines.append("checked before the code runs; `none` is an explicit absence, not an")
    lines.append("oversight. `SECURITY.md` is `missing` when no URL or backticked token in")
    lines.append("that file documents the row; `--strict` fails on any `missing`.")
    lines.append("")
    lines.append("| Capability | OS | Installer type | Target | Pin | Integrity | Executes as | SECURITY disposition |")
    lines.append("|---|---|---|---|---|---|---|---|")
    for row in rows:
        lines.append("| %s | %s | %s | %s | %s | %s | %s | %s |" % (
            code(row["capability"]),
            esc(row["os"]),
            code(row["type"]),
            code(row["target"]),
            esc(row["pin"]),
            esc(row["integrity"]),
            esc(row["executes"]),
            esc(row["disposition"]),
        ))
    lines.append("")
    lines.append("%d rows." % len(rows))
    lines.append("")
    lines.append("## Where URL literals live")
    lines.append("")
    lines.append("Every `https://` literal in the platform code maps to a row above.")
    lines.append("")
    for url in sorted(sources):
        lines.append("- %s - %s" % (
            code(url),
            ", ".join(code(loc) for loc in sources[url]),
        ))
    lines.append("")
    return "\n".join(lines)


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--check", action="store_true",
                        help="exit 1 when docs/installers.md is stale")
    parser.add_argument("--strict", action="store_true",
                        help="exit 1 when a row has no SECURITY.md disposition")
    args = parser.parse_args(argv)

    rows, sources = build_rows()
    text = render(rows, sources)
    status = 0

    if args.strict:
        missing = [row for row in rows if row["disposition"] == "missing"]
        for row in missing:
            print(
                "missing SECURITY.md disposition: %s (%s) %s"
                % (row["capability"], row["os"], row["target"]),
                file=sys.stderr,
            )
        if missing:
            print(
                "%d row(s) have no SECURITY.md disposition" % len(missing),
                file=sys.stderr,
            )
            status = 1
        else:
            print("all %d rows have a SECURITY.md disposition" % len(rows))

    if args.check:
        current = ""
        if OUTPUT.exists():
            current = OUTPUT.read_text(encoding="utf-8")
        if current != text:
            diff = difflib.unified_diff(
                current.splitlines(True),
                text.splitlines(True),
                fromfile=str(OUTPUT.relative_to(ROOT)),
                tofile="regenerated",
            )
            sys.stderr.writelines(diff)
            print(
                "docs/installers.md is stale; run: python3 -B tools/audit-installers.py",
                file=sys.stderr,
            )
            status = 1
        else:
            print("docs/installers.md is up to date (%d rows)" % len(rows))

    if not args.check and not args.strict:
        OUTPUT.parent.mkdir(parents=True, exist_ok=True)
        OUTPUT.write_text(text, encoding="utf-8")
        print("wrote docs/installers.md (%d rows)" % len(rows))

    return status


if __name__ == "__main__":
    sys.exit(main())
