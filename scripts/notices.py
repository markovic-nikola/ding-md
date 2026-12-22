#!/usr/bin/env python3
"""Write the licence notices of every library built into Ding, as Markdown, to stdout.

The MIT and Apache licences of Ding's dependencies (Rune among them) ask that their notices
travel with the binaries; scripts/release.sh ships this file inside each package and beside it.

The fonts in Ding's own assets/fonts/ come first, each with its NAME-LICENSE.txt. Then only the
crates the Linux binary links are listed: normal dependencies, walked from Ding,
not build or dev ones. Packages whose licence texts are identical (a workspace's crates, say)
share one entry.

    scripts/notices.py > THIRD_PARTY_LICENSES.md
"""

import hashlib
import json
import platform
import subprocess
import sys
from pathlib import Path

LICENCE_FILES = ("LICENSE", "LICENCE", "COPYING", "NOTICE", "UNLICENSE", "THIRD_PARTY_NOTICES")


def metadata():
    target = f"{platform.machine()}-unknown-linux-gnu"
    out = subprocess.run(
        ["cargo", "metadata", "--format-version", "1", "--locked", "--filter-platform", target],
        check=True, capture_output=True, text=True,
    ).stdout
    return json.loads(out)


def linked(meta):
    """Package ids the binary links: normal dependencies reachable from the root."""
    nodes = {n["id"]: n for n in meta["resolve"]["nodes"]}
    root = meta["resolve"]["root"]
    seen, todo = set(), [root]
    while todo:
        pid = todo.pop()
        if pid in seen:
            continue
        seen.add(pid)
        for dep in nodes[pid]["deps"]:
            if any(k["kind"] is None for k in dep["dep_kinds"]):
                todo.append(dep["pkg"])
    seen.discard(root)
    return seen


def licence_texts(manifest):
    """The licence files beside a crate and, for a crate inside a git checkout (like Rune's,
    whose main LICENSE sits at the top of its workspace), those in every folder up to the
    checkout's root."""
    here = Path(manifest).parent
    in_checkout = "/git/checkouts/" in str(here)
    found = []
    for folder in [here, *here.parents]:
        found += [
            (f.name, f.read_text(errors="replace").strip())
            for f in sorted(folder.iterdir())
            if f.is_file() and f.name.upper().startswith(LICENCE_FILES)
        ]
        if not in_checkout or (folder / ".git").exists():
            break
    return found


def main():
    meta = metadata()
    wanted = linked(meta)
    groups = {}
    for pkg in sorted(meta["packages"], key=lambda p: (p["name"], p["version"])):
        if pkg["id"] not in wanted:
            continue
        texts = licence_texts(pkg["manifest_path"])
        key = hashlib.sha256(json.dumps(texts).encode()).hexdigest() if texts else f"none:{pkg['id']}"
        group = groups.setdefault(key, {"packages": [], "texts": texts, "licences": set(), "sources": set()})
        group["packages"].append(f"{pkg['name']} {pkg['version']}")
        group["licences"].add(pkg.get("license") or "see the text below")
        if pkg.get("repository"):
            group["sources"].add(pkg["repository"])

    fonts = sorted(Path(meta["workspace_root"], "assets", "fonts").glob("*-LICENSE.txt"))

    out = sys.stdout
    out.write("# Third-party licences\n\n")
    carried = ", and carries the fonts below" if fonts else ""
    out.write(f"Ding is built with these {len(wanted)} libraries{carried}. Their notices follow, as their licences ask.\n")
    for licence in fonts:
        name = licence.name.removesuffix("-LICENSE.txt")
        out.write(f"\n## Font: {name}\n\n````text\n{licence.read_text().strip()}\n````\n")
    for group in sorted(groups.values(), key=lambda g: g["packages"][0]):
        out.write(f"\n## {', '.join(group['packages'])}\n\n")
        out.write(f"Licence: {' / '.join(sorted(group['licences']))}\n")
        if group["sources"]:
            out.write(f"Source: {', '.join(sorted(group['sources']))}\n")
        if not group["texts"]:
            out.write("\nThe package ships no licence file; its licence is the one named above.\n")
        for name, text in group["texts"]:
            # A longer fence than any licence text uses, so none can close it early.
            out.write(f"\n### {name}\n\n````text\n{text}\n````\n")


if __name__ == "__main__":
    main()
